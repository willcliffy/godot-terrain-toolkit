extends ToolkitTestCase


func test_quantized_snapping_invariance() -> void:
	var settings := ClipmapSettings.new()
	settings.grid_resolution = 32
	settings.ring_count = 4
	settings.base_cell_size = 1.0

	var viewer := Node3D.new()
	viewer.position = Vector3(0.5, 10.0, -1.2)
	scene_root.add_child(viewer)

	var terrain := ClipmapTerrain.new()
	terrain.settings = settings
	terrain.viewer = viewer
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	assert_near(terrain.get_snap_step(), 8.0, 1e-4, "coarsest step = 1 * 2^3 = 8.0")
	var mi := terrain.get_mesh_instance()
	assert_ne(mi, null, "ClipmapTerrain owns MeshInstance3D")
	assert_near(mi.position.x, 0.0, 1e-4, "initial snap X = 0")
	assert_near(mi.position.z, 0.0, 1e-4, "initial snap Z = 0")

	# Move viewer within the same [-4, +4) snap cell: mesh must remain locked at (0, 0).
	viewer.position = Vector3(3.4, 15.0, -3.1)
	terrain.update_clipmap()
	assert_near(mi.position.x, 0.0, 1e-4, "sub-step move keeps X locked at 0")
	assert_near(mi.position.z, 0.0, 1e-4, "sub-step move keeps Z locked at 0")

	# Move viewer across snap thresholds: mesh must snap to integer multiples of 8.0.
	viewer.position = Vector3(9.0, 20.0, -17.0)
	terrain.update_clipmap()
	assert_near(mi.position.x, 8.0, 1e-4, "snapped X = 8.0")
	assert_near(mi.position.z, -16.0, 1e-4, "snapped Z = -16.0")

	var mat := terrain.get_shader_material()
	var offset: Variant = mat.get_shader_parameter("world_offset")
	assert_true(offset is Vector2, "world_offset shader param is Vector2")
	assert_near((offset as Vector2).x, 8.0, 1e-4, "shader world_offset.x matches snap")
	assert_near((offset as Vector2).y, -16.0, 1e-4, "shader world_offset.y matches snap")


func test_surface_height_determinism_and_accuracy() -> void:
	var w := 16
	var h := 16
	var img := Image.create(w, h, false, Image.FORMAT_RF)
	for py in range(h):
		for px in range(w):
			var val := float(px + py * w) / float(w * h - 1)
			img.set_pixel(px, py, Color(val, val, val, 1.0))
	var tex := ImageTexture.create_from_image(img)

	var settings := ClipmapSettings.new()
	settings.heightmap = tex
	settings.height_scale = 20.0
	settings.height_offset = 5.0
	settings.world_uv_scale = 0.02

	var terrain := ClipmapTerrain.new()
	terrain.settings = settings
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	# Exact texel center (ix=3, iy=5) -> u = 3.5 / 16, v = 5.5 / 16
	var wx := (3.5 / float(w)) / settings.world_uv_scale
	var wz := (5.5 / float(h)) / settings.world_uv_scale
	var expected_center := img.get_pixel(3, 5).r * 20.0 + 5.0
	var sampled_center := terrain.surface_height(wx, wz)
	assert_near(sampled_center, expected_center, 1e-4, "exact texel center height")

	# Repeat sampling is deterministic
	assert_near(terrain.surface_height(wx, wz), sampled_center, 1e-6, "repeated surface_height deterministic")

	# Bilinear midpoint between (3,5), (4,5), (3,6), (4,6) -> u = 4.0 / 16, v = 6.0 / 16
	var mid_x := (4.0 / float(w)) / settings.world_uv_scale
	var mid_z := (6.0 / float(h)) / settings.world_uv_scale
	var avg_r := 0.25 * (
		img.get_pixel(3, 5).r + img.get_pixel(4, 5).r +
		img.get_pixel(3, 6).r + img.get_pixel(4, 6).r
	)
	assert_near(terrain.surface_height(mid_x, mid_z), avg_r * 20.0 + 5.0, 1e-4, "bilinear midpoint height")

	# Seamless UV wrapping: 1.0 / 0.02 = 50.0 meters period
	assert_near(terrain.surface_height(wx + 50.0, wz - 100.0), sampled_center, 1e-4, "UV repeat wrapping matches")

	# Default NoiseTexture2D determinism across separate instances
	var t_a := ClipmapTerrain.new()
	var t_b := ClipmapTerrain.new()
	scene_root.add_child(t_a)
	scene_root.add_child(t_b)
	for pt in [Vector2(0.0, 0.0), Vector2(42.5, -19.3), Vector2(-130.0, 88.2)]:
		var ha := t_a.surface_height(pt.x, pt.y)
		var hb := t_b.surface_height(pt.x, pt.y)
		assert_true(is_finite(ha), "NoiseTexture2D fallback height finite")
		assert_near(ha, hb, 1e-5, "default heightmap deterministic across instances")


func test_rolling_heightmap_collision_alignment() -> void:
	var settings := ClipmapSettings.new()
	settings.grid_resolution = 32
	settings.ring_count = 4
	settings.base_cell_size = 1.0
	settings.height_scale = 24.0
	settings.height_offset = -4.0
	settings.world_uv_scale = 0.004
	settings.collision_radius_cells = 16
	settings.collision_cell_size = 1.0

	var viewer := Node3D.new()
	viewer.position = Vector3(0.0, 30.0, 0.0)
	scene_root.add_child(viewer)

	var terrain := ClipmapTerrain.new()
	terrain.settings = settings
	terrain.viewer = viewer
	terrain.generate_collision = true
	var regen_count := [0]
	terrain.regenerated.connect(func(): regen_count[0] += 1)
	scene_root.add_child(terrain)
	assert_true(regen_count[0] >= 1, "ClipmapTerrain emitted regenerated on ready")

	await tree.physics_frame
	await tree.physics_frame

	var body := terrain.get_collision_body()
	assert_ne(body, null, "collision StaticBody3D exists")
	var cs := body.get_node_or_null("HeightMapShape") as CollisionShape3D
	assert_ne(cs, null, "HeightMapShape CollisionShape3D exists")
	var shape := cs.shape as HeightMapShape3D
	assert_ne(shape, null, "HeightMapShape3D resource assigned")
	assert_eq(shape.map_width, 33, "map_width = 2 * 16 + 1 = 33")
	assert_eq(shape.map_depth, 33, "map_depth = 2 * 16 + 1 = 33")
	assert_eq(shape.map_data.size(), 33 * 33, "map_data size matches width * depth")

	# Center cell (16, 16) corresponds to world (0, 0)
	var center_sample := shape.map_data[16 * 33 + 16]
	assert_near(center_sample, terrain.surface_height(0.0, 0.0), 1e-4, "center map_data matches surface_height")

	# Corner cell (0, 0) corresponds to world (-16, -16)
	var corner_sample := shape.map_data[0]
	assert_near(corner_sample, terrain.surface_height(-16.0, -16.0), 1e-4, "corner map_data matches surface_height")

	# Physics raycast alignment near initial viewer (exact grid vertices + sub-cell diagonal tolerance)
	var space := terrain.get_world_3d().direct_space_state
	for pt in [Vector2(0.0, 0.0), Vector2(5.0, -3.0), Vector2(-11.0, 9.0)]:
		var q := PhysicsRayQueryParameters3D.create(Vector3(pt.x, 200.0, pt.y), Vector3(pt.x, -200.0, pt.y))
		var hit := space.intersect_ray(q)
		assert_false(hit.is_empty(), "raycast hits rolling HeightMapShape3D at %s" % str(pt))
		if not hit.is_empty():
			var hit_y: float = (hit["position"] as Vector3).y
			assert_near(hit_y, terrain.surface_height(pt.x, pt.y), 0.01, "grid-point raycast matches surface_height at %s" % str(pt))

	for pt in [Vector2(5.5, -3.25), Vector2(-11.2, 8.7)]:
		var q := PhysicsRayQueryParameters3D.create(Vector3(pt.x, 200.0, pt.y), Vector3(pt.x, -200.0, pt.y))
		var hit := space.intersect_ray(q)
		assert_false(hit.is_empty(), "raycast hits rolling HeightMapShape3D at %s" % str(pt))
		if not hit.is_empty():
			var hit_y: float = (hit["position"] as Vector3).y
			assert_near(hit_y, terrain.surface_height(pt.x, pt.y), 0.35, "sub-cell raycast matches surface_height within triangle interp error at %s" % str(pt))

	# Move viewer far away and verify rolling collision recenters and aligns
	viewer.position = Vector3(120.0, 30.0, -80.0)
	terrain.update_clipmap()
	await tree.physics_frame
	await tree.physics_frame

	assert_near(terrain.get_collision_center().x, 120.0, 1e-4, "collision recentered X = 120")
	assert_near(terrain.get_collision_center().y, -80.0, 1e-4, "collision recentered Z = -80")
	var far_q := PhysicsRayQueryParameters3D.create(Vector3(123.5, 200.0, -76.25), Vector3(123.5, -200.0, -76.25))
	var far_hit := space.intersect_ray(far_q)
	assert_false(far_hit.is_empty(), "raycast hits recentered collision at (123.5, -76.25)")
	if not far_hit.is_empty():
		var far_y: float = (far_hit["position"] as Vector3).y
		assert_near(far_y, terrain.surface_height(123.5, -76.25), 0.35, "recentered raycast matches surface_height")

	# Disabling generate_collision clears shape cleanly
	terrain.generate_collision = false
	assert_eq(cs.shape, null, "disabling generate_collision clears HeightMapShape3D")
