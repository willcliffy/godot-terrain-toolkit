extends ToolkitTestCase

const DemoTileset := preload("res://demos/wfc/wfc_demo_tileset.gd")


func test_deterministic_seed_reproducibility() -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()

	var t1 := WfcTerrain.new()
	t1.tileset = ts
	t1.map_size = Vector3i(8, 5, 8)
	t1.chunk_size = Vector3i(5, 5, 5)
	t1.chunk_overlap = 2
	t1.seed = 4242
	t1.auto_generate = false
	t1.generate_collision = false
	scene_root.add_child(t1)
	assert_true(t1.generate_sync(), "t1 solve succeeded")

	var t2 := WfcTerrain.new()
	t2.tileset = ts
	t2.map_size = Vector3i(8, 5, 8)
	t2.chunk_size = Vector3i(5, 5, 5)
	t2.chunk_overlap = 2
	t2.seed = 4242
	t2.auto_generate = false
	t2.generate_collision = false
	scene_root.add_child(t2)
	assert_true(t2.generate_sync(), "t2 solve succeeded")

	var mismatches := 0
	for x in 8:
		for y in 5:
			for z in 8:
				var p1 := t1.get_cell_prototype(Vector3i(x, y, z))
				var p2 := t2.get_cell_prototype(Vector3i(x, y, z))
				if p1 == null or p2 == null or p1.id != p2.id:
					mismatches += 1
	assert_eq(mismatches, 0, "identical seeds must produce identical cell collapses")

	# Different seed should produce a distinct layout
	var t3 := WfcTerrain.new()
	t3.tileset = ts
	t3.map_size = Vector3i(8, 5, 8)
	t3.chunk_size = Vector3i(5, 5, 5)
	t3.chunk_overlap = 2
	t3.seed = 9876
	t3.auto_generate = false
	t3.generate_collision = false
	scene_root.add_child(t3)
	assert_true(t3.generate_sync(), "t3 solve succeeded")

	var diffs := 0
	for x in 8:
		for y in 5:
			for z in 8:
				var p1 := t1.get_cell_prototype(Vector3i(x, y, z))
				var p3 := t3.get_cell_prototype(Vector3i(x, y, z))
				if p1 != null and p3 != null and p1.id != p3.id:
					diffs += 1
	assert_gt(float(diffs), 0.0, "distinct seeds should yield different maps")


func test_terrain_castle_adjacency_and_multichunk_consistency() -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()

	for test_seed in [1042, 2077, 777]:
		var terrain := WfcTerrain.new()
		terrain.tileset = ts
		terrain.map_size = Vector3i(10, 5, 10)
		terrain.chunk_size = Vector3i(6, 5, 6)
		terrain.chunk_overlap = 2
		terrain.seed = test_seed
		terrain.auto_generate = false
		terrain.generate_collision = true
		scene_root.add_child(terrain)

		var chunks_seen: Array[int] = []
		var completed_flag := [false]
		terrain.chunk_completed.connect(func(idx: int) -> void:
			chunks_seen.append(idx)
		)
		terrain.generation_completed.connect(func(ok: bool) -> void:
			completed_flag[0] = ok
		)

		var ok := terrain.generate_sync()
		assert_true(ok, "seed %d solved cleanly" % test_seed)
		assert_true(completed_flag[0], "generation_completed emitted true")
		assert_eq(chunks_seen.size(), 4, "4 overlapping chunks completed")
		assert_eq(terrain.validate_adjacency(), 0, "100%% 6-neighbor adjacency validity for seed %d" % test_seed)

		var stats := terrain.get_stats()
		assert_eq(int(stats.collapsed_cells), 10 * 5 * 10)
		assert_eq(int(stats.failed_cells), 0)

		# Verify boundary constraints: bottom layer never contains air/cliffs, top layer only empty-capped tiles
		for x in 10:
			for z in 10:
				var bot := terrain.get_cell_prototype(Vector3i(x, 0, z))
				assert_true(bot != null and bot.constrain_from != "bottom", "y=0 respects constrain_from=bottom")
				var top := terrain.get_cell_prototype(Vector3i(x, 4, z))
				assert_true(top != null and top.constrain_from != "top", "top layer respects constrain_from=top")
				assert_eq(top.pos_y, "air", "top layer capped with air socket")

		terrain.queue_free()


func test_boundary_constraints_top_and_bottom() -> void:
	var m_floor := WfcModule.new()
	m_floor.id = "floor"
	m_floor.allow_rotations = false
	m_floor.constrain_to = "bottom"
	m_floor.pos_x = "s"
	m_floor.neg_x = "s"
	m_floor.pos_z = "s"
	m_floor.neg_z = "s"
	m_floor.pos_y = "up"
	m_floor.neg_y = "any"

	var m_mid := WfcModule.new()
	m_mid.id = "mid"
	m_mid.allow_rotations = false
	m_mid.constrain_from = "top,bottom"
	m_mid.pos_x = "s"
	m_mid.neg_x = "s"
	m_mid.pos_z = "s"
	m_mid.neg_z = "s"
	m_mid.pos_y = "up"
	m_mid.neg_y = "up"

	var m_cap := WfcModule.new()
	m_cap.id = "cap"
	m_cap.allow_rotations = false
	m_cap.constrain_to = "top"
	m_cap.pos_x = "s"
	m_cap.neg_x = "s"
	m_cap.pos_z = "s"
	m_cap.neg_z = "s"
	m_cap.pos_y = "any"
	m_cap.neg_y = "up"

	var ts := WfcTileset.new()
	ts.modules = [m_floor, m_mid, m_cap]
	ts.rebuild_from_modules()

	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(3, 4, 3)
	terrain.chunk_size = Vector3i(3, 4, 3)
	terrain.chunk_overlap = 0
	terrain.seed = 7
	terrain.auto_generate = false
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	assert_true(terrain.generate_sync())
	assert_eq(terrain.validate_adjacency(), 0)
	for x in 3:
		for z in 3:
			assert_eq(terrain.get_cell_prototype(Vector3i(x, 0, z)).id, "floor")
			assert_eq(terrain.get_cell_prototype(Vector3i(x, 1, z)).id, "mid")
			assert_eq(terrain.get_cell_prototype(Vector3i(x, 2, z)).id, "mid")
			assert_eq(terrain.get_cell_prototype(Vector3i(x, 3, z)).id, "cap")


func test_contradiction_recovery_retry() -> void:
	# Construct a tileset with a high-weight dead-end branch ("trap") that cannot
	# span a 3-cell chain, plus a safe branch ("safe") that can always tile.
	# Ensure WFC recovers via bounded retry/reset without leaving broken cells.
	# Construct an arc-consistent 2x2 parity trap: every tile has valid neighbors
	# on all 4 sides, so initial AC-3 prunes nothing, yet choosing t_nw at (0,0,0)
	# forces t_ne at (1,0,0) and t_sw at (0,0,1) which cannot be jointly satisfied
	# at (1,0,1), requiring contradiction recovery/retry to find a valid tiling.
	var make_tile := func(pid: String, w: float, px: String, nx: String, pz: String, nz: String) -> WfcModule:
		var m := WfcModule.new()
		m.id = pid
		m.weight = w
		m.allow_rotations = false
		m.pos_x = px
		m.neg_x = nx
		m.pos_z = pz
		m.neg_z = nz
		m.pos_y = "s"
		m.neg_y = "s"
		return m

	var ts := WfcTileset.new()
	ts.modules = [
		make_tile.call("safe", 1.5, "s", "s", "s", "s"),
		make_tile.call("t_nw", 4.0, "a", "s", "b", "s"),
		make_tile.call("t_ne", 2.0, "s", "a", "c", "s"),
		make_tile.call("t_sw", 2.0, "d", "s", "s", "b"),
		make_tile.call("t_c", 1.0, "s", "s", "s", "c"),
		make_tile.call("t_d", 1.0, "s", "d", "s", "s"),
	]
	ts.rebuild_from_modules()

	var saw_retry := false
	for test_seed in [1, 2, 3, 4, 5, 6, 7, 8]:
		var terrain := WfcTerrain.new()
		terrain.tileset = ts
		terrain.map_size = Vector3i(2, 1, 2)
		terrain.chunk_size = Vector3i(2, 1, 2)
		terrain.chunk_overlap = 0
		terrain.seed = test_seed
		terrain.max_retries = 32
		terrain.auto_generate = false
		terrain.generate_collision = false
		scene_root.add_child(terrain)

		var ok := terrain.generate_sync()
		assert_true(ok, "solver must recover from trap contradictions via retry/reset (seed %d)" % test_seed)
		assert_eq(terrain.validate_adjacency(), 0, "recovered map must satisfy 100%% adjacency")
		var stats := terrain.get_stats()
		assert_eq(int(stats.failed_cells), 0)
		if int(stats.retries) > 0:
			saw_retry = true
		terrain.queue_free()

	assert_true(saw_retry, "at least one seed should trigger and recover from a contradiction retry")
