extends ToolkitTestCase

## Integration test for HexRoadPath3D: a curved road across hilly terrain must
## flatten the surface to its graded profile, keep trees off the roadbed,
## generate a non-empty ribbon mesh, and update when edited.


func test_road_grading_tree_exclusion_and_edit() -> void:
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

	var road := HexRoadPath3D.new()
	var curve := Curve3D.new()
	curve.add_point(Vector3(-70, 5, 0))
	curve.add_point(Vector3(0, -3, 12))
	curve.add_point(Vector3(70, 16, 0))
	road.curve = curve
	road.road_width = 12.0
	road.falloff = 8.0
	terrain.add_child(road)
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	await wait_frames(2)

	assert_eq(road.weight_at(Vector2(0, 12)), 1.0, "weight_at on centerline should be 1.0")
	assert_eq(road.weight_at(Vector2(0, 500)), 0.0, "weight_at far from road should be 0.0")

	var worst := 0.0
	var moved := 0.0
	var samples := 24
	var length: float = road.curve.get_baked_length()
	for i in samples + 1:
		var lp: Vector3 = road.curve.sample_baked(length * float(i) / float(samples))
		var p := Vector2(lp.x, lp.z)
		var want: float = road.target_height_at(p)
		var got: float = terrain.surface_height(p.x, p.y)
		worst = maxf(worst, absf(got - want))
		var nat: float = terrain.sample_base_height(p)
		moved = maxf(moved, absf(nat - got))
	assert_lt(worst, 1.0, "surface does not track road profile (worst %f)" % worst)
	assert_gt(moved, 0.0, "road flattening had no effect on terrain")

	var trees := 0
	var intruders := 0
	for key in terrain.get_active_chunk_keys():
		if key.z != 0:
			continue
		var chunk := terrain.get_chunk_node(key) as HexTerrainChunk
		var origin: Vector2 = terrain.axial_to_world(key.x, key.y)
		for t in terrain.tree_transforms_for_chunk(chunk.center):
			trees += 1
			var w := Vector2(origin.x + t.origin.x, origin.y + t.origin.z)
			if road.distance_to_road(w) < road.road_width * 0.5:
				intruders += 1
	assert_gt(float(trees), 0.0, "no trees placed at density 1.0")
	assert_eq(intruders, 0, "trees intruded on the roadbed")

	var mi: MeshInstance3D = road.get_node_or_null("RoadMesh")
	assert_true(mi != null and mi.mesh != null and mi.mesh.get_surface_count() > 0, "road ribbon mesh missing")
	if mi != null and mi.mesh != null and mi.mesh.get_surface_count() > 0:
		assert_gt(float(mi.mesh.surface_get_array_len(0)), 0.0, "road ribbon mesh empty")

	road.curve.set_point_position(1, Vector3(0, 0, -15))
	await wait_frames(2)
	var p2 := Vector2(0, -15)
	assert_near(terrain.surface_height(p2.x, p2.y), road.target_height_at(p2), 1.0, "surface tracks edited curve")
