extends ToolkitBenchCase
## Terrain generation, streaming, flyover, and height-memo eviction benchmark.


func _make_terrain(single_lod: bool, chunk_level_val: int = 2) -> Dictionary:
	var terrain := HexTerrain.new()
	terrain.preview_in_editor = false
	terrain.chunk_level = chunk_level_val
	if single_lod:
		terrain.load_radius = 120.0
		terrain.unload_radius = 200.0
		terrain.max_chunk_builds_per_frame = 100000
		terrain.lod_distances = PackedFloat32Array()
	else:
		terrain.lod_distances = PackedFloat32Array([140.0, 320.0, 680.0])
		terrain.max_chunk_builds_per_frame = 4
	terrain.tree_mesh = BoxMesh.new()
	var tn := FastNoiseLite.new()
	tn.seed = 99
	terrain.tree_noise = tn
	terrain.tree_density = 0.3

	var road := HexRoadPath3D.new()
	var curve := Curve3D.new()
	curve.add_point(Vector3(-120.0, 0.0, 0.0))
	curve.add_point(Vector3(0.0, 0.0, 40.0))
	curve.add_point(Vector3(240.0, 0.0, 0.0))
	road.curve = curve
	terrain.add_child(road)

	var zone := HexFlattenZone3D.new()
	zone.radius = 15.0
	zone.position = Vector3(-30.0, 0.0, -40.0)
	terrain.add_child(zone)

	return {"terrain": terrain, "road": road, "zone": zone}


func bench_initial_build_and_queries() -> void:
	var setup := _make_terrain(true)
	var terrain: HexTerrain = setup["terrain"]
	var road: HexRoadPath3D = setup["road"]
	var zone: HexFlattenZone3D = setup["zone"]

	var t0 := Time.get_ticks_usec()
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	var init_ms := float(Time.get_ticks_usec() - t0) / 1000.0
	await wait_frames(1)

	t0 = Time.get_ticks_usec()
	terrain.smooth = false
	terrain.smooth = true
	var rebake_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	t0 = Time.get_ticks_usec()
	for _i in 1000:
		terrain.reconcile_now()
	var idle_reconciles_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	zone.position = Vector3(40.0, 0.0, 40.0)
	t0 = Time.get_ticks_usec()
	await wait_frames(1)
	var zone_move_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	road.curve.set_point_position(1, Vector3(0.0, 0.0, -20.0))
	t0 = Time.get_ticks_usec()
	await wait_frames(1)
	var road_edit_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	t0 = Time.get_ticks_usec()
	var acc := 0.0
	for _i in 20000:
		acc += terrain.surface_height(rng.randf_range(-100.0, 100.0), rng.randf_range(-100.0, 100.0))
	var query_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	record_samples("hex_initial_and_queries", [init_ms], {
		"chunks": terrain.active_chunk_count(),
		"init_ms": snappedf(init_ms, 0.01),
		"two_rebakes_ms": snappedf(rebake_ms, 0.01),
		"idle_1000_reconciles_ms": snappedf(idle_reconciles_ms, 0.01),
		"zone_move_frame_ms": snappedf(zone_move_ms, 0.01),
		"road_edit_frame_ms": snappedf(road_edit_ms, 0.01),
		"query_20k_ms": snappedf(query_ms, 0.01),
		"checksum": snappedf(acc, 0.001),
	})

	terrain.queue_free()
	await wait_frames(2)


func bench_flyover_streaming() -> void:
	var viewer := Node3D.new()
	viewer.position = Vector3(-40.0, 0.0, 0.0)
	scene_root.add_child(viewer)

	var setup := _make_terrain(false, 3)
	var terrain: HexTerrain = setup["terrain"]
	terrain.viewer = viewer
	scene_root.add_child(terrain)

	# Initial settle around start point so flyover isolates streaming frame cost.
	assert(await wait_until(func(): return terrain.is_stream_settled(), 30.0), "hex flyover initial settle")

	var frame_samples: Array[float] = []
	var t_wall0 := Time.get_ticks_usec()
	var last_usec := t_wall0
	for step in 70:
		viewer.position = Vector3(-40.0 + float(step) * 24.0, 0.0, sin(float(step) * 0.12) * 50.0)
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec

	var deadline := Time.get_ticks_msec() + 30000
	var settled_after := terrain.is_stream_settled()
	while not settled_after and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec
		settled_after = terrain.is_stream_settled()
	assert(settled_after, "hex flyover final settle")
	var total_wall_ms := float(Time.get_ticks_usec() - t_wall0) / 1000.0

	record_samples("hex_flyover_streaming", frame_samples, {
		"wall_ms": snappedf(total_wall_ms, 0.01),
		"final_chunks": terrain.active_chunk_count(),
	})

	terrain.queue_free()
	viewer.queue_free()
	await wait_frames(2)


func bench_memo_eviction_sweep() -> void:
	var setup := _make_terrain(true)
	var terrain: HexTerrain = setup["terrain"]
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	await wait_frames(1)

	# Sweep 22 batches x 4096 unique lattice points (90112 unique coords > _HEIGHT_MEMO_CAP = 65536).
	# Repeat a 512-cell hot subset inside each batch so eviction spikes also reveal lost hot hits.
	var batch_samples: Array[float] = []
	var acc := 0.0
	for b in 22:
		var t0 := Time.get_ticks_usec()
		var base := b * 4096
		for i in 4096:
			var idx := base + i
			var x := float((idx % 512) * 3) + 0.5
			var z := float((idx / 512) * 3) + 0.5
			acc += terrain.surface_height(x, z)
		for h in 512:
			acc += terrain.surface_height(float(h * 3) + 0.5, 0.5)
		batch_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	record_samples("hex_memo_eviction_sweep", batch_samples, {
		"batches": 22,
		"checksum": snappedf(acc, 0.001),
	})

	terrain.queue_free()
	await wait_frames(2)
