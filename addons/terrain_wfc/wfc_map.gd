extends RefCounted
## Internal chunked 3D WFC map solver.
## Manages the 3D cell grid, overlapping chunk generation, boundary constraints,
## seeded RNG determinism, and bounded contradiction retry/recovery.

const CellScript := preload("wfc_cell.gd")
const ChunkScript := preload("wfc_chunk.gd")

const DIR_POS_Y := 4
const DIR_NEG_Y := 5

var tileset: WfcTileset
var size: Vector3i
var chunk_size: Vector3i
var chunk_overlap: int
var base_seed: int
var max_retries: int

var proto_count: int = 0
var word_count: int = 1
var proto_weights: PackedFloat32Array = PackedFloat32Array()
## neighbor_masks[proto_idx][dir_idx] -> PackedInt32Array
var neighbor_masks: Array = []

var _cells: Array = []
var chunks: Array = []
var current_chunk_index: int = 0
var _chunk_prepared: bool = false
var _chunk_retries: int = 0
var _map_retries: int = 0
var _max_map_retries: int = 6
var _chunk_snapshot: Dictionary = {}
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

var _role_masks: Dictionary = {}
var finished: bool = false
var failed_cells: int = 0
var total_retries: int = 0


func _init(
	p_tileset: WfcTileset,
	p_size: Vector3i,
	p_chunk_size: Vector3i,
	p_chunk_overlap: int,
	p_seed: int,
	p_max_retries: int = 16
) -> void:
	tileset = p_tileset
	size = Vector3i(maxi(1, p_size.x), maxi(1, p_size.y), maxi(1, p_size.z))
	chunk_size = Vector3i(maxi(1, p_chunk_size.x), maxi(1, p_chunk_size.y), maxi(1, p_chunk_size.z))
	chunk_overlap = maxi(0, p_chunk_overlap)
	base_seed = p_seed
	max_retries = maxi(0, p_max_retries)

	_compile_tileset_tables()
	chunks = build_chunks(size, chunk_size, chunk_overlap)
	_reset_map(base_seed)


func _compile_tileset_tables() -> void:
	if tileset == null or tileset.prototypes.is_empty():
		proto_count = 0
		word_count = 1
		return

	tileset.ensure_indexed()
	var protos := tileset.prototypes
	proto_count = protos.size()
	word_count = CellScript.word_count_for(proto_count)

	proto_weights.resize(proto_count)
	neighbor_masks.clear()
	neighbor_masks.resize(proto_count)

	for i in proto_count:
		var p := protos[i]
		proto_weights[i] = maxf(p.weight, 0.0001) if p != null else 1.0
		var dirs: Array = []
		dirs.resize(6)
		for d in 6:
			var m := CellScript.make_empty_mask(word_count)
			if p != null:
				for nidx in p.valid_neighbor_indices[d]:
					CellScript.set_bit(m, nidx)
			dirs[d] = m
		neighbor_masks[i] = dirs

	_build_boundary_role_masks()


func _build_boundary_role_masks() -> void:
	_role_masks.clear()
	var protos := tileset.prototypes
	var empty_indices := tileset.get_empty_indices()

	for is_bottom in [false, true]:
		for is_top in [false, true]:
			var m := CellScript.make_full_mask(proto_count)
			for i in proto_count:
				var p := protos[i]
				if p == null:
					CellScript.clear_bit(m, i)
					continue
				if not is_bottom and "bottom" in p.constrain_to:
					CellScript.clear_bit(m, i)
					continue
				if is_bottom and "bottom" in p.constrain_from:
					CellScript.clear_bit(m, i)
					continue
				if not is_top and "top" in p.constrain_to:
					CellScript.clear_bit(m, i)
					continue
				if is_top and "top" in p.constrain_from:
					CellScript.clear_bit(m, i)
					continue
				if is_top and tileset.cap_top_with_empty and not empty_indices.is_empty():
					if not _allows_any(p.valid_neighbor_indices[DIR_POS_Y], empty_indices):
						CellScript.clear_bit(m, i)
						continue
				if is_bottom and tileset.cap_bottom_with_empty and not empty_indices.is_empty():
					if not _allows_any(p.valid_neighbor_indices[DIR_NEG_Y], empty_indices):
						CellScript.clear_bit(m, i)
						continue
			_role_masks[_role_key(is_bottom, is_top)] = m


func _allows_any(indices: PackedInt32Array, targets: PackedInt32Array) -> bool:
	for t in targets:
		if t in indices:
			return true
	return false


func _role_key(is_bottom: bool, is_top: bool) -> int:
	return (1 if is_bottom else 0) | (2 if is_top else 0)


func get_initial_mask_for_y(y: int) -> PackedInt32Array:
	var is_bottom := (y == 0)
	var is_top := (y == size.y - 1)
	return _role_masks[_role_key(is_bottom, is_top)]


func _reset_map(run_seed: int) -> void:
	_rng.seed = run_seed
	_cells.clear()
	_cells.resize(size.x)
	for x in size.x:
		var col: Array = []
		col.resize(size.y)
		for y in size.y:
			var row: Array = []
			row.resize(size.z)
			var init_mask := get_initial_mask_for_y(y)
			for z in size.z:
				row[z] = CellScript.new(Vector3i(x, y, z), init_mask)
			col[y] = row
		_cells[x] = col

	current_chunk_index = 0
	_chunk_prepared = false
	_chunk_retries = 0
	_chunk_snapshot.clear()
	finished = (proto_count == 0 or chunks.is_empty())
	failed_cells = 0


func in_bounds(pos: Vector3i) -> bool:
	return (
		pos.x >= 0 and pos.x < size.x
		and pos.y >= 0 and pos.y < size.y
		and pos.z >= 0 and pos.z < size.z
	)


func get_cell(pos: Vector3i):
	if not in_bounds(pos):
		return null
	return _cells[pos.x][pos.y][pos.z]


func reset_cell(pos: Vector3i) -> void:
	var cell = get_cell(pos)
	if cell != null:
		cell.set_mask(get_initial_mask_for_y(pos.y))


func solve_all() -> bool:
	if proto_count == 0:
		finished = true
		return false

	while not finished:
		_step_collapse_internal(false)

	failed_cells = count_contradictions()
	return failed_cells == 0


## Performs one collapse + propagation step (or chunk transition).
## Returns an Array[Vector3i] of cell positions whose state changed during this step.
func step_collapse() -> Array[Vector3i]:
	return _step_collapse_internal(true)


func _step_collapse_internal(track_changes: bool) -> Array[Vector3i]:
	var changed: Array[Vector3i] = []
	if finished or proto_count == 0:
		finished = true
		return changed

	if current_chunk_index >= chunks.size():
		finished = true
		return changed

	var chunk = chunks[current_chunk_index]
	if not _chunk_prepared:
		var prep_ok := _prepare_current_chunk(changed, track_changes)
		if not prep_ok:
			_handle_contradiction(changed, track_changes)
			return changed
		_chunk_prepared = true
		return changed

	var target: Vector3i = chunk.select_lowest_entropy(self, _rng)
	if target.x == -1:
		# Chunk complete; verify no contradictions exist in chunk before advancing.
		if chunk.has_contradiction(self):
			_handle_contradiction(changed, track_changes)
			return changed
		current_chunk_index += 1
		_chunk_prepared = false
		_chunk_retries = 0
		_chunk_snapshot.clear()
		if current_chunk_index >= chunks.size():
			finished = true
		return changed

	var cell = get_cell(target)
	var chosen: int = cell.collapse_weighted(proto_weights, _rng)
	if chosen < 0:
		_handle_contradiction(changed, track_changes)
		return changed

	if track_changes:
		changed.append(target)
	var seeds: Array[Vector3i] = [target]
	var prop_ok: bool = chunk.propagate(seeds, self, changed, track_changes)
	if not prop_ok:
		_handle_contradiction(changed, track_changes)
	return changed


func _prepare_current_chunk(changed_out: Array[Vector3i], track_changes: bool) -> bool:
	var chunk = chunks[current_chunk_index]
	var ok := false
	if current_chunk_index > 0:
		var overlapping_set := {}
		var neighbor_set := {}
		for i in current_chunk_index:
			var other = chunks[i]
			for p in chunk.get_overlapping(other):
				overlapping_set[p] = true
			for np in chunk.get_neighbors(other, 1):
				neighbor_set[np] = true

		for p in overlapping_set.keys():
			reset_cell(p)
			if track_changes:
				changed_out.append(p)

		# Initial AC-3 pass across chunk cells and collapsed neighbor borders.
		var seeds: Array[Vector3i] = []
		for np in neighbor_set.keys():
			seeds.append(np)
		for cp in chunk.get_all_cells():
			seeds.append(cp)
		ok = chunk.propagate(seeds, self, changed_out, track_changes)
	else:
		var all_cells: Array[Vector3i] = chunk.get_all_cells()
		ok = chunk.propagate(all_cells, self, changed_out, track_changes)

	if ok:
		_save_chunk_snapshot(chunk)
	else:
		_chunk_snapshot.clear()
	return ok


func _save_chunk_snapshot(chunk) -> void:
	_chunk_snapshot.clear()
	for pos in chunk.get_all_cells():
		var cell = get_cell(pos)
		if cell != null:
			_chunk_snapshot[pos] = cell.mask.duplicate()


func _restore_chunk_snapshot() -> void:
	for pos in _chunk_snapshot.keys():
		var cell = get_cell(pos)
		if cell != null:
			cell.set_mask(_chunk_snapshot[pos])


func _handle_contradiction(changed_out: Array[Vector3i], track_changes: bool) -> void:
	total_retries += 1
	_chunk_retries += 1
	if _chunk_retries <= max_retries and not _chunk_snapshot.is_empty():
		_restore_chunk_snapshot()
		var retry_seed := _derive_seed(base_seed, current_chunk_index, _chunk_retries + _map_retries * 97)
		_rng.seed = retry_seed
		_chunk_prepared = true
		if track_changes:
			for pos in _chunk_snapshot.keys():
				changed_out.append(pos)
		return

	_map_retries += 1
	if _map_retries <= _max_map_retries:
		var fallback_seed := _derive_seed(base_seed, -1, _map_retries * 7919)
		_reset_map(fallback_seed)
		if track_changes:
			for x in size.x:
				for y in size.y:
					for z in size.z:
						changed_out.append(Vector3i(x, y, z))
		return

	# Exhausted retries; mark finished with failed_cells recorded.
	failed_cells = count_contradictions()
	finished = true


func count_contradictions() -> int:
	var count := 0
	for x in size.x:
		for y in size.y:
			for z in size.z:
				var cell = _cells[x][y][z]
				if cell.entropy != 1:
					count += 1
	return count


func get_collapsed_count() -> int:
	var count := 0
	for x in size.x:
		for y in size.y:
			for z in size.z:
				if _cells[x][y][z].entropy == 1:
					count += 1
	return count


func get_total_cells() -> int:
	return size.x * size.y * size.z


func _derive_seed(seed_val: int, chunk_idx: int, attempt: int) -> int:
	var mixed := seed_val ^ ((chunk_idx + 17) * 2654435761) ^ (attempt * 1013904223)
	return absi(mixed) + 1


## Generates the ordered chunk grid covering [0, map_size) with the configured
## chunk_size and overlap.
static func build_chunks(p_map_size: Vector3i, p_chunk_size: Vector3i, p_overlap: int) -> Array:
	var cs := Vector3i(maxi(1, p_chunk_size.x), maxi(1, p_chunk_size.y), maxi(1, p_chunk_size.z))
	var overlap := Vector3i(
		mini(maxi(0, p_overlap), maxi(0, cs.x - 1)),
		mini(maxi(0, p_overlap), maxi(0, cs.y - 1)),
		mini(maxi(0, p_overlap), maxi(0, cs.z - 1))
	)
	var stride := cs - overlap

	var num_x := 1 if p_map_size.x <= cs.x else 1 + ceili(float(p_map_size.x - cs.x) / float(stride.x))
	var num_y := 1 if p_map_size.y <= cs.y else 1 + ceili(float(p_map_size.y - cs.y) / float(stride.y))
	var num_z := 1 if p_map_size.z <= cs.z else 1 + ceili(float(p_map_size.z - cs.z) / float(stride.z))

	var out: Array = []
	for y in num_y:
		for x in num_x:
			for z in num_z:
				var pos := Vector3i(x * stride.x, y * stride.y, z * stride.z)
				var end := Vector3i(
					mini(pos.x + cs.x, p_map_size.x),
					mini(pos.y + cs.y, p_map_size.y),
					mini(pos.z + cs.z, p_map_size.z)
				)
				out.append(ChunkScript.new(pos, end - pos))
	return out
