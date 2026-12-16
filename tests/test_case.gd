class_name ToolkitTestCase
extends RefCounted
## Base class for toolkit tests. Subclasses add `test_*` methods (sync or async with `await`).
## The runner sets `tree` and `scene_root` before each test method.

var tree: SceneTree
## Fresh Node under the root for scene work; freed by the runner after each test.
var scene_root: Node
var failures: Array[String] = []
var assertions := 0


func assert_true(cond: bool, msg: String = "") -> bool:
	assertions += 1
	if not cond:
		failures.append("assert_true failed: %s" % msg)
	return cond


func assert_false(cond: bool, msg: String = "") -> bool:
	assertions += 1
	if cond:
		failures.append("assert_false failed: %s" % msg)
	return not cond


func assert_eq(a: Variant, b: Variant, msg: String = "") -> bool:
	assertions += 1
	if a != b:
		failures.append("assert_eq failed: %s != %s %s" % [str(a), str(b), msg])
		return false
	return true


func assert_ne(a: Variant, b: Variant, msg: String = "") -> bool:
	assertions += 1
	if a == b:
		failures.append("assert_ne failed: %s == %s %s" % [str(a), str(b), msg])
		return false
	return true


func assert_near(a: float, b: float, eps: float, msg: String = "") -> bool:
	assertions += 1
	if absf(a - b) > eps:
		failures.append("assert_near failed: %s vs %s (eps %s) %s" % [a, b, eps, msg])
		return false
	return true


func assert_gt(a: float, b: float, msg: String = "") -> bool:
	assertions += 1
	if not (a > b):
		failures.append("assert_gt failed: %s <= %s %s" % [a, b, msg])
		return false
	return true


func assert_lt(a: float, b: float, msg: String = "") -> bool:
	assertions += 1
	if not (a < b):
		failures.append("assert_lt failed: %s >= %s %s" % [a, b, msg])
		return false
	return true


func wait_frames(n: int) -> void:
	for i in n:
		await tree.process_frame


## Waits (process frames) until `cond.call()` is true. Returns false on timeout.
func wait_until(cond: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while not cond.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await tree.process_frame
	return true
