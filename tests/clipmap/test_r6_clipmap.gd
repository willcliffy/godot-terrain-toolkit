extends ToolkitTestCase
## Regression tests for R6 ClipmapTerrain polish:
## grid_resolution setter snapping, non-identity transform configuration warning,
## and removal of unused world_offset uniform.


func test_grid_resolution_setter_snaps_multiple_of_four() -> void:
	var s := ClipmapSettings.new()
	s.grid_resolution = 10
	assert_eq(s.grid_resolution, 12, "grid_resolution=10 snaps up to 12")
	s.grid_resolution = 3
	assert_eq(s.grid_resolution, 8, "grid_resolution<8 clamps to 8")
	s.grid_resolution = 32
	assert_eq(s.grid_resolution, 32, "multiple of 4 preserved")
	assert_eq(s.grid_resolution, s.effective_grid_resolution(), "serialized property matches effective_grid_resolution")


func test_transform_warning_and_no_world_offset_uniform() -> void:
	var terrain := ClipmapTerrain.new()
	var s := ClipmapSettings.new()
	s.grid_resolution = 16
	s.ring_count = 2
	terrain.settings = s
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	var mat := terrain.get_shader_material()
	assert_ne(mat, null, "shader material initialized")
	if mat != null and mat.shader != null:
		var has_world_offset := false
		for u in mat.shader.get_shader_uniform_list():
			if u.name == "world_offset":
				has_world_offset = true
		assert_false(has_world_offset, "unused world_offset uniform removed from clipmap.gdshader")

	var base_warnings := terrain._get_configuration_warnings()
	var had_transform_warn := false
	for w in base_warnings:
		if "Non-identity rotation" in w:
			had_transform_warn = true
	assert_false(had_transform_warn, "identity transform emits no rotation/scale warning")

	terrain.rotation_degrees = Vector3(0.0, 25.0, 0.0)
	var rot_warnings := terrain._get_configuration_warnings()
	var saw_rot_warn := false
	for w in rot_warnings:
		if "Non-identity rotation" in w:
			saw_rot_warn = true
	assert_true(saw_rot_warn, "rotation triggers ClipmapTerrain configuration warning")

	terrain.rotation = Vector3.ZERO
	terrain.scale = Vector3(2.0, 1.0, 1.0)
	var scale_warnings := terrain._get_configuration_warnings()
	var saw_scale_warn := false
	for w in scale_warnings:
		if "non-uniform scale" in w:
			saw_scale_warn = true
	assert_true(saw_scale_warn, "non-uniform scale triggers ClipmapTerrain configuration warning")
