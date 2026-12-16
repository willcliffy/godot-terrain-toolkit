extends RefCounted
class_name VoxelMarchingCubesGPU
## Builds chunk meshes on a dedicated thread that owns a local RenderingDevice.
## The main thread queues one batch at a time and polls for completed vertex data.

const SHADER: RDShaderFile = preload("marching_cubes.glsl")
const MAX_TRIANGLES_PER_VOXEL := 5
const BYTES_PER_TRIANGLE := 9 * 4
const DEFAULT_BUFFER_BUDGET_MIB := 128

class Slot:
	var density: RID
	var positions: RID
	var normals: RID
	var counter: RID
	var uniform_set: RID

var _worker := Thread.new()
var _startup := Semaphore.new()
var _work_available := Semaphore.new()
var _mutex := Mutex.new()
var _initialized := false
var _stopping := false
var _busy := false
var _jobs: Array = []
var _iso_level: float
var _voxel_size: float
var _completed: Array = []
var _slot_count: int

# Accessed only by the thread that created the device.
var _rd: RenderingDevice
var _shader: RID
var _pipeline: RID
var _lookup: RID
var _slots: Array[Slot] = []
var _n: int
var _max_triangles: int

## Returns null if the device or a batch of at least one slot cannot be initialized.
static func create(chunk_voxels: int, slot_count: int, buffer_budget_mib: int = DEFAULT_BUFFER_BUDGET_MIB) -> VoxelMarchingCubesGPU:
	if buffer_budget_mib < 1 or buffer_budget_mib > (9223372036854775807 >> 20):
		return null
	var gpu := VoxelMarchingCubesGPU.new()
	if gpu._worker.start(gpu._run.bind(chunk_voxels, slot_count, buffer_budget_mib << 20)) != OK:
		return null
	gpu._startup.wait()
	if not gpu._initialized:
		gpu._worker.wait_to_finish()
		return null
	return gpu

func _run(chunk_voxels: int, slot_count: int, budget_bytes: int) -> void:
	_rd = RenderingServer.create_local_rendering_device()
	_initialized = _rd != null and _setup(chunk_voxels, slot_count, budget_bytes)
	_startup.post()
	if _initialized:
		while true:
			_work_available.wait()
			_mutex.lock()
			if _stopping:
				_mutex.unlock()
				break
			var jobs := _jobs
			var iso_level := _iso_level
			var voxel_size := _voxel_size
			_jobs = []
			_mutex.unlock()

			var results := _mesh_batch(jobs, iso_level, voxel_size)

			_mutex.lock()
			_completed = results
			_mutex.unlock()
	if _rd != null:
		_free_device()

func _setup(chunk_voxels: int, slot_count: int, budget_bytes: int) -> bool:
	if chunk_voxels <= 0 or slot_count <= 0:
		return false
	# Use a float for the preliminary bound so extreme runtime sizes cannot overflow
	# integer buffer calculations. A voxel count that fits the budget is exact here.
	var voxel_count := float(chunk_voxels) * chunk_voxels * chunk_voxels
	if voxel_count * (MAX_TRIANGLES_PER_VOXEL * BYTES_PER_TRIANGLE * 2) > budget_bytes:
		return false

	_n = chunk_voxels
	_max_triangles = MAX_TRIANGLES_PER_VOXEL * int(voxel_count)
	var grid := _n + 3
	var density_bytes := grid * grid * grid * 4
	var vertex_bytes := _max_triangles * BYTES_PER_TRIANGLE
	var slot_bytes := density_bytes + vertex_bytes * 2 + 4
	var lookup_bytes := VoxelMarchingCubesTables.lookup.to_byte_array()
	@warning_ignore("integer_division")
	var budgeted_slots := (budget_bytes - lookup_bytes.size()) / slot_bytes
	var slots_to_allocate := mini(slot_count, budgeted_slots)
	if slots_to_allocate <= 0:
		return false

	var spirv := SHADER.get_spirv()
	if spirv.compile_error_compute != "":
		push_error("Marching cubes shader failed to compile: %s" % spirv.compile_error_compute)
		return false
	_shader = _rd.shader_create_from_spirv(spirv)
	if not _shader.is_valid():
		return false
	_pipeline = _rd.compute_pipeline_create(_shader)
	if not _pipeline.is_valid():
		return false

	_lookup = _rd.storage_buffer_create(lookup_bytes.size(), lookup_bytes)
	if not _lookup.is_valid():
		return false

	for i in slots_to_allocate:
		var slot := Slot.new()
		_slots.append(slot)
		slot.density = _rd.storage_buffer_create(density_bytes)
		slot.positions = _rd.storage_buffer_create(vertex_bytes)
		slot.normals = _rd.storage_buffer_create(vertex_bytes)
		slot.counter = _rd.storage_buffer_create(4)
		var buffers := [slot.density, _lookup, slot.positions, slot.normals, slot.counter]
		var uniforms: Array[RDUniform] = []
		for binding in buffers.size():
			if not buffers[binding].is_valid():
				return false
			var u := RDUniform.new()
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
			u.binding = binding
			u.add_id(buffers[binding])
			uniforms.append(u)
		slot.uniform_set = _rd.uniform_set_create(uniforms, _shader, 0)
		if not slot.uniform_set.is_valid():
			return false
	_slot_count = _slots.size()
	return true

func free_slot_count() -> int:
	return 0 if _busy else _slot_count

## Queues up to free_slot_count() jobs. Each job is [request, density: PackedFloat32Array].
func dispatch(jobs: Array, iso_level: float, voxel_size: float) -> void:
	if jobs.is_empty():
		return
	assert(jobs.size() <= free_slot_count(), "Wait for the previous batch before dispatching again")
	_busy = true
	_mutex.lock()
	_jobs = jobs
	_iso_level = iso_level
	_voxel_size = voxel_size
	_mutex.unlock()
	_work_available.post()

## Polls for [request, positions, normals] per job. Positions/normals are chunk-local.
func collect() -> Array:
	if not _busy:
		return []
	_mutex.lock()
	var results := _completed
	_completed = []
	_mutex.unlock()
	if not results.is_empty():
		_busy = false
	return results

func _mesh_batch(jobs: Array, iso_level: float, voxel_size: float) -> Array:
	var push := PackedByteArray()
	push.resize(16)
	push.encode_float(0, iso_level)
	push.encode_float(4, voxel_size)
	push.encode_u32(8, _n)
	push.encode_u32(12, _max_triangles)

	var zero := PackedByteArray([0, 0, 0, 0])
	var groups := ceili(_n / 4.0)
	# Uploads must happen before the compute list begins.
	for i in jobs.size():
		var slot := _slots[i]
		var bytes := (jobs[i][1] as PackedFloat32Array).to_byte_array()
		_rd.buffer_update(slot.density, 0, bytes.size(), bytes)
		_rd.buffer_update(slot.counter, 0, 4, zero)

	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipeline)
	for i in jobs.size():
		var slot := _slots[i]
		_rd.compute_list_bind_uniform_set(list, slot.uniform_set, 0)
		_rd.compute_list_set_push_constant(list, push, push.size())
		_rd.compute_list_dispatch(list, groups, groups, groups)
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()

	var results := []
	for i in jobs.size():
		var slot := _slots[i]
		var request: Variant = jobs[i][0]
		var count := _rd.buffer_get_data(slot.counter).decode_u32(0)
		if count > _max_triangles:
			push_warning("Marching cubes output overflowed for chunk %s; mesh is incomplete." % [request])
			count = _max_triangles
		var positions := PackedVector3Array()
		var normals := PackedVector3Array()
		if count > 0:
			var size := count * BYTES_PER_TRIANGLE
			positions = _rd.buffer_get_data(slot.positions, 0, size).to_vector3_array()
			normals = _rd.buffer_get_data(slot.normals, 0, size).to_vector3_array()
		results.append([request, positions, normals])
	return results

func release() -> void:
	if not _worker.is_started():
		return
	_mutex.lock()
	_stopping = true
	_mutex.unlock()
	_work_available.post()
	_worker.wait_to_finish()
	_jobs = []
	_completed = []
	_busy = false
	_slot_count = 0

func _free_device() -> void:
	for slot in _slots:
		for rid in [slot.uniform_set, slot.density, slot.positions, slot.normals, slot.counter]:
			if rid.is_valid():
				_rd.free_rid(rid)
	_slots.clear()
	for rid in [_pipeline, _lookup, _shader]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_rd.free()
	_rd = null
