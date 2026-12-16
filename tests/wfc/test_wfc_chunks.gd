extends ToolkitTestCase

const ChunkScript := preload("res://addons/terrain_wfc/wfc_chunk.gd")
const MapScript := preload("res://addons/terrain_wfc/wfc_map.gd")


func _sorted_vecs(arr: Array[Vector3i]) -> Array[Vector3i]:
	var out := arr.duplicate()
	out.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		if a.x != b.x:
			return a.x < b.x
		if a.y != b.y:
			return a.y < b.y
		return a.z < b.z
	)
	return out


func test_chunk_overlapping() -> void:
	# Ported from rust/src/worker/chunk_test.rs::test_get_overlapping
	var cases := [
		{
			"name": "no overlap",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 1)),
			"c2": ChunkScript.new(Vector3i(5, 5, 5), Vector3i(1, 1, 1)),
			"expected": [] as Array[Vector3i],
		},
		{
			"name": "self-contained",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 1)),
			"c2": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 1)),
			"expected": [Vector3i(0, 0, 0)] as Array[Vector3i],
		},
		{
			"name": "subset",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(3, 3, 3)),
			"c2": ChunkScript.new(Vector3i(1, 1, 1), Vector3i(3, 3, 3)),
			"expected": [
				Vector3i(1, 1, 1), Vector3i(1, 1, 2), Vector3i(1, 2, 1), Vector3i(1, 2, 2),
				Vector3i(2, 1, 1), Vector3i(2, 1, 2), Vector3i(2, 2, 1), Vector3i(2, 2, 2),
			] as Array[Vector3i],
		},
		{
			"name": "y-overlap",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(2, 2, 2)),
			"c2": ChunkScript.new(Vector3i(0, 1, 0), Vector3i(2, 3, 2)),
			"expected": [
				Vector3i(0, 1, 0), Vector3i(0, 1, 1), Vector3i(1, 1, 0), Vector3i(1, 1, 1),
			] as Array[Vector3i],
		},
		{
			"name": "x-overlap",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(2, 2, 2)),
			"c2": ChunkScript.new(Vector3i(1, 0, 0), Vector3i(3, 2, 2)),
			"expected": [
				Vector3i(1, 0, 0), Vector3i(1, 0, 1), Vector3i(1, 1, 0), Vector3i(1, 1, 1),
			] as Array[Vector3i],
		},
		{
			"name": "z-overlap",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(2, 2, 2)),
			"c2": ChunkScript.new(Vector3i(0, 0, 1), Vector3i(2, 2, 3)),
			"expected": [
				Vector3i(0, 0, 1), Vector3i(0, 1, 1), Vector3i(1, 0, 1), Vector3i(1, 1, 1),
			] as Array[Vector3i],
		},
	]

	for c in cases:
		var got := _sorted_vecs(c.c1.get_overlapping(c.c2))
		var exp := _sorted_vecs(c.expected)
		assert_eq(got, exp, c.name)


func test_chunk_neighbors() -> void:
	# Ported from rust/src/worker/chunk_test.rs::test_get_neighbors
	var cases := [
		{
			"name": "no neighbors",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 1)),
			"c2": ChunkScript.new(Vector3i(5, 5, 5), Vector3i(1, 1, 1)),
			"expected": [] as Array[Vector3i],
		},
		{
			"name": "same chunk",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 1)),
			"c2": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 1)),
			"expected": [] as Array[Vector3i],
		},
		{
			"name": "+x neighbor",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(2, 1, 1)),
			"c2": ChunkScript.new(Vector3i(1, 0, 0), Vector3i(2, 1, 1)),
			"expected": [Vector3i(2, 0, 0)] as Array[Vector3i],
		},
		{
			"name": "+y neighbor",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 2, 1)),
			"c2": ChunkScript.new(Vector3i(0, 1, 0), Vector3i(1, 2, 1)),
			"expected": [Vector3i(0, 2, 0)] as Array[Vector3i],
		},
		{
			"name": "+z neighbor",
			"c1": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 2)),
			"c2": ChunkScript.new(Vector3i(0, 0, 1), Vector3i(1, 1, 2)),
			"expected": [Vector3i(0, 0, 2)] as Array[Vector3i],
		},
		{
			"name": "-x neighbor",
			"c1": ChunkScript.new(Vector3i(1, 0, 0), Vector3i(2, 1, 1)),
			"c2": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(2, 1, 1)),
			"expected": [Vector3i(0, 0, 0)] as Array[Vector3i],
		},
		{
			"name": "-y neighbor",
			"c1": ChunkScript.new(Vector3i(0, 1, 0), Vector3i(1, 2, 1)),
			"c2": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 2, 1)),
			"expected": [Vector3i(0, 0, 0)] as Array[Vector3i],
		},
		{
			"name": "-z neighbor",
			"c1": ChunkScript.new(Vector3i(0, 0, 1), Vector3i(1, 1, 2)),
			"c2": ChunkScript.new(Vector3i(0, 0, 0), Vector3i(1, 1, 2)),
			"expected": [Vector3i(0, 0, 0)] as Array[Vector3i],
		},
	]

	for c in cases:
		var got := _sorted_vecs(c.c1.get_neighbors(c.c2, 1))
		var exp := _sorted_vecs(c.expected)
		assert_eq(got, exp, c.name)


func test_chunk_grid_coverage_and_overlap() -> void:
	var map_size := Vector3i(10, 5, 10)
	var chunk_size := Vector3i(6, 5, 6)
	var overlap := 2
	var chunks: Array = MapScript.build_chunks(map_size, chunk_size, overlap)

	# Along X and Z: [0, 6) and [4, 10) -> 2x1x2 = 4 chunks
	assert_eq(chunks.size(), 4, "expected 4 overlapping chunks for 10x5x10 with 6x5x6 overlap 2")

	var covered := {}
	for ch in chunks:
		for pos in ch.get_all_cells():
			covered[pos] = int(covered.get(pos, 0)) + 1

	assert_eq(covered.size(), 10 * 5 * 10, "all map cells must be covered")
	# Overlap strip x in [4, 6) or z in [4, 6) appears in multiple chunks
	assert_eq(int(covered[Vector3i(4, 2, 4)]), 4, "center overlap intersection belongs to all 4 chunks")
	assert_eq(int(covered[Vector3i(0, 2, 0)]), 1, "outer corner belongs to 1 chunk")
