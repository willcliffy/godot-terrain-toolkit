extends ToolkitBenchCase
## Baseline throughput & streaming benchmark for terrain_heightmap.


func bench_finite_build_and_queries() -> void:
	var src := NoiseHeightmapSource.new()
	var fnl := FastNoiseLite.new()
	fnl.seed = 2026
	fnl.frequency = 0.015
	src.noise = fnl
	src.amplitude = 24.0

	var hm := HeightmapTerrain.new()
	hm.mode = HeightmapTerrain.Mode.FINITE
	hm.source = src
	hm.terrain_size = Vector2(200.0, 200.0)
	hm.mesh_resolution = Vector2i(129, 129)
	hm.finite_collision_type = HeightmapTerrain.FiniteCollisionType.HEIGHTMAP_SHAPE
	hm.generate_collision = true
	hm.preview_in_editor = false

	var samples: Array[float] = []
	for i in 3:
		var t0 := Time.get_ticks_usec()
		if i == 0:
			scene_root.add_child(hm)
		else:
			hm.regenerate()
		samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	var tq0 := Time.get_ticks_usec()
	var acc := 0.0
	for q in 20000:
		acc += hm.surface_height(float(q % 200) - 100.0, float(q / 200) - 50.0)
	var query_ms := float(Time.get_ticks_usec() - tq0) / 1000.0

	record_samples("heightmap_finite_129x129", samples, {
		"query_20k_ms": snappedf(query_ms, 0.01),
		"checksum": snappedf(acc, 0.01),
	})
	hm.queue_free()
	await wait_frames(2)


func bench_streamed_flyover() -> void:
	var src := NoiseHeightmapSource.new()
	var fnl := FastNoiseLite.new()
	fnl.seed = 77
	src.noise = fnl
	src.amplitude = 20.0

	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var hm := HeightmapTerrain.new()
	hm.mode = HeightmapTerrain.Mode.STREAMED
	hm.source = src
	hm.viewer = viewer
	hm.chunk_size = 48.0
	hm.load_radius = 192.0
	hm.unload_radius = 256.0
	hm.max_subdivisions = 32
	hm.min_subdivisions = 8
	hm.uploads_per_frame = 4
	scene_root.add_child(hm)

	assert(await wait_until(func(): return hm.active_chunk_count() > 0 and hm.is_idle(), 20.0), "heightmap initial settle")

	var frame_samples: Array[float] = []
	var t_wall0 := Time.get_ticks_usec()
	var last_usec := t_wall0
	for step in 50:
		viewer.position = Vector3(float(step) * 16.0, 0.0, 0.0)
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec

	var deadline := Time.get_ticks_msec() + 20000
	while not hm.is_idle() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec

	assert(hm.is_idle(), "heightmap flyover settled")
	record_samples("heightmap_streamed_flyover", frame_samples, {
		"wall_ms": snappedf(float(Time.get_ticks_usec() - t_wall0) / 1000.0, 0.01),
		"chunks": hm.active_chunk_count(),
	})
	hm.queue_free()
	viewer.queue_free()
	await wait_frames(2)


func bench_image_source_and_trimesh() -> void:
	var w := 256
	var h := 256
	var img := Image.create(w, h, false, Image.FORMAT_RF)
	for py in h:
		for px in w:
			var v := 0.5 + 0.5 * sin(float(px) * 0.08) * cos(float(py) * 0.08)
			img.set_pixel(px, py, Color(v, v, v, 1.0))

	var src := ImageHeightmapSource.new()
	src.image = img
	src.terrain_size = Vector2(200.0, 200.0)
	src.max_height = 30.0
	src.wrap_mode = ImageHeightmapSource.WrapMode.REPEAT

	var hm := HeightmapTerrain.new()
	hm.mode = HeightmapTerrain.Mode.FINITE
	hm.source = src
	hm.use_source_bounds = true
	hm.mesh_resolution = Vector2i(129, 129)
	hm.finite_collision_type = HeightmapTerrain.FiniteCollisionType.TRIMESH
	hm.generate_collision = true
	hm.preview_in_editor = false

	var samples: Array[float] = []
	for i in 3:
		var t0 := Time.get_ticks_usec()
		if i == 0:
			scene_root.add_child(hm)
		else:
			hm.regenerate()
		samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	var tq0 := Time.get_ticks_usec()
	var acc := 0.0
	for q in 20000:
		acc += hm.surface_height(float(q % 200) - 100.0, float(q / 200) - 50.0)
	var height_20k_ms := float(Time.get_ticks_usec() - tq0) / 1000.0

	tq0 = Time.get_ticks_usec()
	for q in 5000:
		acc += hm.surface_normal(float(q % 200) - 100.0, float(q / 200) - 50.0).y
	var normal_5k_ms := float(Time.get_ticks_usec() - tq0) / 1000.0

	record_samples("heightmap_image_trimesh_129x129", samples, {
		"height_20k_ms": snappedf(height_20k_ms, 0.01),
		"normal_5k_ms": snappedf(normal_5k_ms, 0.01),
		"checksum": snappedf(acc, 0.01),
	})
	hm.queue_free()
	await wait_frames(2)
