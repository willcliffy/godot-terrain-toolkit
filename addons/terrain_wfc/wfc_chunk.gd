extends RefCounted
## Internal chunk region helper for chunked 3D WFC.
## Handles bounds containment, chunk-to-chunk overlap queries, neighbor shell queries,
## lowest-entropy selection, and iterative AC-3 propagation within the chunk.

const CellScript := preload("wfc_cell.gd")

const DIR_VECTORS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(0, 0, -1),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
]

var position: Vector3i
var size: Vector3i


func _init(pos: Vector3i, chunk_size: Vector3i) -> void:
	position = pos
	size = chunk_size


func contains(pos: Vector3i) -> bool:
	var end := position + size
	return (
		pos.x >= position.x and pos.x < end.x
		and pos.y >= position.y and pos.y < end.y
		and pos.z >= position.z and pos.z < end.z
	)


func get_all_cells() -> Array[Vector3i]:
	var cells: Array[Vector3i] = []
	var end := position + size
	for x in range(position.x, end.x):
		for y in range(position.y, end.y):
			for z in range(position.z, end.z):
				cells.append(Vector3i(x, y, z))
	return cells


## Returns all grid coordinates belonging to both `self` and `other`.
func get_overlapping(other) -> Array[Vector3i]:
	var self_end := position + size
	var other_end: Vector3i = other.position + other.size

	var start_x := maxi(position.x, other.position.x)
	var end_x := mini(self_end.x, other_end.x)
	var start_y := maxi(position.y, other.position.y)
	var end_y := mini(self_end.y, other_end.y)
	var start_z := maxi(position.z, other.position.z)
	var end_z := mini(self_end.z, other_end.z)

	var overlap: Array[Vector3i] = []
	if start_x >= end_x or start_y >= end_y or start_z >= end_z:
		return overlap

	for x in range(start_x, end_x):
		for y in range(start_y, end_y):
			for z in range(start_z, end_z):
				overlap.append(Vector3i(x, y, z))
	return overlap


## Returns cells in `other` that are outside `self` and within Manhattan step `n`
## along a cardinal axis of a cell in `self`.
func get_neighbors(other, n: int = 1) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var other_end: Vector3i = other.position + other.size
	for x in range(other.position.x, other_end.x):
		for y in range(other.position.y, other_end.y):
			for z in range(other.position.z, other_end.z):
				var p := Vector3i(x, y, z)
				if contains(p):
					continue
				if not get_cell_neighbors(p, n).is_empty():
					out.append(p)
	return out


## Returns all cells within `self` that are 1..n steps away from `cell_pos` along the 6 cardinal axes.
func get_cell_neighbors(cell_pos: Vector3i, n: int = 1) -> Array[Vector3i]:
	var neighbors: Array[Vector3i] = []
	for d in DIR_VECTORS:
		for step in range(1, n + 1):
			var candidate := cell_pos + d * step
			if contains(candidate):
				neighbors.append(candidate)
	return neighbors


func select_lowest_entropy(map_ref, rng: RandomNumberGenerator) -> Vector3i:
	var best_entropy := 0x7FFFFFFF
	var candidates: Array[Vector3i] = []
	var end := position + size

	for x in range(position.x, end.x):
		for y in range(position.y, end.y):
			for z in range(position.z, end.z):
				var pos := Vector3i(x, y, z)
				var cell = map_ref.get_cell(pos)
				if cell == null:
					continue
				var e: int = cell.entropy
				if e <= 1 or e > best_entropy:
					continue
				if e < best_entropy:
					best_entropy = e
					candidates.clear()
					candidates.append(pos)
				else:
					candidates.append(pos)

	if candidates.is_empty():
		return Vector3i(-1, -1, -1)
	if candidates.size() == 1:
		return candidates[0]
	return candidates[rng.randi_range(0, candidates.size() - 1)]


func has_contradiction(map_ref) -> bool:
	var end := position + size
	for x in range(position.x, end.x):
		for y in range(position.y, end.y):
			for z in range(position.z, end.z):
				var cell = map_ref.get_cell(Vector3i(x, y, z))
				if cell != null and cell.entropy == 0:
					return true
	return false


## Iterative AC-3 propagation inside this chunk from `seed_positions`.
## Returns `true` if consistent, `false` if any cell hit 0 possibilities (contradiction).
## Note: `seed_positions` may include collapsed border cells outside the chunk; targets are
## restricted to cells inside `self`.
func propagate(
	seed_positions: Array[Vector3i],
	map_ref,
	changed_out: Array[Vector3i],
	track_changes: bool = true
) -> bool:
	var queue: Array[Vector3i] = []
	var in_queue := {}
	for p in seed_positions:
		if map_ref.in_bounds(p) and not in_queue.has(p):
			queue.append(p)
			in_queue[p] = true

	var word_count: int = map_ref.word_count
	var neighbor_masks: Array = map_ref.neighbor_masks
	var allowed := CellScript.make_empty_mask(word_count)
	var head := 0

	while head < queue.size():
		var pos := queue[head]
		head += 1
		in_queue.erase(pos)

		var cell = map_ref.get_cell(pos)
		if cell == null:
			continue
		if cell.entropy == 0:
			return false

		for d_idx in 6:
			var npos := pos + DIR_VECTORS[d_idx]
			if not contains(npos):
				continue
			var ncell = map_ref.get_cell(npos)
			if ncell == null:
				continue
			if ncell.entropy == 0:
				return false

			if cell.entropy == 1:
				var single_mask: PackedInt32Array = neighbor_masks[cell.collapsed_index][d_idx]
				var res: int = ncell.intersect_mask(single_mask)
				if res == -1:
					return false
				if res == 1:
					if track_changes:
						changed_out.append(npos)
					if not in_queue.has(npos):
						queue.append(npos)
						in_queue[npos] = true
			else:
				allowed.fill(0)
				var cmask: PackedInt32Array = cell.mask
				for w in word_count:
					var word := cmask[w]
					var base := w * CellScript.BITS_PER_WORD
					while word != 0:
						var lsb := word & -word
						var bit := CellScript._ctz30(lsb)
						var pidx := base + bit
						var p_neigh: PackedInt32Array = neighbor_masks[pidx][d_idx]
						for mw in word_count:
							allowed[mw] |= p_neigh[mw]
						word &= word - 1

				var res: int = ncell.intersect_mask(allowed)
				if res == -1:
					return false
				if res == 1:
					if track_changes:
						changed_out.append(npos)
					if not in_queue.has(npos):
						queue.append(npos)
						in_queue[npos] = true

	return true
