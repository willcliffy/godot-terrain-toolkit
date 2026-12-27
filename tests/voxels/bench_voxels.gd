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


func bench_density_and_cpu_march_micro() -> void:
	var noise3d := VoxelNoise3DDensity.new()
	var fnl := FastNoiseLite.new()
	fnl.seed = 4242
	fnl.frequency = 0.03
	fnl.fractal_octaves = 4
	noise3d.noise = fnl
	noise3d.amplitude = 2.0
	noise3d.ground_height = 0.0
	noise3d.ground_falloff = 12.0

	var n := 32
	var dims := Vector3i.ONE * (n + 3)
	var origin := Vector3(-1.0, -16.0, -1.0)
	var dense_holder := [PackedFloat32Array()]

	measure_callable("voxels_noise3d_fill_35cubed", func() -> void:
		var g := noise3d.fill(origin, 1.0, dims, 0.0)
		assert(not g.is_empty())
		dense_holder[0] = g
	, 1, 5)

	var dense_grid: PackedFloat32Array = dense_holder[0]
	var faces_holder := [PackedVector3Array()]
	measure_callable("voxels_cpu_march_32_s1", func() -> void:
		var f := VoxelMarchingCubesCPU.march(dense_grid, n, 1, 0.0, 1.0, true)
		assert(not f.is_empty())
		faces_holder[0] = f
	, 1, 5)

	var faces_s1: PackedVector3Array = faces_holder[0]
	measure_callable("voxels_cpu_march_32_s2", func() -> void:
		var faces_s2 := VoxelMarchingCubesCPU.march(dense_grid, n, 2, 0.0, 1.0, true)
		assert(not faces_s2.is_empty())
	, 1, 5)

	measure_callable("voxels_flat_normals", func() -> void:
		var norms := VoxelMarchingCubesCPU.flat_normals(faces_s1)
		assert(norms.size() == faces_s1.size())
	, 1, 5, {"verts": faces_s1.size()})

	# Spherical planet density fill on a surface-straddling chunk
	var planet := VoxelPlanetDensity.new()
	planet.radius = 500.0
	planet.surface_amplitude = 24.0
	planet.falloff = 12.0
	var snoise := FastNoiseLite.new()
	snoise.seed = 777
	snoise.frequency = 0.008
	planet.surface_noise = snoise
	var dnoise := FastNoiseLite.new()
	dnoise.seed = 888
	dnoise.frequency = 0.04
	planet.detail_noise = dnoise
	planet.detail_amplitude = 0.5

	measure_callable("voxels_planet_fill_35cubed", func() -> void:
		var g := planet.fill(Vector3(484.0, -16.0, -16.0), 1.0, dims, 0.0)
		assert(not g.is_empty())
	, 1, 5)

	# Planet density without detail noise (isolates surface_noise vs detail_noise cost)
	var planet_nodetail := VoxelPlanetDensity.new()
	planet_nodetail.radius = 500.0
	planet_nodetail.surface_amplitude = 24.0
	planet_nodetail.falloff = 12.0
	planet_nodetail.surface_noise = snoise
	measure_callable("voxels_planet_fill_nodetail_35", func() -> void:
		var g := planet_nodetail.fill(Vector3(484.0, -16.0, -16.0), 1.0, dims, 0.0)
		assert(not g.is_empty())
	, 1, 5)

	# 2D heightmap density fill
	var hmd := VoxelHeightmapDensity.new()
	var hnoise := FastNoiseLite.new()
	hnoise.seed = 321
	hnoise.frequency = 0.02
	hmd.noise = hnoise
	hmd.amplitude = 16.0
	measure_callable("voxels_heightmap_fill_35cubed", func() -> void:
		var g := hmd.fill(Vector3(-1.0, -16.0, -1.0), 1.0, dims, 0.0)
		assert(not g.is_empty())
	, 1, 5)


func bench_planet_mid_mesh_and_spherical_streaming() -> void:
	var MidMeshBuilder := preload("res://addons/terrain_voxels/planet/mid_mesh_builder.gd")

	var planet := VoxelPlanetDensity.new()
	planet.radius = 500.0
	planet.surface_amplitude = 24.0
	planet.falloff = 12.0
	var snoise := FastNoiseLite.new()
	snoise.seed = 777
	snoise.frequency = 0.008
	snoise.fractal_octaves = 4
	planet.surface_noise = snoise

	# 1. Planet cube-sphere MidMeshBuilder.build() at default grid = 64
	measure_callable("voxels_planet_mid_mesh_64", func() -> void:
		var arrays := MidMeshBuilder.build(planet, 64)
		assert(not arrays.is_empty())
	, 1, 3)

	# 2. Spherical streaming burst + per-frame covered_radius() benchmark
	var settings := VoxelTerrainSettings.new()
	settings.density = planet
	settings.chunk_voxels = 16
	settings.voxel_size = 2.0
	settings.view_distance = 3
	settings.collision_distance = 2
	settings.collision_stride = 2
	settings.streaming_shape = VoxelTerrainSettings.StreamingShape.SPHERICAL

	var pivot := Node3D.new()
	pivot.position = Vector3(500.0, 0.0, 0.0)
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

	var frame_samples: Array[float] = []
	var t_wall0 := Time.get_ticks_usec()
	var deadline := Time.get_ticks_msec() + 30000
	var settled := false
	var last_usec := t_wall0
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now_usec := Time.get_ticks_usec()
		frame_samples.append(float(now_usec - last_usec) / 1000.0)
		last_usec = now_usec
		if loaded[0] > 0 and terrain.is_idle():
			settled = true
			break
	var wall_ms := float(Time.get_ticks_usec() - t_wall0) / 1000.0
	assert(settled, "spherical voxel burst settled")
	record_samples("voxels_spherical_burst", frame_samples, {
		"wall_ms": snappedf(wall_ms, 0.01),
		"chunks": loaded[0],
	})

	# 3. Measure covered_radius() per-frame cost (called every frame by NearRepresentation)
	var acc := [0.0]
	measure_callable("voxels_covered_radius_1000", func() -> void:
		var s := 0.0
		for i in 1000:
			s += terrain.covered_radius(Vector3(500.0 + float(i % 7) * 0.5, 0.0, 0.0))
		acc[0] = s
	, 1, 5)

	terrain.queue_free()
	pivot.queue_free()
	await wait_frames(2)
