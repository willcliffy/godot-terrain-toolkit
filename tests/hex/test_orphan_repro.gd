extends ToolkitTestCase

## Regression test for the chunk-orphan bug: two _rebuild() calls in the same
## frame must coalesce cleanly so chunk child nodes match tracked tables, and
## moving the focus far away with cache_budget_mb = 0 must leave zero visible
## chunk nodes.


func test_double_rebuild_coalesces_and_unloads_cleanly() -> void:
	await wait_frames(1)

	var terrain := HexTerrain.new()
	terrain.max_chunk_builds_per_frame = 100000
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	await wait_frames(1)

	var count_children := func() -> int:
		var n := 0
		for child in terrain.get_children():
			if child is HexTerrainChunk and not child.is_queued_for_deletion():
				n += 1
		return n

	terrain.regenerate()
	terrain.regenerate()
	await wait_frames(2)

	var tracked: int = terrain.active_chunk_count() + terrain.parked_chunk_count()
	var children: int = count_children.call()
	assert_gt(float(tracked), 0.0, "rebuild built nothing")
	assert_eq(children, tracked, "orphan chunk nodes detected (children != tracked)")

	var pivot := Node3D.new()
	terrain.add_child(pivot)
	pivot.position = Vector3(50000, 0, 50000)
	terrain.viewer = pivot
	terrain.max_chunk_builds_per_frame = 0
	terrain.cache_budget_mb = 0
	terrain.reconcile_now()
	await wait_frames(1)

	var visible_left := 0
	for child in terrain.get_children():
		if child is HexTerrainChunk and child.visible and not child.is_queued_for_deletion():
			visible_left += 1
	assert_eq(visible_left, 0, "chunk nodes failed to unload")
