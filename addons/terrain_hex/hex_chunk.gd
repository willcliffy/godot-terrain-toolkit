@tool
class_name HexTerrainChunk
extends Node3D

## One streamed hex-terrain chunk: the ~7^chunk_level cells nearest a sublattice point.
##
## Owns its baked mesh (MeshInstance3D), trimesh collision (StaticBody3D +
## ConcavePolygonShape3D), and placed trees (a MultiMeshInstance3D, lod-0 only),
## but no generation/placement math — it reads geometry and tree transforms back
## from its parent HexTerrain so elevation stays a single pure function. Vertices
## are baked local to the chunk's world origin (axial_to_world of the center cell)
## for float precision far from the world center; this node carries that offset.

## This chunk's center cell (its sublattice point).
var center: Vector2i

## LOD level: 0 is the full-res, collidable ring (meshed on the cell grid and the
## only ring that caches levels + builds trimesh collision). Coarser rings (lod>0)
## are visual-only macro-hex meshes — no collision, no level cache.
var lod := 0

## coord -> discrete level, for the cells this chunk owns. HexTerrain.level_at reads
## this so in-chunk lookups skip the noise sample; out-of-chunk cells fall back
## to recomputing the identical value from noise (seamless borders).
var levels_cache := {}

## Estimated resident size of this chunk's baked geometry, in bytes. Set by rebake
## from the mesh vertex count; HexTerrain's LRU cache sums these to enforce its budget.
## An estimate (per-vertex pos+normal+color, plus trimesh face positions at lod 0),
## not exact GPU residency — but monotonic, which is all the budget needs.
var byte_size := 0

var _mesh_instance: MeshInstance3D
var _body: StaticBody3D
var _collision: CollisionShape3D
var _trees: MultiMeshInstance3D

## byte_size's split between baked mesh/collision and placed trees, tracked
## separately so rebuild_trees can update byte_size on its own (e.g. a
## tree-only rebuild triggered by a HexTreeSkipZone3D edit) without re-measuring
## the mesh.
var _mesh_bytes := 0
var _tree_bytes := 0


## Cache levels, build child nodes, and bake mesh + collision. HexTerrain must
## have already registered this chunk in its table so level_at hits the cache
## for this chunk's own cells during the bake.
func setup(terrain: Node3D, center_cell: Vector2i, lod_level: int = 0) -> void:
	center = center_cell
	lod = lod_level
	name = "Chunk_%d_%d_L%d" % [center.x, center.y, lod]
	var origin: Vector2 = terrain.axial_to_world(center.x, center.y)
	# Coarse rings sink by lod_y_sink per level so a coarse top that coincides
	# exactly with the fine top under it (band overlap) can't z-fight.
	position = Vector3(origin.x, -terrain.lod_y_sink * lod, origin.y)

	recache_levels(terrain)

	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "Mesh"
	add_child(_mesh_instance)

	# Coarse rings are visual only — gameplay queries hit the full-res surface
	# function, not the meshes, so distant LODs skip trimesh collision entirely.
	if lod == 0 and terrain.generate_collision:
		_ensure_collision_nodes(terrain)

	rebake(terrain)


## Populate this chunk directly from a pre-baked worker payload on the main thread.
func setup_from_bake(terrain: Node3D, center_cell: Vector2i, lod_level: int, bake: Dictionary) -> void:
	center = center_cell
	lod = lod_level
	name = "Chunk_%d_%d_L%d" % [center.x, center.y, lod]
	var origin: Vector2 = terrain.axial_to_world(center.x, center.y)
	position = Vector3(origin.x, -terrain.lod_y_sink * lod, origin.y)

	if lod == 0:
		levels_cache = bake["levels_cache"]

	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "Mesh"
	add_child(_mesh_instance)

	var verts: PackedVector3Array = bake["verts"]
	var mesh := ArrayMesh.new()
	if not verts.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = bake["normals"]
		arrays[Mesh.ARRAY_COLOR] = bake["colors"]
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_mesh_instance.mesh = mesh
	_mesh_instance.material_override = terrain.get_material()

	if lod == 0 and terrain.generate_collision:
		_ensure_collision_nodes(terrain)
		var shape := ConcavePolygonShape3D.new()
		if not verts.is_empty():
			shape.set_faces(verts)
		_collision.shape = shape

	_measure(mesh)
	var transforms: Array[Transform3D] = bake["tree_transforms"]
	_apply_trees(terrain, transforms)


func _ensure_collision_nodes(terrain: Node3D) -> void:
	if _body == null:
		_body = StaticBody3D.new()
		_body.name = "Body"
		add_child(_body)
	_body.collision_layer = terrain.collision_layer
	_body.collision_mask = terrain.collision_mask
	if _collision == null:
		_collision = CollisionShape3D.new()
		_collision.name = "Collision"
		_body.add_child(_collision)
	_collision.disabled = not visible


func sync_collision(terrain: Node3D) -> void:
	if lod != 0:
		return
	if terrain.generate_collision:
		_ensure_collision_nodes(terrain)
		if _collision.shape == null and _mesh_instance != null and _mesh_instance.mesh != null:
			_collision.shape = (_mesh_instance.mesh as ArrayMesh).create_trimesh_shape()
	else:
		if _body != null:
			_body.queue_free()
			_body = null
		_collision = null
	if _mesh_instance != null and _mesh_instance.mesh != null:
		_measure(_mesh_instance.mesh as ArrayMesh)


## (Re)populate the level cache for this chunk's cells via HexTerrain.baked_level,
## so the cache reflects the noise AND any flatten zones. Called on first build and
## again when a zone edit invalidates this chunk (HexTerrain._apply_zone_edits).
func recache_levels(terrain: Node3D) -> void:
	# Only lod-0 caches levels (HexTerrain.level_at reads the lod-0 ring); coarser
	# rings sample noise directly when meshing, so there is nothing to cache.
	if lod != 0:
		return
	levels_cache.clear()
	for coord in terrain.chunk_cells(center):
		levels_cache[coord] = terrain.baked_level(coord)


## Re-bake the mesh + collision from the (unchanged) level cache. Used on first
## build and on the smooth/stepped toggle (geometry depends on `smooth`, the
## level cache does not). Reuses the mesh/collision nodes so a re-bake never
## leaves a transient frame with stale or doubled collision.
func rebake(terrain: Node3D) -> void:
	var origin: Vector2 = terrain.axial_to_world(center.x, center.y)
	var mesh: ArrayMesh = terrain.bake_chunk_mesh(center, origin, lod)
	_mesh_instance.mesh = mesh
	_mesh_instance.material_override = terrain.get_material()
	if lod == 0 and terrain.generate_collision:
		_ensure_collision_nodes(terrain)
		_collision.shape = mesh.create_trimesh_shape()
	elif _body != null:
		_body.queue_free()
		_body = null
		_collision = null
	_measure(mesh)
	rebuild_trees(terrain)


## Estimate this chunk's resident byte size from the baked mesh. Non-indexed,
## flat-shaded: each vertex carries position (12) + normal (12) + color (16) = 40 B.
## The lod-0 trimesh shape adds ~12 B/vertex (face positions); coarse rings have no
## collision. Recomputed on every bake so the LRU total stays in sync.
func _measure(mesh: ArrayMesh) -> void:
	var vcount := 0
	if mesh.get_surface_count() > 0:
		vcount = mesh.surface_get_array_len(0)
	_mesh_bytes = vcount * 40
	if _collision != null:
		_mesh_bytes += vcount * 12
	byte_size = _mesh_bytes + _tree_bytes


## (Re)build this chunk's Trees multimesh from HexTerrain.tree_transforms_for_chunk.
## lod>0 chunks are visual-only macro approximations (like their skipped
## collision), so they never carry trees. Frees the Trees node when placement
## comes back empty (no mesh/noise set, or nothing eligible this rebuild).
## Callable standalone (a HexTreeSkipZone3D edit only needs this, not a full
## rebake) as well as from rebake.
func rebuild_trees(terrain: Node3D) -> void:
	if lod != 0:
		return
	var transforms: Array[Transform3D] = terrain.tree_transforms_for_chunk(center)
	_apply_trees(terrain, transforms)


func _apply_trees(terrain: Node3D, transforms: Array[Transform3D]) -> void:
	if lod != 0:
		return
	if transforms.is_empty() or terrain.tree_mesh == null:
		if _trees != null:
			_trees.queue_free()
			_trees = null
	else:
		if _trees == null:
			_trees = MultiMeshInstance3D.new()
			_trees.name = "Trees"
			add_child(_trees)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = terrain.tree_mesh
		mm.instance_count = transforms.size()
		for i in transforms.size():
			mm.set_instance_transform(i, transforms[i])
		_trees.multimesh = mm
	_tree_bytes = transforms.size() * 48
	byte_size = _mesh_bytes + _tree_bytes


## Park (hidden, collision off) or revive this chunk. Parking keeps the baked mesh,
## trimesh, and trees alive but inert so HexTerrain can revive it in a frame instead
## of regenerating it; reviving just makes it active again. Trees hide/show for free —
## the Trees node is a child, and Node3D visibility propagates to children — and
## when a parked chunk is finally evicted (HexTerrain._enforce_cache_budget), queue_free
## takes the Trees child with it, unloading its trees along with the mesh.
func set_parked(parked: bool) -> void:
	visible = not parked
	if _collision != null:
		_collision.disabled = parked
