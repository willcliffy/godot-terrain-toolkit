extends ToolkitTestCase

func _check(path: String) -> void:
	var scene := load(path) as PackedScene
	assert_true(scene != null, "load " + path)
	if scene == null:
		return
	var inst := scene.instantiate()
	var terrain := inst.get_node("Terrain") as VoxelTerrain
	assert_true(terrain != null, "fixture has Terrain")
	if terrain == null:
		return
	var count := [0]
	terrain.chunk_loaded.connect(func(_k: Vector3i, has_geo: bool):
		if has_geo:
			count[0] += 1
	)
	scene_root.add_child(inst)
	var ok: bool = await wait_until(func(): return count[0] > 0, 30.0)
	assert_true(ok, "chunk_loaded(has_geometry=true) fired within 30s for " + path)
	var meshes := 0
	for c in terrain.get_children():
		if c is MeshInstance3D:
			meshes += 1
	assert_true(meshes > 0, "non-zero MeshInstance3D children for %s (got %d)" % [path, meshes])
	var backend := terrain.meshing_backend()
	print("  %s: %d chunk_loaded, %d MeshInstance3D, meshing backend %s" % [path, count[0], meshes, backend])
	# Headless runs have no rendering device, so they exercise the CPU fallback.
	if DisplayServer.get_name() == "headless":
		assert_eq(backend, "cpu", "headless meshing backend for " + path)


func test_planar_heightmap_fixture_meshes() -> void:
	await _check("res://tests/voxels/fixtures/planar_heightmap.tscn")


func test_planar_noise3d_fixture_meshes() -> void:
	await _check("res://tests/voxels/fixtures/planar_noise3d.tscn")
