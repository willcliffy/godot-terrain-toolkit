@tool
class_name HexTerrain
extends "hex_geometry.gd"

## Streamed GBT hex-grid terrain (layer 3 of 3; see hex_lattice.gd for the file
## layout).
##
## This is the scene node: it owns the resident-chunk table (center-cell ->
## HexTerrainChunk node), the streaming loop, the LRU parked-chunk cache,
## zone/tree-zone registration and scoped rebakes, tree placement, and the
## debug aids. All pure math (hex/partition/elevation/mesh) lives in the two
## base layers, so HexTerrainChunk nodes (hex_chunk.gd) can read geometry back
## from this HexTerrain and elevation stays a single pure function.

const ChunkScript := preload("hex_chunk.gd")
const BakeWorker := preload("hex_bake_worker.gd")
const HexGeomScript := preload("hex_geometry.gd")

signal regenerated
signal chunk_loaded(key: Vector3i)
signal chunk_unloaded(key: Vector3i)

@export_group("Streaming")
## Single-LOD mode only: keep chunks whose center is within this world distance.
@export var load_radius := 150.0
## Single-LOD mode only: free chunks past this (> load_radius, the hysteresis gap).
@export var unload_radius := 250.0
## Generation budget per frame in runtime streaming.
@export var max_chunk_builds_per_frame := 2
## Stream chunk geometry, level caches, collision faces, and tree transforms on WorkerThreadPool.
@export var async_streaming: bool = true
## Max concurrent background chunk jobs (0 = CPU cores - 1).
@export var max_jobs: int = 0
## Node3D to center streaming around. Falls back to active Camera3D at runtime when null.
@export var viewer: Node3D:
	set(value):
		if viewer == value:
			return
		viewer = value
		update_configuration_warnings()

## LRU retention budget (in megabytes) for chunks that have left the wanted set.
## Instead of being freed, an unloaded chunk is PARKED — its baked mesh + collision
## kept alive but hidden — so a viewer that swings back revives it in a single frame
## (no recache, no rebake, no new trimesh) rather than regenerating it and flashing
## a gap. Least-recently-used parked chunks are truly freed once this is exceeded.
## 0 disables retention: chunks are freed the instant they unload (original behavior).
@export var cache_budget_mb := 64:
	set(value):
		cache_budget_mb = maxi(value, 0)
		_enforce_cache_budget()

@export_group("Collision")
## Generate ConcavePolygonShape3D StaticBody3D colliders on LOD 0 chunks.
@export var generate_collision: bool = true:
	set(value):
		if generate_collision == value:
			return
		generate_collision = value
		_sync_chunk_collision()
## Physics layers assigned to generated LOD 0 StaticBody3D chunk colliders.
@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		_sync_chunk_collision()
## Physics layers scanned by generated LOD 0 StaticBody3D chunk colliders.
@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		_sync_chunk_collision()

@export_group("Editor")
## Generate initial editor preview when opened in the Godot editor.
@export var preview_in_editor: bool = true
## Automatically rebuild when `noise` or `color_gradient` emits `changed`.
@export var auto_regenerate: bool = false
## Inspector one-shot trigger to rebuild terrain in editor or runtime.
@export var regenerate_trigger := false:
	set(value):
		regenerate_trigger = false
		if value and is_inside_tree():
			regenerate()

@export_group("Trees")
## Mesh instanced (multimeshed) per placed tree. Null disables tree placement
## entirely — no chunk builds a Trees node.
@export var tree_mesh: Mesh:
	set(value):
		tree_mesh = value
		_rebuild_all_trees()
## Placement randomness source: a cell is a tree candidate when this noise,
## sampled at the cell's world position and normalized to [0, 1], falls under
## tree_density. Independent from the terrain `noise` resource so density can be
## tuned/seeded without touching the heightmap.
@export var tree_noise: FastNoiseLite:
	set(value):
		tree_noise = value
		_rebuild_all_trees()
## Fraction (0..1) of eligible cells — not flattened, not inside a
## HexTreeSkipZone3D — that get a tree.
@export_range(0.0, 1.0) var tree_density := 0.3:
	set(value):
		tree_density = clampf(value, 0.0, 1.0)
		_rebuild_all_trees()
## Random uniform scale range (min, max) applied per placed tree.
@export var tree_scale_range := Vector2(0.8, 1.2):
	set(value):
		tree_scale_range = value
		_rebuild_all_trees()

@export_group("Debug")
@export var debug_stream_in_editor := false
## Dev aid (off by default): fly the focus on the XZ plane with WASD to watch
## chunks stream in/out. When on and no focus is assigned, the active camera is
## grabbed as the focus so streaming can be flown without wiring the scene.
@export var debug_focus_wasd := false
@export var debug_focus_speed := 40.0
## Dev aid (off by default): a marker snapped to surface_height under the focus,
## proving the query tracks the drawn surface.
@export var debug_surface_marker := false

# --- State ---
## Resident chunks keyed by Vector3i(center.x, center.y, lod): the same center
## cell can host chunks at different LODs (different partitions), so the LOD rides
## in the key. lod 0 is the full-res, collidable ring.
var _chunks := {}

## Parked (recently-unloaded) chunks, same Vector3i key as _chunks. An ordered map
## doubling as the LRU list: GDScript preserves insertion order, so a chunk is
## re-inserted at the tail when parked (most-recently-used) and evicted from the
## head when over budget (least-recently-used). _cache and _chunks are disjoint.
var _cache := {}
## Running sum of parked chunks' byte_size, compared against cache_budget_mb.
var _cache_bytes := 0

## Active HexTreeSkipZone3D descendants, registered as they enter the tree. Same
## duck-typed pattern as _zones (hex_geometry.gd), avoiding a circular
## preload with hex_tree_skip_zone.gd.
var _tree_skip_zones: Array = []

## Throwaway surface-query marker (created at runtime when enabled).
var _marker: MeshInstance3D

## True while a coalesced _rebuild is pending (see _rebuild).
var _rebuild_queued := false

## Steady-state fast path for _reconcile: true when the last pass left no chunk
## unbuilt, in which case a reconcile with the focus at the same spot is a no-op
## and is skipped entirely. Cleared by anything that can change the wanted set.
var _stream_settled := false
var _settled_focus := Vector2.INF

## Last-applied influence region per registered zone (and tree-skip zone), as
## Vector3(center_x, center_z, reach). Remembered so a zone that moves or leaves
## the tree gets its OLD footprint rebaked too — rebaking only around the new
## position would leave stale flattening (or missing trees) behind.
var _zone_regions := {}
var _tree_zone_regions := {}

## Zone edits awaiting the coalesced end-of-frame rebake (_apply_zone_edits):
## invalidated old regions, plus the zones whose current region to (re)apply.
var _pending_zone_regions: Array = []
var _pending_zones: Array = []
var _pending_tree_regions: Array = []
var _pending_tree_zones: Array = []
var _zone_flush_queued := false

var _generation_id: int = 1
var _snapshot: Dictionary = {}
var _snapshot_gen: int = -1
var _pending_tasks: Dictionary = {} # Vector3i -> int (generation_id)
var _all_tasks: Array[int] = []
var _inbox := _AsyncInbox.new()
var _ready_keys: Dictionary = {} # Vector3i -> generation_id


class _AsyncInbox extends RefCounted:
	var mutex := Mutex.new()
	var results: Array[Dictionary] = []

	func push(item: Dictionary) -> void:
		mutex.lock()
		results.append(item)
		mutex.unlock()

	func pop_all() -> Array[Dictionary]:
		mutex.lock()
		var out := results.duplicate()
		results.clear()
		mutex.unlock()
		return out

	func clear() -> void:
		mutex.lock()
		results.clear()
		mutex.unlock()

	func is_empty() -> bool:
		mutex.lock()
		var e := results.is_empty()
		mutex.unlock()
		return e


func _ready() -> void:
	_recompute_lattice()
	# The initial build below bakes every registered zone in; record their
	# regions so later edits know the footprint they must un-apply.
	_snapshot_zone_regions()
	if Engine.is_editor_hint():
		if preview_in_editor:
			_rebuild()
		else:
			set_process(false)
	else:
		_ensure_noise()
		# Debug convenience: with no viewer assigned, fly the active camera so
		# streaming can be exercised with WASD.
		if debug_focus_wasd and viewer == null:
			viewer = get_viewport().get_camera_3d()
		if debug_surface_marker:
			_make_surface_marker()
		if _use_async_streaming():
			_reconcile_async()
		else:
			_reconcile()


func _exit_tree() -> void:
	_cancel_and_wait_tasks()


func _process(delta: float) -> void:
	# No streaming churn in the editor — the regenerate trigger drives previews.
	if !debug_stream_in_editor and Engine.is_editor_hint():
		return
	if debug_focus_wasd and viewer != null:
		_drive_focus(delta)
	if _use_async_streaming():
		_reconcile_async()
	else:
		_reconcile()
	if _marker != null:
		var fp := _focus_world()
		_marker.global_position = Vector3(fp.x, surface_height(fp.x, fp.y), fp.y)


## Dev aid: WASD-fly the viewer on the XZ plane.
func _drive_focus(delta: float) -> void:
	var dir := Vector3.ZERO
	if Input.is_physical_key_pressed(KEY_W):
		dir.z -= 1.0
	if Input.is_physical_key_pressed(KEY_S):
		dir.z += 1.0
	if Input.is_physical_key_pressed(KEY_A):
		dir.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D):
		dir.x += 1.0
	if dir != Vector3.ZERO:
		viewer.global_position += dir.normalized() * debug_focus_speed * delta


# =====================================================================
# Streaming loop (HEX_TERRAIN_PLAN.md §1.4) — keep chunks whose center is within
# load_radius resident, free those past unload_radius (hysteresis), with a
# per-frame build budget. Distances are world-space (not chunk counts).
# =====================================================================

func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if lod_distances.is_empty() and unload_radius <= load_radius:
		warnings.append("Single-LOD mode: unload_radius should be > load_radius for streaming hysteresis.")
	if viewer == null:
		warnings.append("viewer is unset; runtime tracks active Camera3D while editor centers at world origin.")
	return warnings

## The viewer point on the XZ plane, as (x, z) (active Camera3D or origin when unset).
func _focus_world() -> Vector2:
	if is_instance_valid(viewer):
		var fp := viewer.global_position if viewer.is_inside_tree() else viewer.position
		return Vector2(fp.x, fp.z)
	if is_inside_tree() and not Engine.is_editor_hint():
		var vp := get_viewport()
		if vp != null:
			var cam := vp.get_camera_3d()
			if is_instance_valid(cam):
				return Vector2(cam.global_position.x, cam.global_position.z)
	return Vector2.ZERO


## Queues a full rebuild of the load disc around the viewer.
func regenerate() -> void:
	_rebuild()


## Returns the number of currently active (resident) chunks.
func active_chunk_count() -> int:
	return _chunks.size()


## Returns the number of parked chunks held in the LRU retention cache.
func parked_chunk_count() -> int:
	return _cache.size()


## Returns true once streaming has settled with no pending chunk builds around the viewer.
func is_stream_settled() -> bool:
	return _stream_settled and _pending_tasks.is_empty() and _inbox.is_empty() and _deferred_uploads.is_empty()


## Returns true if a deferred rebuild or scoped zone flush is currently queued.
func has_pending_rebuilds() -> bool:
	return _rebuild_queued or _zone_flush_queued


## Executes one immediate streaming reconciliation step around the current viewer.
func reconcile_now() -> void:
	_reconcile()


## Returns true when world `(x, z)` falls inside any registered HexTreeSkipZone3D.
func is_tree_skipped(world_xz: Vector2) -> bool:
	return _is_tree_skipped(world_xz)


## Returns the active chunk keys (`Vector3i(center_q, center_r, lod)`).
func get_active_chunk_keys() -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for key: Vector3i in _chunks:
		out.append(key)
	return out


## Returns the active `HexTerrainChunk` node for `key`, or `null` if not resident.
func get_chunk_node(key: Vector3i) -> Node3D:
	return _chunks.get(key)


func _on_noise_resource_changed() -> void:
	if auto_regenerate and is_inside_tree():
		_invalidate_heights()
		_rebuild()


func _on_gradient_resource_changed() -> void:
	if auto_regenerate and is_inside_tree():
		_rebuild_resident_meshes()


func _sync_chunk_collision() -> void:
	for chunk in _chunks.values():
		if chunk != null:
			chunk.sync_collision(self)
	for chunk in _cache.values():
		if chunk != null:
			chunk.sync_collision(self)
	_enforce_cache_budget()


## Request a full rebuild of the load disc around the focus (editor preview /
## regenerate button; runtime uses _reconcile). Coalesced: the work is deferred
## and same-frame requests run once. The deferred hop is also a CORRECTNESS
## requirement, not just perf — build_chunk parents chunks via a deferred
## add_child, so a synchronous second rebuild in the same frame would clear the
## chunk table while the first rebuild's chunks are not yet children, orphaning
## them (visible, meshed, untracked — they never unload and z-fight whatever
## streams in over them). Deferred calls flush FIFO, so by the time _do_rebuild
## runs every pending chunk is a real child and _clear_chunks sees it.
func _rebuild() -> void:
	if _rebuild_queued:
		return
	_rebuild_queued = true
	_do_rebuild.call_deferred()


func _do_rebuild() -> void:
	_rebuild_queued = false
	if not is_inside_tree():
		return
	_invalidate_async()
	_ensure_noise()
	_invalidate_heights()
	_snapshot_zone_regions()
	_stream_settled = false
	_clear_chunks()
	for key in _wanted_set(_focus_world()):
		build_chunk(Vector2i(key.x, key.y), key.z)
	regenerated.emit()


## One streaming step: park chunks that left the wanted area, then build the
## missing wanted chunks nearest-first under the per-frame budget. Skipped
## outright in the settled steady state (focus unmoved, wanted set fully
## built): zone edits rebake resident chunks in place and never change which
## chunks are wanted, so only focus motion / _rebuild can invalidate the set.
func _reconcile() -> void:
	var fp := _focus_world()
	if _stream_settled and fp == _settled_focus:
		return
	var wanted := _wanted_set(fp)
	# Unload pass. Single-LOD keeps its hysteresis gap — residents between
	# load_radius and unload_radius stay parked-in-place. Banded LOD parks
	# anything that left the wanted set (its padded band edges are the slack;
	# a LOD swap briefly shows the coarser/finer neighbor through the seam
	# until the replacement builds, hidden by the skirts).
	if lod_distances.is_empty():
		for key in _chunks.keys():
			if axial_to_world(key.x, key.y).distance_to(fp) > unload_radius:
				_park_chunk(key)
	else:
		for key in _chunks.keys():
			if not wanted.has(key):
				_park_chunk(key)
	_stream_settled = _build_missing(wanted) == 0
	_settled_focus = fp


## The wanted-chunk set for the current mode: single-LOD when lod_distances is
## empty (the original hysteresis disc), banded otherwise. Either way a
## Dictionary of Vector3i(center.x, center.y, lod) -> focus distance.
func _wanted_set(fp: Vector2) -> Dictionary:
	return _wanted_chunks_single(fp) if lod_distances.is_empty() else _wanted_chunks(fp)


## Cover the wanted set: revive parked chunks in place (frame-cheap, outside
## the budget), then build the still-missing ones nearest-first, capped at the
## per-frame budget. Returns the number left unbuilt (the settle signal).
func _build_missing(wanted: Dictionary) -> int:
	var candidates: Array = []
	for key in wanted:
		if _chunks.has(key) or _revive(key):
			continue
		candidates.append(key)

	var budget := max_chunk_builds_per_frame
	if budget <= 0:
		return candidates.size()
	if candidates.size() > 1 and budget < candidates.size():
		candidates.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
			return wanted[a] < wanted[b])
	var built := 0
	for key in candidates:
		if built >= budget:
			break
		build_chunk(Vector2i(key.x, key.y), key.z)
		built += 1
	return candidates.size() - built


## The set of wanted LOD chunks: Vector3i(center.x, center.y, lod) -> focus
## distance. For each band, enumerate the chunk centers of that LOD's partition
## (level lod + chunk_level) over a hex-disc around the focus, keep those whose
## center distance lands in the band's annulus.
##
## The annulus is PADDED by the chunk's covering radius (the Voronoi hexagon's
## circumradius, spacing/sqrt(3)) on both sides. Without that pad, the hard
## [inner, outer) cut leaves a ring of gaps at every LOD boundary: the two bands
## use non-aligned partition lattices, so a point near the seam can have its fine
## owner just OUTSIDE the fine band while its coarse owner is just INSIDE the
## coarse band — neither chunk gets built. Padding makes adjacent bands overlap by
## at least a chunk, guaranteeing every point is covered by at least one LOD (the
## overlap is double-drawn but gap-free, and hidden by the skirts). A band only
## GUARANTEES coverage of [lo + cover, hi - cover], so both pads are load-bearing
## — this is the minimal overlap, not an over-generous one.
func _wanted_chunks(fp: Vector2) -> Dictionary:
	var out := {}
	var inner := 0.0
	for lod in lod_distances.size():
		var outer: float = lod_distances[lod]
		var plevel: int = lod + chunk_level
		var L := _lattice(plevel)
		var spacing := axial_to_world(L.la, L.lc).length()
		var cover := spacing / SQRT3              # chunk circumradius (covering radius)
		var lo := inner - cover                   # overlap inward to meet the finer band
		var hi := outer + cover                   # ...and outward to meet the coarser one
		var fc := chunk_of_level(world_to_axial(fp.x, fp.y), plevel)
		var r := int(ceil(hi / spacing)) + 1
		for di in range(-r, r + 1):
			for dj in range(-r, r + 1):
				if _hex_dist(di, dj) > r:
					continue
				var cc := fc + Vector2i(L.la * di + L.lb * dj, L.lc * di + L.ld * dj)
				var d := axial_to_world(cc.x, cc.y).distance_to(fp)
				if d >= lo and d < hi:
					out[Vector3i(cc.x, cc.y, lod)] = d
		inner = outer
	return out


## Single-LOD wanted set: lod-0 chunks whose center is within load_radius of
## the focus. Enumerates a hex-disc of sublattice steps around the focus chunk,
## mapped to center cells via M^chunk_level, then keeps those inside the radius.
func _wanted_chunks_single(fp: Vector2) -> Dictionary:
	var fc := chunk_of(world_to_axial(fp.x, fp.y))
	# +1 ring of slack so a center just outside a sublattice step still appears.
	var r := int(ceil(load_radius / chunk_spacing())) + 1
	var out := {}
	for di in range(-r, r + 1):
		for dj in range(-r, r + 1):
			if _hex_dist(di, dj) > r:
				continue
			# fc + M^n*(di, dj) is another sublattice point (chunk center).
			var cc := fc + Vector2i(_la * di + _lb * dj, _lc * di + _ld * dj)
			var d := axial_to_world(cc.x, cc.y).distance_to(fp)
			if d <= load_radius:
				out[Vector3i(cc.x, cc.y, 0)] = d
	return out


# =====================================================================
# Chunk lifecycle.
# =====================================================================

## Free every generated chunk and clear the resident table. Frees via the
## tables AND a child sweep: a chunk whose deferred add_child hasn't flushed is
## in a table but not yet a child, while a stray from an old scene save is a
## child but in no table. Double queue_free on the intersection is a no-op.
func _clear_chunks() -> void:
	var unloaded_keys: Array[Vector3i] = []
	for key: Vector3i in _chunks:
		unloaded_keys.append(key)
		var chunk = _chunks[key]
		if chunk != null:
			chunk.queue_free()
	for chunk in _cache.values():
		if chunk != null:
			chunk.queue_free()
	for child in get_children():
		if child is Node3D and child != _marker and child.get_script() == ChunkScript:
			child.queue_free()
	_chunks.clear()
	_cache.clear()
	_cache_bytes = 0
	for key in unloaded_keys:
		chunk_unloaded.emit(key)


## Build the chunk centered at `cc`: register it (so level_at hits its cache for
## in-chunk cells), then let the Chunk node cache levels + bake mesh/collision.
## Safe to call only when cc is not already resident.
##
## In the editor the chunk is given the edited scene as its `owner` so it shows
## up as a real, selectable node in the scene dock for manual debugging. That
## owner would normally cause it to be serialized into the .tscn on save, so the
## EDITOR_PRE_SAVE/POST_SAVE hooks (see _notification) strip and restore the
## owner around each save — the generated map is debuggable but never baked in.
## At runtime get_edited_scene_root() is null, so chunks stay unowned there.
func build_chunk(cc: Vector2i, lod: int = 0) -> void:
	var chunk := ChunkScript.new()
	var key := Vector3i(cc.x, cc.y, lod)
	_chunks[key] = chunk
	add_child.call_deferred(chunk)
	if Engine.is_editor_hint() and is_inside_tree():
		chunk.set_owner.bind(get_tree().get_edited_scene_root()).call_deferred()
	chunk.setup(self, cc, lod)
	chunk_loaded.emit(key)


## Keep the generated chunks owned (selectable/debuggable) during an edit
## session, but strip ownership the moment before the scene serializes so the
## procedural map is never written into the .tscn — then restore it afterward.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_cancel_and_wait_tasks()
		return
	if not Engine.is_editor_hint():
		return
	# Sweep by child + script rather than the _chunks/_cache tables, so a chunk
	# the tables somehow lost track of still can't leak into the saved scene.
	if what == NOTIFICATION_EDITOR_PRE_SAVE:
		for child in get_children():
			if child is Node3D and child.get_script() == ChunkScript:
				child.owner = null
	elif what == NOTIFICATION_EDITOR_POST_SAVE:
		var root := get_tree().get_edited_scene_root()
		for child in get_children():
			if child is Node3D and child.get_script() == ChunkScript:
				child.owner = root


## Re-bake every resident chunk's mesh in place. Drives the smooth/stepped
## toggle — geometry depends on `smooth`, the level caches do not.
func _rebuild_resident_meshes() -> void:
	_invalidate_async()
	# Parked chunks were baked under the old setting; drop them rather than revive
	# stale geometry. (Reviving them later rebuilds fresh.)
	_flush_cache()
	for chunk in _chunks.values():
		if chunk != null:
			chunk.rebake(self)


## Discrete elevation level for ANY coordinate, resident or not. Reads the
## resident chunk's cache when available, otherwise recomputes the IDENTICAL
## value from noise (+ flatten zones) — the seamless-border invariant streaming
## depends on. Drives the color ramp (topographic bands); smooth uses cell_height.
func level_at(coord: Vector2i) -> int:
	# Only the lod-0 ring caches levels; coarser rings sample noise directly. A
	# coord covered only by a coarse ring (or none) recomputes the identical value.
	var center := chunk_of(coord)
	var chunk = _chunks.get(Vector3i(center.x, center.y, 0))
	if chunk != null:
		var level = chunk.levels_cache.get(coord)
		if level != null:
			return level
	return baked_level(coord)


# =====================================================================
# LRU chunk cache. Parks unloaded chunks (baked but hidden) so a returning focus
# revives them in a frame, capped by cache_budget_mb. See cache_budget_mb's note.
# =====================================================================

## Move a resident chunk to the parked cache instead of freeing it: hide it,
## disable its collision, account its bytes, and record it as most-recently-used.
## Then evict LRU entries until back under budget (with cache_budget_mb = 0 the
## chunk is parked and immediately evicted, i.e. freed — the original behavior).
func _park_chunk(key: Vector3i) -> void:
	var chunk = _chunks.get(key)
	_chunks.erase(key)
	if chunk == null:
		return
	chunk.set_parked(true)
	_cache_bytes += chunk.byte_size
	_cache[key] = chunk          # insertion at the tail = most recently used
	_enforce_cache_budget()
	chunk_unloaded.emit(key)


## Bring a parked chunk back to active in place — show it, re-enable collision —
## without any rebuild. Returns true when it revived one, false when not cached.
## Cheap by design, so callers run it outside the per-frame build budget.
func _revive(key: Vector3i) -> bool:
	var chunk = _cache.get(key)
	if chunk == null:
		return false
	_cache.erase(key)
	_cache_bytes -= chunk.byte_size
	chunk.set_parked(false)
	_chunks[key] = chunk
	chunk_loaded.emit(key)
	return true


## Evict least-recently-used parked chunks until at or under the byte budget.
func _enforce_cache_budget() -> void:
	var budget := cache_budget_mb * 1024 * 1024
	while _cache_bytes > budget and not _cache.is_empty():
		var oldest_key: Variant
		for k in _cache:
			oldest_key = k
			break
		_evict_parked(oldest_key)   # the head is the least recently used


## Free the parked chunk at `key` and drop its cache record.
func _evict_parked(key: Vector3i) -> void:
	var chunk = _cache.get(key)
	_cache.erase(key)
	if chunk != null:
		_cache_bytes -= chunk.byte_size
		chunk.queue_free()


## Free every parked chunk and reset the cache. Called whenever a GLOBAL
## geometry parameter changes (smooth/skirt/gradient/trees), since a parked mesh
## baked under the old settings would revive stale. Zone edits evict only the
## parked chunks they touch (_apply_zone_edits).
func _flush_cache() -> void:
	for chunk in _cache.values():
		if chunk != null:
			chunk.queue_free()
	_cache.clear()
	_cache_bytes = 0


# =====================================================================
# Zone registration + scoped rebakes. HexFlattenZone3D / HexRoadPath3D /
# HexTreeSkipZone3D descendants register here as they enter the tree; their
# edits rebake ONLY the chunks whose geometry (or tree placement) can depend on
# the zone — the old footprint and the new — coalesced once per frame. Neither
# the editor nor the runtime ever regenerates the whole map for a zone edit.
# =====================================================================

## A HexFlattenZone3D / HexRoadPath3D registers here when it enters the tree.
func _register_zone(z) -> void:
	if not _zones.has(z):
		_zones.append(z)
	_on_zones_dirty(z)


## ...and unregisters on leaving the tree, so a removed pad reverts the terrain.
func _unregister_zone(z) -> void:
	_zones.erase(z)
	_on_zones_dirty(z)


## A registered zone changed a property or moved.
func _zone_changed(z) -> void:
	_on_zones_dirty(z)


## A HexTreeSkipZone3D registers here when it enters the tree.
func _register_tree_zone(z) -> void:
	if not _tree_skip_zones.has(z):
		_tree_skip_zones.append(z)
	_on_tree_zones_dirty(z)


## ...and unregisters on leaving the tree.
func _unregister_tree_zone(z) -> void:
	_tree_skip_zones.erase(z)
	_on_tree_zones_dirty(z)


## A registered tree-skip zone changed a property or moved.
func _tree_zone_changed(z) -> void:
	_on_tree_zones_dirty(z)


## Queue a scoped rebake for a zone edit. Ignored until HexTerrain is ready
## (initial registrations happen before _ready, which builds with the full list
## and snapshots every zone's region). The zone's previously-applied footprint
## is captured NOW (the edit may move it); its new footprint is read at flush
## time, after the whole gesture's changes have landed.
func _on_zones_dirty(z) -> void:
	_queue_zone_edit(z, _zone_regions, _pending_zone_regions, _pending_zones)


## Tree-skip variant of _on_zones_dirty (tree edits are cheaper: only tree
## placement is invalidated, never the terrain mesh/collision).
func _on_tree_zones_dirty(z) -> void:
	_queue_zone_edit(z, _tree_zone_regions, _pending_tree_regions, _pending_tree_zones)


## Shared body of the two dirty hooks: move the zone's applied footprint to the
## pending-invalidation list, queue the zone itself, and schedule the flush.
func _queue_zone_edit(z, applied: Dictionary, pending_regions: Array, pending_zones: Array) -> void:
	if not is_node_ready():
		return
	var old = applied.get(z)
	if old != null:
		pending_regions.append(old)
		applied.erase(z)
	if not pending_zones.has(z):
		pending_zones.append(z)
	_queue_zone_flush()


## Coalesce zone edits to one _apply_zone_edits per frame — a drag gesture
## delivers a burst of change notifications, but the affected chunks rebake once.
func _queue_zone_flush() -> void:
	if _zone_flush_queued:
		return
	_zone_flush_queued = true
	_apply_zone_edits.call_deferred()


## Apply the queued zone edits: recache + rebake every resident chunk an edit
## touches (old footprint + new), rebuild only trees where just tree eligibility
## changed, and evict parked chunks in the affected regions (their baked
## geometry/trees predate the edit and would revive stale).
func _apply_zone_edits() -> void:
	_zone_flush_queued = false
	if not is_inside_tree():
		return
	var terrain_regions := _drain_zone_edits(_pending_zone_regions, _pending_zones, _zones, _zone_regions)
	var tree_regions := _drain_zone_edits(_pending_tree_regions, _pending_tree_zones, _tree_skip_zones, _tree_zone_regions)
	if terrain_regions.is_empty() and tree_regions.is_empty():
		return
	if not terrain_regions.is_empty():
		_invalidate_async()
		_invalidate_heights()
	for key in _chunks:
		var chunk = _chunks[key]
		if chunk == null:
			continue
		var cw := axial_to_world(key.x, key.y)
		var reach := _chunk_reach(key.z)
		if _hits_any(cw, terrain_regions, reach):
			chunk.recache_levels(self)
			chunk.rebake(self)          # rebake re-places trees too
		elif key.z == 0 and _hits_any(cw, tree_regions, reach):
			chunk.rebuild_trees(self)
	for key in _cache.keys():
		var cw := axial_to_world(key.x, key.y)
		var reach := _chunk_reach(key.z)
		if _hits_any(cw, terrain_regions, reach) \
				or (key.z == 0 and _hits_any(cw, tree_regions, reach)):
			_evict_parked(key)


## Collect the regions a batch of zone edits invalidates: the pending zones'
## previously-applied footprints (queued at dirty time) plus their current ones
## (computed now that the edit has settled), updating the applied table. A zone
## that left the tree contributes only its old footprint — that is what reverts
## the terrain under a removed pad/road.
func _drain_zone_edits(pending_regions: Array, pending_zones: Array, registered: Array, applied: Dictionary) -> Array:
	var out := pending_regions.duplicate()
	pending_regions.clear()
	for z in pending_zones:
		if not is_instance_valid(z) or not registered.has(z) or not z.is_inside_tree():
			continue
		var c: Vector2 = z.center_world()
		var reg := Vector3(c.x, c.y, z.influence_radius())
		applied[z] = reg
		out.append(reg)
	pending_zones.clear()
	return out


## Record every registered zone's current footprint as applied, dropping any
## queued edits. Called when a full (re)build is about to bake them all in.
func _snapshot_zone_regions() -> void:
	_pending_zone_regions.clear()
	_pending_zones.clear()
	_pending_tree_regions.clear()
	_pending_tree_zones.clear()
	_record_regions(_zones, _zone_regions)
	_record_regions(_tree_skip_zones, _tree_zone_regions)


## Rewrite `applied` with the current footprint of every live zone in `zones`.
func _record_regions(zones: Array, applied: Dictionary) -> void:
	applied.clear()
	for z in zones:
		if is_instance_valid(z) and z.is_inside_tree():
			var c: Vector2 = z.center_world()
			applied[z] = Vector3(c.x, c.y, z.influence_radius())


## True when p lies within `reach` of any region (Vector3: center xz + radius).
func _hits_any(p: Vector2, regions: Array, reach: float) -> bool:
	for reg in regions:
		if Vector2(reg.x, reg.y).distance_to(p) <= reg.z + reach:
			return true
	return false


## Worst-case distance from a lod-n chunk's center to any world point its baked
## output can depend on: the chunk's covering radius (the Voronoi circumradius
## of its partition cell) plus two mesh strides — corner smoothing reads one
## stride-neighbor out, whose own hex extends roughly one stride more. Coarse
## rings have a much larger reach than lod 0; using the lod-0 reach for them
## would leave stale terrain on distant LOD rings after a zone edit.
func _chunk_reach(lod: int) -> float:
	var part := _lattice(lod + chunk_level)
	var stride := _lattice(lod)
	return axial_to_world(part.la, part.lc).length() / SQRT3 \
			+ 2.0 * axial_to_world(stride.la, stride.lc).length()


# =====================================================================
# Tree scatter — random trees multimeshed per lod-0 chunk. A cell is eligible
# when it isn't (a) under a flatten zone's core (flattened ground stays clear
# for prefabs) or (b) inside a HexTreeSkipZone3D; eligible cells become trees when
# tree_noise, sampled at the cell and normalized to [0, 1], falls under
# tree_density. Position jitter/rotation/scale come from a deterministic hash
# of the cell coord, so placement is stable across rebuilds without a stored
# RNG per cell.
# =====================================================================

## True when world point w falls inside any registered HexTreeSkipZone3D.
func _is_tree_skipped(w: Vector2) -> bool:
	for z in _tree_skip_zones:
		if z.contains(w):
			return true
	return false


## Rebuild every resident chunk's trees in place (mesh/collision untouched).
## Drives the GLOBAL tree parameters (tree_mesh/tree_noise/tree_density/
## tree_scale_range); zone edits use the scoped path above instead.
func _rebuild_all_trees() -> void:
	if not is_inside_tree():
		return
	_invalidate_async()
	_flush_cache()
	for chunk in _chunks.values():
		if chunk != null:
			chunk.rebuild_trees(self)


## The trees a lod-0 chunk centered at `center` should carry: one Transform3D
## (local to the chunk's world origin, matching bake_chunk_mesh's convention)
## per placed tree. Pure function of the chunk + world state, so Chunk can call
## it directly whenever it (re)builds its Trees multimesh.
func tree_transforms_for_chunk(center: Vector2i) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	if tree_mesh == null or tree_noise == null:
		return out
	var origin: Vector2 = axial_to_world(center.x, center.y)
	for coord in chunk_cells(center):
		var w := axial_to_world(coord.x, coord.y)
		# Cheapest rejects first: the density roll (one noise sample) kills most
		# cells, then the plain shape tests, and the flatten scan — a curve
		# query per road — runs only for cells that are otherwise trees.
		var t := clampf((tree_noise.get_noise_2d(w.x, w.y) + 1.0) * 0.5, 0.0, 1.0)
		if t > tree_density:
			continue
		if _is_tree_skipped(w):
			continue
		if _is_flattened(w):
			continue
		var h := _tree_hash(coord)
		var jitter := Vector2(h.x - 0.5, h.y - 0.5) * hex_size
		var pos := w + jitter
		var y := surface_height(pos.x, pos.y)
		var basis := Basis(Vector3.UP, h.z * TAU)
		var s := lerpf(tree_scale_range.x, tree_scale_range.y, h.w)
		basis = basis.scaled(Vector3(s, s, s))
		var local := Vector3(pos.x - origin.x, y, pos.y - origin.y)
		out.append(Transform3D(basis, local))
	return out


## Four independent pseudo-random floats in [0, 1) for a cell coord, seeded by
## tree_noise's seed so re-seeding the noise also reshuffles jitter/rotation/
## scale. Same inputs always give the same outputs (xorshift-style integer
## mix), so placement is stable across rebuilds without a stored RNG.
func _tree_hash(coord: Vector2i) -> Vector4:
	var s: int = tree_noise.seed if tree_noise != null else 0
	return BakeWorker.tree_hash(coord, s)


## Create the throwaway surface-query marker (a small unshaded sphere).
func _make_surface_marker() -> void:
	if _marker != null:
		return
	_marker = MeshInstance3D.new()
	_marker.name = "SurfaceMarker"
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	_marker.mesh = sphere
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(1.0, 0.1, 0.1)
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_marker.material_override = m
	add_child(_marker)


# =====================================================================
# Async WorkerThreadPool streaming pipeline (R4).
# =====================================================================

var _deferred_uploads: Array[Dictionary] = []


func _use_async_streaming() -> bool:
	if not async_streaming or Engine.is_editor_hint():
		return false
	var scr: Script = get_script()
	return scr != null and scr.get_base_script() == HexGeomScript


func _invalidate_async() -> void:
	_generation_id += 1
	_snapshot_gen = -1
	_pending_tasks.clear()
	_ready_keys.clear()
	_deferred_uploads.clear()
	_inbox.clear()
	_stream_settled = false


func _current_snapshot() -> Dictionary:
	if _snapshot_gen == _generation_id and not _snapshot.is_empty():
		return _snapshot
	_ensure_noise()
	var zone_snaps: Array = []
	for z in _zones:
		if not is_instance_valid(z) or not z.is_inside_tree():
			continue
		if z.has_method("create_bake_snapshot"):
			if z is HexRoadPath3D:
				zone_snaps.append(z.create_bake_snapshot())
			else:
				zone_snaps.append(z.create_bake_snapshot(_zone_target(z)))
	var tree_snaps: Array = []
	for z in _tree_skip_zones:
		if is_instance_valid(z) and z.is_inside_tree() and z.has_method("create_bake_snapshot"):
			tree_snaps.append(z.create_bake_snapshot())

	var needed_lods := {chunk_level: true}
	for lod_i in range(0, lod_distances.size() + 1):
		needed_lods[lod_i] = true
		needed_lods[lod_i + chunk_level] = true
	var lattices_copy := {}
	for n: int in needed_lods:
		lattices_copy[n] = _lattice(n).duplicate()
	var stamps_copy := {}
	stamps_copy[chunk_level] = _stamp(chunk_level).duplicate()

	_snapshot = {
		"hex_size": hex_size,
		"chunk_level": chunk_level,
		"levels": levels,
		"step_height": step_height,
		"smooth": smooth,
		"skirt_depth": skirt_depth,
		"has_lods": not lod_distances.is_empty(),
		"noise": noise.duplicate(true),
		"tree_noise": tree_noise.duplicate(true) if tree_noise != null else null,
		"color_gradient": color_gradient.duplicate(true) if color_gradient != null else null,
		"has_tree_mesh": tree_mesh != null,
		"tree_density": tree_density,
		"tree_scale_range": tree_scale_range,
		"tree_seed": tree_noise.seed if tree_noise != null else 0,
		"zones": zone_snaps,
		"tree_zones": tree_snaps,
		"lattices": lattices_copy,
		"stamps": stamps_copy,
		"corner_cache": _corner_offsets_cache.duplicate(),
	}
	_snapshot_gen = _generation_id
	return _snapshot


static func _run_worker_task(inbox: _AsyncInbox, snap: Dictionary, center: Vector2i, lod: int, gen: int) -> void:
	var result := BakeWorker.bake_chunk(snap, center, lod)
	result["gen"] = gen
	inbox.push(result)


func _reap_completed_tasks() -> void:
	for i in range(_all_tasks.size() - 1, -1, -1):
		var tid := _all_tasks[i]
		if WorkerThreadPool.is_task_completed(tid):
			WorkerThreadPool.wait_for_task_completion(tid)
			_all_tasks.remove_at(i)


func _cancel_and_wait_tasks() -> void:
	_invalidate_async()
	for tid in _all_tasks:
		WorkerThreadPool.wait_for_task_completion(tid)
	_all_tasks.clear()
	_inbox.clear()


func _reconcile_async() -> void:
	_reap_completed_tasks()
	var incoming := _inbox.pop_all()
	for item in incoming:
		var k: Vector3i = item["key"]
		_pending_tasks.erase(k)
		if int(item["gen"]) == _generation_id:
			_ready_keys[k] = _generation_id
			_deferred_uploads.append(item)

	var fp := _focus_world()
	if _stream_settled and fp == _settled_focus and _pending_tasks.is_empty() and _deferred_uploads.is_empty():
		return

	var wanted := _wanted_set(fp)
	if lod_distances.is_empty():
		for key in _chunks.keys():
			if axial_to_world(key.x, key.y).distance_to(fp) > unload_radius:
				_park_chunk(key)
	else:
		for key in _chunks.keys():
			if not wanted.has(key):
				_park_chunk(key)

	var budget := max_chunk_builds_per_frame
	if budget > 0 and not _deferred_uploads.is_empty():
		var uploaded := 0
		var keep: Array[Dictionary] = []
		for i in _deferred_uploads.size():
			var item := _deferred_uploads[i]
			var k: Vector3i = item["key"]
			if int(item["gen"]) != _generation_id or not wanted.has(k) or _chunks.has(k):
				_ready_keys.erase(k)
				continue
			if uploaded < budget:
				_ready_keys.erase(k)
				_attach_baked_chunk(k, item)
				uploaded += 1
			else:
				keep.append(item)
		_deferred_uploads = keep

	var missing: Array = []
	for key in wanted:
		if _chunks.has(key) or _revive(key):
			continue
		if _pending_tasks.has(key) or _ready_keys.has(key):
			continue
		missing.append(key)

	if budget > 0 and not missing.is_empty():
		var jobs_cap := max_jobs if max_jobs > 0 else maxi(1, OS.get_processor_count() - 1)
		if missing.size() > 1:
			missing.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
				return wanted[a] < wanted[b])
		var snap := _current_snapshot()
		for key: Vector3i in missing:
			if _pending_tasks.size() >= jobs_cap:
				break
			var center := Vector2i(key.x, key.y)
			var tid := WorkerThreadPool.add_task(
				_run_worker_task.bind(_inbox, snap, center, key.z, _generation_id),
				false,
				"Hex chunk bake"
			)
			_pending_tasks[key] = _generation_id
			_all_tasks.append(tid)

	var all_resident := true
	for key in wanted:
		if not _chunks.has(key):
			all_resident = false
			break
	_stream_settled = all_resident and _pending_tasks.is_empty() and _deferred_uploads.is_empty() and _inbox.is_empty()
	_settled_focus = fp


func _attach_baked_chunk(key: Vector3i, bake: Dictionary) -> void:
	var chunk := ChunkScript.new()
	_chunks[key] = chunk
	add_child.call_deferred(chunk)
	chunk.setup_from_bake(self, Vector2i(key.x, key.y), key.z, bake)
	chunk_loaded.emit(key)
