@tool
class_name HeightmapTerrain
extends Node3D
## CPU heightmap terrain supporting both FINITE single-mesh mode (with optional
## HeightMapShape3D or trimesh collision) and STREAMED chunked LOD mode around
## viewers/active camera via WorkerThreadPool.
##
## Streamed mode unloads chunks beyond `unload_radius` (with hysteresis) and
## adds downward edge skirts along chunk borders to hide LOD T-junction cracks.

signal chunk_loaded(key: Vector2i)
signal chunk_lod_changed(key: Vector2i, subdivisions: int)
signal chunk_unloaded(key: Vector2i)
signal regenerated

enum Mode {
	## Single configurable-resolution ArrayMesh covering a finite rectangle.
	FINITE,
	## Infinite/bounded chunked LOD streaming around `viewer` / `_extra_viewers` or active Camera3D.
	STREAMED,
}

enum FiniteCollisionType {
	## Godot HeightMapShape3D (1 sample per world unit, scaled for fractional sizes).
	HEIGHTMAP_SHAPE,
	## Exact ConcavePolygonShape3D built from mesh surface triangles.
	TRIMESH,
}

const HeightmapSourceScript := preload("heightmap_source.gd")
const DEFAULT_SLOPE_SHADER := preload("heightmap_slope.gdshader")

@export_group("Source & Rendering")
## Heightfield data source (NoiseHeightmapSource or ImageHeightmapSource).
@export var source: HeightmapSourceScript = null:
	set(value):
		if source == value:
			return
		if source != null and source.changed.is_connected(_on_source_changed):
			source.changed.disconnect(_on_source_changed)
		source = value
		if source != null and not source.changed.is_connected(_on_source_changed):
			source.changed.connect(_on_source_changed)
		update_configuration_warnings()
		if auto_regenerate and is_inside_tree():
			regenerate()
## Terrain generation mode: FINITE single mesh or STREAMED LOD chunks.
@export var mode: Mode = Mode.STREAMED:
	set(value):
		mode = value
		notify_property_list_changed()
		update_configuration_warnings()
## Material applied to generated MeshInstance3D nodes.
@export var material: Material = null:
	set(value):
		material = value
		_apply_material_to_active_nodes()
## Automatically apply the bundled slope/elevation ShaderMaterial when `material` is null.
@export var use_default_slope_material: bool = false:
	set(value):
		if use_default_slope_material == value:
			return
		use_default_slope_material = value
		_apply_material_to_active_nodes()
## UV tiling multiplier across terrain_size (FINITE) or per chunk (STREAMED).
@export var uv_scale: Vector2 = Vector2(1.0, 1.0)

@export_group("Finite Mode")
## World-space XZ extent when `source` is unbounded or `use_source_bounds` is false.
@export var terrain_size: Vector2 = Vector2(100.0, 100.0):
	set(value):
		terrain_size = value
		update_configuration_warnings()
## Automatically adopt `source.get_bounds_rect().size` in FINITE mode when non-empty.
@export var use_source_bounds: bool = true
## Vertex grid dimensions (width x depth) for the single FINITE ArrayMesh.
@export var mesh_resolution: Vector2i = Vector2i(65, 65):
	set(value):
		mesh_resolution = value
		update_configuration_warnings()
## Collider shape type built in FINITE mode when `generate_collision` is enabled.
@export var finite_collision_type: FiniteCollisionType = FiniteCollisionType.HEIGHTMAP_SHAPE

@export_group("Streamed LOD")
## Primary Node3D to stream chunks around. Falls back to active Camera3D or origin if null.
@export var viewer: Node3D = null:
	set(value):
		if viewer == value:
			return
		viewer = value
		_reconcile_dirty = true
## World-space width/depth of each square streamed chunk.
@export_range(4.0, 512.0, 1.0) var chunk_size: float = 48.0:
	set(value):
		chunk_size = value
		update_configuration_warnings()
## Horizontal radius around viewers within which chunks are loaded.
@export_range(16.0, 4096.0, 1.0) var load_radius: float = 192.0:
	set(value):
		load_radius = value
		_reconcile_dirty = true
		update_configuration_warnings()
## Horizontal radius beyond which loaded chunks are freed (>= load_radius for hysteresis).
@export_range(16.0, 4096.0, 1.0) var unload_radius: float = 256.0:
	set(value):
		unload_radius = value
		_reconcile_dirty = true
		update_configuration_warnings()
## Subdivisions per chunk edge at close range (`<= lod_start_radius`).
@export_range(2, 128, 1) var max_subdivisions: int = 32:
	set(value):
		max_subdivisions = value
		_reconcile_dirty = true
		update_configuration_warnings()
## Subdivisions per chunk edge at far range (`>= lod_end_radius`).
@export_range(2, 64, 1) var min_subdivisions: int = 4:
	set(value):
		min_subdivisions = value
		_reconcile_dirty = true
		update_configuration_warnings()
## Distance at which subdivision count starts stepping down from `max_subdivisions`.
@export_range(0.0, 2048.0, 1.0) var lod_start_radius: float = 64.0:
	set(value):
		lod_start_radius = value
		_reconcile_dirty = true
		update_configuration_warnings()
## Distance at which subdivision count reaches `min_subdivisions`.
@export_range(1.0, 4096.0, 1.0) var lod_end_radius: float = 200.0:
	set(value):
		lod_end_radius = value
		_reconcile_dirty = true
		update_configuration_warnings()
## Downward skirt depth on chunk borders (world units) to conceal LOD cracks (0 = off).
@export_range(0.0, 64.0, 0.25) var skirt_depth: float = 4.0
## Max concurrent WorkerThreadPool tasks (0 = automatic based on CPU count).
@export_range(0, 32, 1) var max_concurrent_jobs: int = 0
## Max completed streamed chunks uploaded to the scene tree per frame.
@export_range(1, 32, 1) var uploads_per_frame: int = 4

@export_group("Collision")
## Generate StaticBody3D colliders (HeightMapShape3D / ConcavePolygonShape3D).
@export var generate_collision: bool = true:
	set(value):
		if generate_collision == value:
			return
		generate_collision = value
		_on_collision_settings_changed()
## In STREAMED mode, only chunks within this radius build trimesh collision (< 0 = all).
@export var collision_radius: float = 160.0:
	set(value):
		if is_equal_approx(collision_radius, value):
			return
		collision_radius = value
		_reconcile_dirty = true
## Physics layers assigned to generated StaticBody3D terrain colliders.
@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		_sync_collision_layers()
## Physics layers scanned by generated StaticBody3D terrain colliders.
@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		_sync_collision_layers()

@export_group("Editor")
## Generate an initial preview when opened in the Godot editor.
@export var preview_in_editor: bool = true
## Continuously stream around editor viewport/viewer in editor when enabled.
@export var debug_stream_in_editor: bool = false
## Automatically calls `regenerate()` when `source` emits `changed` (heavy for dense meshes; opt-in).
@export var auto_regenerate: bool = false
## Inspector one-shot trigger to clear and rebuild terrain.
@export var regenerate_trigger: bool = false:
	set(value):
		regenerate_trigger = false
		if value and is_inside_tree():
			regenerate()


class _ChunkEntry:
	var node: MeshInstance3D
	var body: StaticBody3D
	var subdivisions: int = 0
	var has_collision: bool = false


var _generation_id: int = 0
var _source_snapshot: HeightmapSourceScript = null
var _snap_chunk_size: float = 48.0
var _snap_skirt_depth: float = 4.0
var _snap_uv_scale: Vector2 = Vector2.ONE
var _chunks: Dictionary = {}          # Vector2i -> _ChunkEntry
var _finite_mesh_node: MeshInstance3D = null
var _finite_body_node: StaticBody3D = null
var _default_slope_mat: ShaderMaterial = null

var _job_queue: Array[Dictionary] = []  # pending {key, subdivisions, want_collision, dist}
var _queued_keys: Dictionary = {}       # Vector2i -> {subdivisions, want_collision}
var _in_flight: Dictionary = {}         # Vector2i -> {subdivisions, want_collision, seq}
var _key_seq: Dictionary = {}           # Vector2i -> int (latest requested seq per chunk)
var _tasks: Array[int] = []             # active WorkerThreadPool task IDs
var _results: Array[Dictionary] = []    # completed payloads from worker threads
var _results_mutex := Mutex.new()
var _last_viewer_xzs: Array[Vector2] = []
var _reconcile_dirty: bool = true
var _extra_viewers: Array[Node3D] = []


func _ready() -> void:
	if source != null and not source.changed.is_connected(_on_source_changed):
		source.changed.connect(_on_source_changed)
	if Engine.is_editor_hint() and not preview_in_editor:
		set_process(false)
		return
	regenerate()


func _on_source_changed() -> void:
	if auto_regenerate and is_inside_tree():
		regenerate()


func _exit_tree() -> void:
	_wait_and_clear_tasks()


func _process(_delta: float) -> void:
	if Engine.is_editor_hint() and not debug_stream_in_editor:
		return
	if mode != Mode.STREAMED or _source_snapshot == null:
		return

	var viewer_xzs := _resolve_viewer_positions()
	_reap_completed_tasks()
	_upload_completed_results(viewer_xzs)
	_reconcile_streamed(viewer_xzs)
	_dispatch_queued_jobs()


func _validate_property(property: Dictionary) -> void:
	const FINITE_PROPS: PackedStringArray = [
		"terrain_size", "use_source_bounds", "mesh_resolution", "finite_collision_type",
	]
	const STREAMED_PROPS: PackedStringArray = [
		"viewer", "chunk_size", "load_radius", "unload_radius",
		"max_subdivisions", "min_subdivisions", "lod_start_radius", "lod_end_radius",
		"skirt_depth", "max_concurrent_jobs", "uploads_per_frame", "collision_radius",
	]
	var pname: String = property["name"]
	if mode == Mode.STREAMED and pname in FINITE_PROPS:
		property["usage"] &= ~PROPERTY_USAGE_EDITOR
	elif mode == Mode.FINITE and pname in STREAMED_PROPS:
		property["usage"] &= ~PROPERTY_USAGE_EDITOR


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if source == null:
		warnings.append("Assign a HeightmapSource (NoiseHeightmapSource or ImageHeightmapSource).")
	if mode == Mode.FINITE:
		if terrain_size.x <= 0.0 or terrain_size.y <= 0.0:
			warnings.append("terrain_size components must be > 0 in FINITE mode.")
		if mesh_resolution.x < 2 or mesh_resolution.y < 2:
			warnings.append("mesh_resolution must be at least (2, 2) in FINITE mode.")
	else:
		if chunk_size <= 0.0:
			warnings.append("chunk_size must be > 0 in STREAMED mode.")
		if unload_radius < load_radius:
			warnings.append("unload_radius should be >= load_radius for streaming hysteresis.")
		if min_subdivisions > max_subdivisions:
			warnings.append("min_subdivisions should be <= max_subdivisions.")
		if lod_end_radius < lod_start_radius:
			warnings.append("lod_end_radius should be >= lod_start_radius.")
	return warnings


## Registers an additional viewer Node3D for multi-viewer STREAMED mode chunk loading.
func add_viewer(node: Node3D) -> void:
	if node != null and node != viewer and node not in _extra_viewers:
		_extra_viewers.append(node)
		_reconcile_dirty = true


## Unregisters a viewer Node3D from STREAMED mode tracking.
func remove_viewer(node: Node3D) -> void:
	var removed := false
	if viewer == node:
		viewer = null
		removed = true
	if node in _extra_viewers:
		_extra_viewers.erase(node)
		removed = true
	if removed:
		_reconcile_dirty = true


## Returns terrain surface height Y at terrain-local coordinates `(x, z)`.
func surface_height(x: float, z: float) -> float:
	if source == null:
		return 0.0
	return source.sample_height(x, z)


## Returns terrain surface normal at terrain-local coordinates `(x, z)`.
func surface_normal(x: float, z: float, step: float = 0.5) -> Vector3:
	if source == null:
		return Vector3.UP
	return source.sample_normal(x, z, step)


## Returns the number of currently active chunks (or 1 when FINITE terrain is built).
func active_chunk_count() -> int:
	if mode == Mode.FINITE:
		return 1 if _finite_mesh_node != null and is_instance_valid(_finite_mesh_node) else 0
	return _chunks.size()


## Returns true when no chunk work is queued, running on WorkerThreadPool, or awaiting upload.
func is_idle() -> bool:
	if mode == Mode.FINITE:
		return true
	_results_mutex.lock()
	var has_results := not _results.is_empty()
	_results_mutex.unlock()
	return _job_queue.is_empty() and _tasks.is_empty() and not has_results


## Clears existing geometry/collision and rebuilds from the current `source` and settings.
func regenerate() -> void:
	_clear_terrain()
	if not is_inside_tree():
		return

	if source == null:
		if not Engine.is_editor_hint():
			push_warning("HeightmapTerrain: no HeightmapSource assigned — skipping generation.")
		_source_snapshot = null
		return

	_source_snapshot = source.snapshot()
	if _source_snapshot == null:
		push_error("HeightmapTerrain: source.snapshot() returned null.")
		return

	_snap_chunk_size = maxf(chunk_size, 0.5)
	_snap_skirt_depth = maxf(skirt_depth, 0.0)
	_snap_uv_scale = uv_scale
	_reconcile_dirty = true

	if mode == Mode.FINITE:
		set_process(false)
		_build_finite()
		regenerated.emit()
	else:
		set_process(not Engine.is_editor_hint() or debug_stream_in_editor)
		var viewer_xzs := _resolve_viewer_positions()
		_reconcile_streamed(viewer_xzs)
		if Engine.is_editor_hint() and not debug_stream_in_editor:
			_build_streamed_sync_preview()
		else:
			_dispatch_queued_jobs()
		regenerated.emit()


func _clear_terrain() -> void:
	_wait_and_clear_tasks()
	for entry: _ChunkEntry in _chunks.values():
		if entry != null and entry.node != null and is_instance_valid(entry.node):
			if entry.node.get_parent() == self:
				remove_child(entry.node)
			entry.node.free()
	_chunks.clear()
	if _finite_mesh_node != null and is_instance_valid(_finite_mesh_node):
		if _finite_mesh_node.get_parent() == self:
			remove_child(_finite_mesh_node)
		_finite_mesh_node.free()
	_finite_mesh_node = null
	if _finite_body_node != null and is_instance_valid(_finite_body_node):
		if _finite_body_node.get_parent() == self:
			remove_child(_finite_body_node)
		_finite_body_node.free()
	_finite_body_node = null
	_last_viewer_xzs.clear()
	_reconcile_dirty = true


func _effective_material() -> Material:
	if material != null:
		return material
	if use_default_slope_material:
		if _default_slope_mat == null:
			_default_slope_mat = ShaderMaterial.new()
			_default_slope_mat.shader = DEFAULT_SLOPE_SHADER
		return _default_slope_mat
	return null


func _apply_material_to_active_nodes() -> void:
	var mat := _effective_material()
	if _finite_mesh_node != null and is_instance_valid(_finite_mesh_node):
		_finite_mesh_node.material_override = mat
	for entry: _ChunkEntry in _chunks.values():
		if entry != null and entry.node != null and is_instance_valid(entry.node):
			entry.node.material_override = mat


func _on_collision_settings_changed() -> void:
	_reconcile_dirty = true
	if not is_inside_tree():
		return
	if mode == Mode.FINITE and _finite_mesh_node != null and is_instance_valid(_finite_mesh_node):
		if not generate_collision:
			if _finite_body_node != null and is_instance_valid(_finite_body_node):
				if _finite_body_node.get_parent() == self:
					remove_child(_finite_body_node)
				_finite_body_node.free()
				_finite_body_node = null
		elif _finite_body_node == null and _source_snapshot != null:
			_attach_finite_collision(_effective_finite_bounds(), _finite_mesh_node.mesh)
		return
	if mode == Mode.STREAMED:
		if not generate_collision:
			for entry: _ChunkEntry in _chunks.values():
				if entry != null and entry.has_collision:
					_strip_chunk_collision(entry)
		else:
			var viewer_xzs := _resolve_viewer_positions()
			_reconcile_streamed(viewer_xzs)


func _sync_collision_layers() -> void:
	if _finite_body_node != null and is_instance_valid(_finite_body_node):
		_finite_body_node.collision_layer = collision_layer
		_finite_body_node.collision_mask = collision_mask
	for entry: _ChunkEntry in _chunks.values():
		if entry != null and entry.body != null and is_instance_valid(entry.body):
			entry.body.collision_layer = collision_layer
			entry.body.collision_mask = collision_mask


func _wait_and_clear_tasks() -> void:
	_generation_id += 1
	for tid in _tasks:
		WorkerThreadPool.wait_for_task_completion(tid)
	_tasks.clear()
	_results_mutex.lock()
	_results.clear()
	_results_mutex.unlock()
	_job_queue.clear()
	_queued_keys.clear()
	_in_flight.clear()
	_key_seq.clear()


func _effective_finite_bounds() -> Rect2:
	if use_source_bounds and _source_snapshot != null:
		var bounds := _source_snapshot.get_bounds_rect()
		if bounds.has_area():
			return bounds
	var sz := Vector2(maxf(terrain_size.x, 1.0), maxf(terrain_size.y, 1.0))
	return Rect2(-sz * 0.5, sz)


func _build_finite() -> void:
	var bounds := _effective_finite_bounds()
	var size := bounds.size
	var center := bounds.get_center()
	var w := maxi(2, mesh_resolution.x)
	var h := maxi(2, mesh_resolution.y)
	var data := _build_grid_arrays(
		bounds.position, size, w - 1, h - 1, 0.0, uv_scale,
		generate_collision and finite_collision_type == FiniteCollisionType.TRIMESH,
		_source_snapshot, true
	)

	var mesh := _arrays_to_mesh(data)
	var mi := MeshInstance3D.new()
	mi.name = "TerrainMesh"
	mi.position = Vector3(center.x, 0.0, center.y)
	mi.mesh = mesh
	var eff_mat := _effective_material()
	if eff_mat != null:
		mi.material_override = eff_mat
	add_child(mi)
	_finite_mesh_node = mi

	if generate_collision:
		_attach_finite_collision(bounds, mesh, data["collision_faces"], data["verts"], w, h)


func _attach_finite_collision(
	bounds: Rect2,
	mesh: ArrayMesh,
	prebuilt_faces: PackedVector3Array = PackedVector3Array(),
	mesh_verts: PackedVector3Array = PackedVector3Array(),
	mesh_w: int = 0,
	mesh_h: int = 0
) -> void:
	var size := bounds.size
	var center := bounds.get_center()
	var body := StaticBody3D.new()
	body.name = "TerrainBody"
	body.position = Vector3(center.x, 0.0, center.y)
	body.collision_layer = collision_layer
	body.collision_mask = collision_mask

	var col := CollisionShape3D.new()
	col.name = "TerrainCollision"
	if finite_collision_type == FiniteCollisionType.HEIGHTMAP_SHAPE:
		var w_s := maxi(2, roundi(size.x) + 1)
		var h_s := maxi(2, roundi(size.y) + 1)
		if mesh_w == w_s and mesh_h == h_s and mesh_verts.size() >= w_s * h_s:
			var shape := HeightMapShape3D.new()
			shape.map_width = w_s
			shape.map_depth = h_s
			var map_data := PackedFloat32Array()
			var total := w_s * h_s
			map_data.resize(total)
			for i in total:
				map_data[i] = mesh_verts[i].y
			shape.map_data = map_data
			col.shape = shape
		else:
			col.shape = _build_heightmap_shape(_source_snapshot, bounds, w_s, h_s)
		var sx := size.x / float(w_s - 1)
		var sz := size.y / float(h_s - 1)
		if not is_equal_approx(sx, 1.0) or not is_equal_approx(sz, 1.0):
			col.scale = Vector3(sx, 1.0, sz)
	else:
		var tri := ConcavePolygonShape3D.new()
		if not prebuilt_faces.is_empty():
			tri.set_faces(prebuilt_faces)
		elif mesh != null and mesh.get_surface_count() > 0:
			var arr := mesh.surface_get_arrays(0)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var indices: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			var faces := PackedVector3Array()
			faces.resize(indices.size())
			for i in indices.size():
				faces[i] = verts[indices[i]]
			tri.set_faces(faces)
		col.shape = tri

	body.add_child(col)
	add_child(body)
	_finite_body_node = body


static func _build_heightmap_shape(src: HeightmapSourceScript, bounds: Rect2, w: int, h: int) -> HeightMapShape3D:
	var shape := HeightMapShape3D.new()
	shape.map_width = w
	shape.map_depth = h
	var step_x := bounds.size.x / float(w - 1)
	var step_z := bounds.size.y / float(h - 1)
	shape.map_data = src.sample_grid(bounds.position.x, bounds.position.y, step_x, step_z, w, h)
	return shape


func _build_streamed_sync_preview() -> void:
	while not _job_queue.is_empty():
		var job: Dictionary = _job_queue.pop_front()
		var key: Vector2i = job["key"]
		_queued_keys.erase(key)
		var subdivs: int = job["subdivisions"]
		var want_col: bool = job["want_collision"]
		var origin := Vector2(float(key.x) * _snap_chunk_size, float(key.y) * _snap_chunk_size)
		var data := _build_grid_arrays(
			origin, Vector2(_snap_chunk_size, _snap_chunk_size), subdivs, subdivs,
			_snap_skirt_depth, _snap_uv_scale, want_col, _source_snapshot, false
		)
		_apply_chunk_payload({
			"gen_id": _generation_id,
			"key": key,
			"subdivisions": subdivs,
			"want_collision": want_col,
			"data": data,
		})


func _resolve_viewer_positions() -> Array[Vector2]:
	var out: Array[Vector2] = []
	if is_instance_valid(viewer):
		var local_v := to_local(viewer.global_position) if viewer.is_inside_tree() and is_inside_tree() else viewer.position
		out.append(Vector2(local_v.x, local_v.z))
	for v in _extra_viewers:
		if is_instance_valid(v):
			var local := to_local(v.global_position) if v.is_inside_tree() and is_inside_tree() else v.position
			var xz := Vector2(local.x, local.z)
			if xz not in out:
				out.append(xz)
	if out.is_empty() and is_inside_tree():
		var vp := get_viewport()
		if vp != null:
			var cam := vp.get_camera_3d()
			if cam != null and is_instance_valid(cam):
				var local_cam := to_local(cam.global_position) if cam.is_inside_tree() else cam.position
				out.append(Vector2(local_cam.x, local_cam.z))
	if out.is_empty():
		out.append(Vector2.ZERO)
	return out


func _chunk_center_xz(key: Vector2i) -> Vector2:
	return Vector2((float(key.x) + 0.5) * _snap_chunk_size, (float(key.y) + 0.5) * _snap_chunk_size)


static func _min_distance_sq(point: Vector2, targets: Array[Vector2]) -> float:
	var best := INF
	for t in targets:
		var d := point.distance_squared_to(t)
		if d < best:
			best = d
	return best


func _subdivisions_for_distance(dist: float) -> int:
	var hi := maxi(2, max_subdivisions)
	var lo := clampi(min_subdivisions, 2, hi)
	if hi == lo:
		return hi
	if dist <= lod_start_radius:
		return hi
	if dist >= lod_end_radius:
		return lo
	var span := maxf(lod_end_radius - lod_start_radius, 0.001)
	var t := clampf((dist - lod_start_radius) / span, 0.0, 1.0)
	var raw := lerpf(float(hi), float(lo), t)
	var step := maxi(2, (hi - lo) / 4)
	var quantized := lo + roundi((raw - float(lo)) / float(step)) * step
	return clampi(quantized, lo, hi)


func _reconcile_streamed(viewer_xzs: Array[Vector2]) -> void:
	if not _reconcile_dirty and viewer_xzs == _last_viewer_xzs:
		return
	_reconcile_dirty = false
	_last_viewer_xzs = viewer_xzs.duplicate()

	var eff_load := maxf(load_radius, 1.0)
	var eff_unload := maxf(unload_radius, eff_load)
	var eff_load_sq := eff_load * eff_load
	var eff_unload_sq := eff_unload * eff_unload
	var col_r_sq := collision_radius * collision_radius if collision_radius >= 0.0 else INF

	# 1. Unload distant chunks past unload_radius (hysteresis band is (load_radius, unload_radius]).
	var to_unload: Array[Vector2i] = []
	for key: Vector2i in _chunks:
		if _min_distance_sq(_chunk_center_xz(key), viewer_xzs) > eff_unload_sq:
			to_unload.append(key)
	for key in to_unload:
		_unload_chunk(key)

	# 2. Drop queued jobs that moved outside unload_radius before starting.
	if not _job_queue.is_empty():
		var kept: Array[Dictionary] = []
		for job in _job_queue:
			var key: Vector2i = job["key"]
			if _min_distance_sq(_chunk_center_xz(key), viewer_xzs) <= eff_unload_sq:
				kept.append(job)
			else:
				_queued_keys.erase(key)
		_job_queue = kept

	# 3. Enqueue chunks within load_radius that are missing or need LOD/collision update.
	var seen: Dictionary = {}
	var queue_dirty := false
	for vp in viewer_xzs:
		var min_cx := floori((vp.x - eff_load) / _snap_chunk_size) - 1
		var max_cx := ceili((vp.x + eff_load) / _snap_chunk_size)
		var min_cz := floori((vp.y - eff_load) / _snap_chunk_size) - 1
		var max_cz := ceili((vp.y + eff_load) / _snap_chunk_size)
		for cz in range(min_cz, max_cz + 1):
			for cx in range(min_cx, max_cx + 1):
				var key := Vector2i(cx, cz)
				if seen.has(key):
					continue
				seen[key] = true
				var dist_sq := _min_distance_sq(_chunk_center_xz(key), viewer_xzs)
				if dist_sq > eff_load_sq:
					continue

				var target_subdivs := _subdivisions_for_distance(sqrt(dist_sq))
				var want_col := generate_collision and (collision_radius < 0.0 or dist_sq <= col_r_sq)

				var existing: _ChunkEntry = _chunks.get(key)
				if existing != null and existing.subdivisions == target_subdivs:
					if existing.has_collision == want_col:
						continue
					if existing.has_collision and not want_col:
						_strip_chunk_collision(existing)
						continue
					if not existing.has_collision and want_col and _attach_streamed_collision_from_mesh(existing):
						continue

				if _in_flight.has(key):
					var flight: Dictionary = _in_flight[key]
					if flight["subdivisions"] == target_subdivs and flight["want_collision"] == want_col:
						continue

				var queued_job = _queued_keys.get(key)
				if queued_job != null:
					if queued_job["subdivisions"] == target_subdivs and queued_job["want_collision"] == want_col:
						continue
					queued_job["subdivisions"] = target_subdivs
					queued_job["want_collision"] = want_col
					queued_job["dist_sq"] = dist_sq
					queue_dirty = true
					continue

				var new_job := {
					"key": key,
					"subdivisions": target_subdivs,
					"want_collision": want_col,
					"dist_sq": dist_sq,
				}
				_job_queue.append(new_job)
				_queued_keys[key] = new_job
				queue_dirty = true

	if queue_dirty and _job_queue.size() > 1:
		# Sort descending so nearest jobs are popped from the back in O(1).
		_job_queue.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["dist_sq"]) > float(b["dist_sq"])
		)


func _dispatch_queued_jobs() -> void:
	if _job_queue.is_empty() or _source_snapshot == null:
		return
	var limit := max_concurrent_jobs if max_concurrent_jobs > 0 else maxi(1, OS.get_processor_count() - 1)
	while _tasks.size() < limit and not _job_queue.is_empty():
		var job: Dictionary = _job_queue.pop_back()
		var key: Vector2i = job["key"]
		_queued_keys.erase(key)
		var subdivs: int = job["subdivisions"]
		var want_col: bool = job["want_collision"]
		var seq: int = int(_key_seq.get(key, 0)) + 1
		_key_seq[key] = seq
		_in_flight[key] = {"subdivisions": subdivs, "want_collision": want_col, "seq": seq}
		var payload := {
			"gen_id": _generation_id,
			"seq": seq,
			"key": key,
			"subdivisions": subdivs,
			"want_collision": want_col,
			"chunk_size": _snap_chunk_size,
			"skirt_depth": _snap_skirt_depth,
			"uv_scale": _snap_uv_scale,
			"source": _source_snapshot,
		}
		var tid := WorkerThreadPool.add_task(_worker_build_chunk.bind(payload))
		_tasks.append(tid)


func _worker_build_chunk(params: Dictionary) -> void:
	var key: Vector2i = params["key"]
	var c_size: float = params["chunk_size"]
	var subdivs: int = params["subdivisions"]
	var want_col: bool = params["want_collision"]
	var s_depth: float = params["skirt_depth"]
	var uvs: Vector2 = params["uv_scale"]
	var src: HeightmapSourceScript = params["source"]
	var origin := Vector2(float(key.x) * c_size, float(key.y) * c_size)

	var data := _build_grid_arrays(
		origin, Vector2(c_size, c_size), subdivs, subdivs,
		s_depth, uvs, want_col, src, false
	)
	_results_mutex.lock()
	_results.append({
		"gen_id": params["gen_id"],
		"seq": params["seq"],
		"key": key,
		"subdivisions": subdivs,
		"want_collision": want_col,
		"data": data,
	})
	_results_mutex.unlock()


func _reap_completed_tasks() -> void:
	var i := _tasks.size() - 1
	while i >= 0:
		var tid := _tasks[i]
		if WorkerThreadPool.is_task_completed(tid):
			WorkerThreadPool.wait_for_task_completion(tid)
			_tasks.remove_at(i)
		i -= 1


func _upload_completed_results(viewer_xzs: Array[Vector2]) -> void:
	var uploaded := 0
	var eff_unload := maxf(unload_radius, maxf(load_radius, 1.0))
	var eff_unload_sq := eff_unload * eff_unload

	while uploaded < uploads_per_frame:
		_results_mutex.lock()
		var item: Dictionary = _results.pop_back() if not _results.is_empty() else {}
		_results_mutex.unlock()
		if item.is_empty():
			break

		var key: Vector2i = item["key"]
		var item_seq := int(item.get("seq", 0))
		var flight: Dictionary = _in_flight.get(key, {})
		if not flight.is_empty() and int(flight.get("seq", -1)) == item_seq:
			_in_flight.erase(key)

		if int(item["gen_id"]) != _generation_id:
			continue
		if item_seq != int(_key_seq.get(key, item_seq)):
			continue
		if _min_distance_sq(_chunk_center_xz(key), viewer_xzs) > eff_unload_sq:
			continue

		_apply_chunk_payload(item)
		uploaded += 1


func _apply_chunk_payload(item: Dictionary) -> void:
	var key: Vector2i = item["key"]
	var subdivs: int = item["subdivisions"]
	var want_col: bool = item["want_collision"]
	var data: Dictionary = item["data"]

	var existing: _ChunkEntry = _chunks.get(key)
	var is_new := existing == null
	var old_subdivs := -1 if is_new else existing.subdivisions
	var eff_mat := _effective_material()
	if is_new:
		existing = _ChunkEntry.new()
		var mi := MeshInstance3D.new()
		mi.name = "Chunk_%d_%d" % [key.x, key.y]
		mi.position = Vector3(float(key.x) * _snap_chunk_size, 0.0, float(key.y) * _snap_chunk_size)
		if eff_mat != null:
			mi.material_override = eff_mat
		add_child(mi)
		existing.node = mi
		_chunks[key] = existing
	elif eff_mat != null:
		existing.node.material_override = eff_mat

	existing.node.mesh = _arrays_to_mesh(data)
	existing.subdivisions = subdivs

	if want_col:
		_attach_collision_faces(existing, data["collision_faces"])
	else:
		_strip_chunk_collision(existing)

	if is_new:
		chunk_loaded.emit(key)
	elif old_subdivs != subdivs:
		chunk_lod_changed.emit(key, subdivs)


func _attach_collision_faces(entry: _ChunkEntry, faces: PackedVector3Array) -> void:
	if entry.body == null:
		var body := StaticBody3D.new()
		body.name = "Body"
		body.collision_layer = collision_layer
		body.collision_mask = collision_mask
		var col := CollisionShape3D.new()
		col.name = "Collision"
		body.add_child(col)
		entry.node.add_child(body)
		entry.body = body
	var tri := ConcavePolygonShape3D.new()
	tri.set_faces(faces)
	var col_node := entry.body.get_node("Collision") as CollisionShape3D
	col_node.shape = tri
	entry.has_collision = true


func _attach_streamed_collision_from_mesh(entry: _ChunkEntry) -> bool:
	if entry.node == null or entry.node.mesh == null or entry.node.mesh.get_surface_count() == 0:
		return false
	var arr := entry.node.mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	var top_idx_count := mini(entry.subdivisions * entry.subdivisions * 6, indices.size())
	var faces := PackedVector3Array()
	faces.resize(top_idx_count)
	for i in top_idx_count:
		faces[i] = verts[indices[i]]
	_attach_collision_faces(entry, faces)
	return true


func _strip_chunk_collision(entry: _ChunkEntry) -> void:
	if entry.body != null and is_instance_valid(entry.body):
		if entry.body.get_parent() != null:
			entry.body.get_parent().remove_child(entry.body)
		entry.body.queue_free()
		entry.body = null
	entry.has_collision = false


func _unload_chunk(key: Vector2i) -> void:
	var entry: _ChunkEntry = _chunks.get(key)
	_chunks.erase(key)
	_key_seq.erase(key)
	if entry != null and entry.node != null and is_instance_valid(entry.node):
		if entry.node.get_parent() == self:
			remove_child(entry.node)
		entry.node.queue_free()
	chunk_unloaded.emit(key)


static func _arrays_to_mesh(data: Dictionary) -> ArrayMesh:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = data["verts"]
	arrays[Mesh.ARRAY_NORMAL] = data["normals"]
	arrays[Mesh.ARRAY_TEX_UV] = data["uvs"]
	arrays[Mesh.ARRAY_INDEX] = data["indices"]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## Pure static mesh/collision array builder safe to execute on WorkerThreadPool.
## Vertices are generated in chunk-local space starting at `(0, y, 0)` when
## `centered_local` is false, or centered at `(0, y, 0)` when `centered_local` is true.
static func _build_grid_arrays(
	world_origin: Vector2,
	area_size: Vector2,
	cells_x: int,
	cells_z: int,
	skirt: float,
	uv_mult: Vector2,
	build_collision: bool,
	src: HeightmapSourceScript,
	centered_local: bool
) -> Dictionary:
	var w := cells_x + 1
	var h := cells_z + 1
	var top_vert_count := w * h
	var has_skirt := skirt > 0.0
	var skirt_vert_count := 2 * (w + h) if has_skirt else 0
	var total_verts := top_vert_count + skirt_vert_count

	var top_index_count := cells_x * cells_z * 6
	var skirt_index_count := 2 * (cells_x + cells_z) * 6 if has_skirt else 0
	var total_indices := top_index_count + skirt_index_count

	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	verts.resize(total_verts)
	normals.resize(total_verts)
	uvs.resize(total_verts)
	indices.resize(total_indices)

	var step_x := area_size.x / float(cells_x)
	var step_z := area_size.y / float(cells_z)
	var base_local := -area_size * 0.5 if centered_local else Vector2.ZERO

	# Sample height grid with a 1-ring border halo via batch sample_grid() so
	# finite-difference normals reuse sampled vertices with minimal virtual dispatch.
	var gw := w + 2
	var gh := h + 2
	var heights := src.sample_grid(
		world_origin.x - step_x,
		world_origin.y - step_z,
		step_x,
		step_z,
		gw,
		gh
	)

	var inv_2dx := 0.5 / maxf(step_x, 0.0001)
	var inv_2dz := 0.5 / maxf(step_z, 0.0001)
	var du := uv_mult.x / float(cells_x)
	var dv := uv_mult.y / float(cells_z)
	var base_lx := base_local.x
	var base_lz := base_local.y
	for zi in h:
		var lz := base_lz + float(zi) * step_z
		var v_uv := float(zi) * dv
		var row := zi * w
		var hrow := (zi + 1) * gw + 1
		var lx := base_lx
		var u_uv := 0.0
		for xi in w:
			var vi := row + xi
			var hi := hrow + xi
			verts[vi] = Vector3(lx, heights[hi], lz)
			var dx := (heights[hi + 1] - heights[hi - 1]) * inv_2dx
			var dz := (heights[hi + gw] - heights[hi - gw]) * inv_2dz
			var inv_len := 1.0 / sqrt(dx * dx + 1.0 + dz * dz)
			normals[vi] = Vector3(-dx * inv_len, inv_len, -dz * inv_len)
			uvs[vi] = Vector2(u_uv, v_uv)
			lx += step_x
			u_uv += du

	var collision_faces := PackedVector3Array()
	var idx := 0
	if build_collision:
		collision_faces.resize(top_index_count)
		for zi in cells_z:
			var row0 := zi * w
			var row1 := row0 + w
			for xi in cells_x:
				var tl := row0 + xi
				var tr := tl + 1
				var bl := row1 + xi
				var br := bl + 1
				indices[idx] = tl
				indices[idx + 1] = tr
				indices[idx + 2] = bl
				indices[idx + 3] = tr
				indices[idx + 4] = br
				indices[idx + 5] = bl
				var vtl := verts[tl]
				var vtr := verts[tr]
				var vbl := verts[bl]
				var vbr := verts[br]
				collision_faces[idx] = vtl
				collision_faces[idx + 1] = vtr
				collision_faces[idx + 2] = vbl
				collision_faces[idx + 3] = vtr
				collision_faces[idx + 4] = vbr
				collision_faces[idx + 5] = vbl
				idx += 6
	else:
		for zi in cells_z:
			var row0 := zi * w
			var row1 := row0 + w
			for xi in cells_x:
				var tl := row0 + xi
				var tr := tl + 1
				var bl := row1 + xi
				var br := bl + 1
				indices[idx] = tl
				indices[idx + 1] = tr
				indices[idx + 2] = bl
				indices[idx + 3] = tr
				indices[idx + 4] = br
				indices[idx + 5] = bl
				idx += 6

	if has_skirt:
		var sv := top_vert_count
		var skirt_offset := Vector3(0.0, skirt, 0.0)
		var edge_specs: Array[Array] = [
			[0, 1, w, true],                 # North border (z = 0, outward -Z)
			[cells_z * w, 1, w, false],      # South border (z = cells_z, outward +Z)
			[0, w, h, false],                # West border (x = 0, outward -X)
			[cells_x, w, h, true],           # East border (x = cells_x, outward +X)
		]
		for spec in edge_specs:
			var start_top: int = spec[0]
			var stride: int = spec[1]
			var vcount: int = spec[2]
			var flip_winding: bool = spec[3]
			var base := sv
			for i in vcount:
				var top_i := start_top + i * stride
				verts[sv] = verts[top_i] - skirt_offset
				normals[sv] = normals[top_i]
				uvs[sv] = uvs[top_i]
				sv += 1
			for i in vcount - 1:
				var ta := start_top + i * stride
				var tb := ta + stride
				var ba := base + i
				var bb := ba + 1
				if flip_winding:
					indices[idx] = ta
					indices[idx + 1] = ba
					indices[idx + 2] = tb
					indices[idx + 3] = tb
					indices[idx + 4] = ba
					indices[idx + 5] = bb
				else:
					indices[idx] = ta
					indices[idx + 1] = tb
					indices[idx + 2] = ba
					indices[idx + 3] = tb
					indices[idx + 4] = bb
					indices[idx + 5] = ba
				idx += 6

	return {
		"verts": verts,
		"normals": normals,
		"uvs": uvs,
		"indices": indices,
		"collision_faces": collision_faces,
	}
