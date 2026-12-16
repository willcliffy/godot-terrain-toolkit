extends SceneTree
## Windowed screenshot capture utility for toolkit demos.
## Usage:
##   .\godot.ps1 --path . --script res://tests/screenshot_capture.gd -- --scene=res://... --out=docs/screenshots/.../shot.png [--shot=name] [--frames=30] [--width=1280] [--height=720]

func _initialize() -> void:
	_run()


func _run() -> void:
	var scene_path := ""
	var out_path := ""
	var shot_name := ""
	var settle_frames := 30
	var width := 1280
	var height := 720

	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--scene="):
			scene_path = arg.substr("--scene=".length())
		elif arg.begins_with("--out="):
			out_path = arg.substr("--out=".length())
		elif arg.begins_with("--shot="):
			shot_name = arg.substr("--shot=".length())
		elif arg.begins_with("--frames="):
			settle_frames = maxi(2, int(arg.substr("--frames=".length())))
		elif arg.begins_with("--width="):
			width = maxi(64, int(arg.substr("--width=".length())))
		elif arg.begins_with("--height="):
			height = maxi(64, int(arg.substr("--height=".length())))

	if scene_path.is_empty() or out_path.is_empty():
		push_error("screenshot_capture: --scene= and --out= are required")
		quit(1)
		return

	DisplayServer.window_set_size(Vector2i(width, height))
	root.size = Vector2i(width, height)

	var packed := ResourceLoader.load(scene_path) as PackedScene
	if packed == null:
		push_error("screenshot_capture: failed to load scene %s" % scene_path)
		quit(1)
		return

	var instance := packed.instantiate()
	if instance == null:
		push_error("screenshot_capture: failed to instantiate %s" % scene_path)
		quit(1)
		return

	root.add_child(instance)
	await process_frame

	if not shot_name.is_empty() and instance.has_method("configure_capture"):
		await instance.configure_capture(shot_name)

	for i in settle_frames:
		await process_frame

	if instance.has_method("is_capture_ready"):
		var max_extra := 240
		while not instance.is_capture_ready() and max_extra > 0:
			max_extra -= 1
			await process_frame
		# Give a couple frames after readiness for final render pass
		await process_frame
		await process_frame

	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	if image == null or image.is_empty():
		push_error("screenshot_capture: captured empty image")
		quit(1)
		return

	var abs_out := ProjectSettings.globalize_path(out_path) if out_path.begins_with("res://") else out_path
	var parent_dir := abs_out.get_base_dir()
	if not parent_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(parent_dir)

	var err := image.save_png(abs_out)
	if err != OK:
		push_error("screenshot_capture: save_png failed (%s) for %s" % [error_string(err), abs_out])
		quit(1)
		return

	print("CAPTURED: %s (%dx%d)" % [abs_out, image.get_width(), image.get_height()])
	quit(0)
