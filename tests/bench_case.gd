extends RefCounted
class_name ToolkitBenchCase
## Base class for deterministic performance benchmarks discovered by tests/bench_run.gd.

var tree: SceneTree
var scene_root: Node
var results: Array[Dictionary] = []


func wait_frames(n: int) -> void:
	for _i in n:
		await tree.process_frame


func wait_until(pred: Callable, timeout_s: float = 30.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while not pred.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await tree.process_frame
	return true


func record_samples(bench_name: String, samples_ms: Array[float], extra: Dictionary = {}) -> Dictionary:
	var sorted := samples_ms.duplicate()
	sorted.sort()
	var n := sorted.size()
	var total := 0.0
	for v in sorted:
		total += v
	var mean_v := total / float(n) if n > 0 else 0.0
	var median_v := 0.0
	var p95_v := 0.0
	var min_v := 0.0
	var max_v := 0.0
	if n > 0:
		min_v = sorted[0]
		max_v = sorted[n - 1]
		if n % 2 == 1:
			median_v = sorted[n / 2]
		else:
			median_v = 0.5 * (sorted[n / 2 - 1] + sorted[n / 2])
		var p95_idx := clampi(int(ceil(0.95 * float(n))) - 1, 0, n - 1)
		p95_v = sorted[p95_idx]

	var entry := {
		"name": bench_name,
		"samples": n,
		"min_ms": min_v,
		"median_ms": median_v,
		"p95_ms": p95_v,
		"max_ms": max_v,
		"mean_ms": mean_v,
		"total_ms": total,
	}
	for k in extra:
		entry[k] = extra[k]
	results.append(entry)
	return entry


func measure_callable(
	bench_name: String,
	fn: Callable,
	warmup: int = 1,
	iters: int = 5,
	extra: Dictionary = {}
) -> Dictionary:
	for _w in warmup:
		fn.call()
	var samples: Array[float] = []
	samples.resize(iters)
	for i in iters:
		var t0 := Time.get_ticks_usec()
		fn.call()
		samples[i] = float(Time.get_ticks_usec() - t0) / 1000.0
	return record_samples(bench_name, samples, extra)
