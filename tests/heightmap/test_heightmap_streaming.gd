extends ToolkitTestCase
## Tests for HeightmapTerrain in FINITE and STREAMED LOD modes.

const TerrainScript := preload("res://addons/terrain_heightmap/heightmap_terrain.gd")
const NoiseSourceScript := preload("res://addons/terrain_heightmap/noise_heightmap_source.gd")
const ImageSourceScript := preload("res://addons/terrain_heightmap/image_heightmap_source.gd")


func test_finite_mode_mesh_and_heightmap_shape_alignment() -> void:
	var img := Image.create(8, 8, false, Image.FORMAT_RF)
	for z in 8:
		for x in 8:
			var h := 0.5 + 0.35 * sin(float(x) * 0.9) * cos(float(z) * 0.7)
			img.set_pixel(x, z, Color(h, h, h, 1.0))

	var src := ImageSourceScript.new()
	src.image = img
	src.terrain_size = Vector2(40.0, 40.0)
	src.max_height = 12.0
	src.base_height = 2.0
	src.wrap_mode = ImageSourceScript.WrapMode.CLAMP

	var terrain := TerrainScript.new()
	terrain.mode = TerrainScript.Mode.FINITE
	terrain.source = src
	terrain.mesh_resolution = Vector2i(17, 17)
	terrain.generate_collision = true
	terrain.finite_collision_type = TerrainScript.FiniteCollisionType.HEIGHTMAP_SHAPE
	scene_root.add_child(terrain)
	await wait_frames(1)

	assert_eq(terrain.active_chunk_count(), 1, "FINITE terrain should report 1 active mesh")

	var mesh_node := terrain.get_node_or_null("TerrainMesh") as MeshInstance3D
	assert_true(mesh_node != null and mesh_node.mesh != null, "FINITE mode must build TerrainMesh")
	var arrays := mesh_node.mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	assert_eq(verts.size(), 17 * 17, "mesh_resolution 17x17 vertex count")
	assert_eq(indices.size(), 16 * 16 * 6, "mesh_resolution 17x17 index count")

	for i in verts.size():
		var v := verts[i]
		assert_near(v.y, terrain.surface_height(v.x, v.z), 0.001, "vertex Y must match surface_height")
		assert_near(normals[i].length(), 1.0, 0.01, "vertex normal must be normalized")
		assert_gt(normals[i].y, 0.0, "vertex normal must point upward")

	var body := terrain.get_node_or_null("TerrainBody") as StaticBody3D
	assert_true(body != null, "FINITE mode with generate_collision must create TerrainBody")
	var col := body.get_node_or_null("TerrainCollision") as CollisionShape3D
	assert_true(col != null and col.shape is HeightMapShape3D, "FINITE default collider must be HeightMapShape3D")

	var hm := col.shape as HeightMapShape3D
	assert_eq(hm.map_width, 41, "HeightMapShape3D width = terrain_size.x + 1")
	assert_eq(hm.map_depth, 41, "HeightMapShape3D depth = terrain_size.y + 1")
	assert_eq(hm.map_data.size(), 41 * 41, "HeightMapShape3D map_data size")

	for zi in [0, 10, 20, 40]:
		for xi in [0, 15, 30, 40]:
			var wx := float(xi) - 20.0
			var wz := float(zi) - 20.0
			var expected := terrain.surface_height(wx, wz)
			assert_near(hm.map_data[zi * 41 + xi], expected, 0.001, "HeightMapShape3D sample at (%d, %d)" % [xi, zi])

	# Also verify FINITE TRIMESH option works headlessly
	terrain.finite_collision_type = TerrainScript.FiniteCollisionType.TRIMESH
	terrain.regenerate()
	var col_tri := terrain.get_node("TerrainBody/TerrainCollision") as CollisionShape3D
	assert_true(col_tri.shape is ConcavePolygonShape3D, "TRIMESH mode should build ConcavePolygonShape3D")
	assert_eq((col_tri.shape as ConcavePolygonShape3D).get_faces().size(), 16 * 16 * 6, "trimesh face vertex count")


func test_streamed_load_unload_hysteresis_and_zero_leaks() -> void:
	var fnl := FastNoiseLite.new()
	fnl.seed = 9001
	fnl.frequency = 0.012
	var src := NoiseSourceScript.new()
	src.noise = fnl
	src.amplitude = 18.0
	src.base_height = 4.0

	var viewer := Node3D.new()
	viewer.position = Vector3.ZERO
	scene_root.add_child(viewer)

	var terrain := TerrainScript.new()
	terrain.mode = TerrainScript.Mode.STREAMED
	terrain.source = src
	terrain.chunk_size = 32.0
	terrain.load_radius = 64.0
	terrain.unload_radius = 112.0
	terrain.max_subdivisions = 16
	terrain.min_subdivisions = 4
	terrain.lod_start_radius = 32.0
	terrain.lod_end_radius = 96.0
	terrain.skirt_depth = 4.0
	terrain.generate_collision = true
	terrain.collision_radius = 80.0
	terrain.uploads_per_frame = 32
	terrain.add_viewer(viewer)
	scene_root.add_child(terrain)

	var loaded := await wait_until(func() -> bool:
		return terrain.is_idle() and terrain.active_chunk_count() > 0
	, 15.0)
	assert_true(loaded, "streamed terrain should load initial chunks around origin")

	var origin_chunks: Array[Vector2i] = []
	for key: Vector2i in terrain._chunks:
		origin_chunks.append(key)
	assert_gt(float(origin_chunks.size()), 0.0, "expected resident chunks around origin")
	assert_eq(terrain.get_child_count(), terrain.active_chunk_count(), "child count must match active_chunk_count")

	# Hysteresis check: move viewer slightly so some origin chunks lie in (load_radius, unload_radius]
	viewer.position = Vector3(36.0, 0.0, 0.0)
	await wait_frames(2)
	await wait_until(func() -> bool: return terrain.is_idle(), 15.0)
	for key in origin_chunks:
		var center := Vector2((float(key.x) + 0.5) * terrain.chunk_size, (float(key.y) + 0.5) * terrain.chunk_size)
		var d := center.distance_to(Vector2(36.0, 0.0))
		if d > terrain.load_radius and d <= terrain.unload_radius:
			assert_true(terrain._chunks.has(key), "chunk %s inside hysteresis band (%.1f) must stay loaded" % [key, d])

	# Distant move check: move viewer far away; wait frames so _process() runs reconcile before polling idle
	viewer.position = Vector3(5000.0, 0.0, 5000.0)
	await wait_frames(2)
	var moved_done := await wait_until(func() -> bool:
		return terrain.is_idle() and terrain.active_chunk_count() > 0
	, 15.0)
	assert_true(moved_done, "streamed terrain should settle after viewer teleport")

	for key in origin_chunks:
		assert_false(terrain._chunks.has(key), "distant origin chunk %s should be unloaded" % key)
	for key: Vector2i in terrain._chunks:
		var center := Vector2((float(key.x) + 0.5) * terrain.chunk_size, (float(key.y) + 0.5) * terrain.chunk_size)
		var d := center.distance_to(Vector2(5000.0, 5000.0))
		assert_true(d <= terrain.unload_radius + 0.01, "all remaining chunks must be near new viewer position")

	await wait_frames(2)
	assert_eq(terrain.get_child_count(), terrain.active_chunk_count(), "zero leaked MeshInstance3D nodes after unloading")

	# Remove viewer and regenerate should still work cleanly
	terrain.remove_viewer(viewer)
	terrain.regenerate()
	var regen_done := await wait_until(func() -> bool: return terrain.is_idle(), 15.0)
	assert_true(regen_done, "regenerate after viewer removal should settle cleanly")


func test_streamed_surface_height_and_skirt_validity() -> void:
	var fnl := FastNoiseLite.new()
	fnl.seed = 42
	fnl.frequency = 0.02
	var src := NoiseSourceScript.new()
	src.noise = fnl
	src.amplitude = 15.0
	src.base_height = 0.0

	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var terrain := TerrainScript.new()
	terrain.mode = TerrainScript.Mode.STREAMED
	terrain.source = src
	terrain.chunk_size = 32.0
	terrain.load_radius = 24.0
	terrain.unload_radius = 48.0
	terrain.max_subdivisions = 8
	terrain.min_subdivisions = 8
	terrain.skirt_depth = 5.0
	terrain.generate_collision = true
	terrain.collision_radius = -1.0
	terrain.uploads_per_frame = 16
	terrain.add_viewer(viewer)
	scene_root.add_child(terrain)

	var ok := await wait_until(func() -> bool:
		return terrain.is_idle() and terrain.active_chunk_count() > 0
	, 15.0)
	assert_true(ok, "chunks should build in streamed mode")

	for key: Vector2i in terrain._chunks:
		var entry = terrain._chunks[key]
		var mi: MeshInstance3D = entry.node
		assert_true(mi != null and mi.mesh != null, "chunk has mesh")
		var arrays := mi.mesh.surface_get_arrays(0)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]

		var s := 8
		var w := s + 1
		var top_verts := w * w
		var expected_skirt_verts := 2 * (w + w)
		assert_eq(verts.size(), top_verts + expected_skirt_verts, "chunk vertex count includes 4 border skirts")
		assert_eq(indices.size(), (s * s + 2 * (s + s)) * 6, "chunk index count includes top + 4 skirts")

		# Verify top grid vertices match surface_height
		for vi in top_verts:
			var world_v := mi.position + verts[vi]
			assert_near(world_v.y, terrain.surface_height(world_v.x, world_v.z), 0.001, "top vertex height matches surface_height")
			assert_near(normals[vi].length(), 1.0, 0.01, "top vertex normal is unit length")

		# Verify skirt bottom vertices sit exactly skirt_depth below top border
		var north_top_0 := verts[0]
		var north_bot_0 := verts[top_verts]
		assert_near(north_bot_0.y, north_top_0.y - terrain.skirt_depth, 0.001, "skirt drops downward by skirt_depth")

		# Verify collider excludes skirt triangles (only top surface triangles)
		assert_true(entry.body != null, "chunk has StaticBody3D")
		var col := entry.body.get_node("Collision") as CollisionShape3D
		assert_true(col != null and col.shape is ConcavePolygonShape3D, "chunk collider is ConcavePolygonShape3D")
		var faces := (col.shape as ConcavePolygonShape3D).get_faces()
		assert_eq(faces.size(), s * s * 6, "chunk collision faces must exclude skirt triangles")
