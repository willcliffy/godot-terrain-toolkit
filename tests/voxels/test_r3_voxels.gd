extends ToolkitTestCase


func test_cpu_uploads_per_frame_throttling() -> void:
	var density := VoxelHeightmapDensity.new()
	density.amplitude = 10.0
	density.base_height = 2.0

	var settings := VoxelTerrainSettings.new()
	settings.density = density
	settings.chunk_voxels = 12
	settings.voxel_size = 2.0
	settings.chunk_y_min = -1
	settings.chunk_y_max = 1
	settings.view_distance = 2
	settings.collision_distance = 2
	settings.collision_stride = 1

	var pivot := Node3D.new()
	scene_root.add_child(pivot)

	var t := VoxelTerrain.new()
	t.settings = settings
	t.viewer = pivot
	t.generate_collision = true
	t.cpu_uploads_per_frame = 1

	var per_frame := []
	var frame_count := [0]
	t.chunk_loaded.connect(func(_k: Vector3i, has_geo: bool):
		if has_geo:
			frame_count[0] += 1
	)
	scene_root.add_child(t)

	for _f in 30:
		frame_count[0] = 0
		await wait_frames(1)
		if frame_count[0] > 0:
			per_frame.append(frame_count[0])
		if t.is_idle() and not per_frame.is_empty():
			break

	assert_true(await wait_until(func(): return t.is_idle(), 15.0), "throttled VoxelTerrain reaches idle")
	assert_gt(float(per_frame.size()), 1.0, "chunks spread across multiple frames")
	for c in per_frame:
		assert_true(c <= 1, "expected <= 1 heavy chunk upload per frame, got %d" % c)


func test_planet_near_collision_and_atmosphere_fog() -> void:
	var cfg := VoxelPlanetConfig.new()
	cfg.seed = 77
	cfg.radius = 200.0
	cfg.navigable_radius = 400.0
	cfg.mid_grid = 24
	cfg.surface_amplitude = 12.0
	cfg.detail_amplitude = 2.0
	cfg.has_atmosphere = true
	cfg.atmosphere_color = Color(0.25, 0.55, 0.95)
	cfg.atmosphere_height = 80.0
	cfg.atmosphere_density = 0.8
	cfg.terrain_settings.chunk_voxels = 16
	cfg.terrain_settings.voxel_size = 4.0
	cfg.terrain_settings.view_distance = 2
	cfg.terrain_settings.collision_distance = 1
	cfg.terrain_settings.collision_stride = 2

	var cam := Node3D.new()
	cam.position = Vector3(cfg.radius + 4.0, 0.0, 0.0)
	scene_root.add_child(cam)

	var planet := VoxelPlanet.new()
	planet.config = cfg
	planet.viewer = cam
	planet.generate_collision = true
	planet.collision_layer = 4
	planet.collision_mask = 8
	scene_root.add_child(planet)

	var mat_near := planet.surface_material(VoxelPlanet.LAYER_NEAR)
	var fog_col: Color = mat_near.get_shader_parameter("fog_color")
	var fog_den: float = mat_near.get_shader_parameter("fog_density")
	assert_near(fog_col.b, 0.95, 1e-3, "near fog_color synced from atmosphere_color")
	assert_gt(fog_den, 0.0, "near fog_density > 0 when has_atmosphere is true")

	planet.update_lod(cam.position)
	assert_true(await wait_until(func():
		planet.update_lod(cam.position)
		return planet.current_tier() == &"near"
	, 20.0), "planet reached near tier")

	var near_t := planet.near_terrain()
	assert_ne(near_t, null, "near terrain exists")
	if near_t != null:
		assert_true(near_t.generate_collision, "VoxelPlanet forwarded generate_collision=true")
		assert_eq(near_t.collision_layer, 4, "VoxelPlanet forwarded collision_layer")
		assert_eq(near_t.collision_mask, 8, "VoxelPlanet forwarded collision_mask")
		await wait_frames(2)
		assert_true(await wait_until(func(): return not near_t.get_children().is_empty() and near_t.is_idle(), 20.0), "near terrain settled")
		var bodies := 0
		for child in near_t.get_children():
			if child is StaticBody3D:
				bodies += 1
		assert_gt(float(bodies), 0.0, "near terrain generated StaticBody3D colliders")

	cfg.has_atmosphere = false
	cfg.emit_changed()
	# Set auto_regenerate on planet to verify disabling atmosphere resets fog_density
	planet.auto_regenerate = true
	cfg.has_atmosphere = true
	cfg.has_atmosphere = false
	assert_near(float(mat_near.get_shader_parameter("fog_density")), 0.0, 1e-6, "fog_density resets to 0 when atmosphere disabled")
