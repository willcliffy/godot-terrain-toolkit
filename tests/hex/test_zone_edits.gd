extends ToolkitTestCase

## Regression test for scoped zone edits (HexTerrain._apply_zone_edits):
## adding, moving, and removing HexFlattenZone3D / HexTreeSkipZone3D at runtime
## must rebake only the chunks each edit touches (old and new footprints),
## leaving distant control chunks untouched.

const ZONE_HEIGHT := 12.0
const POS_A := Vector2(30, 0)
const POS_B := Vector2(-40, 25)
const POS_FAR := Vector2(0, -75)


func _chunk_at(terrain: HexTerrain, p: Vector2) -> HexTerrainChunk:
	var center: Vector2i = terrain.chunk_of(terrain.world_to_axial(p.x, p.y))
	return terrain.get_chunk_node(Vector3i(center.x, center.y, 0)) as HexTerrainChunk


func _check_caches_fresh(terrain: HexTerrain, label: String) -> void:
	var stale := 0
	for key in terrain.get_active_chunk_keys():
		if key.z != 0:
			continue
		var chunk := terrain.get_chunk_node(key) as HexTerrainChunk
		for coord in chunk.levels_cache:
			if chunk.levels_cache[coord] != terrain.baked_level(coord):
				stale += 1
	assert_eq(stale, 0, "%s: stale level-cache entries (missed rebake)" % label)


func test_scoped_zone_edits_and_tree_skip() -> void:
	await wait_frames(1)

	var terrain := HexTerrain.new()
	terrain.load_radius = 80.0
	terrain.unload_radius = 140.0
	terrain.max_chunk_builds_per_frame = 100000
	terrain.lod_distances = PackedFloat32Array()
	terrain.tree_mesh = BoxMesh.new()
	var tn := FastNoiseLite.new()
	tn.seed = 99
	terrain.tree_noise = tn
	terrain.tree_density = 1.0
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	await wait_frames(1)

	var nat_a: float = terrain.surface_height(POS_A.x, POS_A.y)
	var nat_b: float = terrain.surface_height(POS_B.x, POS_B.y)
	var far_chunk := _chunk_at(terrain, POS_FAR)
	assert_true(far_chunk != null, "far control chunk not resident")
	if far_chunk == null:
		return
	var far_mesh_id: int = far_chunk.get_node("Mesh").mesh.get_instance_id()

	# Add a flatten zone at A.
	var zone := HexFlattenZone3D.new()
	zone.radius = 15.0
	zone.falloff = 8.0
	zone.height = ZONE_HEIGHT
	zone.snap_to_level = false
	zone.position = Vector3(POS_A.x, 0, POS_A.y)
	terrain.add_child(zone)
	await wait_frames(2)

	assert_near(terrain.surface_height(POS_A.x, POS_A.y), ZONE_HEIGHT, 0.5, "surface at A flattened")
	_check_caches_fresh(terrain, "after add")

	# Move the zone to B: B flattens AND A reverts.
	zone.position = Vector3(POS_B.x, 0, POS_B.y)
	await wait_frames(2)

	assert_near(terrain.surface_height(POS_B.x, POS_B.y), ZONE_HEIGHT, 0.5, "surface at B flattened")
	assert_near(terrain.surface_height(POS_A.x, POS_A.y), nat_a, 0.001, "surface at A reverted")
	_check_caches_fresh(terrain, "after move")

	# Remove the zone: B reverts too.
	terrain.remove_child(zone)
	zone.free()
	await wait_frames(2)

	assert_near(terrain.surface_height(POS_B.x, POS_B.y), nat_b, 0.001, "surface at B reverted")
	_check_caches_fresh(terrain, "after removal")

	# Far control chunk must not have been rebaked.
	assert_eq(far_chunk.get_node("Mesh").mesh.get_instance_id(), far_mesh_id, "far chunk rebaked unexpectedly")

	# Tree-skip zone: trees vanish under it, return when it moves away.
	var s_chunk := _chunk_at(terrain, POS_A)
	assert_true(s_chunk != null and s_chunk.get_node_or_null("Trees") != null, "control chunk has trees")
	var trees_before: int = s_chunk.get_node("Trees").multimesh.instance_count
	assert_gt(float(trees_before), 0.0, "control chunk has trees at density 1.0")

	var skip := HexTreeSkipZone3D.new()
	skip.radius = 30.0
	skip.position = Vector3(POS_A.x, 0, POS_A.y)
	terrain.add_child(skip)
	await wait_frames(2)

	var trees_node := s_chunk.get_node_or_null("Trees")
	var trees_during: int = trees_node.multimesh.instance_count if trees_node != null else 0
	assert_eq(trees_during, 0, "trees remain under skip zone")

	skip.position = Vector3(POS_FAR.x, 0, POS_FAR.y)
	await wait_frames(2)

	trees_node = s_chunk.get_node_or_null("Trees")
	var trees_after: int = trees_node.multimesh.instance_count if trees_node != null else 0
	assert_eq(trees_after, trees_before, "trees should return after skip zone moves away")
