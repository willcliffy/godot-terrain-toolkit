extends RefCounted
## Internal chunked 3D WFC map solver.
## Manages the 3D cell grid, overlapping chunk generation, boundary constraints,
## seeded RNG determinism, and bounded contradiction retry/recovery.

const CellScript := preload("wfc_cell.gd")
const ChunkScript := preload("wfc_chunk.gd")

const DIR_POS_X := 0
const DIR_NEG_Z := 1
const DIR_NEG_X := 2
const DIR_POS_Z := 3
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
## Fast 60-bit flat neighbor tables when proto_count <= 60 (fits in one 64-bit int).
var use_u60: bool = false
var neighbor_u60 := PackedInt64Array()
## rev_neighbor_u60[target_proto * 6 + d] = bitmask of source protos allowing target_proto in dir d.
var rev_neighbor_u60 := PackedInt64Array()
var _active_protos_scratch := PackedInt32Array()

var _cells: Array = []
var _cell_positions: Array[Vector3i] = []
var _neighbor_idx := PackedInt32Array()
var _prop_queue := PackedInt32Array()
var _prop_stamp := PackedInt32Array()
var _dirty_stamp := PackedInt32Array()
var _dirty_counter: int = 0
var _stamp_counter: int = 0
var _allowed_scratch := PackedInt32Array()
var _size_x: int = 1
var _size_z: int = 1
var _total_cells: int = 1

var chunks: Array = []
var current_chunk_index: int = 0
var _chunk_prepared: bool = false
var _chunk_retries: int = 0
var _map_retries: int = 0
var _max_map_retries: int = 6
var _chunk_snapshot_indices := PackedInt32Array()
var _chunk_snapshot_masks: Array[PackedInt32Array] = []
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

var _role_masks: Dictionary = {}
var _empty_indices := PackedInt32Array()
var _pinned_masks: Dictionary = {} # cell_idx (int) -> PackedInt32Array
var _pin_contradiction: bool = false
var finished: bool = false
var failed_cells: int = 0
var total_retries: int = 0


func _init(
	p_tileset: WfcTileset,
	p_size: Vector3i,
	p_chunk_size: Vector3i,
	p_chunk_overlap: int,
	p_seed: int,
	p_max_retries: int = 16,
	p_max_map_retries: int = 6,
	p_pinned_cells: Dictionary = {}
) -> void:
	CellScript.preinit_tables()
	tileset = p_tileset
	size = Vector3i(maxi(1, p_size.x), maxi(1, p_size.y), maxi(1, p_size.z))
	chunk_size = Vector3i(maxi(1, p_chunk_size.x), maxi(1, p_chunk_size.y), maxi(1, p_chunk_size.z))
	chunk_overlap = maxi(0, p_chunk_overlap)
	base_seed = p_seed
	max_retries = maxi(0, p_max_retries)
	_max_map_retries = maxi(0, p_max_map_retries)

	_size_x = size.x
	_size_z = size.z
	_total_cells = size.x * size.y * size.z

	_compile_tileset_tables()
	_precompute_grid_topology()
	_compile_pins(p_pinned_cells)
	chunks = build_chunks(size, chunk_size, chunk_overlap)
	for ch in chunks:
		ch.bind_map(size, proto_count)
	_reset_map(base_seed)


func _precompute_grid_topology() -> void:
	_cell_positions.resize(_total_cells)
	_neighbor_idx.resize(_total_cells * 6)
	_prop_queue.resize(_total_cells * 2)
	_prop_stamp.resize(_total_cells)
	_prop_stamp.fill(0)
	_dirty_stamp.resize(_total_cells)
	_dirty_stamp.fill(0)
	_dirty_counter = 0
	_stamp_counter = 0
	_allowed_scratch = CellScript.make_empty_mask(word_count)

	var dirs := ChunkScript.DIR_VECTORS
	for y in size.y:
		var y_off := y * _size_z
		for z in _size_z:
			for x in _size_x:
				var idx := x + _size_x * (z + y_off)
				var pos := Vector3i(x, y, z)
				_cell_positions[idx] = pos
				var base := idx * 6
				for d in 6:
					var np := pos + dirs[d]
					if in_bounds(np):
						_neighbor_idx[base + d] = np.x + _size_x * (np.z + _size_z * np.y)
					else:
						_neighbor_idx[base + d] = -1


func _compile_tileset_tables() -> void:
	if tileset == null or tileset.prototypes.is_empty():
		proto_count = 0
		word_count = 1
		use_u60 = false
		neighbor_u60 = PackedInt64Array()
		rev_neighbor_u60 = PackedInt64Array()
		return

	tileset.ensure_indexed()
	var protos := tileset.prototypes
	proto_count = protos.size()
	word_count = CellScript.word_count_for(proto_count)
	use_u60 = proto_count > 0 and proto_count <= 60
	_active_protos_scratch.resize(proto_count)

	proto_weights.resize(proto_count)
	neighbor_masks.clear()
	neighbor_masks.resize(proto_count)
	if use_u60:
		neighbor_u60.resize(proto_count * 6)
		neighbor_u60.fill(0)
		rev_neighbor_u60.resize(proto_count * 6)
		rev_neighbor_u60.fill(0)
	else:
		neighbor_u60 = PackedInt64Array()
		rev_neighbor_u60 = PackedInt64Array()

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
					if use_u60:
						rev_neighbor_u60[nidx * 6 + d] |= (1 << i)
			dirs[d] = m
			if use_u60:
				neighbor_u60[i * 6 + d] = m[0] | ((m[1] << 30) if word_count > 1 else 0)
		neighbor_masks[i] = dirs

	_role_masks.clear()
	_empty_indices = tileset.get_empty_indices()
	var any_cap := tileset.cap_top_with_empty or tileset.cap_bottom_with_empty or tileset.cap_sides_with_empty
	if any_cap and _empty_indices.is_empty():
		push_warning("WfcMap: boundary empty-capping is enabled on WfcTileset, but no empty prototypes (is_empty = true) exist.")


func _allows_any(indices: PackedInt32Array, targets: PackedInt32Array) -> bool:
	for t in targets:
		if t in indices:
			return true
	return false


func _role_key_for_pos(pos: Vector3i) -> int:
	var bits := 0
	if pos.y == 0:
		bits |= 1
	if pos.y == size.y - 1:
		bits |= 2
	if tileset != null and tileset.cap_sides_with_empty:
		if pos.x == 0:
			bits |= 4
		if pos.x == size.x - 1:
			bits |= 8
		if pos.z == 0:
			bits |= 16
		if pos.z == size.z - 1:
			bits |= 32
	return bits


func _get_boundary_role_mask(role_bits: int) -> PackedInt32Array:
	if _role_masks.has(role_bits):
		return _role_masks[role_bits]
	var protos := tileset.prototypes
	var is_bottom := (role_bits & 1) != 0
	var is_top := (role_bits & 2) != 0
	var is_neg_x := (role_bits & 4) != 0
	var is_pos_x := (role_bits & 8) != 0
	var is_neg_z := (role_bits & 16) != 0
	var is_pos_z := (role_bits & 32) != 0
	var has_empty := not _empty_indices.is_empty()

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
		if has_empty:
			if is_top and tileset.cap_top_with_empty and not _allows_any(p.valid_neighbor_indices[DIR_POS_Y], _empty_indices):
				CellScript.clear_bit(m, i)
				continue
			if is_bottom and tileset.cap_bottom_with_empty and not _allows_any(p.valid_neighbor_indices[DIR_NEG_Y], _empty_indices):
				CellScript.clear_bit(m, i)
				continue
			if tileset.cap_sides_with_empty:
				if is_neg_x and not _allows_any(p.valid_neighbor_indices[DIR_NEG_X], _empty_indices):
					CellScript.clear_bit(m, i)
					continue
				if is_pos_x and not _allows_any(p.valid_neighbor_indices[DIR_POS_X], _empty_indices):
					CellScript.clear_bit(m, i)
					continue
				if is_neg_z and not _allows_any(p.valid_neighbor_indices[DIR_NEG_Z], _empty_indices):
					CellScript.clear_bit(m, i)
					continue
				if is_pos_z and not _allows_any(p.valid_neighbor_indices[DIR_POS_Z], _empty_indices):
					CellScript.clear_bit(m, i)
					continue
	_role_masks[role_bits] = m
	return m


func _get_boundary_mask_for_pos(pos: Vector3i) -> PackedInt32Array:
	return _get_boundary_role_mask(_role_key_for_pos(pos))


func get_initial_mask_for_y(y: int) -> PackedInt32Array:
	var bits := (1 if y == 0 else 0) | (2 if y == size.y - 1 else 0)
	return _get_boundary_role_mask(bits)


func get_initial_mask_for_pos(pos: Vector3i) -> PackedInt32Array:
	var idx := cell_index(pos)
	if _pinned_masks.has(idx):
		return _pinned_masks[idx]
	return _get_boundary_mask_for_pos(pos)


func _compile_pins(p_pinned_cells: Dictionary) -> void:
	_pinned_masks.clear()
	_pin_contradiction = false
	if proto_count == 0 or p_pinned_cells.is_empty():
		return
	for key in p_pinned_cells:
		if not (key is Vector3i):
			continue
		var pos: Vector3i = key
		if not in_bounds(pos):
			continue
		var spec: Variant = p_pinned_cells[key]
		var pin_mask := CellScript.make_empty_mask(word_count)
		var matched := _resolve_pin_spec(spec, pin_mask)
		if not matched:
			push_warning("WfcMap: pin at %s matched no known prototypes (%s)." % [pos, str(spec)])
			continue
		var bmask := _get_boundary_mask_for_pos(pos)
		var combined := CellScript.make_empty_mask(word_count)
		var any_valid := false
		for w in word_count:
			var v := pin_mask[w] & bmask[w]
			combined[w] = v
			if v != 0:
				any_valid = true
		var idx := cell_index(pos)
		_pinned_masks[idx] = combined
		if not any_valid:
			push_warning("WfcMap: pin at %s contradicts boundary constraints (zero valid prototypes)." % pos)
			_pin_contradiction = true


func _resolve_pin_spec(spec: Variant, out_mask: PackedInt32Array) -> bool:
	if spec is int:
		var pidx: int = spec
		if pidx >= 0 and pidx < proto_count:
			CellScript.set_bit(out_mask, pidx)
			return true
		return false
	if spec is String or spec is StringName:
		var s := String(spec)
		var exact := tileset.get_prototype_index(s)
		if exact >= 0:
			CellScript.set_bit(out_mask, exact)
			return true
		var found := false
		var protos := tileset.prototypes
		for i in proto_count:
			var p := protos[i]
			if p != null and p.module_id == s:
				CellScript.set_bit(out_mask, i)
				found = true
		return found
	if spec is Array or spec is PackedStringArray or spec is PackedInt32Array:
		var any := false
		for elem in spec:
			if _resolve_pin_spec(elem, out_mask):
				any = true
		return any
	return false


func cell_index(pos: Vector3i) -> int:
	return pos.x + _size_x * (pos.z + _size_z * pos.y)


func _reset_map(run_seed: int) -> void:
	_rng.seed = run_seed
	var reuse := (_cells.size() == _total_cells)
	if not reuse:
		_cells.resize(_total_cells)
	for y in size.y:
		var y_off := y * _size_z
		for z in _size_z:
			for x in _size_x:
				var idx := x + _size_x * (z + y_off)
				var pos := _cell_positions[idx]
				var init_mask := get_initial_mask_for_pos(pos)
				if reuse and _cells[idx] != null:
					_cells[idx].set_mask(init_mask)
				else:
					_cells[idx] = CellScript.new(pos, init_mask)

	current_chunk_index = 0
	_chunk_prepared = false
	_chunk_retries = 0
	_chunk_snapshot_indices = PackedInt32Array()
	_chunk_snapshot_masks.clear()
	if _pin_contradiction:
		finished = true
		failed_cells = count_contradictions()
	else:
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
	return _cells[pos.x + _size_x * (pos.z + _size_z * pos.y)]


func reset_cell(pos: Vector3i) -> void:
	var cell = get_cell(pos)
	if cell != null:
		cell.set_mask(get_initial_mask_for_pos(pos))


func solve_all(cancel_state: Object = null) -> bool:
	if proto_count == 0:
		finished = true
		return false
	if _pin_contradiction:
		finished = true
		failed_cells = count_contradictions()
		return false

	while not finished:
		if cancel_state != null and cancel_state.cancelled:
			return false
		_step_collapse_internal(false)

	failed_cells = count_contradictions()
	return failed_cells == 0


## Executes up to `steps` live collapse/propagation steps and returns deduplicated changed cell indices.
func step_collapse_batch(steps: int) -> Array[int]:
	_dirty_counter += 1
	var dirty_id := _dirty_counter
	var dirty_list: Array[int] = []
	var empty_changes: Array[Vector3i] = []
	for _s in steps:
		if not _step_collapse_internal(false, empty_changes, dirty_id, dirty_list):
			break
	return dirty_list


## Performs one collapse + propagation step (or chunk transition).
## Returns an Array[Vector3i] of cell positions whose state changed during this step.
func step_collapse() -> Array[Vector3i]:
	var changed: Array[Vector3i] = []
	_step_collapse_internal(true, changed)
	return changed


func _mark_dirty(idx: int, changed_out: Array[Vector3i], track_changes: bool, dirty_id: int, dirty_list: Array[int]) -> void:
	if dirty_id > 0:
		if _dirty_stamp[idx] != dirty_id:
			_dirty_stamp[idx] = dirty_id
			dirty_list.append(idx)
	elif track_changes:
		changed_out.append(_cell_positions[idx])


func _step_collapse_internal(
	track_changes: bool,
	changed: Array[Vector3i] = [],
	dirty_id: int = 0,
	dirty_list: Array[int] = []
) -> bool:
	if finished or proto_count == 0 or current_chunk_index >= chunks.size():
		finished = true
		return false

	var chunk = chunks[current_chunk_index]
	if not _chunk_prepared:
		var prep_ok := _prepare_current_chunk(changed, track_changes, dirty_id, dirty_list)
		if not prep_ok:
			_handle_contradiction(changed, track_changes, dirty_id, dirty_list)
			return true
		_chunk_prepared = true
		return true

	var target_idx: int = chunk.select_lowest_entropy_index(self, _rng)
	if target_idx < 0:
		if chunk.has_contradiction(self):
			_handle_contradiction(changed, track_changes, dirty_id, dirty_list)
			return true
		current_chunk_index += 1
		_chunk_prepared = false
		_chunk_retries = 0
		_chunk_snapshot_indices = PackedInt32Array()
		_chunk_snapshot_masks.clear()
		if current_chunk_index >= chunks.size():
			finished = true
		return not finished

	var cell = _cells[target_idx]
	var chosen: int = cell.collapse_weighted(proto_weights, _rng)
	if chosen < 0:
		_handle_contradiction(changed, track_changes, dirty_id, dirty_list)
		return true

	_mark_dirty(target_idx, changed, track_changes, dirty_id, dirty_list)
	var seeds: Array[int] = [target_idx]
	var prop_ok: bool = chunk.propagate_indices(seeds, self, changed, track_changes, _dirty_stamp, dirty_id, dirty_list)
	if not prop_ok:
		_handle_contradiction(changed, track_changes, dirty_id, dirty_list)
	return true


func _prepare_current_chunk(
	changed_out: Array[Vector3i],
	track_changes: bool,
	dirty_id: int = 0,
	dirty_list: Array[int] = []
) -> bool:
	var chunk = chunks[current_chunk_index]
	var ok := false
	var chunk_indices: PackedInt32Array = chunk.get_cell_indices()
	if current_chunk_index > 0:
		var c_pos: Vector3i = chunk.position
		var c_end: Vector3i = c_pos + chunk.size
		for i in current_chunk_index:
			var other = chunks[i]
			var o_pos: Vector3i = other.position
			var o_end: Vector3i = o_pos + other.size
			var sx := maxi(c_pos.x, o_pos.x)
			var ex := mini(c_end.x, o_end.x)
			if sx >= ex:
				continue
			var sy := maxi(c_pos.y, o_pos.y)
			var ey := mini(c_end.y, o_end.y)
			if sy >= ey:
				continue
			var sz := maxi(c_pos.z, o_pos.z)
			var ez := mini(c_end.z, o_end.z)
			if sz >= ez:
				continue
			for x in range(sx, ex):
				for y in range(sy, ey):
					var y_off := y * _size_z
					for z in range(sz, ez):
						var idx := x + _size_x * (z + y_off)
						var pos := _cell_positions[idx]
						_cells[idx].set_mask(get_initial_mask_for_pos(pos))
						_mark_dirty(idx, changed_out, track_changes, dirty_id, dirty_list)

		var seeds: Array[int] = []
		var seen_borders := {}
		for idx in chunk_indices:
			var base := idx * 6
			for d in 6:
				var nidx := _neighbor_idx[base + d]
				if nidx >= 0 and chunk._in_chunk[nidx] == 0 and not seen_borders.has(nidx):
					if _cells[nidx].entropy == 1:
						seen_borders[nidx] = true
						seeds.append(nidx)
		for idx in chunk_indices:
			seeds.append(idx)
		ok = chunk.propagate_indices(seeds, self, changed_out, track_changes, _dirty_stamp, dirty_id, dirty_list)
	else:
		var seeds: Array[int] = []
		seeds.resize(chunk_indices.size())
		for i in chunk_indices.size():
			seeds[i] = chunk_indices[i]
		ok = chunk.propagate_indices(seeds, self, changed_out, track_changes, _dirty_stamp, dirty_id, dirty_list)

	if ok:
		chunk.rebuild_buckets(_cells, proto_count)
		_save_chunk_snapshot(chunk)
	else:
		_chunk_snapshot_indices = PackedInt32Array()
		_chunk_snapshot_masks.clear()
	return ok


func _save_chunk_snapshot(chunk) -> void:
	_chunk_snapshot_indices = chunk.get_cell_indices()
	_chunk_snapshot_masks.resize(_chunk_snapshot_indices.size())
	for i in _chunk_snapshot_indices.size():
		_chunk_snapshot_masks[i] = _cells[_chunk_snapshot_indices[i]].mask.duplicate()


func _restore_chunk_snapshot() -> void:
	for i in _chunk_snapshot_indices.size():
		_cells[_chunk_snapshot_indices[i]].set_mask(_chunk_snapshot_masks[i])
	if current_chunk_index < chunks.size():
		chunks[current_chunk_index].rebuild_buckets(_cells, proto_count)


func _handle_contradiction(
	changed_out: Array[Vector3i],
	track_changes: bool,
	dirty_id: int = 0,
	dirty_list: Array[int] = []
) -> void:
	total_retries += 1
	_chunk_retries += 1
	if _chunk_retries <= max_retries and not _chunk_snapshot_indices.is_empty():
		_restore_chunk_snapshot()
		var retry_seed := _derive_seed(base_seed, current_chunk_index, _chunk_retries + _map_retries * 97)
		_rng.seed = retry_seed
		_chunk_prepared = true
		for idx in _chunk_snapshot_indices:
			_mark_dirty(idx, changed_out, track_changes, dirty_id, dirty_list)
		return

	_map_retries += 1
	if _map_retries <= _max_map_retries:
		var fallback_seed := _derive_seed(base_seed, -1, _map_retries * 7919)
		_reset_map(fallback_seed)
		if dirty_id > 0:
			for idx in _total_cells:
				_mark_dirty(idx, changed_out, false, dirty_id, dirty_list)
		elif track_changes:
			for pos in _cell_positions:
				changed_out.append(pos)
		return

	failed_cells = count_contradictions()
	finished = true


func count_contradictions() -> int:
	var count := 0
	for cell in _cells:
		if cell.entropy != 1:
			count += 1
	return count


func get_collapsed_count() -> int:
	var count := 0
	for cell in _cells:
		if cell.entropy == 1:
			count += 1
	return count


func get_total_cells() -> int:
	return _total_cells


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
