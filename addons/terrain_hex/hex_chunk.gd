@tool
class_name HexTerrainChunk
extends Node3D

## One streamed hex-terrain chunk: the ~7^chunk_level cells nearest a sublattice point.
##
## Owns its baked mesh (MeshInstance3D), playable-surface trimesh collision
## (StaticBody3D + ConcavePolygonShape3D, lod-0 only, excluding border skirts),
## legacy placed trees (MultiMeshInstance3D, lod-0 only), and multi-layer foliage /
## coarse-LOD impostor MultiMeshInstance3D children. Vertices are baked local to
## the chunk's world origin (axial_to_world of the center cell) for float precision
## far from the world center; this node carries that offset.

## This chunk's center cell (its sublattice point).
var center: Vector2i

## LOD level: 0 is the full-res, collidable ring (meshed on the cell grid and the
## only ring that caches levels + builds trimesh collision). Coarser rings (lod>0)
## are visual-only macro-hex meshes (optionally carrying coarse-LOD foliage impostors).
var lod := 0

## coord -> discrete level, for the cells this chunk owns. HexTerrain.level_at reads
## this so in-chunk lookups skip the noise sample; out-of-chunk cells fall back
## to recomputing the identical value from noise (seamless borders).
var levels_cache := {}

## Estimated resident size of this chunk's baked geometry and foliage, in bytes.
## HexTerrain's LRU cache sums these to enforce its budget.
var byte_size := 0

## Number of leading vertices in the chunk mesh belonging to playable top/step
## surfaces (before downward border skirts). Preserved across collision toggles.
var playable_vert_count := 0

var _mesh_instance: MeshInstance3D
var _body: StaticBody3D
var _collision: CollisionShape3D
var _trees: MultiMeshInstance3D
var _foliage_nodes: Dictionary = {} # int (layer_idx) -> MultiMeshInstance3D

var _mesh_bytes := 0
var _tree_bytes := 0
var _foliage_bytes := 0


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
	_apply_mesh_lod_settings(terrain)
	add_child(_mesh_instance)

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
	playable_vert_count = int(bake.get("playable_vert_count", verts.size()))
	var mesh := ArrayMesh.new()
	if not verts.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = bake["normals"]
		arrays[Mesh.ARRAY_COLOR] = bake["colors"]
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_mesh_instance.mesh = mesh
	_apply_mesh_lod_settings(terrain)

	if lod == 0 and terrain.generate_collision:
		_ensure_collision_nodes(terrain)
		_collision.shape = _build_playable_collision_shape_from_verts(verts)

	_measure(mesh)
	var transforms: Array[Transform3D] = bake["tree_transforms"]
	_apply_trees(terrain, transforms)
	var foliage_map: Dictionary = bake.get("foliage_transforms", {})
	_apply_foliage(terrain, foliage_map)


func _apply_mesh_lod_settings(terrain: Node3D) -> void:
	if _mesh_instance == null:
		return
	_mesh_instance.material_override = terrain.get_material_for_lod(lod)
	_mesh_instance.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if lod >= 1
		else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	)


func sync_material(terrain: Node3D) -> void:
	_apply_mesh_lod_settings(terrain)


func _build_playable_collision_shape_from_verts(verts: PackedVector3Array) -> ConcavePolygonShape3D:
	var shape := ConcavePolygonShape3D.new()
	var count := mini(playable_vert_count, verts.size())
	if count >= 3:
		if count == verts.size():
			shape.set_faces(verts)
		else:
			shape.set_faces(verts.slice(0, count))
	return shape


func _build_playable_collision_shape_from_mesh(mesh: ArrayMesh) -> ConcavePolygonShape3D:
	if mesh == null or mesh.get_surface_count() == 0:
		return ConcavePolygonShape3D.new()
	var arrays := mesh.surface_get_arrays(0)
	if arrays.is_empty() or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
		return ConcavePolygonShape3D.new()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	return _build_playable_collision_shape_from_verts(verts)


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
			_collision.shape = _build_playable_collision_shape_from_mesh(_mesh_instance.mesh as ArrayMesh)
	else:
		if _body != null:
			if _body.get_parent() == self:
				remove_child(_body)
			_body.queue_free()
			_body = null
		_collision = null
	if _mesh_instance != null and _mesh_instance.mesh != null:
		_measure(_mesh_instance.mesh as ArrayMesh)


## (Re)populate the level cache for this chunk's cells via HexTerrain.baked_level,
## so the cache reflects the noise AND any flatten zones.
func recache_levels(terrain: Node3D) -> void:
	if lod != 0:
		return
	levels_cache.clear()
	for coord in terrain.chunk_cells(center):
		var lh: Vector2 = terrain._eval_cell_level_and_height(coord)
		levels_cache[coord] = int(lh.x)


## Re-bake the mesh + collision from the (unchanged) level cache.
func rebake(terrain: Node3D) -> void:
	var origin: Vector2 = terrain.axial_to_world(center.x, center.y)
	var geom: Dictionary = terrain.bake_chunk_geometry(center, origin, lod)
	var mesh: ArrayMesh = geom["mesh"]
	playable_vert_count = int(geom["playable_vert_count"])
	_mesh_instance.mesh = mesh
	_apply_mesh_lod_settings(terrain)
	if lod == 0 and terrain.generate_collision:
		_ensure_collision_nodes(terrain)
		_collision.shape = _build_playable_collision_shape_from_mesh(mesh)
	elif _body != null:
		_body.queue_free()
		_body = null
		_collision = null
	_measure(mesh)
	rebuild_trees(terrain)
	rebuild_foliage(terrain)


## Estimate this chunk's resident byte size from the baked mesh, playable collision,
## trees, and multi-layer foliage.
func _measure(mesh: ArrayMesh) -> void:
	var vcount := 0
	if mesh != null and mesh.get_surface_count() > 0:
		vcount = mesh.surface_get_array_len(0)
	_mesh_bytes = vcount * 40
	if _collision != null:
		_mesh_bytes += mini(playable_vert_count, vcount) * 12
	byte_size = _mesh_bytes + _tree_bytes + _foliage_bytes


## (Re)build this chunk's legacy Trees multimesh (LOD 0 only).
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
	byte_size = _mesh_bytes + _tree_bytes + _foliage_bytes


## (Re)build this chunk's multi-layer foliage (LOD 0 meshes and coarse-LOD impostors).
func rebuild_foliage(terrain: Node3D) -> void:
	var foliage_map: Dictionary = terrain.foliage_transforms_for_chunk(center, lod)
	_apply_foliage(terrain, foliage_map)


func _apply_foliage(terrain: Node3D, foliage_map: Dictionary) -> void:
	var layers: Array = terrain.foliage_layers
	var keep_indices := {}
	var total_instances := 0

	for layer_idx_var in foliage_map:
		var layer_idx: int = int(layer_idx_var)
		if layer_idx < 0 or layer_idx >= layers.size():
			continue
		var layer = layers[layer_idx]
		if layer == null:
			continue
		var mesh_res: Mesh = layer.mesh_for_lod(lod)
		if mesh_res == null:
			continue
		var xforms: Array[Transform3D] = foliage_map[layer_idx_var]
		if xforms.is_empty():
			continue

		keep_indices[layer_idx] = true
		var mmi: MultiMeshInstance3D = _foliage_nodes.get(layer_idx)
		if mmi == null or not is_instance_valid(mmi):
			mmi = MultiMeshInstance3D.new()
			mmi.name = "FoliageLayer_%d" % layer_idx
			add_child(mmi)
			_foliage_nodes[layer_idx] = mmi
		mmi.cast_shadow = (
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			if layer.casts_shadow_for_lod(lod)
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh_res
		mm.instance_count = xforms.size()
		for i in xforms.size():
			mm.set_instance_transform(i, xforms[i])
		mmi.multimesh = mm
		total_instances += xforms.size()

	for existing_idx in _foliage_nodes.keys():
		if not keep_indices.has(existing_idx):
			var stale: MultiMeshInstance3D = _foliage_nodes[existing_idx]
			_foliage_nodes.erase(existing_idx)
			if stale != null and is_instance_valid(stale):
				stale.queue_free()

	_foliage_bytes = total_instances * 48
	byte_size = _mesh_bytes + _tree_bytes + _foliage_bytes


## Park (hidden, collision off) or revive this chunk.
func set_parked(parked: bool) -> void:
	visible = not parked
	if _collision != null:
		_collision.disabled = parked
