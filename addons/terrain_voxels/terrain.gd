@tool
extends Node3D
class_name VoxelTerrain
## Streams marching cubes terrain in chunks around a viewer (or optional extra viewers).
##
## Pipeline per chunk:
##   worker thread: density grid (VoxelDensitySource) + CPU collision faces if near a viewer
##   GPU thread:    compute shader turns the density grid into vertices and normals
##   main thread:   builds and attaches mesh and collision nodes
##
## Multiplayer: generation is deterministic from `settings`, so every peer builds the
## same terrain locally and nothing needs to be replicated beyond the settings/seed.
## A dedicated server can set render_meshes = false and add extra viewers via
## `add_viewer()` to get collision only, with no GPU required.

## Emitted when `regenerate()` completes resetting and reconfiguring terrain generation.
signal regenerated
## Emitted once when a wanted chunk's render build completes (with or without geometry).
signal chunk_loaded(key: Vector3i, has_geometry: bool)
## Emitted when a previously loaded chunk is freed/unloaded.
signal chunk_unloaded(key: Vector3i)
## Emitted once when a wanted chunk's collision build completes (with or without a collider body).
signal chunk_collision_ready(key: Vector3i, has_geometry: bool)

@export_group("Configuration")
## Enables or disables streaming/generation for this terrain node.
@export var enabled: bool = true:
	set(value):
		if enabled == value:
			return
		enabled = value
		if is_inside_tree():
			if _is_enabled() and not _streaming_stopped:
				set_process(true)
				if _generation_settings == null:
					_configure_generation()
			else:
				set_process(false)
## Applied when the terrain enters the scene and when regenerate() is called.
@export var settings: VoxelTerrainSettings:
	set(value):
		if settings == value:
			return
		if settings != null and settings.changed.is_connected(_on_settings_changed):
			settings.changed.disconnect(_on_settings_changed)
		settings = value
		if settings != null and not settings.changed.is_connected(_on_settings_changed):
			settings.changed.connect(_on_settings_changed)
		update_configuration_warnings()
		if auto_regenerate and is_inside_tree():
			regenerate()
## Primary Node3D to stream chunks around. When null (and no extra viewers are registered),
## automatically tracks the viewport's active Camera3D.
@export var viewer: Node3D = null:
	set(value):
		if viewer == value:
			return
		viewer = value
		update_configuration_warnings()

@export_group("Rendering & Collision")
## Build visible meshes. Needs the Forward+ or Mobile renderer for the GPU path;
## falls back to slower CPU meshing otherwise.
@export var render_meshes: bool = true
## Generate ConcavePolygonShape3D collision bodies around nearby viewers.
@export var generate_collision: bool = true:
	set(value):
		if generate_collision == value:
			return
		generate_collision = value
		if not generate_collision:
			for key in _chunks:
				_free_collision(_chunks[key])
			_collision_keys.clear()
## Physics layers assigned to generated StaticBody3D chunk colliders.
@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		_sync_collision_layers()
## Physics layers scanned by generated StaticBody3D chunk colliders.
@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		_sync_collision_layers()

@export_group("Performance & GPU")
## Max density/collision jobs running on the WorkerThreadPool at once. 0 = cores - 1.
@export var max_jobs: int = 0
## Maximum chunks submitted together to the GPU. The buffer budget may reduce this.
@export_range(1, 16) var gpu_batch_size: int = 4
## Storage buffer limit per terrain GPU mesher. Call regenerate() after changing it at runtime.
@export_range(1, 8192, 1, "or_greater", "suffix:MiB") var gpu_buffer_budget_mib: int = VoxelMarchingCubesGPU.DEFAULT_BUFFER_BUDGET_MIB
## Maximum completed GPU meshes uploaded to the scene per frame.
@export_range(1, 16) var gpu_mesh_uploads_per_frame: int = 2
## Maximum completed CPU mesh/collision chunk uploads applied to the scene per frame.
@export_range(1, 32) var cpu_uploads_per_frame: int = 2

@export_group("Editor")
## Streams terrain automatically inside the Godot editor when enabled (heavy; opt-in).
@export var preview_in_editor: bool = false:
	set(value):
		if preview_in_editor == value:
			return
		preview_in_editor = value
		if Engine.is_editor_hint() and is_inside_tree():
			if preview_in_editor:
				regenerate()
			else:
				for key in _chunks.keys():
					_free_chunk(key)
				set_process(false)
## Automatically calls `regenerate()` when `settings` emits `changed` (heavy; opt-in).
@export var auto_regenerate: bool = false
## Click in the Inspector to rebuild voxel terrain inside the editor or at runtime.
@export var regenerate_trigger: bool = false:
	set(value):
		regenerate_trigger = false
		if value and is_inside_tree():
			regenerate()

class ChunkRequest:
	var key: Vector3i

	func _init(chunk_key: Vector3i) -> void:
		key = chunk_key

	func _to_string() -> String:
		return str(key)

class Chunk:
	var mesh: MeshInstance3D
	var body: StaticBody3D
	var has_mesh := false       # mesh built (may be null if the chunk had no triangles)
	var has_collision := false
	var mesh_completion_emitted := false
	var collision_completion_emitted := false
	var empty := false          # density source reported no surface
	var job_running := false
	var gpu_queued := false
	var request: ChunkRequest

var _generation_settings: VoxelTerrainSettings
var _chunks: Dictionary[Vector3i, Chunk] = {}
var _gpu: VoxelMarchingCubesGPU
var _gpu_chunk_voxels: int
var _gpu_batch_size: int
var _gpu_buffer_budget_mib: int
var _gpu_queue: Array = []          # [request, density]
var _gpu_upload_queue: Array = []   # [request, positions, normals]
var _cpu_upload_queue: Array = []   # completed worker results awaiting main-thread attach/cook
var _job_queue: Array[Vector3i] = []
var _tasks: Array[int] = []
var _results: Array = []
var _results_mutex := Mutex.new()
var _last_viewer_cells: Array[Vector3i] = []
var _mesh_keys: Dictionary[Vector3i, bool] = {}
var _collision_keys: Dictionary[Vector3i, bool] = {}
var _extra_viewers: Array[Node3D] = []
## Set by stop_streaming(); never cleared. A stopped terrain only drains in-flight work.
var _streaming_stopped := false
## Spherical mode: cached may_contain_surface() answers per chunk key for the current
## generation snapshot. A pure function of (snapshot, key), so it stays valid across
## frames; cleared with each new snapshot and whenever it grows past the limit.
var _surface_cache: Dictionary[Vector3i, bool] = {}
const _SURFACE_CACHE_LIMIT := 65536
var _cov_gx := PackedFloat64Array()
var _cov_gy := PackedFloat64Array()
var _cov_gz := PackedFloat64Array()
var _coverage_epoch: int = 1
var _last_cov_epoch: int = -1
var _last_cov_pos: Vector3 = Vector3(INF, INF, INF)
var _last_cov_radius: float = 0.0

static func generation_enabled() -> bool:
	return ProjectSettings.get_setting("terrain/marching_cubes_enabled", true)

func _is_enabled() -> bool:
	return enabled and generation_enabled()

func _ready() -> void:
	if settings != null and not settings.changed.is_connected(_on_settings_changed):
		settings.changed.connect(_on_settings_changed)
	if Engine.is_editor_hint() and not preview_in_editor:
		set_process(false)
		return
	if not _is_enabled():
		set_process(false)
		return
	_configure_generation()
	if settings == null and not Engine.is_editor_hint():
		push_warning("VoxelTerrain has no settings; nothing will generate.")


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if settings == null:
		warnings.append("Assign a VoxelTerrainSettings resource.")
	elif settings.density == null:
		warnings.append("VoxelTerrainSettings.density is null; nothing will generate.")
	return warnings


func _on_settings_changed() -> void:
	update_configuration_warnings()
	if auto_regenerate and is_inside_tree():
		regenerate()


func _sync_collision_layers() -> void:
	for chunk: Chunk in _chunks.values():
		if chunk != null and chunk.body != null and is_instance_valid(chunk.body):
			chunk.body.collision_layer = collision_layer
			chunk.body.collision_mask = collision_mask

func _configure_generation() -> void:
	_generation_settings = null
	_surface_cache.clear()
	_coverage_epoch += 1
	if _is_enabled() and settings != null:
		_generation_settings = settings.duplicate() as VoxelTerrainSettings
		if settings.density != null:
			_generation_settings.density = settings.density.snapshot()
			if _generation_settings.density == null:
				push_error("Could not snapshot the terrain density source for generation.")

	var use_gpu := render_meshes and _generation_settings != null and _generation_settings.density != null
	if _gpu != null:
		if (use_gpu and _gpu_chunk_voxels == _generation_settings.chunk_voxels
				and _gpu_batch_size == gpu_batch_size and _gpu_buffer_budget_mib == gpu_buffer_budget_mib):
			return
		_gpu.release()
		_gpu = null
	if not use_gpu:
		return
	_gpu_chunk_voxels = _generation_settings.chunk_voxels
	_gpu_batch_size = gpu_batch_size
	_gpu_buffer_budget_mib = gpu_buffer_budget_mib
	_gpu = VoxelMarchingCubesGPU.create(_gpu_chunk_voxels, _gpu_batch_size, _gpu_buffer_budget_mib)
	if _gpu == null:
		push_warning("Could not initialize GPU terrain meshing. Terrain meshes will be built on the CPU.")

func _exit_tree() -> void:
	for task in _tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	_tasks.clear()
	if _gpu:
		_gpu.release()
		_gpu = null
	_gpu_upload_queue.clear()

func _process(_delta: float) -> void:
	if _streaming_stopped:
		_discard_in_flight()
		return
	if _gpu:
		_gpu_upload_queue.append_array(_gpu.collect())
		_upload_gpu_meshes()
	_drain_results()
	# A completion signal handler above may have stopped streaming.
	if _streaming_stopped:
		_discard_in_flight()
		return
	if _generation_settings != null and _generation_settings.density != null:
		_update_wanted()
	if _streaming_stopped:
		_discard_in_flight()
		return
	_start_jobs()
	_dispatch_gpu()

## Registers an additional viewer Node3D for multi-viewer / dedicated-server streaming.
func add_viewer(node: Node3D) -> void:
	if node != null and node != viewer and node not in _extra_viewers:
		_extra_viewers.append(node)

## Unregisters a viewer (clears primary `viewer` if it matches or removes from extra viewers).
func remove_viewer(node: Node3D) -> void:
	if viewer == node:
		viewer = null
	_extra_viewers.erase(node)

## Drops all chunks and regenerates. Call after changing settings at runtime.
func regenerate() -> void:
	for key in _chunks.keys():
		_free_chunk(key)
	_gpu_queue.clear()
	_gpu_upload_queue.clear()
	_cpu_upload_queue.clear()
	_job_queue.clear()
	_last_viewer_cells.clear()
	_mesh_keys.clear()
	_collision_keys.clear()
	var active := _is_enabled() and not _streaming_stopped and (not Engine.is_editor_hint() or preview_in_editor)
	set_process(active)
	if is_inside_tree() and _is_enabled() and not _streaming_stopped:
		_configure_generation()
	regenerated.emit()

## Stops queueing new chunks so a release can drain without blocking. Does not free anything.
## Idempotent and permanent. Afterwards _process neither updates wanted keys nor starts
## jobs nor dispatches GPU batches. Queued jobs and queued GPU work are dropped; work
## already in flight (worker tasks, the dispatched GPU batch) finishes and its results
## are discarded. Poll is_idle() before freeing the terrain so _exit_tree never blocks.
func stop_streaming() -> void:
	if _streaming_stopped:
		return
	_streaming_stopped = true
	_coverage_epoch += 1
	_discard_queued_work()

## True when no chunk work is queued or in flight: no worker task, no busy GPU batch,
## and no queued job, density grid, completed GPU mesh or worker result waiting.
func is_idle() -> bool:
	if not _tasks.is_empty():
		return false
	if _gpu != null and _gpu.is_busy():
		return false
	if not (_job_queue.is_empty() and _gpu_queue.is_empty() and _gpu_upload_queue.is_empty() and _cpu_upload_queue.is_empty()):
		return false
	_results_mutex.lock()
	var pending := not _results.is_empty()
	_results_mutex.unlock()
	return not pending

## Radius in meters around `local_position` (terrain-local) within which every wanted
## chunk has completed, capped at view_distance * chunk_world_size(). Returns 0 when
## streaming is stopped or nothing has been requested yet.
##
## Distance is measured to the nearest point of each incomplete chunk's AABB. A chunk is
## incomplete when it is wanted for meshing and has neither a mesh nor an empty result,
## or when its AABB is inside the cap sphere, it is not wanted, and the density source
## has no proven bound that drops it (so with an unknown bound every unwanted chunk in
## the cap counts). Computed fresh from the chunk table on each call; call it after this
## terrain's _process for the frame.
func covered_radius(local_position: Vector3) -> float:
	if _streaming_stopped or _mesh_keys.is_empty():
		return 0.0
	if _last_cov_epoch == _coverage_epoch and _last_cov_pos == local_position:
		return _last_cov_radius
	var s := _generation_settings
	if s == null or s.density == null:
		return 0.0
	var size := s.chunk_world_size()
	var cap := s.view_distance * size
	if not cap > 0.0:
		return 0.0
	var inv_size := 1.0 / size
	var lx := floori((local_position.x - cap) * inv_size)
	var ly := floori((local_position.y - cap) * inv_size)
	var lz := floori((local_position.z - cap) * inv_size)
	var hx := floori((local_position.x + cap) * inv_size)
	var hy := floori((local_position.y + cap) * inv_size)
	var hz := floori((local_position.z + cap) * inv_size)
	var nx := hx - lx + 1
	var ny := hy - ly + 1
	var nz := hz - lz + 1
	if _cov_gx.size() != nx:
		_cov_gx.resize(nx)
	if _cov_gy.size() != ny:
		_cov_gy.resize(ny)
	if _cov_gz.size() != nz:
		_cov_gz.resize(nz)
	var gx := _cov_gx
	var gy := _cov_gy
	var gz := _cov_gz
	var px := local_position.x
	var py := local_position.y
	var pz := local_position.z
	for i in nx:
		var a := float(lx + i) * size
		var gap := maxf(maxf(a - px, px - (a + size)), 0.0)
		gx[i] = gap * gap
	for j in ny:
		var a := float(ly + j) * size
		var gap := maxf(maxf(a - py, py - (a + size)), 0.0)
		gy[j] = gap * gap
	for k in nz:
		var a := float(lz + k) * size
		var gap := maxf(maxf(a - pz, pz - (a + size)), 0.0)
		gz[k] = gap * gap

	var best := cap * cap
	var mesh_keys := _mesh_keys
	var chunks := _chunks
	for k in nz:
		var dz := gz[k]
		if dz >= best:
			continue
		var kz := lz + k
		for j in ny:
			var dzy := dz + gy[j]
			if dzy >= best:
				continue
			var ky := ly + j
			for i in nx:
				var d := dzy + gx[i]
				if d >= best:
					continue
				var key := Vector3i(lx + i, ky, kz)
				var incomplete: bool
				if mesh_keys.has(key):
					var chunk: Chunk = chunks.get(key)
					incomplete = chunk == null or not (chunk.has_mesh or chunk.empty)
				else:
					incomplete = _may_contain_surface(key)
				if incomplete:
					best = d
	var res := sqrt(best)
	_last_cov_epoch = _coverage_epoch
	_last_cov_pos = local_position
	_last_cov_radius = res
	return res

## Name of the active meshing backend: "gpu" when the GPU mesher is running, else "cpu".
func meshing_backend() -> String:
	return "gpu" if _gpu != null else "cpu"

func world_to_chunk(position: Vector3) -> Vector3i:
	var s := _generation_settings if _generation_settings != null else settings
	if s == null:
		return Vector3i.ZERO
	var cws := s.chunk_world_size()
	if cws <= 0.0:
		return Vector3i.ZERO
	return Vector3i((position / cws).floor())

func chunk_origin(key: Vector3i) -> Vector3:
	var s := _generation_settings if _generation_settings != null else settings
	if s == null:
		return Vector3.ZERO
	return Vector3(key) * s.chunk_world_size()

## Samples the active density field at `local_pos` in terrain-local space.
func sample_density(local_pos: Vector3) -> float:
	var s := _generation_settings if _generation_settings != null else settings
	if s == null or s.density == null:
		return 0.0
	return s.density.sample(local_pos)


# --- Streaming ---------------------------------------------------------------

func _viewer_cells() -> Array[Vector3i]:
	var cells: Array[Vector3i] = []
	var spherical := _is_spherical()
	var found_valid := false
	if is_instance_valid(viewer) and viewer.is_inside_tree():
		found_valid = true
		var cell := world_to_chunk(to_local(viewer.global_position))
		if not spherical:
			cell.y = 0
		cells.append(cell)
	for v in _extra_viewers:
		if is_instance_valid(v) and v.is_inside_tree():
			found_valid = true
			var cell := world_to_chunk(to_local(v.global_position))
			if not spherical:
				cell.y = 0
			if cell not in cells:
				cells.append(cell)
	if not found_valid and is_inside_tree() and not Engine.is_editor_hint():
		var camera := get_viewport().get_camera_3d()
		if camera != null:
			var cell := world_to_chunk(to_local(camera.global_position))
			if not spherical:
				cell.y = 0
			cells.append(cell)
	cells.sort()
	return cells

func _update_wanted() -> void:
	var cells := _viewer_cells()
	if cells == _last_viewer_cells:
		return
	_last_viewer_cells = cells
	_coverage_epoch += 1

	_mesh_keys.clear()
	_collision_keys.clear()
	# Any viewer closer than one that wants a key will also reach it in that radius.
	var distances: Dictionary[Vector3i, int] = {}
	if _is_spherical():
		if render_meshes:
			_add_keys_in_ball(cells, _generation_settings.view_distance, _mesh_keys, distances)
		if generate_collision:
			_add_keys_in_ball(cells, _generation_settings.collision_distance, _collision_keys, distances)
	else:
		if render_meshes:
			_add_keys_in_radius(cells, _generation_settings.view_distance, _mesh_keys, distances)
		if generate_collision:
			_add_keys_in_radius(cells, _generation_settings.collision_distance, _collision_keys, distances)

	for key in _chunks.keys():
		if not _mesh_keys.has(key) and not _collision_keys.has(key):
			_free_chunk(key)
			continue
		var chunk := _chunks[key]
		if not _wants_collision(key):
			_free_collision(chunk)
		if not _wants_mesh(key):
			chunk.mesh_completion_emitted = false
		_notify_completed(key, chunk)
		if _chunks.get(key) != chunk:
			return  # a completion signal handler can regenerate the terrain

	_job_queue.clear()
	for key in distances:
		if _needs_job(key):
			_job_queue.append(key)
	# Nearest first; popped from the back.
	_job_queue.sort_custom(func(a, b): return distances[a] > distances[b])

func _add_keys_in_radius(cells: Array[Vector3i], radius: int, out: Dictionary[Vector3i, bool],
		distances: Dictionary[Vector3i, int]) -> void:
	var radius_squared := radius * radius
	for cell in cells:
		for dz in range(-radius, radius + 1):
			for dx in range(-radius, radius + 1):
				var distance := dx * dx + dz * dz
				if distance > radius_squared:
					continue
				for y in range(_generation_settings.chunk_y_min, _generation_settings.chunk_y_max + 1):
					var key := Vector3i(cell.x + dx, y, cell.z + dz)
					out[key] = true
					distances[key] = mini(distances.get(key, distance), distance)

func _is_spherical() -> bool:
	var s := _generation_settings if _generation_settings != null else settings
	return s != null and s.streaming_shape == VoxelTerrainSettings.StreamingShape.SPHERICAL

## Spherical mode: every key in a 3D ball of `radius` chunks around each cell, except
## keys the density source proves cannot contain surface. chunk_y_min/max are ignored.
## `distances` holds the squared chunk distance used as job queue priority.
func _add_keys_in_ball(cells: Array[Vector3i], radius: int, out: Dictionary[Vector3i, bool],
		distances: Dictionary[Vector3i, int]) -> void:
	var radius_squared := radius * radius
	for cell in cells:
		for dz in range(-radius, radius + 1):
			for dy in range(-radius, radius + 1):
				var distance_zy := dz * dz + dy * dy
				if distance_zy > radius_squared:
					continue
				for dx in range(-radius, radius + 1):
					var distance := distance_zy + dx * dx
					if distance > radius_squared:
						continue
					var key := Vector3i(cell.x + dx, cell.y + dy, cell.z + dz)
					if not out.has(key) and not _may_contain_surface(key):
						continue
					out[key] = true
					distances[key] = mini(distances.get(key, distance), distance)

## Whether the density source may have surface in the region fill() samples for `key`:
## the chunk box plus one voxel on every side (fill() starts at origin - voxel_size and
## takes chunk_voxels + 3 samples). Uses the generation snapshot.
func _may_contain_surface(key: Vector3i) -> bool:
	var cached: Variant = _surface_cache.get(key)
	if cached != null:
		return cached
	var s := _generation_settings
	var padding := Vector3.ONE * s.voxel_size
	var aabb := AABB(chunk_origin(key) - padding, Vector3.ONE * s.chunk_world_size() + 2.0 * padding)
	var result := s.density.may_contain_surface(aabb, s.iso_level)
	if _surface_cache.size() >= _SURFACE_CACHE_LIMIT:
		_surface_cache.clear()
	_surface_cache[key] = result
	return result

func _wants_mesh(key: Vector3i) -> bool:
	return _mesh_keys.has(key)

func _wants_collision(key: Vector3i) -> bool:
	return _collision_keys.has(key)

func _needs_job(key: Vector3i) -> bool:
	var chunk: Chunk = _chunks.get(key)
	if chunk == null:
		return true
	if chunk.empty or chunk.job_running or chunk.gpu_queued:
		return false
	return (_wants_mesh(key) and not chunk.has_mesh) or (_wants_collision(key) and not chunk.has_collision)

# --- Jobs (worker threads) ---------------------------------------------------

func _start_jobs() -> void:
	_prune_finished_tasks()

	var limit := max_jobs if max_jobs > 0 else maxi(1, OS.get_processor_count() - 1)
	# Don't let density grids pile up faster than the GPU can mesh them.
	while _tasks.size() < limit and _gpu_queue.size() < gpu_batch_size * 4 and not _job_queue.is_empty():
		var key: Vector3i = _job_queue.pop_back()
		if not _needs_job(key):
			continue
		var chunk: Chunk = _chunks.get(key)
		if chunk == null:
			chunk = Chunk.new()
			_chunks[key] = chunk
		var want_mesh := _wants_mesh(key) and not chunk.has_mesh
		var want_collision := _wants_collision(key) and not chunk.has_collision
		chunk.request = ChunkRequest.new(key)
		chunk.job_running = true
		_tasks.append(WorkerThreadPool.add_task(
			_run_job.bind(chunk.request, _generation_settings, want_mesh, want_collision, _gpu == null),
			false, "Terrain chunk %s" % key))

func _prune_finished_tasks() -> void:
	for i in range(_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_tasks[i]):
			WorkerThreadPool.wait_for_task_completion(_tasks[i])
			_tasks.remove_at(i)

func _discard_queued_work() -> void:
	_job_queue.clear()
	_gpu_queue.clear()
	_gpu_upload_queue.clear()
	_cpu_upload_queue.clear()

## Stopped mode, once per frame: lets in-flight work finish without applying any of it.
func _discard_in_flight() -> void:
	if _gpu:
		_gpu.collect()  # drains the in-flight batch and resets _busy; freed in _exit_tree()
	_discard_queued_work()
	# Prune first: a task appends its result before it completes, so the drain below
	# also drops the results of every task pruned here.
	_prune_finished_tasks()
	_results_mutex.lock()
	_results = []
	_results_mutex.unlock()

## Runs on a worker thread. Touches no scene state; results are handed back via _results.
func _run_job(request: ChunkRequest, s: VoxelTerrainSettings, want_mesh: bool, want_collision: bool, cpu_mesh: bool) -> void:
	var n := s.chunk_voxels
	var vs := s.voxel_size
	var stride := s.effective_collision_stride() if want_collision else 1
	var origin := Vector3(request.key) * n * vs
	var coarse_collision := want_collision and not want_mesh and stride > 1
	var density: PackedFloat32Array
	if coarse_collision:
		density = s.density.fill(origin, vs * stride, Vector3i.ONE * (n / stride + 1), s.iso_level)
	else:
		density = s.density.fill(origin - Vector3.ONE * vs, vs, Vector3i.ONE * (n + 3), s.iso_level)

	# An empty coarse grid still allows a finer mesh to be requested later.
	var result := {request = request, empty = not coarse_collision and density.is_empty()}
	if not result.empty:
		if want_mesh:
			if cpu_mesh:
				var faces := VoxelMarchingCubesCPU.march(density, n, 1, s.iso_level, vs)
				result.positions = faces
				result.normals = VoxelMarchingCubesCPU.flat_normals(faces)
			else:
				result.density = density
		if want_collision:
			if want_mesh and cpu_mesh and stride == 1:
				result.collision = result.positions
			else:
				result.collision = VoxelMarchingCubesCPU.march(density, n, stride, s.iso_level, vs, not coarse_collision)

	_results_mutex.lock()
	_results.append(result)
	_results_mutex.unlock()

func _drain_results() -> void:
	_results_mutex.lock()
	if not _results.is_empty():
		_cpu_upload_queue.append_array(_results)
		_results.clear()
	_results_mutex.unlock()

	var budget := maxi(1, cpu_uploads_per_frame)
	var uploads := 0
	while uploads < budget and not _cpu_upload_queue.is_empty():
		if _streaming_stopped:
			_cpu_upload_queue.clear()
			break  # a completion signal handler stopped streaming; drop the rest
		var result: Dictionary = _cpu_upload_queue.pop_front()
		var request: ChunkRequest = result.request
		var key := request.key
		var chunk := _chunk_for_request(request)
		if chunk == null:
			continue
		chunk.job_running = false
		if result.empty:
			chunk.empty = true
			_coverage_epoch += 1
			_notify_completed(key, chunk)
			continue
		var heavy := false
		if result.has("collision") and _wants_collision(key) and not chunk.has_collision:
			heavy = heavy or not (result.collision as PackedVector3Array).is_empty()
			_apply_collision(key, chunk, result.collision)
			if _chunk_for_request(request) == null:
				if heavy:
					uploads += 1
				continue  # a collision signal handler can regenerate the terrain
		if result.has("positions"):
			heavy = heavy or not (result.positions as PackedVector3Array).is_empty()
			_apply_mesh(key, chunk, result.positions, result.normals)
		elif result.has("density") and _wants_mesh(key):
			chunk.gpu_queued = true
			_gpu_queue.append([request, result.density])
		if _chunk_for_request(request) != null:
			_notify_completed(key, chunk)
		if _chunk_for_request(request) != null and _needs_job(key):
			_job_queue.append(key)  # viewer moved while the job ran
		if heavy:
			uploads += 1

func _chunk_for_request(request: ChunkRequest) -> Chunk:
	var chunk: Chunk = _chunks.get(request.key)
	return chunk if chunk != null and chunk.request == request else null

func _dispatch_gpu() -> void:
	if _gpu == null or _gpu_queue.is_empty():
		return
	while not _gpu_queue.is_empty() and _gpu_upload_queue.size() < gpu_batch_size * 2:
		var available_slots := _gpu.free_slot_count()
		if available_slots <= 0:
			return
		var batch := []
		while batch.size() < available_slots and not _gpu_queue.is_empty():
			var job: Array = _gpu_queue.pop_front()
			var chunk := _chunk_for_request(job[0])
			if chunk != null and not chunk.has_mesh:
				batch.append(job)
		if batch.is_empty():
			continue
		_gpu.dispatch(batch, _generation_settings.iso_level, _generation_settings.voxel_size)

func _upload_gpu_meshes() -> void:
	var remaining := maxi(1, gpu_mesh_uploads_per_frame)
	while remaining > 0 and not _gpu_upload_queue.is_empty():
		var result: Array = _gpu_upload_queue.pop_front()
		var request: ChunkRequest = result[0]
		var chunk := _chunk_for_request(request)
		if chunk == null:
			continue
		var key := request.key
		_apply_mesh(key, chunk, result[1], result[2])
		if _chunk_for_request(request) != null:
			_notify_completed(key, chunk)
		if _chunk_for_request(request) != null and _needs_job(key):
			_job_queue.append(key)  # collision may have become wanted while the mesh was queued
		remaining -= 1

# --- Scene nodes ---------------------------------------------------------------

func _notify_completed(key: Vector3i, chunk: Chunk) -> void:
	if _wants_collision(key) and (chunk.has_collision or chunk.empty) and not chunk.collision_completion_emitted:
		chunk.collision_completion_emitted = true
		chunk_collision_ready.emit(key, chunk.body != null)
		if _chunks.get(key) != chunk:
			return
	if _wants_mesh(key) and (chunk.has_mesh or chunk.empty) and not chunk.mesh_completion_emitted:
		chunk.mesh_completion_emitted = true
		chunk_loaded.emit(key, chunk.mesh != null)

func _apply_mesh(key: Vector3i, chunk: Chunk, positions: PackedVector3Array, normals: PackedVector3Array) -> void:
	if chunk.has_mesh:
		return
	chunk.gpu_queued = false
	chunk.has_mesh = true
	_coverage_epoch += 1
	if positions.is_empty():
		return

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = positions
	arrays[Mesh.ARRAY_NORMAL] = normals
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	chunk.mesh = MeshInstance3D.new()
	chunk.mesh.name = "Mesh_%d_%d_%d" % [key.x, key.y, key.z]
	chunk.mesh.mesh = mesh
	chunk.mesh.material_override = _generation_settings.material
	chunk.mesh.position = chunk_origin(key)
	add_child(chunk.mesh)

func _apply_collision(key: Vector3i, chunk: Chunk, faces: PackedVector3Array) -> void:
	chunk.has_collision = true
	if faces.is_empty():
		return
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	var collider := CollisionShape3D.new()
	collider.shape = shape

	chunk.body = StaticBody3D.new()
	chunk.body.name = "Collision_%d_%d_%d" % [key.x, key.y, key.z]
	chunk.body.collision_layer = collision_layer
	chunk.body.collision_mask = collision_mask
	chunk.body.position = chunk_origin(key)
	chunk.body.add_child(collider)
	add_child(chunk.body)

func _free_collision(chunk: Chunk) -> void:
	if chunk.body:
		chunk.body.queue_free()
		chunk.body = null
	chunk.has_collision = false
	chunk.collision_completion_emitted = false

func _free_chunk(key: Vector3i) -> void:
	var chunk: Chunk = _chunks[key]
	var was_loaded := chunk.mesh_completion_emitted or chunk.has_mesh
	_free_collision(chunk)
	if chunk.mesh:
		chunk.mesh.queue_free()
	_chunks.erase(key)
	_coverage_epoch += 1
	if was_loaded:
		chunk_unloaded.emit(key)
