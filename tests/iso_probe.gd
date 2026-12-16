extends SceneTree
## Headless probe run inside an isolated temporary project containing a single addon.
## Usage: godot --headless --path <tmp_project> --script res://iso_probe.gd -- <addon_name>

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		push_error("iso_probe: missing <addon_name> argument")
		quit(1)
		return
	var addon_name := args[0]
	var addon_dir := "res://addons/%s" % addon_name
	var files: Array[String] = []
	_collect_files(addon_dir, files)
	files.sort()

	if files.is_empty():
		push_error("iso_probe: no files found in %s" % addon_dir)
		quit(1)
		return

	var loaded := 0
	var failed := 0
	for path in files:
		var res := ResourceLoader.load(path)
		if res == null:
			push_error("iso_probe: failed to load %s" % path)
			failed += 1
			continue
		if res is GDScript:
			var script := res as GDScript
			if not script.can_instantiate():
				# Abstract classes (e.g. VoxelDensitySource) cannot be instantiated directly; ensure reload succeeded.
				if script.get_source_code().is_empty():
					push_error("iso_probe: empty source in %s" % path)
					failed += 1
					continue
		loaded += 1

	# Also instantiate and free the EditorPlugin script if present (without editor interface calls)
	var plugin_path := addon_dir.path_join("plugin.gd")
	var plugin_script := ResourceLoader.load(plugin_path) as GDScript
	if plugin_script == null:
		push_error("iso_probe: missing or unloadable %s" % plugin_path)
		failed += 1
	else:
		var plugin_inst := plugin_script.new()
		if plugin_inst == null:
			push_error("iso_probe: could not instantiate %s" % plugin_path)
			failed += 1
		elif plugin_inst is Node:
			plugin_inst.free()

	print("ISO_PROBE(%s): loaded=%d failed=%d" % [addon_name, loaded, failed])
	quit(1 if failed > 0 else 0)


func _collect_files(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if not name.begins_with("."):
			var full := dir_path.path_join(name)
			if dir.current_is_dir():
				_collect_files(full, out)
			else:
				var ext := name.get_extension().to_lower()
				if ext in ["gd", "gdshader", "glsl", "tres", "tscn"]:
					out.append(full)
		name = dir.get_next()
	dir.list_dir_end()
