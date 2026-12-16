extends ToolkitTestCase

## Round-trip test for the GBT sublattice partition (HEX_TERRAIN_PLAN §1).
## For each chunk_level (1, 2, 3), verifies over a region of cells:
## (a) chunk_of is stable;
## (b) every cell is in chunk_cells(chunk_of(cell));
## (c) chunks partition the region with no cell in two chunks;
## (d) interior chunk sizes all equal 7^level.


func test_partition_levels() -> void:
	for level in [1, 2, 3]:
		_check_level(level)


func _check_level(level: int) -> void:
	var terrain := HexTerrain.new()
	terrain.chunk_level = level
	var expected := int(pow(7, level))

	var span: int = 5 * terrain.partition_ring() + 6
	var lo := -span
	var hi := span

	# (a) Stability + collect ownership.
	var owner_of := {}
	var seen_centers := {}
	for q in range(lo, hi + 1):
		for r in range(lo, hi + 1):
			var c := Vector2i(q, r)
			var ctr: Vector2i = terrain.chunk_of(c)
			assert_eq(terrain.chunk_of(c), ctr, "L%d unstable chunk_of at %s" % [level, c])
			owner_of[c] = ctr
			seen_centers[ctr] = true

	# (b) Membership: each center maps to itself; each cell is in its chunk_cells.
	for ctr in seen_centers.keys():
		assert_eq(terrain.chunk_of(ctr), ctr, "L%d center %s does not map to itself" % [level, ctr])
	var member_fail := 0
	for c in owner_of.keys():
		var cells: Array = terrain.chunk_cells(owner_of[c])
		if not cells.has(c):
			member_fail += 1
	assert_eq(member_fail, 0, "L%d cells missing from chunk_cells()" % level)

	# (c) Partition / no overlap.
	var claimed := {}
	var overlap := 0
	for ctr in seen_centers.keys():
		for c in terrain.chunk_cells(ctr):
			if claimed.has(c) and claimed[c] != ctr:
				overlap += 1
			claimed[c] = ctr
	assert_eq(overlap, 0, "L%d cells claimed by multiple chunks" % level)

	# (d) Size clustering: interior chunks have exactly 7^level cells.
	var interior_centers := 0
	var size_ok := 0
	for ctr in seen_centers.keys():
		var cells: Array = terrain.chunk_cells(ctr)
		var inside := true
		for c in cells:
			if c.x < lo or c.x > hi or c.y < lo or c.y > hi:
				inside = false
				break
		if inside:
			interior_centers += 1
			if cells.size() == expected:
				size_ok += 1
	assert_gt(float(interior_centers), 0.0, "L%d expected at least one interior chunk" % level)
	assert_eq(size_ok, interior_centers, "L%d interior chunks not all %d cells" % [level, expected])

	terrain.free()
