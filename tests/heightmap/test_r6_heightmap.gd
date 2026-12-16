extends ToolkitTestCase
## Regression tests for R6 HeightmapTerrain polish:
## chunk_lod_changed vs chunk_loaded, collision-only toggles preserving mesh instances,
## non-centered finite source bounds, _validate_property editor filtering, and default slope material.


class ShiftedHeightmapSource extends HeightmapSource:
	var origin := Vector2(40.0, -30.0)
	var span := Vector2(60.0, 50.0)

	func sample_height(x: float, z: float) -> float:
		return 0.1 * x + 0.05 * z

	func get_bounds_rect() -> Rect2:
		return Rect2(origin, span)


func test_chunk_lod_changed_and_collision_toggle_preserve_mesh() -> void:
	var src := NoiseHeightmapSource.new()
	var fnl := FastNoiseLite.new()
	fnl.seed = 909
	src.noise = fnl
	src.amplitude = 14.0

	var pivot := Node3D.new()
	pivot.position = Vector3(24.0, 0.0, 24.0)
	scene_root.add_child(pivot)

	var hm := HeightmapTerrain.new()
	hm.mode = HeightmapTerrain.Mode.STREAMED
	hm.source = src
	hm.viewer = pivot
	hm.chunk_size = 48.0
	hm.load_radius = 96.0
	hm.unload_radius = 144.0
	hm.max_subdivisions = 16
	hm.min_subdivisions = 4
	hm.lod_start_radius = 30.0
	hm.lod_end_radius = 90.0
	hm.collision_radius = 96.0
	hm.generate_collision = false

	var loaded := {}
	var lod_changes := []
	hm.chunk_loaded.connect(func(k: Vector2i) -> void:
		loaded[k] = int(loaded.get(k, 0)) + 1
	)
	hm.chunk_lod_changed.connect(func(k: Vector2i, subdivs: int) -> void:
		lod_changes.append({"key": k, "subdivs": subdivs})
	)

	scene_root.add_child(hm)
	assert_true(await wait_until(func(): return hm.active_chunk_count() > 0 and hm.is_idle(), 15.0), "streamed heightmap settled")

	var center_key := Vector2i(0, 0)
	var center_node := hm.get_node_or_null("Chunk_0_0") as MeshInstance3D
	assert_ne(center_node, null, "Chunk_0_0 created")
	var initial_mesh_id: int = center_node.mesh.get_instance_id()
	var initial_loaded_count: int = int(loaded.get(center_key, 0))
	assert_eq(initial_loaded_count, 1, "Chunk_0_0 emitted chunk_loaded exactly once")

	# Toggle generate_collision = true: attaches Body without rebuilding visual mesh or firing chunk_loaded
	hm.generate_collision = true
	await wait_frames(2)
	assert_eq(center_node.mesh.get_instance_id(), initial_mesh_id, "collision-only enable preserves visual Mesh RID")
	assert_ne(center_node.get_node_or_null("Body"), null, "collision-only enable attached StaticBody3D")
	assert_eq(int(loaded.get(center_key, 0)), 1, "collision-only enable did not re-emit chunk_loaded")

	# Move viewer away while keeping Chunk_0_0 inside load_radius so its LOD subdivisions drop
	pivot.position = Vector3(110.0, 0.0, 24.0)
	await wait_frames(2)
	assert_true(await wait_until(func(): return hm.is_idle(), 15.0), "settled after LOD move")

	var saw_center_lod := false
	for ev in lod_changes:
		if ev["key"] == center_key:
			saw_center_lod = true
			assert_true(int(ev["subdivs"]) < 16, "LOD change lowered subdivisions")
	assert_true(saw_center_lod, "chunk_lod_changed emitted for Chunk_0_0")
	assert_eq(int(loaded.get(center_key, 0)), 1, "LOD change did not re-emit chunk_loaded")


func test_shifted_finite_bounds_and_inspector_properties_and_slope_mat() -> void:
	var src := ShiftedHeightmapSource.new()
	var hm := HeightmapTerrain.new()
	hm.mode = HeightmapTerrain.Mode.FINITE
	hm.source = src
	hm.use_source_bounds = true
	hm.mesh_resolution = Vector2i(13, 11)
	hm.use_default_slope_material = true
	scene_root.add_child(hm)

	var mesh_node := hm.get_node_or_null("TerrainMesh") as MeshInstance3D
	var body_node := hm.get_node_or_null("TerrainBody") as StaticBody3D
	assert_ne(mesh_node, null, "TerrainMesh created")
	assert_ne(body_node, null, "TerrainBody created")
	if mesh_node != null:
		# Rect2(40, -30, 60, 50) -> center (70, -5)
		assert_near(mesh_node.position.x, 70.0, 1e-3, "TerrainMesh centered at shifted bounds X")
		assert_near(mesh_node.position.z, -5.0, 1e-3, "TerrainMesh centered at shifted bounds Z")
		assert_true(mesh_node.material_override is ShaderMaterial, "use_default_slope_material applies ShaderMaterial")
	if body_node != null:
		assert_near(body_node.position.x, 70.0, 1e-3, "TerrainBody aligned with shifted bounds X")
		assert_near(body_node.position.z, -5.0, 1e-3, "TerrainBody aligned with shifted bounds Z")

	# Finite mode hides streamed-only properties from Inspector editor usage
	var finite_usage := {}
	for p in hm.get_property_list():
		finite_usage[p.name] = int(p.usage)
	assert_eq(int(finite_usage["chunk_size"]) & PROPERTY_USAGE_EDITOR, 0, "chunk_size hidden in FINITE mode")
	assert_ne(int(finite_usage["mesh_resolution"]) & PROPERTY_USAGE_EDITOR, 0, "mesh_resolution visible in FINITE mode")

	hm.mode = HeightmapTerrain.Mode.STREAMED
	var streamed_usage := {}
	for p in hm.get_property_list():
		streamed_usage[p.name] = int(p.usage)
	assert_ne(int(streamed_usage["chunk_size"]) & PROPERTY_USAGE_EDITOR, 0, "chunk_size visible in STREAMED mode")
	assert_eq(int(streamed_usage["mesh_resolution"]) & PROPERTY_USAGE_EDITOR, 0, "mesh_resolution hidden in STREAMED mode")
