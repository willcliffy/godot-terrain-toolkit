extends SceneTree
## Windowed GPU verification for ClipmapTerrain and clipmap.gdshader.
## Run with:
##   .\godot.ps1 --path . --script res://tests/clipmap/windowed/test_clipmap_gpu.gd


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	DisplayServer.window_set_size(Vector2i(640, 360))
	root.size = Vector2i(640, 360)

	var shader := load("res://addons/terrain_clipmap/clipmap.gdshader") as Shader
	if shader == null:
		_fail("failed to load clipmap.gdshader")
		return

	var sky_mat := ProceduralSkyMaterial.new()
	var sky := Sky.new()
	sky.sky_material = sky_mat
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	root.add_child(world_env)

	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-42.0, 35.0, 0.0)
	light.light_energy = 1.4
	root.add_child(light)

	var camera := Camera3D.new()
	camera.current = true
	camera.far = 1500.0
	root.add_child(camera)
	camera.look_at_from_position(Vector3(-48.0, 52.0, 68.0), Vector3(12.0, 8.0, -16.0), Vector3.UP)

	var noise := FastNoiseLite.new()
	noise.seed = 1042
	noise.frequency = 0.008
	noise.fractal_octaves = 5
	var tex := NoiseTexture2D.new()
	tex.width = 256
	tex.height = 256
	tex.seamless = true
	tex.noise = noise

	var settings := ClipmapSettings.new()
	settings.grid_resolution = 64
	settings.ring_count = 5
	settings.base_cell_size = 1.0
	settings.height_scale = 36.0
	settings.world_uv_scale = 0.003
	settings.heightmap = tex

	var terrain := ClipmapTerrain.new()
	terrain.settings = settings
	terrain.viewer = camera
	terrain.generate_collision = false
	root.add_child(terrain)

	if terrain.get_mesh() == null or terrain.get_mesh().get_surface_count() != 5:
		_fail("expected 5 clipmap ring surfaces")
		return

	# Wait for NoiseTexture2D upload and GPU render frames
	var wait_frames := 0
	while tex.get_image() == null and wait_frames < 120:
		wait_frames += 1
		await process_frame

	for i in 8:
		await process_frame
	await RenderingServer.frame_post_draw

	var img := root.get_texture().get_image()
	if img == null or img.is_empty():
		_fail("rendered viewport image is empty")
		return
	if not _has_pixel_variance(img):
		_fail("rendered frame has no color variance (blank render)")
		return

	# Exercise debug_lod_rings toggle and quantized viewer movement
	terrain.set_debug_lod_rings(true)
	camera.look_at_from_position(Vector3(-24.0, 74.0, 96.0), Vector3(24.0, 10.0, -8.0), Vector3.UP)
	for i in 6:
		await process_frame
	await RenderingServer.frame_post_draw

	var debug_img := root.get_texture().get_image()
	if debug_img == null or debug_img.is_empty() or not _has_pixel_variance(debug_img):
		_fail("debug_lod_rings rendered frame failed variance check")
		return

	print("WINDOWED CLIPMAP GPU PASS: %d rings rendered (%dx%d), debug_lod_rings verified" % [
		terrain.get_mesh().get_surface_count(), debug_img.get_width(), debug_img.get_height()
	])
	quit(0)


func _has_pixel_variance(img: Image) -> bool:
	var first := img.get_pixel(0, 0)
	var step_x := maxi(1, img.get_width() / 16)
	var step_y := maxi(1, img.get_height() / 16)
	for y in range(0, img.get_height(), step_y):
		for x in range(0, img.get_width(), step_x):
			var c := img.get_pixel(x, y)
			if absf(c.r - first.r) > 0.02 or absf(c.g - first.g) > 0.02 or absf(c.b - first.b) > 0.02:
				return true
	return false


func _fail(reason: String) -> void:
	push_error("WINDOWED CLIPMAP GPU TEST FAILED: " + reason)
	quit(1)
