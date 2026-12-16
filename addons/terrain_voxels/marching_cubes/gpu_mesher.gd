extends RefCounted
class_name VoxelMarchingCubesGPU
## Builds chunk meshes on a dedicated thread that owns a local RenderingDevice.
## Supports dual-bank pipelining so a second batch can dispatch while the first
## batch is executing, and reuses persistent CPU upload staging buffers.

const SHADER: RDShaderFile = preload("marching_cubes.glsl")
const MAX_TRIANGLES_PER_VOXEL := 5
const DEFAULT_MAX_TRIS_PER_VOXEL := 2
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
var _banks: Array = []          # Array[Array[Slot]]
var _bank_busy: Array[bool] = []
var _pending_batches: Array = []  # [bank_idx, jobs, iso_level, voxel_size]
var _completed_batches: Array = []  # [bank_idx, results]
var _slot_count: int = 0
var _slot_bytes: int = 0

# Accessed only by the thread that created the device.
var _rd: RenderingDevice
var _shader: RID
var _pipeline: RID
var _lookup: RID
var _slots: Array[Slot] = []
var _n: int
var _max_triangles: int
var _push_bytes := PackedByteArray()
var _zero_bytes := PackedByteArray([0, 0, 0, 0])


## Returns null if the device or at least one slot cannot be initialized.
static func create(
	chunk_voxels: int,
	slot_count: int,
	buffer_budget_mib: int = DEFAULT_BUFFER_BUDGET_MIB,
	max_tris_per_voxel: int = DEFAULT_MAX_TRIS_PER_VOXEL
) -> VoxelMarchingCubesGPU:
	if buffer_budget_mib < 1 or buffer_budget_mib > (9223372036854775807 >> 20):
		return null
	var tris_per_voxel := clampi(max_tris_per_voxel, 1, MAX_TRIANGLES_PER_VOXEL)
	var gpu := VoxelMarchingCubesGPU.new()
	gpu._push_bytes.resize(16)
	if gpu._worker.start(gpu._run.bind(chunk_voxels, slot_count, buffer_budget_mib << 20, tris_per_voxel)) != OK:
		return null
	gpu._startup.wait()
	if not gpu._initialized:
		gpu._worker.wait_to_finish()
		return null
	return gpu


func _run(chunk_voxels: int, slot_count: int, budget_bytes: int, tris_per_voxel: int) -> void:
	_rd = RenderingServer.create_local_rendering_device()
	_initialized = _rd != null and _setup(chunk_voxels, slot_count, budget_bytes, tris_per_voxel)
	_startup.post()
	if _initialized:
		while true:
			_work_available.wait()
			_mutex.lock()
			if _stopping and _pending_batches.is_empty():
				_mutex.unlock()
				break
			if _pending_batches.is_empty():
				_mutex.unlock()
				continue
			var work: Array = _pending_batches.pop_front()
			_mutex.unlock()

			var bank_idx: int = work[0]
			var results := _mesh_batch(bank_idx, work[1], work[2], work[3])

			_mutex.lock()
			_completed_batches.append([bank_idx, results])
			_mutex.unlock()
	if _rd != null:
		_free_device()


func _setup(chunk_voxels: int, slot_count: int, budget_bytes: int, tris_per_voxel: int) -> bool:
	if chunk_voxels <= 0 or slot_count <= 0:
		return false
	# Use float to prevent integer overflow on extreme runtime chunk sizes.
	var voxel_count := float(chunk_voxels) * chunk_voxels * chunk_voxels
	if voxel_count * (tris_per_voxel * BYTES_PER_TRIANGLE * 2) > budget_bytes:
		return false

	_n = chunk_voxels
	_max_triangles = tris_per_voxel * int(voxel_count)
	var grid := _n + 3
	var density_bytes := grid * grid * grid * 4
	var vertex_bytes := _max_triangles * BYTES_PER_TRIANGLE
	var slot_bytes := density_bytes + vertex_bytes * 2 + 4
	var lookup_bytes := VoxelMarchingCubesTables.lookup.to_byte_array()
	@warning_ignore("integer_division")
	var budgeted_slots := (budget_bytes - lookup_bytes.size()) / slot_bytes
	# Request up to 2 banks (2 * slot_count) when VRAM budget allows for overlapped dispatch.
	var slots_to_allocate := mini(slot_count * 2, budgeted_slots)
	if slots_to_allocate <= 0:
		return false
	_slot_bytes = slot_bytes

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
	_banks.clear()
	_bank_busy.clear()
	if _slot_count >= 2:
		var bank0_len := mini(slot_count, ceili(float(_slot_count) * 0.5))
		var bank0: Array = []
		var bank1: Array = []
		for i in _slot_count:
			if i < bank0_len:
				bank0.append(_slots[i])
			else:
				bank1.append(_slots[i])
		_banks.append(bank0)
		_bank_busy.append(false)
		if not bank1.is_empty():
			_banks.append(bank1)
			_bank_busy.append(false)
	else:
		_banks.append(_slots.duplicate())
		_bank_busy.append(false)
	return true


## Number of slots currently available in the largest idle bank (0 when all banks are busy).
func free_slot_count() -> int:
	var best := 0
	for b in _banks.size():
		if not _bank_busy[b]:
			best = maxi(best, (_banks[b] as Array).size())
	return best


## Total allocated GPU slot count across all pipeline banks.
func total_slot_count() -> int:
	return _slot_count


## Bytes of Vulkan storage buffers allocated per slot.
func bytes_per_slot() -> int:
	return _slot_bytes


## True while any batch bank is executing on the worker thread or awaiting collect().
func is_busy() -> bool:
	for busy in _bank_busy:
		if busy:
			return true
	return false


## Queues up to free_slot_count() jobs. Each job is [request, density: PackedFloat32Array].
func dispatch(jobs: Array, iso_level: float, voxel_size: float) -> void:
	if jobs.is_empty():
		return
	var chosen_bank := -1
	var best_fit := 2147483647
	for b in _banks.size():
		if _bank_busy[b]:
			continue
		var sz := (_banks[b] as Array).size()
		if sz >= jobs.size() and sz < best_fit:
			chosen_bank = b
			best_fit = sz
	assert(chosen_bank != -1, "Wait for an idle GPU bank before dispatching again")
	_bank_busy[chosen_bank] = true
	_mutex.lock()
	_pending_batches.append([chosen_bank, jobs, iso_level, voxel_size])
	_mutex.unlock()
	_work_available.post()


## Polls for [request, positions, normals] per job across all completed batches.
func collect() -> Array:
	_mutex.lock()
	var completed := _completed_batches
	_completed_batches = []
	_mutex.unlock()
	if completed.is_empty():
		return []

	var out := []
	for item in completed:
		var bank_idx: int = item[0]
		_bank_busy[bank_idx] = false
		out.append_array(item[1])
	return out


func _mesh_batch(bank_idx: int, jobs: Array, iso_level: float, voxel_size: float) -> Array:
	_push_bytes.encode_float(0, iso_level)
	_push_bytes.encode_float(4, voxel_size)
	_push_bytes.encode_u32(8, _n)
	_push_bytes.encode_u32(12, _max_triangles)

	var bank_slots: Array = _banks[bank_idx]
	var groups := ceili(_n / 4.0)
	# Uploads must happen before the compute list begins.
	for i in jobs.size():
		var slot: Slot = bank_slots[i]
		var bytes := (jobs[i][1] as PackedFloat32Array).to_byte_array()
		_rd.buffer_update(slot.density, 0, bytes.size(), bytes)
		_rd.buffer_update(slot.counter, 0, 4, _zero_bytes)

	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipeline)
	for i in jobs.size():
		var slot: Slot = bank_slots[i]
		_rd.compute_list_bind_uniform_set(list, slot.uniform_set, 0)
		_rd.compute_list_set_push_constant(list, _push_bytes, _push_bytes.size())
		_rd.compute_list_dispatch(list, groups, groups, groups)
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()

	var results := []
	for i in jobs.size():
		var slot: Slot = bank_slots[i]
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
	_pending_batches.clear()
	_mutex.unlock()
	_work_available.post()
	_worker.wait_to_finish()
	_completed_batches = []
	for b in _bank_busy.size():
		_bank_busy[b] = false
	_banks.clear()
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
