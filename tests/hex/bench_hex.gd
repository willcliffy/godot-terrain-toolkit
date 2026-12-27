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


func _make_rich_terrain(single_lod: bool, chunk_level_val: int = 3) -> HexTerrain:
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

	var biome := HexBiomeProfile.new()
	biome.water_enabled = true
	biome.sea_level = -1.5
	biome.shore_width = 2.0
	biome.ridge_weight = 0.35
	biome.frontier_start_radius = 260.0
	biome.frontier_end_radius = 480.0
	biome.frontier_bias_strength = 0.65
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
	grad.colors = PackedColorArray([Color(0.12, 0.32, 0.14), Color(0.32, 0.52, 0.22), Color(0.75, 0.72, 0.64)])
	biome.color_gradient = grad
	var reg_noise := FastNoiseLite.new()
	reg_noise.seed = 314
	reg_noise.frequency = 0.008
	biome.region_noise = reg_noise
	biome.region_tint_strength = 0.35
	terrain.biome_profile = biome

	var tn := FastNoiseLite.new()
	tn.seed = 99
	terrain.tree_noise = tn

	# 3 foliage layers: trees (with LOD 1-2 impostors), normal-aligned rocks, radial-fade grass
	var layer_trees := HexFoliageLayer.new()
	layer_trees.mesh = BoxMesh.new()
	layer_trees.impostor_mesh = QuadMesh.new()
	layer_trees.density = 0.35
	layer_trees.min_height = -0.5
	layer_trees.max_height = 18.0
	layer_trees.max_slope_deg = 38.0
	layer_trees.max_lod = 2
	layer_trees.impostor_density_scale = 1.5
	layer_trees.impostor_samples_per_cell = 3
	layer_trees.seed_offset = 11

	var layer_rocks := HexFoliageLayer.new()
	layer_rocks.mesh = BoxMesh.new()
	layer_rocks.density = 0.2
	layer_rocks.max_slope_deg = 60.0
	layer_rocks.align_to_normal = true
	layer_rocks.seed_offset = 29

	var layer_grass := HexFoliageLayer.new()
	layer_grass.mesh = QuadMesh.new()
	layer_grass.density = 0.5
	layer_grass.min_height = 0.0
	layer_grass.max_slope_deg = 30.0
	layer_grass.radial_fade_start_radius = 80.0
	layer_grass.radial_fade_end_radius = 220.0
	layer_grass.seed_offset = 53

	var layers: Array[HexFoliageLayer] = [layer_trees, layer_rocks, layer_grass]
	terrain.foliage_layers = layers

	# 12 rotated flatten zones
	for i in 12:
		var fz := HexFlattenZone3D.new()
		fz.shape = HexZone3D.Shape.RECT if (i % 2 == 0) else HexZone3D.Shape.CIRCLE
		fz.radius = 16.0
		fz.extents = Vector2(18.0, 10.0)
		fz.yaw_degrees = float(i * 27)
		fz.falloff = 12.0
		fz.min_height = -1.0
		fz.max_height = 12.0
		fz.clear_foliage = (i % 3 != 0)
		var ang := float(i) * TAU / 12.0
		fz.position = Vector3(cos(ang) * 90.0 + float(i * 25), 0.0, sin(ang) * 90.0)
		terrain.add_child(fz)

	# 3 graded roads
	for r_idx in 3:
		var road := HexRoadPath3D.new()
		road.generate_mesh = (r_idx == 0)
		road.road_width = 7.0
		road.falloff = 10.0
		road.min_height = -0.5
		var curve := Curve3D.new()
		var z_off := float(r_idx - 1) * 70.0
		curve.add_point(Vector3(-140.0, 0.0, z_off))
		curve.add_point(Vector3(40.0, 0.0, z_off + 35.0))
		curve.add_point(Vector3(320.0, 0.0, z_off - 20.0))
		road.curve = curve
		terrain.add_child(road)

	# 8 rotated tree-skip zones
	for i in 8:
		var tz := HexTreeSkipZone3D.new()
		tz.shape = HexZone3D.Shape.RECT
		tz.extents = Vector2(12.0, 8.0)
		tz.yaw_degrees = float(i * 35)
		tz.position = Vector3(float(i * 40) - 80.0, 0.0, float((i % 3) - 1) * 45.0)
		terrain.add_child(tz)

	return terrain


func bench_biome_foliage_and_zones_sync() -> void:
	var terrain := _make_rich_terrain(true, 2)
	var t0 := Time.get_ticks_usec()
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	var init_ms := float(Time.get_ticks_usec() - t0) / 1000.0
	await wait_frames(1)

	# Measure 20k surface_height and 20k surface_normal queries
	var rng := RandomNumberGenerator.new()
	rng.seed = 123
	t0 = Time.get_ticks_usec()
	var h_acc := 0.0
	for _i in 20000:
		h_acc += terrain.surface_height(rng.randf_range(-100.0, 100.0), rng.randf_range(-100.0, 100.0))
	var height_20k_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	rng.seed = 123
	t0 = Time.get_ticks_usec()
	var n_acc := 0.0
	for _i in 20000:
		n_acc += terrain.surface_normal(rng.randf_range(-100.0, 100.0), rng.randf_range(-100.0, 100.0)).y
	var normal_20k_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	# Measure foliage_transforms_for_chunk across 20 chunks
	var centers: Array[Vector2i] = []
	for key: Vector3i in terrain._chunks:
		if key.z == 0:
			centers.append(Vector2i(key.x, key.y))
			if centers.size() >= 20:
				break
	t0 = Time.get_ticks_usec()
	var inst_count := 0
	for c in centers:
		var fm := terrain.foliage_transforms_for_chunk(c, 0)
		for arr: Array in fm.values():
			inst_count += arr.size()
	var foliage_20chunks_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	record_samples("hex_rich_sync_init", [init_ms], {
		"chunks": terrain.active_chunk_count(),
		"height_20k_ms": snappedf(height_20k_ms, 0.01),
		"normal_20k_ms": snappedf(normal_20k_ms, 0.01),
		"foliage_20chunks_ms": snappedf(foliage_20chunks_ms, 0.01),
		"foliage_instances": inst_count,
		"checksum": snappedf(h_acc + n_acc, 0.01),
	})

	terrain.queue_free()
	await wait_frames(2)


func bench_biome_foliage_async_flyover() -> void:
	var viewer := Node3D.new()
	viewer.position = Vector3(-40.0, 0.0, 0.0)
	scene_root.add_child(viewer)

	var terrain := _make_rich_terrain(false, 3)
	terrain.viewer = viewer
	scene_root.add_child(terrain)

	assert(await wait_until(func(): return terrain.is_stream_settled(), 30.0), "rich hex flyover initial settle")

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
	while not terrain.is_stream_settled() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec
	assert(terrain.is_stream_settled(), "rich hex flyover final settle")
	var total_wall_ms := float(Time.get_ticks_usec() - t_wall0) / 1000.0

	record_samples("hex_rich_async_flyover", frame_samples, {
		"wall_ms": snappedf(total_wall_ms, 0.01),
		"chunks": terrain.active_chunk_count(),
	})

	terrain.queue_free()
	viewer.queue_free()
	await wait_frames(2)


func bench_worker_single_chunk_micro() -> void:
	var BakeWorker := preload("res://addons/terrain_hex/hex_bake_worker.gd")
	var terrain := _make_rich_terrain(false, 3)
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	await wait_frames(1)

	var snap: Dictionary = terrain._current_snapshot()
	var lod0_samples: Array[float] = []
	var lod1_samples: Array[float] = []
	var verts_lod0 := 0
	var foliage_lod0 := 0
	var foliage_lod1 := 0

	# Warmup
	BakeWorker.bake_chunk(snap, Vector2i.ZERO, 0)
	BakeWorker.bake_chunk(snap, Vector2i.ZERO, 1)

	for i in 6:
		var c := terrain.chunk_of(Vector2i(i * 15, i * 7))
		var t0 := Time.get_ticks_usec()
		var res0: Dictionary = BakeWorker.bake_chunk(snap, c, 0)
		lod0_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		verts_lod0 = (res0["verts"] as PackedVector3Array).size()
		for arr: Array in (res0["foliage_transforms"] as Dictionary).values():
			foliage_lod0 += arr.size()

		var c1 := terrain.chunk_of_level(Vector2i(i * 40, i * 20), 4)
		t0 = Time.get_ticks_usec()
		var res1: Dictionary = BakeWorker.bake_chunk(snap, c1, 1)
		lod1_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		for arr: Array in (res1["foliage_transforms"] as Dictionary).values():
			foliage_lod1 += arr.size()

	record_samples("hex_worker_bake_lod0_343c", lod0_samples, {
		"verts": verts_lod0,
		"foliage_instances": foliage_lod0,
	})
	record_samples("hex_worker_bake_lod1_impostors", lod1_samples, {
		"foliage_instances": foliage_lod1,
	})

	terrain.queue_free()
	await wait_frames(2)


func bench_stepped_and_active_impostors_micro() -> void:
	var BakeWorker := preload("res://addons/terrain_hex/hex_bake_worker.gd")
	var terrain := _make_rich_terrain(false, 3)
	terrain.smooth = false
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	await wait_frames(1)

	# 1. Stepped mode (smooth = false) LOD 0 worker bake (exercises wall-quad & skirt emission)
	var snap_step: Dictionary = terrain._current_snapshot()
	BakeWorker.bake_chunk(snap_step, Vector2i.ZERO, 0)
	var step_samples: Array[float] = []
	var step_verts := 0
	for i in 6:
		var c := terrain.chunk_of(Vector2i(i * 12 - 24, i * 6 - 12))
		var t0 := Time.get_ticks_usec()
		var res: Dictionary = BakeWorker.bake_chunk(snap_step, c, 0)
		step_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		step_verts = (res["verts"] as PackedVector3Array).size()

	record_samples("hex_worker_lod0_stepped_343c", step_samples, {
		"verts": step_verts,
	})

	# 2. Smooth LOD 1 worker bake centered in dense active-foliage interior (within frontier)
	terrain.smooth = true
	await wait_frames(1)
	var snap_smooth: Dictionary = terrain._current_snapshot()
	var near_chunks: Array[Vector2i] = [
		terrain.chunk_of_level(Vector2i(0, 0), 4),
		terrain.chunk_of_level(Vector2i(25, 0), 4),
		terrain.chunk_of_level(Vector2i(-25, 10), 4),
		terrain.chunk_of_level(Vector2i(0, 25), 4),
		terrain.chunk_of_level(Vector2i(15, -20), 4),
		terrain.chunk_of_level(Vector2i(-15, -15), 4),
	]
	BakeWorker.bake_chunk(snap_smooth, near_chunks[0], 1)
	var imp_samples: Array[float] = []
	var total_impostors := 0
	for c1 in near_chunks:
		var t0 := Time.get_ticks_usec()
		var res1: Dictionary = BakeWorker.bake_chunk(snap_smooth, c1, 1)
		imp_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		for arr: Array in (res1["foliage_transforms"] as Dictionary).values():
			total_impostors += arr.size()

	record_samples("hex_worker_lod1_dense_impostors", imp_samples, {
		"foliage_instances": total_impostors,
	})

	terrain.queue_free()
	await wait_frames(2)


func bench_lru_revive_and_long_road_edit() -> void:
	# 1. LRU parked-chunk revive vs cold streaming (fly out 360m, then return along same path)
	var viewer := Node3D.new()
	viewer.position = Vector3.ZERO
	scene_root.add_child(viewer)

	var setup := _make_terrain(false, 2)
	var terrain: HexTerrain = setup["terrain"]
	terrain.viewer = viewer
	terrain.cache_budget_mb = 64
	terrain.lod_distances = PackedFloat32Array([100.0, 240.0])
	terrain.max_chunk_builds_per_frame = 4
	scene_root.add_child(terrain)

	assert(await wait_until(func(): return terrain.is_stream_settled(), 20.0), "lru initial settle")

	# Fly out so origin chunks get parked in LRU cache
	for step in 25:
		viewer.position = Vector3(float(step + 1) * 16.0, 0.0, 0.0)
		await tree.process_frame
	assert(await wait_until(func(): return terrain.is_stream_settled(), 20.0), "lru outward settle")
	var parked_before := terrain.parked_chunk_count()

	# Fly back across parked chunks and measure frame times
	var return_samples: Array[float] = []
	var t_ret0 := Time.get_ticks_usec()
	var last_usec := t_ret0
	for step in 25:
		viewer.position = Vector3(float(24 - step) * 16.0, 0.0, 0.0)
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		return_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec
	assert(await wait_until(func(): return terrain.is_stream_settled(), 20.0), "lru return settle")

	record_samples("hex_lru_return_flyover", return_samples, {
		"wall_ms": snappedf(float(Time.get_ticks_usec() - t_ret0) / 1000.0, 0.01),
		"parked_before": parked_before,
		"chunks": terrain.active_chunk_count(),
	})

	terrain.queue_free()
	viewer.queue_free()
	await wait_frames(2)

	# 2. Scoped edit cost of a 400m diagonal road on a multi-LOD world
	var rt := HexTerrain.new()
	rt.preview_in_editor = false
	rt.async_streaming = false
	rt.chunk_level = 2
	rt.lod_distances = PackedFloat32Array([140.0, 320.0])
	rt.max_chunk_builds_per_frame = 100000
	var long_road := HexRoadPath3D.new()
	long_road.road_width = 7.0
	long_road.falloff = 10.0
	var curve := Curve3D.new()
	curve.add_point(Vector3(-200.0, 0.0, -200.0))
	curve.add_point(Vector3(0.0, 0.0, 0.0))
	curve.add_point(Vector3(200.0, 0.0, 200.0))
	long_road.curve = curve
	rt.add_child(long_road)
	scene_root.add_child(rt)
	rt.ensure_noise()
	rt.reconcile_now()
	await wait_frames(2)

	var edit_samples: Array[float] = []
	for i in 3:
		long_road.curve.set_point_position(1, Vector3(0.0, 0.0, float((i + 1) * 10)))
		var t0 := Time.get_ticks_usec()
		await wait_frames(1)
		edit_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	record_samples("hex_long_road_400m_edit", edit_samples, {
		"chunks": rt.active_chunk_count(),
	})

	rt.queue_free()
	await wait_frames(2)


func bench_surface_queries_isolated() -> void:
	var terrain := _make_rich_terrain(true, 2)
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	await wait_frames(1)

	var xs := PackedFloat32Array()
	var zs := PackedFloat32Array()
	xs.resize(20000)
	zs.resize(20000)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	for i in 20000:
		xs[i] = rng.randf_range(-100.0, 100.0)
		zs[i] = rng.randf_range(-100.0, 100.0)

	var acc := [0.0]
	measure_callable("hex_surface_height_20k_rich", func() -> void:
		var s := 0.0
		for i in 20000:
			s += terrain.surface_height(xs[i], zs[i])
		acc[0] = s
	, 1, 3)

	measure_callable("hex_surface_normal_20k_rich", func() -> void:
		var s := 0.0
		for i in 20000:
			s += terrain.surface_normal(xs[i], zs[i]).y
		acc[0] = s
	, 1, 3)

	terrain.queue_free()
	await wait_frames(2)
