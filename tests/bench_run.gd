extends SceneTree
## Unified headless benchmark runner for godot-terrain-toolkit.
## Usage:
##   .\godot.ps1 --headless --path . --script res://tests/bench_run.gd ['--' --filter=<substr> --out=<json_path>]

var _all_results: Array[Dictionary] = []
var _errors := 0


func _initialize() -> void:
	_run_all()


func _run_all() -> void:
	await process_frame
	var filter := ""
	var out_path := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--filter="):
			filter = arg.substr("--filter=".length())
		elif arg.begins_with("--out="):
			out_path = arg.substr("--out=".length())

	var files: Array[String] = []
	_collect_bench_files("res://tests", files)
	files.sort()

	for path in files:
		var rel := path.trim_prefix("res://tests/")
		if rel == "bench_case.gd" or rel == "bench_run.gd":
			continue
		var script := load(path) as GDScript
		if script == null or not script.can_instantiate():
			_errors += 1
			push_error("BENCH LOAD FAILED: %s" % rel)
			continue
		if not script.get_base_script() == ToolkitBenchCase:
			var probe = script.new()
			if not (probe is ToolkitBenchCase):
				continue

		var methods: Array[String] = []
		for m in script.get_script_method_list():
			if String(m.name).begins_with("bench_"):
				methods.append(m.name)
		for m in methods:
			var id := "%s::%s" % [rel, m]
			if filter != "" and id.find(filter) == -1:
				continue
			await _run_bench(script, id, m)

	print("\nBENCHMARKS COMPLETE: %d suites/cases recorded, %d errors" % [_all_results.size(), _errors])
	if not out_path.is_empty():
		_write_json(out_path)
	quit(1 if _errors > 0 else 0)


func _collect_bench_files(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if not name.begins_with("."):
			var full := dir_path.path_join(name)
			if dir.current_is_dir():
				if name != "windowed":
					_collect_bench_files(full, out)
			elif name.begins_with("bench_") and name.ends_with(".gd"):
				out.append(full)
		name = dir.get_next()
	dir.list_dir_end()


func _run_bench(script: GDScript, id: String, method: String) -> void:
	var bench: ToolkitBenchCase = script.new()
	bench.tree = self
	bench.scene_root = Node3D.new()
	bench.scene_root.name = "BenchRoot"
	root.add_child(bench.scene_root)

	await bench.call(method)
	for entry in bench.results:
		var rec := entry.duplicate()
		rec["id"] = id
		_all_results.append(rec)
		var extra_parts: Array[String] = []
		for k in ["wall_ms", "chunks", "nodes", "ops_per_sec"]:
			if rec.has(k):
				extra_parts.append("%s=%s" % [k, str(rec[k])])
		var extra_str := (" | " + ", ".join(extra_parts)) if not extra_parts.is_empty() else ""
		print("BENCH %-48s median=%.2fms  p95=%.2fms  max=%.2fms  mean=%.2fms%s" % [
			"%s [%s]" % [id, rec.get("name", "")],
			float(rec.get("median_ms", 0.0)),
			float(rec.get("p95_ms", 0.0)),
			float(rec.get("max_ms", 0.0)),
			float(rec.get("mean_ms", 0.0)),
			extra_str,
		])

	if is_instance_valid(bench.scene_root):
		bench.scene_root.free()
		await process_frame


func _write_json(path: String) -> void:
	var abs_out := ProjectSettings.globalize_path(path) if path.begins_with("res://") else path
	var parent_dir := abs_out.get_base_dir()
	if not parent_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(parent_dir)
	var payload := {
		"godot_version": Engine.get_version_info().get("string", ""),
		"cpu_count": OS.get_processor_count(),
		"results": _all_results,
	}
	var f := FileAccess.open(abs_out, FileAccess.WRITE)
	if f == null:
		push_error("bench_run: failed to open %s for write" % abs_out)
		_errors += 1
		return
	f.store_string(JSON.stringify(payload, "\t"))
	f.close()
	print("WROTE BENCH JSON: ", abs_out)
