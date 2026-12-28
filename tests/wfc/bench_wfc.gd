extends ToolkitBenchCase
## Headless benchmark for terrain_wfc solving speed and live_mode incremental frame cost.

const DemoTileset := preload("res://demos/wfc/wfc_demo_tileset.gd")


func _solve_seeds(map_sz: Vector3i, chunk_sz: Vector3i, seeds: Array[int], bench_name: String) -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()
	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = map_sz
	terrain.chunk_size = chunk_sz
	terrain.chunk_overlap = 2
	terrain.auto_generate = false
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	# Warmup
	terrain.seed = seeds[0]
	assert(terrain.generate_sync(), "%s warmup failed" % bench_name)

	var samples: Array[float] = []
	var retries_total := 0
	for s in seeds:
		terrain.seed = s
		var t0 := Time.get_ticks_usec()
		var ok := terrain.generate_sync()
		var dt_ms := float(Time.get_ticks_usec() - t0) / 1000.0
		assert(ok, "%s failed on seed %d" % [bench_name, s])
		assert(terrain.validate_adjacency() == 0, "%s adjacency violation on seed %d" % [bench_name, s])
		samples.append(dt_ms)
		var st := terrain.get_stats()
		retries_total += int(st.get("retries", 0))

	record_samples(bench_name, samples, {
		"map_size": "%dx%dx%d" % [map_sz.x, map_sz.y, map_sz.z],
		"retries": retries_total,
	})
	terrain.queue_free()
	await wait_frames(2)


func bench_solve_12x5x12() -> void:
	await _solve_seeds(Vector3i(12, 5, 12), Vector3i(6, 5, 6), [1042, 2077, 777, 31337, 9001], "wfc_solve_12x5x12")


func bench_solve_20x6x20() -> void:
	await _solve_seeds(Vector3i(20, 6, 20), Vector3i(7, 6, 7), [1042, 2077, 777], "wfc_solve_20x6x20")


func bench_live_mode() -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()
	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(20, 6, 20)
	terrain.chunk_size = Vector3i(7, 6, 7)
	terrain.chunk_overlap = 2
	terrain.seed = 1042
	terrain.auto_generate = false
	terrain.generate_collision = false
	terrain.live_mode = true
	terrain.steps_per_frame = 60
	terrain.show_uncollapsed_preview = true
	scene_root.add_child(terrain)

	var done := [false]
	var succeeded := [false]
	terrain.generation_completed.connect(func(ok: bool) -> void:
		done[0] = true
		succeeded[0] = ok
	)

	var frame_samples: Array[float] = []
	terrain.generate()
	var t_wall0 := Time.get_ticks_usec()
	var last_usec := t_wall0
	var deadline := Time.get_ticks_msec() + 30000
	while not done[0] and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec

	assert(done[0] and succeeded[0], "wfc bench_live_mode completed cleanly")
	var total_wall_ms := float(Time.get_ticks_usec() - t_wall0) / 1000.0

	var visual_root := terrain.get_node_or_null("_WfcGenerated")
	var visual_children := visual_root.get_child_count() if visual_root != null else 0

	record_samples("wfc_live_mode", frame_samples, {
		"wall_ms": snappedf(total_wall_ms, 0.01),
		"visual_children": visual_children,
		"validate_errors": terrain.validate_adjacency(),
	})
	terrain.queue_free()
	await wait_frames(2)


func _make_multi_mesh_scene(submesh_count: int = 4, mirrored: bool = true) -> PackedScene:
	var root := Node3D.new()
	root.name = "KitRoot"
	for i in submesh_count:
		var mi := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(1.0, 0.5 + float(i) * 0.2, 1.0)
		box.subdivide_width = 2
		box.subdivide_height = 2
		box.subdivide_depth = 2
		mi.mesh = box
		mi.position = Vector3(float(i) * 0.3, float(i) * 0.2, 0.0)
		if mirrored and (i % 2 == 1):
			mi.scale = Vector3(-1.0, 1.0, 1.0)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.2 * float(i), 0.5, 0.8)
		mi.material_override = mat
		root.add_child(mi)
		mi.owner = root
	var ps := PackedScene.new()
	ps.pack(root)
	root.free()
	return ps


func bench_adjacency_and_scene_extraction() -> void:
	var Extractor := preload("res://addons/terrain_wfc/wfc_scene_mesh_extractor.gd")
	var scenes: Array[PackedScene] = []
	for i in 12:
		scenes.append(_make_multi_mesh_scene(4, i % 2 == 0))

	# Benchmark pure scene mesh extraction across 12 multi-mesh mirrored scenes
	measure_callable("wfc_extract_12_scenes", func() -> void:
		for ps in scenes:
			var m := Extractor.extract_array_mesh(ps)
			assert(m != null and m.get_surface_count() == 4)
	, 1, 5)

	# Benchmark full adjacency building on the demo tileset
	var base_ts := DemoTileset.create_terrain_castle_tileset()
	var mods := base_ts.modules
	measure_callable("wfc_adjacency_build_demo", func() -> void:
		var built := WfcAdjacencyBuilder.build_from_modules(mods)
		assert(built.size() > 0)
	, 1, 5, {"modules": mods.size(), "prototypes": base_ts.prototypes.size()})


func bench_solve_pinned_and_capped() -> void:
	# 1. Pinned cells on full terrain+castle tileset (16x5x16)
	var ts := DemoTileset.create_terrain_castle_tileset()
	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(16, 5, 16)
	terrain.chunk_size = Vector3i(6, 5, 6)
	terrain.chunk_overlap = 2
	terrain.auto_generate = false
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	# Pin open air on upper layer and solid meadow foundation in the interior
	for x in range(4, 12):
		terrain.pin_cell(Vector3i(x, 4, 8), "air")
	for x in range(6, 10):
		terrain.pin_cell(Vector3i(x, 0, 8), "meadow_block")

	var seeds := [1042, 2077, 777, 31337, 9001]
	terrain.seed = seeds[0]
	assert(terrain.generate_sync(), "wfc_solve_pinned warmup failed")

	var samples: Array[float] = []
	var retries_total := 0
	for s in seeds:
		terrain.seed = s
		var t0 := Time.get_ticks_usec()
		var ok := terrain.generate_sync()
		samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		assert(ok, "wfc_solve_pinned failed on seed %d" % s)
		assert(terrain.validate_adjacency() == 0)
		retries_total += int(terrain.get_stats().get("retries", 0))

	record_samples("wfc_solve_16x5x16_pinned", samples, {
		"retries": retries_total,
	})
	terrain.queue_free()
	await wait_frames(2)

	# 2. Horizontal perimeter capping (cap_sides_with_empty = true) on a self-contained modular kit
	var m_air := WfcModule.new()
	m_air.id = "air"
	m_air.is_empty = true
	m_air.allow_rotations = false
	m_air.weight = 1.5
	m_air.pos_x = "air"
	m_air.neg_x = "air"
	m_air.pos_z = "air"
	m_air.neg_z = "air"
	m_air.pos_y = "air"
	m_air.neg_y = "air"

	var m_bridge := WfcModule.new()
	m_bridge.id = "bridge"
	m_bridge.mesh = BoxMesh.new()
	m_bridge.allow_rotations = true
	m_bridge.weight = 2.5
	m_bridge.pos_x = "wall"
	m_bridge.neg_x = "wall"
	m_bridge.pos_z = "air"
	m_bridge.neg_z = "air"
	m_bridge.pos_y = "air"
	m_bridge.neg_y = "air"

	var m_corner := WfcModule.new()
	m_corner.id = "corner"
	m_corner.mesh = BoxMesh.new()
	m_corner.allow_rotations = true
	m_corner.weight = 2.0
	m_corner.pos_x = "wall"
	m_corner.neg_x = "air"
	m_corner.pos_z = "wall"
	m_corner.neg_z = "air"
	m_corner.pos_y = "air"
	m_corner.neg_y = "air"

	var m_end := WfcModule.new()
	m_end.id = "endcap"
	m_end.mesh = BoxMesh.new()
	m_end.allow_rotations = true
	m_end.weight = 2.0
	m_end.pos_x = "air"
	m_end.neg_x = "wall"
	m_end.pos_z = "air"
	m_end.neg_z = "air"
	m_end.pos_y = "air"
	m_end.neg_y = "air"

	var cap_ts := WfcTileset.new()
	cap_ts.cell_size = Vector3(2.0, 2.0, 2.0)
	cap_ts.cap_top_with_empty = true
	cap_ts.cap_sides_with_empty = true
	cap_ts.modules = [m_air, m_bridge, m_corner, m_end]
	cap_ts.rebuild_from_modules()

	var cap_terrain := WfcTerrain.new()
	cap_terrain.tileset = cap_ts
	cap_terrain.map_size = Vector3i(16, 4, 16)
	cap_terrain.chunk_size = Vector3i(6, 4, 6)
	cap_terrain.chunk_overlap = 2
	cap_terrain.auto_generate = false
	cap_terrain.generate_collision = false
	scene_root.add_child(cap_terrain)

	cap_terrain.seed = seeds[0]
	assert(cap_terrain.generate_sync(), "wfc_solve_capped warmup failed")

	var cap_samples: Array[float] = []
	for s in seeds:
		cap_terrain.seed = s
		var t0 := Time.get_ticks_usec()
		var ok := cap_terrain.generate_sync()
		cap_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		assert(ok, "wfc_solve_capped failed on seed %d" % s)
		assert(cap_terrain.validate_adjacency() == 0)

	record_samples("wfc_solve_16x4x16_cap_sides", cap_samples)
	cap_terrain.queue_free()
	await wait_frames(2)


func bench_collision_sync_vs_budgeted() -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()

	# 1. Sync solve + sync collision cooking (collision_chunks_per_frame = 0)
	var t_sync := WfcTerrain.new()
	t_sync.tileset = ts
	t_sync.map_size = Vector3i(20, 6, 20)
	t_sync.chunk_size = Vector3i(7, 6, 7)
	t_sync.chunk_overlap = 2
	t_sync.seed = 1042
	t_sync.auto_generate = false
	t_sync.generate_collision = true
	t_sync.collision_chunks_per_frame = 0
	scene_root.add_child(t_sync)

	var t0 := Time.get_ticks_usec()
	assert(t_sync.generate_sync(), "wfc sync collision failed")
	var sync_total_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	# Isolate pure collision cook time on already-solved map
	var cook_samples: Array[float] = []
	for _i in 3:
		t0 = Time.get_ticks_usec()
		t_sync._build_collision_bodies()
		cook_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	record_samples("wfc_collision_sync_cook_20x6x20", cook_samples, {
		"full_gen_with_col_ms": snappedf(sync_total_ms, 0.01),
	})
	t_sync.queue_free()
	await wait_frames(2)

	# 2. Budgeted collision cooking (2 chunks/frame)
	var t_bud := WfcTerrain.new()
	t_bud.tileset = ts
	t_bud.map_size = Vector3i(20, 6, 20)
	t_bud.chunk_size = Vector3i(7, 6, 7)
	t_bud.chunk_overlap = 2
	t_bud.seed = 1042
	t_bud.auto_generate = false
	t_bud.use_worker_thread = false
	t_bud.generate_collision = true
	t_bud.collision_chunks_per_frame = 2
	scene_root.add_child(t_bud)

	var col_done := [false]
	t_bud.collision_completed.connect(func() -> void:
		col_done[0] = true
	)
	t_bud.generate(false)
	var frame_samples: Array[float] = []
	var t_wall0 := Time.get_ticks_usec()
	var last_usec := t_wall0
	var deadline := Time.get_ticks_msec() + 15000
	while not col_done[0] and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec
	assert(col_done[0], "budgeted collision completed")

	record_samples("wfc_collision_budget2_frames", frame_samples, {
		"wall_ms": snappedf(float(Time.get_ticks_usec() - t_wall0) / 1000.0, 0.01),
	})
	t_bud.queue_free()
	await wait_frames(2)


func bench_multiword_and_mesh_inference() -> void:
	# 1. Multi-word (>60 prototypes, use_u60 = false) solver benchmark (76 prototypes)
	var mods: Array[WfcModule] = []
	var m_air := WfcModule.new()
	m_air.id = "air"
	m_air.is_empty = true
	m_air.allow_rotations = false
	m_air.weight = 2.0
	m_air.pos_x = "open"; m_air.neg_x = "open"
	m_air.pos_z = "open"; m_air.neg_z = "open"
	m_air.pos_y = "open"; m_air.neg_y = "open"
	mods.append(m_air)

	# 19 rotated modules * 4 rotations = 76 + 1 air = 77 prototypes (> 60 -> 3 words)
	for i in 19:
		var m := WfcModule.new()
		m.id = "block_%d" % i
		m.mesh = BoxMesh.new()
		m.allow_rotations = true
		m.weight = 1.0 + float(i % 4) * 0.4
		var side_a := "open" if (i % 3 != 0) else "wall_%d" % (i % 4)
		var side_b := "open" if (i % 2 == 0) else "wall_%d" % (i % 4)
		m.pos_x = side_a
		m.neg_x = side_b
		m.pos_z = "open"
		m.neg_z = side_a
		m.pos_y = "open"
		m.neg_y = "open"
		mods.append(m)

	var ts_mw := WfcTileset.new()
	ts_mw.cell_size = Vector3(2.0, 2.0, 2.0)
	ts_mw.modules = mods
	ts_mw.rebuild_from_modules()
	assert(ts_mw.prototypes.size() > 60, "multiword tileset must exceed 60 prototypes")

	var terrain_mw := WfcTerrain.new()
	terrain_mw.tileset = ts_mw
	terrain_mw.map_size = Vector3i(12, 4, 12)
	terrain_mw.chunk_size = Vector3i(6, 4, 6)
	terrain_mw.chunk_overlap = 2
	terrain_mw.auto_generate = false
	terrain_mw.generate_collision = false
	scene_root.add_child(terrain_mw)

	var mw_seeds: Array[int] = [1042, 2077, 777]
	terrain_mw.seed = mw_seeds[0]
	assert(terrain_mw.generate_sync(), "multiword warmup failed")
	var mw_samples: Array[float] = []
	for s in mw_seeds:
		terrain_mw.seed = s
		var t0 := Time.get_ticks_usec()
		var ok := terrain_mw.generate_sync()
		mw_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		assert(ok and terrain_mw.validate_adjacency() == 0)
	record_samples("wfc_solve_multiword_77p_12x4x12", mw_samples, {
		"prototypes": ts_mw.prototypes.size(),
	})
	terrain_mw.queue_free()
	await wait_frames(2)

	# 2. Automatic mesh-boundary socket inference benchmark (16 subdivided meshes)
	var infer_mods: Array[WfcModule] = []
	for i in 16:
		var m := WfcModule.new()
		m.id = "mesh_mod_%d" % i
		var box := BoxMesh.new()
		box.size = Vector3(2.0, 2.0 if (i % 2 == 0) else 1.0, 2.0)
		box.subdivide_width = 3
		box.subdivide_height = 3
		box.subdivide_depth = 3
		m.mesh = box
		infer_mods.append(m)

	measure_callable("wfc_infer_mesh_sigs_16m", func() -> void:
		var tags := WfcAdjacencyBuilder.infer_face_signatures_from_meshes(infer_mods, Vector3(2.0, 2.0, 2.0), 0.01)
		assert(tags.size() == 16)
	, 1, 5)


func bench_solve_vs_visuals_and_validate() -> void:
	const WfcMapScript := preload("res://addons/terrain_wfc/wfc_map.gd")
	var ts := DemoTileset.create_terrain_castle_tileset()

	# 1. Pure WfcMap.solve_all() isolated from visuals/collision
	var solve_samples: Array[float] = []
	for s in [1042, 2077, 777]:
		var m = WfcMapScript.new(ts, Vector3i(20, 6, 20), Vector3i(7, 6, 7), 2, s, 16, 6, {})
		var t0 := Time.get_ticks_usec()
		var ok: bool = m.solve_all()
		solve_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		assert(ok)
	record_samples("wfc_map_solve_only_20x6x20", solve_samples)

	# 2. Isolated _build_batched_visuals() and validate_adjacency()
	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(20, 6, 20)
	terrain.chunk_size = Vector3i(7, 6, 7)
	terrain.chunk_overlap = 2
	terrain.seed = 1042
	terrain.auto_generate = false
	terrain.generate_collision = false
	scene_root.add_child(terrain)
	assert(terrain.generate_sync(), "wfc visuals setup failed")

	measure_callable("wfc_build_visuals_20x6x20", func() -> void:
		if terrain._visual_root != null and is_instance_valid(terrain._visual_root):
			terrain.remove_child(terrain._visual_root)
			terrain._visual_root.free()
			terrain._visual_root = null
		terrain._build_batched_visuals()
	, 1, 5)

	measure_callable("wfc_validate_adj_20x6x20", func() -> void:
		assert(terrain.validate_adjacency() == 0)
	, 1, 5)

	terrain.queue_free()
	await wait_frames(2)
