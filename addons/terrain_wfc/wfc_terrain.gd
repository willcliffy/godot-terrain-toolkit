@tool
class_name WfcTerrain
extends Node3D
## Pure-GDScript chunked 3D Wave Function Collapse terrain & structure generator.
## Supports synchronous/headless deterministic builds, WorkerThreadPool async builds,
## live frame-by-frame collapse visualization, MultiMesh batching, and trimesh collision.

const WfcMapScript := preload("wfc_map.gd")
const WfcAdjacencyBuilderScript := preload("wfc_adjacency_builder.gd")

signal regenerated
signal chunk_completed(chunk_index: int)
signal cells_changed(changes: Array)
signal generation_completed(success: bool)

## Compiled WfcTileset (modules/prototypes + 6-face adjacency) used for WFC generation.
@export var tileset: WfcTileset = null:
	set(value):
		if tileset == value:
			return
		if tileset != null and tileset.changed.is_connected(_on_tileset_changed):
			tileset.changed.disconnect(_on_tileset_changed)
		tileset = value
		if tileset != null and not tileset.changed.is_connected(_on_tileset_changed):
			tileset.changed.connect(_on_tileset_changed)
		update_configuration_warnings()
		if auto_regenerate and is_inside_tree():
			regenerate()

@export_group("Map & Chunks")
## Total grid dimensions (width X, height Y, depth Z) in cells.
@export var map_size: Vector3i = Vector3i(12, 5, 12):
	set(value):
		map_size = value
		update_configuration_warnings()
## Solver chunk size per pass (larger chunks reduce seam risk; smaller chunks reduce retry scope).
@export var chunk_size: Vector3i = Vector3i(6, 5, 6):
	set(value):
		chunk_size = value
		update_configuration_warnings()
## Cell overlap margin shared with previously collapsed chunks for seam continuity.
@export_range(0, 8, 1) var chunk_overlap: int = 2
## Deterministic RNG seed driving collapse choices and retry seeds.
@export var seed: int = 1042
## Maximum per-chunk backtrack retries before escalating to a full-map seed retry.
@export_range(0, 64, 1) var max_retries: int = 16
## Maximum full-map seed retries after chunk backtracking is exhausted.
@export_range(0, 32, 1) var max_map_retries: int = 6

@export_group("Execution & Rendering")
## Automatically runs `generate()` during `_ready()`.
@export var auto_generate: bool = true
## Reveals collapse progress incrementally in `_process()` using `steps_per_frame`.
@export var live_mode: bool = false
## Number of collapse/propagation steps executed per frame when `live_mode` is enabled.
@export_range(1, 200, 1) var steps_per_frame: int = 14
## Runs synchronous solving on a WorkerThreadPool task when not in headless or live mode.
@export var use_worker_thread: bool = false
## Builds per-chunk ConcavePolygonShape3D StaticBody3D colliders after solving.
@export var generate_collision: bool = true
## Physics layers assigned to generated WFC chunk collision bodies.
@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		_sync_collision_layers()
## Physics layers scanned by generated WFC chunk collision bodies.
@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		_sync_collision_layers()
## Displays translucent entropy indicator boxes over constrained uncollapsed cells in `live_mode`.
@export var show_uncollapsed_preview: bool = true

@export_group("Editor")
## Automatically generates a WFC preview when opened in the Godot editor (heavy; opt-in).
@export var preview_in_editor: bool = false
## Automatically regenerates when `tileset` emits `changed` (heavy; opt-in).
@export var auto_regenerate: bool = false
## Click in the Inspector to run synchronous generation inside the editor or runtime.
@export var regenerate_trigger: bool = false:
	set(value):
		regenerate_trigger = false
		if value and is_inside_tree():
			if tileset == null:
				push_warning("WfcTerrain: assign a WfcTileset before regenerating.")
			else:
				generate(Engine.is_editor_hint())

var _map = null
var _visual_root: Node3D = null
var _live_cell_nodes: Dictionary = {}
var _live_mesh_batches: Dictionary = {} # Mesh -> {mmi, mm, count, slots}
var _live_cell_entries: Dictionary = {} # Vector3i -> {mesh, slot}
var _live_preview_mm: MultiMeshInstance3D = null
var _preview_positions: Array[Vector3i] = []
var _preview_slot_map: Dictionary = {} # Vector3i -> int
var _preview_count: int = 0
var _live_active: bool = false
var _last_chunk_reported: int = 0
var _worker_task_id: int = -1
var _worker_success: bool = false
var _gen_start_msec: int = 0
var _last_elapsed_ms: float = 0.0


func _ready() -> void:
	if tileset != null and not tileset.changed.is_connected(_on_tileset_changed):
		tileset.changed.connect(_on_tileset_changed)
	if Engine.is_editor_hint():
		if preview_in_editor and tileset != null:
			generate(true)
		return
	if auto_generate and tileset != null:
		generate()


func _on_tileset_changed() -> void:
	update_configuration_warnings()
	if auto_regenerate and is_inside_tree() and tileset != null:
		generate(Engine.is_editor_hint())


func _sync_collision_layers() -> void:
	if _visual_root == null or not is_instance_valid(_visual_root):
		return
	for child in _visual_root.get_children():
		if child is StaticBody3D:
			var body := child as StaticBody3D
			body.collision_layer = collision_layer
			body.collision_mask = collision_mask


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if tileset == null:
		warnings.append("Assign a WfcTileset resource.")
	elif tileset.prototypes.is_empty() and tileset.modules.is_empty():
		warnings.append("Assigned WfcTileset has no modules or compiled prototypes.")
	if map_size.x <= 0 or map_size.y <= 0 or map_size.z <= 0:
		warnings.append("map_size components must all be > 0.")
	if chunk_size.x <= 0 or chunk_size.y <= 0 or chunk_size.z <= 0:
		warnings.append("chunk_size components must all be > 0.")
	return warnings


func _exit_tree() -> void:
	_wait_for_worker()


func _process(_delta: float) -> void:
	if _worker_task_id != -1:
		if WorkerThreadPool.is_task_completed(_worker_task_id):
			WorkerThreadPool.wait_for_task_completion(_worker_task_id)
			_worker_task_id = -1
			_finalize_solved_map(_worker_success)
		return

	if not _live_active or _map == null:
		return

	var emit_changes := cells_changed.has_connections()
	var batch_changes: Array = []
	var dirty_indices: Array[int] = _map.step_collapse_batch(steps_per_frame)

	while _last_chunk_reported < _map.current_chunk_index:
		chunk_completed.emit(_last_chunk_reported)
		_last_chunk_reported += 1

	var preview_enabled := show_uncollapsed_preview
	var map_cells: Array = _map._cells
	var map_positions: Array[Vector3i] = _map._cell_positions
	var pcount: int = _map.proto_count
	for idx in dirty_indices:
		var cell = map_cells[idx]
		var pos: Vector3i = map_positions[idx]
		var ent: int = cell.entropy
		if ent == 1 or _live_cell_entries.has(pos) or _live_cell_nodes.has(pos):
			_update_live_cell_visual(pos, cell)
		if preview_enabled and ((ent > 1 and ent < pcount) or _preview_slot_map.has(pos)):
			_update_live_preview_cell(pos, cell)
		if emit_changes:
			var pid := ""
			if ent == 1 and cell.collapsed_index >= 0:
				pid = tileset.prototypes[cell.collapsed_index].id
			batch_changes.append({
				"position": pos,
				"prototype_id": pid,
				"entropy": ent,
			})

	if emit_changes and not batch_changes.is_empty():
		cells_changed.emit(batch_changes)

	if _map.finished:
		_live_active = false
		_finalize_live_mesh_batches()
		_clear_live_preview_multimesh()
		_last_elapsed_ms = float(Time.get_ticks_msec() - _gen_start_msec)
		_map.failed_cells = _map.count_contradictions()
		if _map.failed_cells > 0:
			push_warning("WfcTerrain: finished with %d uncollapsed/contradicted cell(s)." % _map.failed_cells)
		if generate_collision:
			_build_collision_bodies()
		generation_completed.emit(_map.failed_cells == 0)
		regenerated.emit()


## Rebuilds the WFC terrain using the current `tileset` and settings.
func regenerate() -> void:
	generate(Engine.is_editor_hint())


## Starts WFC generation. Pass `force_sync = true` (or call `generate_sync()`) to block
## until the full map is solved and rendered.
func generate(force_sync: bool = false) -> void:
	_wait_for_worker()
	_live_active = false
	_clear_visuals()

	if tileset == null or tileset.prototypes.is_empty():
		if tileset != null and not tileset.modules.is_empty():
			tileset.rebuild_from_modules()
		else:
			push_warning("WfcTerrain: cannot generate without a populated WfcTileset")
			generation_completed.emit(false)
			return

	_gen_start_msec = Time.get_ticks_msec()
	_last_chunk_reported = 0
	_map = WfcMapScript.new(tileset, map_size, chunk_size, chunk_overlap, seed, max_retries, max_map_retries)
	_ensure_visual_root()

	if live_mode and not force_sync:
		_live_active = true
		_init_live_mesh_batches()
		if show_uncollapsed_preview:
			_init_live_preview_multimesh()
		return

	if use_worker_thread and not force_sync and not OS.has_feature("headless"):
		_worker_success = false
		_worker_task_id = WorkerThreadPool.add_task(_worker_solve_task)
		return

	var ok: bool = _map.solve_all()
	_finalize_solved_map(ok)


## Runs synchronous deterministic generation and returns true if all cells collapsed cleanly.
func generate_sync() -> bool:
	generate(true)
	return _map != null and _map.failed_cells == 0


func is_generating() -> bool:
	return _live_active or _worker_task_id != -1


func get_cell_prototype(pos: Vector3i) -> WfcPrototype:
	if _map == null or tileset == null:
		return null
	var cell = _map.get_cell(pos)
	if cell == null or cell.entropy != 1 or cell.collapsed_index < 0:
		return null
	return tileset.prototypes[cell.collapsed_index]


func get_map_size() -> Vector3i:
	return map_size


func get_stats() -> Dictionary:
	if _map == null:
		return {
			"collapsed_cells": 0,
			"total_cells": 0,
			"retries": 0,
			"failed_cells": 0,
			"elapsed_ms": 0.0,
		}
	return {
		"collapsed_cells": _map.get_collapsed_count(),
		"total_cells": _map.get_total_cells(),
		"retries": _map.total_retries,
		"failed_cells": _map.failed_cells,
		"elapsed_ms": _last_elapsed_ms,
	}


## Validates that every adjacent collapsed pair in the current map satisfies `valid_neighbors`.
## Returns the number of invalid neighbor pairs (0 means 100% valid).
func validate_adjacency() -> int:
	if _map == null or tileset == null:
		return -1
	var bits_per_word: int = WfcMapScript.CellScript.BITS_PER_WORD
	var nmasks: Array = _map.neighbor_masks
	var violations := 0
	for x in _map.size.x:
		for y in _map.size.y:
			for z in _map.size.z:
				var pos := Vector3i(x, y, z)
				var cell_a = _map.get_cell(pos)
				if cell_a == null or cell_a.entropy != 1 or cell_a.collapsed_index < 0:
					violations += 1
					continue
				var idx_a: int = cell_a.collapsed_index
				var proto_masks: Array = nmasks[idx_a]
				for d in 6:
					var npos: Vector3i = pos + WfcAdjacencyBuilderScript.DIR_VECTORS[d]
					if not _map.in_bounds(npos):
						continue
					var cell_b = _map.get_cell(npos)
					if cell_b == null or cell_b.entropy != 1 or cell_b.collapsed_index < 0:
						violations += 1
						continue
					var idx_b: int = cell_b.collapsed_index
					var mask: PackedInt32Array = proto_masks[d]
					var w_idx := idx_b / bits_per_word
					var bit := idx_b % bits_per_word
					if w_idx >= mask.size() or (mask[w_idx] & (1 << bit)) == 0:
						violations += 1
	return violations


func _worker_solve_task() -> void:
	if _map != null:
		_worker_success = _map.solve_all()


func _wait_for_worker() -> void:
	if _worker_task_id != -1:
		WorkerThreadPool.wait_for_task_completion(_worker_task_id)
		_worker_task_id = -1


func _finalize_solved_map(ok: bool) -> void:
	_last_elapsed_ms = float(Time.get_ticks_msec() - _gen_start_msec)
	if _map == null:
		generation_completed.emit(false)
		return
	if not ok and _map.failed_cells > 0:
		push_warning("WfcTerrain: finished with %d uncollapsed/contradicted cell(s)." % _map.failed_cells)

	_build_batched_visuals()
	if generate_collision:
		_build_collision_bodies()

	for c_idx in _map.chunks.size():
		chunk_completed.emit(c_idx)

	generation_completed.emit(ok)
	regenerated.emit()


func _ensure_visual_root() -> void:
	if _visual_root != null and is_instance_valid(_visual_root):
		return
	_visual_root = Node3D.new()
	_visual_root.name = "_WfcGenerated"
	add_child(_visual_root)


func _clear_visuals() -> void:
	_live_cell_nodes.clear()
	_live_mesh_batches.clear()
	_live_cell_entries.clear()
	_preview_positions.clear()
	_preview_slot_map.clear()
	_preview_count = 0
	_live_preview_mm = null
	if _visual_root != null and is_instance_valid(_visual_root):
		remove_child(_visual_root)
		_visual_root.queue_free()
	_visual_root = null


func _cell_transform(pos: Vector3i, mesh_rot: int) -> Transform3D:
	var csize := tileset.cell_size
	var center := (Vector3(pos) + Vector3(0.5, 0.5, 0.5)) * csize
	var basis := Basis(Vector3.UP, float(mesh_rot % 4) * PI * 0.5)
	return Transform3D(basis, center)


func _build_batched_visuals() -> void:
	_ensure_visual_root()
	var mesh_buckets := {}

	for x in _map.size.x:
		for y in _map.size.y:
			for z in _map.size.z:
				var pos := Vector3i(x, y, z)
				var proto := get_cell_prototype(pos)
				if proto == null or proto.is_empty:
					continue
				var xform := _cell_transform(pos, proto.mesh_rotation)
				if proto.scene != null:
					var inst := proto.scene.instantiate()
					if inst is Node3D:
						(inst as Node3D).transform = xform
					_visual_root.add_child(inst)
				elif proto.mesh != null:
					if not mesh_buckets.has(proto.mesh):
						mesh_buckets[proto.mesh] = []
					(mesh_buckets[proto.mesh] as Array).append(xform)

	var bucket_idx := 0
	for mesh_res in mesh_buckets.keys():
		var xforms: Array = mesh_buckets[mesh_res]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh_res
		mm.instance_count = xforms.size()
		for i in xforms.size():
			mm.set_instance_transform(i, xforms[i])

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Batch_%d" % bucket_idx
		mmi.multimesh = mm
		_visual_root.add_child(mmi)
		bucket_idx += 1


func _build_collision_bodies() -> void:
	if _map == null or tileset == null:
		return
	_ensure_visual_root()

	var visited := {}
	var mesh_faces_cache := {}
	for c_idx in _map.chunks.size():
		var chunk = _map.chunks[c_idx]
		var faces := PackedVector3Array()
		var c_start: Vector3i = chunk.position
		var c_end: Vector3i = chunk.position + chunk.size
		for x in range(c_start.x, c_end.x):
			for y in range(c_start.y, c_end.y):
				for z in range(c_start.z, c_end.z):
					var pos := Vector3i(x, y, z)
					if visited.has(pos):
						continue
					visited[pos] = true
					var proto := get_cell_prototype(pos)
					if proto == null or proto.is_empty or proto.mesh == null:
						continue
					var mesh_faces: PackedVector3Array
					if mesh_faces_cache.has(proto.mesh):
						mesh_faces = mesh_faces_cache[proto.mesh]
					else:
						mesh_faces = proto.mesh.get_faces()
						mesh_faces_cache[proto.mesh] = mesh_faces
					if mesh_faces.is_empty():
						continue
					var xform := _cell_transform(pos, proto.mesh_rotation)
					for v in mesh_faces:
						faces.append(xform * v)

		if faces.is_empty():
			continue

		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(faces)
		var col := CollisionShape3D.new()
		col.shape = shape
		var body := StaticBody3D.new()
		body.name = "ChunkCollision_%d" % c_idx
		body.collision_layer = collision_layer
		body.collision_mask = collision_mask
		body.add_child(col)
		_visual_root.add_child(body)


func _init_live_mesh_batches() -> void:
	if tileset == null:
		return
	for p: WfcPrototype in tileset.prototypes:
		if p != null and not p.is_empty and p.scene == null and p.mesh != null:
			_get_or_create_live_batch(p.mesh)


func _get_or_create_live_batch(mesh_res: Mesh) -> Dictionary:
	if _live_mesh_batches.has(mesh_res):
		return _live_mesh_batches[mesh_res]
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh_res
	mm.instance_count = 64
	mm.visible_instance_count = 0

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Batch_%d" % _live_mesh_batches.size()
	mmi.multimesh = mm
	_visual_root.add_child(mmi)

	var slots: Array[Vector3i] = []
	slots.resize(64)
	var batch := {
		"mmi": mmi,
		"mm": mm,
		"count": 0,
		"slots": slots,
	}
	_live_mesh_batches[mesh_res] = batch
	return batch


func _remove_live_mesh_entry(pos: Vector3i) -> void:
	if not _live_cell_entries.has(pos):
		return
	var entry: Dictionary = _live_cell_entries[pos]
	_live_cell_entries.erase(pos)
	var batch: Dictionary = _live_mesh_batches[entry["mesh"]]
	var mm: MultiMesh = batch["mm"]
	var count: int = batch["count"]
	var slot: int = entry["slot"]
	var last := count - 1
	var slots: Array[Vector3i] = batch["slots"]
	if slot != last and last >= 0:
		var moved_pos: Vector3i = slots[last]
		mm.set_instance_transform(slot, mm.get_instance_transform(last))
		slots[slot] = moved_pos
		_live_cell_entries[moved_pos]["slot"] = slot
	count = maxi(0, last)
	batch["count"] = count
	mm.visible_instance_count = count


func _finalize_live_mesh_batches() -> void:
	# MultiMesh.visible_instance_count already bounds active instances cleanly without reallocating GPU buffers.
	pass


func _update_live_cell_visual(pos: Vector3i, cell) -> void:
	if _live_cell_nodes.has(pos):
		var old_node: Node = _live_cell_nodes[pos]
		if is_instance_valid(old_node):
			old_node.queue_free()
		_live_cell_nodes.erase(pos)

	if cell.entropy != 1 or cell.collapsed_index < 0:
		_remove_live_mesh_entry(pos)
		return

	var proto := tileset.prototypes[cell.collapsed_index]
	if proto == null or proto.is_empty:
		_remove_live_mesh_entry(pos)
		return

	var xform := _cell_transform(pos, proto.mesh_rotation)
	if proto.scene != null:
		_remove_live_mesh_entry(pos)
		var inst := proto.scene.instantiate()
		if inst is Node3D:
			(inst as Node3D).transform = xform
		_visual_root.add_child(inst)
		_live_cell_nodes[pos] = inst
	elif proto.mesh != null:
		if _live_cell_entries.has(pos):
			var prev: Dictionary = _live_cell_entries[pos]
			if prev["mesh"] == proto.mesh:
				var prev_mm: MultiMesh = _live_mesh_batches[proto.mesh]["mm"]
				prev_mm.set_instance_transform(int(prev["slot"]), xform)
				return
			_remove_live_mesh_entry(pos)
		var batch := _get_or_create_live_batch(proto.mesh)
		var mm: MultiMesh = batch["mm"]
		var count: int = batch["count"]
		var slots: Array[Vector3i] = batch["slots"]
		if count >= mm.instance_count:
			var new_cap := maxi(64, mm.instance_count * 2)
			var saved: Array[Transform3D] = []
			saved.resize(count)
			for i in count:
				saved[i] = mm.get_instance_transform(i)
			mm.instance_count = new_cap
			for i in count:
				mm.set_instance_transform(i, saved[i])
			slots.resize(new_cap)
		mm.set_instance_transform(count, xform)
		slots[count] = pos
		_live_cell_entries[pos] = {"mesh": proto.mesh, "slot": count}
		count += 1
		batch["count"] = count
		mm.visible_instance_count = count
	else:
		_remove_live_mesh_entry(pos)


func _ensure_live_preview_multimesh() -> void:
	if _map == null or _map.proto_count <= 1:
		return
	_ensure_visual_root()
	if _live_preview_mm != null and is_instance_valid(_live_preview_mm):
		return
	var box := BoxMesh.new()
	box.size = tileset.cell_size * 0.45
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(0.45, 0.78, 0.95, 0.22)
	mat.roughness = 0.9
	box.material = mat

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = box
	var cap := maxi(64, _map.get_total_cells() / 2)
	mm.instance_count = cap
	mm.visible_instance_count = 0
	_preview_positions.resize(cap)
	_preview_slot_map.clear()
	_preview_count = 0

	_live_preview_mm = MultiMeshInstance3D.new()
	_live_preview_mm.name = "LiveEntropyPreview"
	_live_preview_mm.multimesh = mm
	_visual_root.add_child(_live_preview_mm)


func _init_live_preview_multimesh() -> void:
	_ensure_live_preview_multimesh()
	if _live_preview_mm == null:
		return
	for pos: Vector3i in _map._cell_positions:
		var cell = _map.get_cell(pos)
		if cell != null:
			_update_live_preview_cell(pos, cell)


func _update_live_preview_cell(pos: Vector3i, cell) -> void:
	if _map == null or _map.proto_count <= 1:
		return
	_ensure_live_preview_multimesh()
	if _live_preview_mm == null:
		return
	var mm := _live_preview_mm.multimesh
	var ent: int = cell.entropy
	var should_show: bool = ent > 1 and ent < int(_map.proto_count)
	if not should_show:
		if _preview_slot_map.has(pos):
			var slot: int = _preview_slot_map[pos]
			_preview_slot_map.erase(pos)
			var last := _preview_count - 1
			if slot != last and last >= 0:
				var moved_pos: Vector3i = _preview_positions[last]
				mm.set_instance_transform(slot, mm.get_instance_transform(last))
				_preview_positions[slot] = moved_pos
				_preview_slot_map[moved_pos] = slot
			_preview_count = maxi(0, last)
			mm.visible_instance_count = _preview_count
		return

	var scale_val := clampf(float(cell.entropy) / float(maxi(1, _map.proto_count)), 0.2, 0.9)
	var center := (Vector3(pos) + Vector3(0.5, 0.5, 0.5)) * tileset.cell_size
	var xform := Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * scale_val), center)
	if _preview_slot_map.has(pos):
		mm.set_instance_transform(int(_preview_slot_map[pos]), xform)
		return

	if _preview_count >= mm.instance_count:
		var new_cap := maxi(64, mm.instance_count * 2)
		var saved: Array[Transform3D] = []
		saved.resize(_preview_count)
		for i in _preview_count:
			saved[i] = mm.get_instance_transform(i)
		mm.instance_count = new_cap
		for i in _preview_count:
			mm.set_instance_transform(i, saved[i])
		_preview_positions.resize(new_cap)

	mm.set_instance_transform(_preview_count, xform)
	_preview_positions[_preview_count] = pos
	_preview_slot_map[pos] = _preview_count
	_preview_count += 1
	mm.visible_instance_count = _preview_count


func _clear_live_preview_multimesh() -> void:
	_preview_positions.clear()
	_preview_slot_map.clear()
	_preview_count = 0
	if _live_preview_mm != null and is_instance_valid(_live_preview_mm):
		_live_preview_mm.queue_free()
		_live_preview_mm = null
