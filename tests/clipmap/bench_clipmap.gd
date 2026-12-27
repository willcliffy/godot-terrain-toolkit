extends ToolkitBenchCase
## Baseline mesh-build, snapping/rolling-collision update, and surface_height query benchmark for terrain_clipmap.


func bench_clipmap_build_update_and_queries() -> void:
	var w := 64
	var h := 64
	var img := Image.create(w, h, false, Image.FORMAT_RF)
	for py in h:
		for px in w:
			var v := 0.5 + 0.5 * sin(float(px) * 0.2) * cos(float(py) * 0.2)
			img.set_pixel(px, py, Color(v, v, v, 1.0))
	var tex := ImageTexture.create_from_image(img)

	var settings := ClipmapSettings.new()
	settings.grid_resolution = 64
	settings.ring_count = 5
	settings.base_cell_size = 1.0
	settings.heightmap = tex
	settings.collision_radius_cells = 32
	settings.collision_cell_size = 1.0

	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var cm := ClipmapTerrain.new()
	cm.settings = settings
	cm.viewer = viewer
	cm.generate_collision = true
	cm.preview_in_editor = false

	var regen_samples: Array[float] = []
	for i in 3:
		var t0 := Time.get_ticks_usec()
		if i == 0:
			scene_root.add_child(cm)
		else:
			cm.regenerate()
		regen_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	# Rolling snapping + collision updates across 32 steps forcing collision rebuilds
	var update_samples: Array[float] = []
	for step in 32:
		viewer.position = Vector3(float(step) * 16.0, 0.0, float(step) * 8.0)
		var t0 := Time.get_ticks_usec()
		cm.update_clipmap()
		update_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	var tq0 := Time.get_ticks_usec()
	var acc := 0.0
	for q in 20000:
		acc += cm.surface_height(float(q % 200) * 1.3, float(q / 200) * 1.3)
	var query_ms := float(Time.get_ticks_usec() - tq0) / 1000.0

	record_samples("clipmap_regenerate_res64_r5", regen_samples, {
		"query_20k_ms": snappedf(query_ms, 0.01),
		"checksum": snappedf(acc, 0.01),
	})
	record_samples("clipmap_rolling_update", update_samples)

	cm.queue_free()
	viewer.queue_free()
	await wait_frames(2)


func bench_high_res_mesh_and_collision() -> void:
	var MeshBuilder := preload("res://addons/terrain_clipmap/clipmap_mesh_builder.gd")
	measure_callable("clipmap_mesh_build_128_r6", func() -> void:
		var m := MeshBuilder.build(128, 6, 1.0, 256.0)
		assert(m != null and m.get_surface_count() == 6)
	, 1, 5)

	var w := 256
	var h := 256
	var img := Image.create(w, h, false, Image.FORMAT_RF)
	for py in h:
		for px in w:
			var v := 0.5 + 0.5 * sin(float(px) * 0.1) * cos(float(py) * 0.1)
			img.set_pixel(px, py, Color(v, v, v, 1.0))
	var tex := ImageTexture.create_from_image(img)

	var settings := ClipmapSettings.new()
	settings.grid_resolution = 128
	settings.ring_count = 6
	settings.base_cell_size = 1.0
	settings.heightmap = tex
	settings.collision_radius_cells = 48
	settings.collision_cell_size = 1.0

	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var cm := ClipmapTerrain.new()
	cm.settings = settings
	cm.viewer = viewer
	cm.generate_collision = true
	cm.preview_in_editor = false
	scene_root.add_child(cm)

	var update_samples: Array[float] = []
	for step in 16:
		viewer.position = Vector3(float(step) * 32.0, 0.0, float(step) * 16.0)
		var t0 := Time.get_ticks_usec()
		cm.update_clipmap(true)
		update_samples.append(float(Time.get_ticks_usec() - t0) / 1000.0)

	record_samples("clipmap_rolling_col_97x97", update_samples)

	cm.queue_free()
	viewer.queue_free()
	await wait_frames(2)


func bench_steady_state_queries_and_cache() -> void:
	# 1. Non-RF (RGBA8) 512x512 heightmap cache extraction & conversion
	var img_rgba := Image.create(512, 512, false, Image.FORMAT_RGBA8)
	for py in 512:
		for px in 512:
			var v := 0.5 + 0.5 * sin(float(px) * 0.05) * cos(float(py) * 0.05)
			img_rgba.set_pixel(px, py, Color(v, v, v, 1.0))
	var tex_rgba := ImageTexture.create_from_image(img_rgba)

	var settings := ClipmapSettings.new()
	settings.grid_resolution = 64
	settings.ring_count = 5
	settings.base_cell_size = 1.0
	settings.heightmap = tex_rgba
	settings.collision_radius_cells = 32
	settings.collision_cell_size = 1.0

	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var cm := ClipmapTerrain.new()
	cm.settings = settings
	cm.viewer = viewer
	cm.generate_collision = true
	cm.preview_in_editor = false
	scene_root.add_child(cm)

	measure_callable("clipmap_cache_rgba8_512", func() -> void:
		cm._cache_dirty = true
		cm._ensure_heightmap_cache()
	, 1, 5)

	# 2. Steady-state no-op update_clipmap() overhead (10k frames with stationary viewer)
	cm.update_clipmap(true)
	measure_callable("clipmap_noop_update_10k", func() -> void:
		for _i in 10000:
			cm.update_clipmap(false)
	, 1, 5)

	# 3. Dedicated 20k surface_height() benchmark
	var acc := [0.0]
	measure_callable("clipmap_surface_height_20k", func() -> void:
		var s := 0.0
		for q in 20000:
			s += cm.surface_height(float(q % 200) * 1.3, float(q / 200) * 1.3)
		acc[0] = s
	, 1, 5)

	cm.queue_free()
	viewer.queue_free()
	await wait_frames(2)
