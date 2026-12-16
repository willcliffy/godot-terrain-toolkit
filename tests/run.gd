extends SceneTree
## Unified headless test runner for godot-terrain-toolkit.
## Usage:
##   .\godot.ps1 --headless --path . --script res://tests/run.gd [-- --filter=<substr>] [--self-check] [--self-check-fail]
## Exits 0 only if at least one test ran and every test passed.

const DEFAULT_TIMEOUT_S := 60.0

var _passed := 0
var _failed := 0


func _initialize() -> void:
	_run_all()


func _run_all() -> void:
	await process_frame
	var filter := ""
	var self_check := false
	var self_check_fail := false
	var timeout_s := DEFAULT_TIMEOUT_S

	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--filter="):
			filter = arg.substr("--filter=".length())
		elif arg == "--self-check":
			self_check = true
		elif arg == "--self-check-fail":
			self_check_fail = true
		elif arg.begins_with("--timeout="):
			timeout_s = maxf(1.0, float(arg.substr("--timeout=".length())))

	if self_check_fail:
		_fail("self-check-fail requested")
		print("TESTS: %d passed, %d failed" % [_passed, _failed])
		quit(1)
		return

	if self_check:
		var tc := ToolkitTestCase.new()
		tc.tree = self
		tc.assert_true(true, "self-check true")
		tc.assert_eq(2 + 2, 4, "self-check math")
		tc.assert_near(1.0, 1.001, 0.01, "self-check near")
		if tc.failures.is_empty():
			_passed += 1
			print("PASS  runner::self_check")
			print("TESTS: %d passed, %d failed" % [_passed, _failed])
			quit(0)
		else:
			_failed += 1
			for msg in tc.failures:
				print("FAIL  runner::self_check -> ", msg)
			print("TESTS: %d passed, %d failed" % [_passed, _failed])
			quit(1)
		return

	var files: Array[String] = []
	_collect_test_files("res://tests", files)
	files.sort()

	for path in files:
		var rel := path.trim_prefix("res://tests/")
		var script := load(path) as GDScript
		if script == null or not script.can_instantiate():
			_fail("%s: failed to load or compile GDScript" % rel)
			continue
		var methods: Array[String] = []
		for m in script.get_script_method_list():
			if String(m.name).begins_with("test_"):
				methods.append(m.name)
		for m in methods:
			var id := "%s::%s" % [rel, m]
			if filter != "" and id.find(filter) == -1:
				continue
			await _run_test(script, id, m, timeout_s)

	if _passed == 0 and _failed == 0:
		_fail("No tests matched filter '%s'" % filter)

	print("TESTS: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _collect_test_files(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		push_error("Cannot open test directory: %s" % dir_path)
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if not name.begins_with("."):
			var full := dir_path.path_join(name)
			if dir.current_is_dir():
				if name != "windowed":
					_collect_test_files(full, out)
			elif name.begins_with("test_") and name.ends_with(".gd") and name != "test_case.gd":
				out.append(full)
		name = dir.get_next()
	dir.list_dir_end()


func _run_test(script: GDScript, id: String, method: String, timeout_s: float) -> void:
	var test: Variant = script.new()
	if not (test is ToolkitTestCase):
		_fail("%s: script does not extend ToolkitTestCase" % id)
		return
	test.tree = self
	test.scene_root = Node.new()
	root.add_child(test.scene_root)
	var state := {"done": false}
	_invoke(test, method, state)
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	var timed_out := false
	while not state.done:
		if Time.get_ticks_msec() > deadline:
			timed_out = true
			break
		await process_frame
	if timed_out:
		test.failures.append("timed out after %ss" % timeout_s)
	if test.failures.is_empty():
		_passed += 1
		print("PASS  ", id)
	else:
		_failed += 1
		print("FAIL  ", id)
		for msg in test.failures:
			print("      ", msg)
	if not timed_out and is_instance_valid(test.scene_root):
		test.scene_root.queue_free()
		await process_frame


func _invoke(test: Object, method: String, state: Dictionary) -> void:
	await test.call(method)
	state.done = true


func _fail(msg: String) -> void:
	_failed += 1
	print("FAIL  ", msg)
