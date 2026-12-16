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
