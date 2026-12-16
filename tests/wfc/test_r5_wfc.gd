extends ToolkitTestCase
## Regression tests for R5: non-mutating mesh inference, WfcTileset.adjacency_mode,
## bake_inferred_tags_to_modules, max_map_retries, and live_mode MultiMesh batching.

const DemoTileset := preload("res://demos/wfc/wfc_demo_tileset.gd")


func _make_sample_modules() -> Array[WfcModule]:
	var mat := StandardMaterial3D.new()
	var air := WfcModule.new()
	air.id = "air"
	air.is_empty = true
	air.allow_rotations = false
	air.pos_x = "keep_air"
	air.neg_y = "keep_air_y"

	var earth := WfcModule.new()
	earth.id = "earth"
	earth.mesh = DemoTileset._mesh_earth_fill(mat)
	earth.allow_rotations = false
	earth.pos_x = "keep_earth_x"
	earth.pos_y = "keep_earth_y"

	var cliff := WfcModule.new()
	cliff.id = "cliff"
	cliff.mesh = DemoTileset._mesh_cliff_straight(mat)
	cliff.allow_rotations = true
	cliff.neg_z = "keep_cliff_nz"

	return [air, earth, cliff]


func test_non_mutating_mesh_inference_and_bake_helper() -> void:
	var mods := _make_sample_modules()
	var ts := WfcTileset.new()
	ts.cell_size = Vector3(2.0, 2.0, 2.0)
	ts.modules = mods

	ts.rebuild_from_modules(true, 0.02)
	assert_gt(float(ts.prototypes.size()), 0.0, "rebuild_from_modules(true) compiled prototypes")
	assert_eq(mods[0].pos_x, "keep_air", "module pos_x preserved")
	assert_eq(mods[0].neg_y, "keep_air_y", "module neg_y preserved")
	assert_eq(mods[1].pos_x, "keep_earth_x", "earth pos_x preserved")
	assert_eq(mods[1].pos_y, "keep_earth_y", "earth pos_y preserved")
	assert_eq(mods[2].neg_z, "keep_cliff_nz", "cliff neg_z preserved")

	var cliff_r0: WfcPrototype = null
	for p in ts.prototypes:
		if p.id == "cliff_r0":
			cliff_r0 = p
			break
	assert_ne(cliff_r0, null, "cliff_r0 prototype built")
	if cliff_r0 != null:
		assert_true("earth" in cliff_r0.valid_neighbors[WfcAdjacencyBuilder.DIR_NEG_Z], "inferred cliff back neighbors earth")

	# Test Inspector enum adjacency_mode = 1 ("Infer From Meshes") without mutating modules.
	var ts_mode := WfcTileset.new()
	ts_mode.cell_size = Vector3(2.0, 2.0, 2.0)
	ts_mode.modules = mods
	ts_mode.adjacency_mode = 1
	ts_mode.inference_tolerance = 0.02
	ts_mode.rebuild_from_modules()
	assert_eq(ts_mode.prototypes.size(), ts.prototypes.size(), "adjacency_mode=1 matches explicit rebuild")
	assert_eq(mods[1].pos_x, "keep_earth_x", "adjacency_mode=1 does not mutate modules")

	# Explicit opt-in bake helper should write inferred tags back onto modules.
	WfcAdjacencyBuilder.bake_inferred_tags_to_modules(mods, Vector3(2.0, 2.0, 2.0), 0.02)
	assert_eq(mods[0].pos_x, "mesh_empty", "bake_inferred_tags_to_modules updates air module")
	assert_ne(mods[1].pos_x, "keep_earth_x", "bake_inferred_tags_to_modules updates earth module")


func test_live_mode_multimesh_batching_and_max_map_retries() -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()
	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(8, 5, 8)
	terrain.chunk_size = Vector3i(5, 5, 5)
	terrain.chunk_overlap = 2
	terrain.seed = 1042
	terrain.max_map_retries = 11
	terrain.auto_generate = false
	terrain.generate_collision = false
	terrain.live_mode = true
	terrain.steps_per_frame = 24
	terrain.show_uncollapsed_preview = true
	scene_root.add_child(terrain)

	var done := [false]
	var ok := [false]
	terrain.generation_completed.connect(func(success: bool) -> void:
		done[0] = true
		ok[0] = success
	)
	terrain.generate()
	assert_ne(terrain._map, null, "map initialized")
	if terrain._map != null:
		assert_eq(terrain._map._max_map_retries, 11, "max_map_retries propagated to WfcMap")

	assert_true(await wait_until(func(): return done[0], 20.0), "live_mode finished")
	assert_true(ok[0], "live_mode succeeded cleanly")
	assert_eq(terrain.validate_adjacency(), 0, "live_mode adjacency 100% valid")

	var vis_root := terrain.get_node_or_null("_WfcGenerated")
	assert_ne(vis_root, null, "_WfcGenerated exists after live_mode")
	if vis_root != null:
		var unique_meshes := {}
		for p in ts.prototypes:
			if p != null and not p.is_empty and p.scene == null and p.mesh != null:
				unique_meshes[p.mesh] = true

		var loose_mesh_nodes := 0
		var batch_nodes := 0
		for child in vis_root.get_children():
			if child is MeshInstance3D:
				loose_mesh_nodes += 1
			elif child is MultiMeshInstance3D:
				batch_nodes += 1
		assert_eq(loose_mesh_nodes, 0, "live_mode creates 0 per-cell MeshInstance3D nodes")
		assert_gt(float(batch_nodes), 0.0, "live_mode uses MultiMeshInstance3D batches")
		assert_true(batch_nodes <= unique_meshes.size(), "live_mode child count <= unique meshes (%d <= %d)" % [batch_nodes, unique_meshes.size()])
