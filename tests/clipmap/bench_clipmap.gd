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
