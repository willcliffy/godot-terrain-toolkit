extends ToolkitBenchCase
## Headless benchmark for VoxelTerrain CPU fallback burst chunk upload & collision cooking.
## Capture pre-R3 baseline before modifying addons/terrain_voxels/terrain.gd.


func bench_cpu_burst_upload() -> void:
	var density := VoxelNoise3DDensity.new()
	var fnl := FastNoiseLite.new()
	fnl.seed = 4242
	fnl.frequency = 0.03
	fnl.fractal_octaves = 4
	density.noise = fnl
	density.amplitude = 2.0
	density.ground_height = 0.0
	density.ground_falloff = 12.0

	var settings := VoxelTerrainSettings.new()
	settings.density = density
	settings.chunk_voxels = 32
	settings.voxel_size = 1.0
	settings.chunk_y_min = -1
	settings.chunk_y_max = 1
	settings.view_distance = 2
	settings.collision_distance = 2
	settings.collision_stride = 1
	settings.streaming_shape = VoxelTerrainSettings.StreamingShape.PLANAR

	var pivot := Node3D.new()
	pivot.position = Vector3(0.0, 2.0, 0.0)
	scene_root.add_child(pivot)

	var terrain := VoxelTerrain.new()
	terrain.settings = settings
	terrain.viewer = pivot
	terrain.generate_collision = true
	var loaded := [0]
	terrain.chunk_loaded.connect(func(_k: Vector3i, has_geo: bool):
		if has_geo:
			loaded[0] += 1
	)
	scene_root.add_child(terrain)

	# Let worker threads produce a backlog of completed chunks? Measure main-thread frame duration
	# across every frame until terrain settles.
	var frame_samples: Array[float] = []
	var t_wall0 := Time.get_ticks_usec()
	var deadline := Time.get_ticks_msec() + 30000
	var settled := false
	var last_usec := Time.get_ticks_usec()
	# Disable processing initially for 250ms? No, run normal frame loop while recording process delta,
	# and explicitly measure each process frame tick cost while draining results.
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec
		if loaded[0] > 0 and terrain.is_idle():
			settled = true
			break
	var total_wall_ms := float(Time.get_ticks_usec() - t_wall0) / 1000.0
	assert(settled, "bench_cpu_burst_upload settled")
	record_samples("cpu_burst_upload", frame_samples, {
		"wall_ms": snappedf(total_wall_ms, 0.01),
		"chunks": loaded[0],
	})
