extends ToolkitTestCase

const WfcDemoTileset := preload("res://demos/wfc/wfc_demo_tileset.gd")


func _has_signal(obj: Object, sig_name: StringName) -> bool:
	for s in obj.get_signal_list():
		if s.name == sig_name:
			return true
	return false


func _has_prop(obj: Object, prop_name: StringName) -> bool:
	for p in obj.get_property_list():
		if p.name == prop_name:
			return true
	return false


func test_standardized_signals_and_properties() -> void:
	var vt := VoxelTerrain.new()
	var vp := VoxelPlanet.new()
	var hx := HexTerrain.new()
	var hm := HeightmapTerrain.new()
	var cm := ClipmapTerrain.new()
	var wf := WfcTerrain.new()
	var all_nodes: Array[Node] = [vt, vp, hx, hm, cm, wf]

	for n in all_nodes:
		assert_true(_has_signal(n, &"regenerated"), "%s has signal regenerated" % n.get_class())
		assert_true(n.has_method(&"regenerate"), "%s has method regenerate()" % n.get_class())
		for prop in [&"preview_in_editor", &"auto_regenerate", &"regenerate_trigger", &"generate_collision", &"collision_layer", &"collision_mask"]:
			assert_true(_has_prop(n, prop), "%s has property %s" % [n.get_class(), prop])
		for legacy in [&"regenerate_in_editor", &"terrain_regenerated", &"viewers", &"focus", &"collision_enabled"]:
			assert_false(_has_prop(n, legacy), "%s removed legacy prop %s" % [n.get_class(), legacy])

	for n in [vt, vp, hx, hm, cm]:
		assert_true(_has_prop(n, &"viewer"), "%s has viewer" % n.get_class())

	assert_true(_has_signal(vt, &"chunk_loaded"), "VoxelTerrain has chunk_loaded")
	assert_true(_has_signal(vt, &"chunk_unloaded"), "VoxelTerrain has chunk_unloaded")
	assert_true(_has_signal(vt, &"chunk_collision_ready"), "VoxelTerrain has chunk_collision_ready")
	for old_sig in [&"chunk_meshed", &"chunk_mesh_completed", &"chunk_collision_completed"]:
		assert_false(_has_signal(vt, old_sig), "VoxelTerrain removed old signal %s" % old_sig)

	assert_true(_has_signal(hx, &"chunk_loaded"), "HexTerrain has chunk_loaded")
	assert_true(_has_signal(hx, &"chunk_unloaded"), "HexTerrain has chunk_unloaded")
	assert_false(_has_signal(hm, &"terrain_regenerated"), "HeightmapTerrain removed terrain_regenerated")
	assert_false(_has_prop(ClipmapSettings.new(), &"collision_enabled"), "ClipmapSettings removed collision_enabled")

	for n in all_nodes:
		n.free()


func test_voxel_signals_and_sample_density() -> void:
	var d := VoxelHeightmapDensity.new()
	d.amplitude = 8.0
	d.base_height = 4.0
	var s := VoxelTerrainSettings.new()
	s.density = d
	s.chunk_voxels = 8
	s.voxel_size = 2.0
	s.view_distance = 1
	s.collision_distance = 1
	s.collision_stride = 2
	s.chunk_y_min = -1
	s.chunk_y_max = 1

	var pivot := Node3D.new()
	scene_root.add_child(pivot)

	var t := VoxelTerrain.new()
	t.settings = s
	t.viewer = pivot
	t.generate_collision = true
	var counts := {"loaded": 0, "unloaded": 0, "col": 0, "regen": 0}
	t.chunk_loaded.connect(func(_k, _g): counts.loaded += 1)
	t.chunk_unloaded.connect(func(_k): counts.unloaded += 1)
	t.chunk_collision_ready.connect(func(_k, _g): counts.col += 1)
	t.regenerated.connect(func(): counts.regen += 1)
	scene_root.add_child(t)

	var ok: bool = await wait_until(func(): return counts.loaded > 0 and counts.col > 0, 15.0)
	assert_true(ok, "VoxelTerrain emitted chunk_loaded and chunk_collision_ready")

	assert_gt(t.sample_density(Vector3(0.0, -50.0, 0.0)), 0.0, "deep underground is positive density")
	assert_lt(t.sample_density(Vector3(0.0, 50.0, 0.0)), 0.0, "high sky is negative density")

	t.regenerate()
	assert_eq(counts.regen, 1, "VoxelTerrain emitted regenerated on regenerate()")
	assert_gt(counts.unloaded, 0, "VoxelTerrain emitted chunk_unloaded when clearing chunks")


func test_hex_signals_and_collision_layers() -> void:
	var hx := HexTerrain.new()
	hx.lod_distances = PackedFloat32Array()
	hx.load_radius = 40.0
	hx.unload_radius = 80.0
	hx.max_chunk_builds_per_frame = 100
	hx.collision_layer = 4
	hx.collision_mask = 8
	var counts := {"loaded": 0, "unloaded": 0, "regen": 0}
	hx.chunk_loaded.connect(func(_k): counts.loaded += 1)
	hx.chunk_unloaded.connect(func(_k): counts.unloaded += 1)
	hx.regenerated.connect(func(): counts.regen += 1)
	scene_root.add_child(hx)
	await wait_frames(2)

	assert_gt(counts.loaded, 0, "HexTerrain emitted chunk_loaded")
	var found_body := false
	for ch in hx.get_children():
		if ch is HexTerrainChunk and ch.lod == 0:
			var body := ch.get_node_or_null("Body") as StaticBody3D
			if body != null:
				found_body = true
				assert_eq(body.collision_layer, 4, "HexTerrainChunk respects collision_layer")
				assert_eq(body.collision_mask, 8, "HexTerrainChunk respects collision_mask")
				break
	assert_true(found_body, "HexTerrain generated LOD 0 StaticBody3D")

	hx.generate_collision = false
	await wait_frames(1)
	for ch in hx.get_children():
		if ch is HexTerrainChunk and ch.lod == 0:
			assert_eq(ch.get_node_or_null("Body"), null, "generate_collision=false strips chunk bodies")

	hx.regenerate()
	await wait_frames(2)
	assert_gt(counts.regen, 0, "HexTerrain emitted regenerated")
	assert_gt(counts.unloaded, 0, "HexTerrain emitted chunk_unloaded on rebuild")


func test_heightmap_and_wfc_and_clipmap_reactivity() -> void:
	await wait_frames(1)
	var hm_src := NoiseHeightmapSource.new()
	var hm := HeightmapTerrain.new()
	hm.mode = HeightmapTerrain.Mode.FINITE
	hm.terrain_size = Vector2(20.0, 20.0)
	hm.mesh_resolution = Vector2i(8, 8)
	hm.source = hm_src
	hm.auto_regenerate = false
	var hm_regen := [0]
	hm.regenerated.connect(func(): hm_regen[0] += 1)
	scene_root.add_child(hm)
	assert_eq(hm_regen[0], 1, "HeightmapTerrain emitted regenerated on ready")

	hm_src.amplitude = 40.0
	assert_eq(hm_regen[0], 1, "auto_regenerate=false suppresses source.changed rebuild")
	hm.auto_regenerate = true
	hm_src.amplitude = 50.0
	assert_eq(hm_regen[0], 2, "auto_regenerate=true triggers rebuild on source.changed")

	var cm_s := ClipmapSettings.new()
	cm_s.grid_resolution = 16
	cm_s.ring_count = 2
	var cm := ClipmapTerrain.new()
	cm.settings = cm_s
	cm.generate_collision = false
	cm.auto_regenerate = false
	scene_root.add_child(cm)
	cm_s.height_scale = 42.0
	assert_near(float(cm.get_shader_material().get_shader_parameter("height_scale")), 28.0, 1e-4, "Clipmap auto_regenerate=false skips sync")
	cm.auto_regenerate = true
	cm_s.height_scale = 55.0
	assert_near(float(cm.get_shader_material().get_shader_parameter("height_scale")), 55.0, 1e-4, "Clipmap auto_regenerate=true syncs uniform")

	var wf := WfcTerrain.new()
	wf.tileset = WfcDemoTileset.create_terrain_castle_tileset()
	wf.map_size = Vector3i(4, 3, 4)
	wf.chunk_size = Vector3i(4, 3, 4)
	wf.auto_generate = false
	wf.collision_layer = 2
	wf.collision_mask = 16
	var wf_regen := [0]
	wf.regenerated.connect(func(): wf_regen[0] += 1)
	scene_root.add_child(wf)
	assert_true(wf.generate_sync(), "WfcTerrain solved")
	assert_eq(wf_regen[0], 1, "WfcTerrain emitted regenerated")
	var vis_root := wf.get_node_or_null("_WfcGenerated")
	assert_ne(vis_root, null, "_WfcGenerated exists")
	if vis_root != null:
		var checked_body := false
		for child in vis_root.get_children():
			if child is StaticBody3D:
				checked_body = true
				assert_eq(child.collision_layer, 2, "WfcTerrain collision_layer applied")
				assert_eq(child.collision_mask, 16, "WfcTerrain collision_mask applied")
		assert_true(checked_body, "WfcTerrain built collision body")
