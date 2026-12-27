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

var _cell_indices := PackedInt32Array()
var _in_chunk := PackedByteArray()
var _bound_map_size := Vector3i(-1, -1, -1)
var _buckets: Array = []
var _min_bucket_entropy: int = 2


func _init(pos: Vector3i, chunk_size: Vector3i) -> void:
	position = pos
	size = chunk_size


func bind_map(map_size: Vector3i, proto_count: int) -> void:
	if _bound_map_size != map_size:
		_bound_map_size = map_size
		var sx := map_size.x
		var sz := map_size.z
		var total := sx * map_size.y * sz
		_in_chunk.resize(total)
		_in_chunk.fill(0)
		var end := position + size
		var count := maxi(0, size.x) * maxi(0, size.y) * maxi(0, size.z)
		_cell_indices.resize(count)
		var k := 0
		for x in range(position.x, end.x):
			for y in range(position.y, end.y):
				var y_off := y * sz
				for z in range(position.z, end.z):
					var idx := x + sx * (z + y_off)
					_cell_indices[k] = idx
					_in_chunk[idx] = 1
					k += 1
	_init_buckets(proto_count)


func _init_buckets(proto_count: int) -> void:
	var n := maxi(2, proto_count + 1)
	if _buckets.size() != n:
		_buckets.resize(n)
	for e in n:
		_buckets[e] = [] as Array[int]
	_min_bucket_entropy = 2


func rebuild_buckets(cells: Array, proto_count: int) -> void:
	_init_buckets(proto_count)
	var min_e := proto_count + 1
	for idx in _cell_indices:
		var e: int = cells[idx].entropy
		if e >= 2:
			(_buckets[e] as Array).append(idx)
			if e < min_e:
				min_e = e
	_min_bucket_entropy = mini(min_e, proto_count)


func rebuild_buckets_flat(ent_arr: PackedInt32Array, proto_count: int) -> void:
	_init_buckets(proto_count)
	var min_e := proto_count + 1
	for idx in _cell_indices:
		var e := ent_arr[idx]
		if e >= 2:
			(_buckets[e] as Array).append(idx)
			if e < min_e:
				min_e = e
	_min_bucket_entropy = mini(min_e, proto_count)


func get_cell_indices() -> PackedInt32Array:
	return _cell_indices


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
	if _bound_map_size == map_ref.size and not _buckets.is_empty():
		var idx := select_lowest_entropy_index(map_ref, rng)
		if idx < 0:
			return Vector3i(-1, -1, -1)
		return map_ref._cell_positions[idx]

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


func select_lowest_entropy_index(map_ref, rng: RandomNumberGenerator) -> int:
	var ent_arr: PackedInt32Array = map_ref._cell_entropy
	var max_e := _buckets.size() - 1
	var e := maxi(2, _min_bucket_entropy)
	while e <= max_e:
		var bucket: Array = _buckets[e]
		if not bucket.is_empty():
			var write := 0
			for i in bucket.size():
				var idx: int = bucket[i]
				if ent_arr[idx] == e:
					bucket[write] = idx
					write += 1
			bucket.resize(write)
			if write > 0:
				_min_bucket_entropy = e
				if write == 1:
					return bucket[0]
				return bucket[rng.randi_range(0, write - 1)]
		e += 1
	_min_bucket_entropy = max_e + 1
	return -1


func has_contradiction(map_ref) -> bool:
	if _bound_map_size == map_ref.size:
		var ent_arr: PackedInt32Array = map_ref._cell_entropy
		for idx in _cell_indices:
			if ent_arr[idx] == 0:
				return true
		return false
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
func propagate(
	seed_positions: Array[Vector3i],
	map_ref,
	changed_out: Array[Vector3i],
	track_changes: bool = true
) -> bool:
	var seeds_idx: Array[int] = []
	seeds_idx.resize(seed_positions.size())
	var k := 0
	for p in seed_positions:
		if map_ref.in_bounds(p):
			seeds_idx[k] = map_ref.cell_index(p)
			k += 1
	seeds_idx.resize(k)
	return propagate_indices(seeds_idx, map_ref, changed_out, track_changes)


func propagate_indices(
	seed_indices: Array[int],
	map_ref,
	changed_out: Array[Vector3i],
	track_changes: bool = true,
	dirty_stamp: PackedInt32Array = PackedInt32Array(),
	dirty_id: int = 0,
	dirty_list: Array[int] = []
) -> bool:
	if _bound_map_size != map_ref.size:
		bind_map(map_ref.size, map_ref.proto_count)

	map_ref._stamp_counter += 1
	var stamp: int = map_ref._stamp_counter
	var prop_queue: PackedInt32Array = map_ref._prop_queue
	var prop_stamp: PackedInt32Array = map_ref._prop_stamp
	var q_len := 0
	for idx in seed_indices:
		if idx >= 0 and prop_stamp[idx] != stamp:
			prop_stamp[idx] = stamp
			if q_len >= prop_queue.size():
				prop_queue.resize(maxi(16, prop_queue.size() * 2))
				map_ref._prop_queue = prop_queue
			prop_queue[q_len] = idx
			q_len += 1

	var ent_arr: PackedInt32Array = map_ref._cell_entropy
	var col_arr: PackedInt32Array = map_ref._cell_collapsed
	var positions: Array[Vector3i] = map_ref._cell_positions
	var neighbor_idx: PackedInt32Array = map_ref._neighbor_idx
	var use_buckets := not _buckets.is_empty()
	var use_dirty := dirty_id > 0 and not dirty_stamp.is_empty()
	var max_bucket := _buckets.size() - 1
	var head := 0
	var pop := CellScript._POP8
	var debruijn := CellScript._DEBRUIJN32
	var active_protos: PackedInt32Array = map_ref._active_protos_scratch

	if map_ref.use_u60:
		var bits60_arr: PackedInt64Array = map_ref._cell_bits60
		var neighbor_u60: PackedInt64Array = map_ref.neighbor_u60
		var rev_neighbor_u60: PackedInt64Array = map_ref.rev_neighbor_u60
		while head < q_len:
			var idx := prop_queue[head]
			head += 1
			prop_stamp[idx] = 0

			var c_ent := ent_arr[idx]
			if c_ent == 0:
				return false

			var base_n := idx * 6
			if c_ent == 1:
				var c_base := col_arr[idx] * 6
				for d_idx in 6:
					var nidx := neighbor_idx[base_n + d_idx]
					if nidx < 0 or _in_chunk[nidx] == 0:
						continue
					var nbits := bits60_arr[nidx]
					if nbits == 0:
						return false
					var next_bits := nbits & neighbor_u60[c_base + d_idx]
					if next_bits != nbits:
						bits60_arr[nidx] = next_bits
						if next_bits == 0:
							ent_arr[nidx] = 0
							col_arr[nidx] = -1
							return false
						var nlo := next_bits & 0x3FFFFFFF
						var nhi := next_bits >> 30
						var ne := pop[nlo & 0xFF] + pop[(nlo >> 8) & 0xFF] \
							+ pop[(nlo >> 16) & 0xFF] + pop[(nlo >> 24) & 0x3F]
						if nhi != 0:
							ne += pop[nhi & 0xFF] + pop[(nhi >> 8) & 0xFF] \
								+ pop[(nhi >> 16) & 0xFF] + pop[(nhi >> 24) & 0x3F]
						ent_arr[nidx] = ne
						if ne == 1:
							if nlo != 0:
								col_arr[nidx] = debruijn[((nlo * 0x077CB531) & 0xFFFFFFFF) >> 27]
							else:
								col_arr[nidx] = 30 + debruijn[((nhi * 0x077CB531) & 0xFFFFFFFF) >> 27]
						else:
							col_arr[nidx] = -1
							if use_buckets and ne <= max_bucket:
								(_buckets[ne] as Array).append(nidx)
								if ne < _min_bucket_entropy:
									_min_bucket_entropy = ne
						if use_dirty and dirty_stamp[nidx] != dirty_id:
							dirty_stamp[nidx] = dirty_id
							dirty_list.append(nidx)
						elif track_changes:
							changed_out.append(positions[nidx])
						if prop_stamp[nidx] != stamp:
							prop_stamp[nidx] = stamp
							if q_len >= prop_queue.size():
								prop_queue.resize(maxi(16, prop_queue.size() * 2))
								map_ref._prop_queue = prop_queue
							prop_queue[q_len] = nidx
							q_len += 1
			else:
				var cbits := bits60_arr[idx]
				var p_count := 0
				var unpacked := false
				for d_idx in 6:
					var nidx := neighbor_idx[base_n + d_idx]
					if nidx < 0 or _in_chunk[nidx] == 0:
						continue
					var nent := ent_arr[nidx]
					if nent == 0:
						return false
					if nent == 1:
						if (cbits & rev_neighbor_u60[col_arr[nidx] * 6 + d_idx]) == 0:
							bits60_arr[nidx] = 0
							ent_arr[nidx] = 0
							col_arr[nidx] = -1
							return false
						continue
					var nbits := bits60_arr[nidx]
					var next_bits := 0
					if nent <= 3 and c_ent > nent * 2:
						# Bidirectional AC-3 only when neighbor has <= 3 candidates and source is much wider.
						var rlo := nbits & 0x3FFFFFFF
						while rlo != 0:
							var lsb := rlo & -rlo
							var np := debruijn[((lsb * 0x077CB531) & 0xFFFFFFFF) >> 27]
							if (cbits & rev_neighbor_u60[np * 6 + d_idx]) != 0:
								next_bits |= lsb
							rlo &= rlo - 1
						var rhi := nbits >> 30
						while rhi != 0:
							var lsb := rhi & -rhi
							var np := 30 + debruijn[((lsb * 0x077CB531) & 0xFFFFFFFF) >> 27]
							if (cbits & rev_neighbor_u60[np * 6 + d_idx]) != 0:
								next_bits |= (lsb << 30)
							rhi &= rhi - 1
					else:
						if not unpacked:
							unpacked = true
							var lo := cbits & 0x3FFFFFFF
							while lo != 0:
								var lsb := lo & -lo
								active_protos[p_count] = debruijn[((lsb * 0x077CB531) & 0xFFFFFFFF) >> 27] * 6
								p_count += 1
								lo &= lo - 1
							var hi := cbits >> 30
							while hi != 0:
								var lsb := hi & -hi
								active_protos[p_count] = (30 + debruijn[((lsb * 0x077CB531) & 0xFFFFFFFF) >> 27]) * 6
								p_count += 1
								hi &= hi - 1
						var allowed60 := 0
						for pi in p_count:
							allowed60 |= neighbor_u60[active_protos[pi] + d_idx]
							if (allowed60 & nbits) == nbits:
								break
						next_bits = nbits & allowed60
					if next_bits != nbits:
						bits60_arr[nidx] = next_bits
						if next_bits == 0:
							ent_arr[nidx] = 0
							col_arr[nidx] = -1
							return false
						var nlo := next_bits & 0x3FFFFFFF
						var nhi := next_bits >> 30
						var ne := pop[nlo & 0xFF] + pop[(nlo >> 8) & 0xFF] \
							+ pop[(nlo >> 16) & 0xFF] + pop[(nlo >> 24) & 0x3F]
						if nhi != 0:
							ne += pop[nhi & 0xFF] + pop[(nhi >> 8) & 0xFF] \
								+ pop[(nhi >> 16) & 0xFF] + pop[(nhi >> 24) & 0x3F]
						ent_arr[nidx] = ne
						if ne == 1:
							if nlo != 0:
								col_arr[nidx] = debruijn[((nlo * 0x077CB531) & 0xFFFFFFFF) >> 27]
							else:
								col_arr[nidx] = 30 + debruijn[((nhi * 0x077CB531) & 0xFFFFFFFF) >> 27]
						else:
							col_arr[nidx] = -1
							if use_buckets and ne <= max_bucket:
								(_buckets[ne] as Array).append(nidx)
								if ne < _min_bucket_entropy:
									_min_bucket_entropy = ne
						if use_dirty and dirty_stamp[nidx] != dirty_id:
							dirty_stamp[nidx] = dirty_id
							dirty_list.append(nidx)
						elif track_changes:
							changed_out.append(positions[nidx])
						if prop_stamp[nidx] != stamp:
							prop_stamp[nidx] = stamp
							if q_len >= prop_queue.size():
								prop_queue.resize(maxi(16, prop_queue.size() * 2))
								map_ref._prop_queue = prop_queue
							prop_queue[q_len] = nidx
							q_len += 1
		return true

	# Multi-word (> 60 prototypes) flat 60-bit-word path with lazy unpacking, O(1) collapsed check, and early-out.
	var wc60: int = map_ref.word_count60
	var mw_arr: PackedInt64Array = map_ref._cell_mw60
	var neighbor_mw60: PackedInt64Array = map_ref.neighbor_mw60
	var rev_neighbor_mw60: PackedInt64Array = map_ref.rev_neighbor_mw60
	var allowed_mw: PackedInt64Array = map_ref._allowed_mw60

	while head < q_len:
		var idx := prop_queue[head]
		head += 1
		prop_stamp[idx] = 0

		var c_ent := ent_arr[idx]
		if c_ent == 0:
			return false

		var base_n := idx * 6
		var c_mw_base := idx * wc60
		if c_ent == 1:
			var s_base := col_arr[idx] * 6 * wc60
			for d_idx in 6:
				var nidx := neighbor_idx[base_n + d_idx]
				if nidx < 0 or _in_chunk[nidx] == 0:
					continue
				if ent_arr[nidx] == 0:
					return false
				var n_mw_base := nidx * wc60
				var d_mw_base := s_base + d_idx * wc60
				var changed := false
				var total := 0
				var single_p := -1
				for w60 in wc60:
					var prev := mw_arr[n_mw_base + w60]
					var nxt := prev & neighbor_mw60[d_mw_base + w60]
					if nxt != prev:
						mw_arr[n_mw_base + w60] = nxt
						changed = true
					if nxt != 0:
						var nlo := nxt & 0x3FFFFFFF
						var nhi := nxt >> 30
						var bc := pop[nlo & 0xFF] + pop[(nlo >> 8) & 0xFF] \
							+ pop[(nlo >> 16) & 0xFF] + pop[(nlo >> 24) & 0x3F]
						if nhi != 0:
							bc += pop[nhi & 0xFF] + pop[(nhi >> 8) & 0xFF] \
								+ pop[(nhi >> 16) & 0xFF] + pop[(nhi >> 24) & 0x3F]
						total += bc
						if bc == 1 and total == 1:
							if nlo != 0:
								single_p = w60 * 60 + debruijn[((nlo * 0x077CB531) & 0xFFFFFFFF) >> 27]
							else:
								single_p = w60 * 60 + 30 + debruijn[((nhi * 0x077CB531) & 0xFFFFFFFF) >> 27]
				if changed:
					ent_arr[nidx] = total
					if total == 0:
						col_arr[nidx] = -1
						return false
					col_arr[nidx] = single_p if total == 1 else -1
					if use_buckets and total >= 2 and total <= max_bucket:
						(_buckets[total] as Array).append(nidx)
						if total < _min_bucket_entropy:
							_min_bucket_entropy = total
					if use_dirty and dirty_stamp[nidx] != dirty_id:
						dirty_stamp[nidx] = dirty_id
						dirty_list.append(nidx)
					elif track_changes:
						changed_out.append(positions[nidx])
					if prop_stamp[nidx] != stamp:
						prop_stamp[nidx] = stamp
						if q_len >= prop_queue.size():
							prop_queue.resize(maxi(16, prop_queue.size() * 2))
							map_ref._prop_queue = prop_queue
						prop_queue[q_len] = nidx
						q_len += 1
		else:
			var p_count := 0
			var unpacked := false
			for d_idx in 6:
				var nidx := neighbor_idx[base_n + d_idx]
				if nidx < 0 or _in_chunk[nidx] == 0:
					continue
				var nent := ent_arr[nidx]
				if nent == 0:
					return false
				if nent == 1:
					var rev_base := (col_arr[nidx] * 6 + d_idx) * wc60
					var supported := false
					for w60 in wc60:
						if (mw_arr[c_mw_base + w60] & rev_neighbor_mw60[rev_base + w60]) != 0:
							supported = true
							break
					if not supported:
						var n_mw_base := nidx * wc60
						for w60 in wc60:
							mw_arr[n_mw_base + w60] = 0
						ent_arr[nidx] = 0
						col_arr[nidx] = -1
						return false
					continue

				if not unpacked:
					unpacked = true
					for w60 in wc60:
						var word := mw_arr[c_mw_base + w60]
						if word == 0:
							continue
						var p_base := w60 * 60
						var lo := word & 0x3FFFFFFF
						while lo != 0:
							var lsb := lo & -lo
							active_protos[p_count] = (p_base + debruijn[((lsb * 0x077CB531) & 0xFFFFFFFF) >> 27]) * 6 * wc60
							p_count += 1
							lo &= lo - 1
						var hi := word >> 30
						while hi != 0:
							var lsb := hi & -hi
							active_protos[p_count] = (p_base + 30 + debruijn[((lsb * 0x077CB531) & 0xFFFFFFFF) >> 27]) * 6 * wc60
							p_count += 1
							hi &= hi - 1

				var n_mw_base := nidx * wc60
				for w60 in wc60:
					allowed_mw[w60] = 0
				var d_off := d_idx * wc60
				var covered := false
				for pi in p_count:
					var p_off := active_protos[pi] + d_off
					var all_cov := true
					for w60 in wc60:
						var aw := allowed_mw[w60] | neighbor_mw60[p_off + w60]
						allowed_mw[w60] = aw
						var nw := mw_arr[n_mw_base + w60]
						if (aw & nw) != nw:
							all_cov = false
					if all_cov:
						covered = true
						break
				if covered:
					continue

				var changed := false
				var total := 0
				var single_p := -1
				for w60 in wc60:
					var prev := mw_arr[n_mw_base + w60]
					var nxt := prev & allowed_mw[w60]
					if nxt != prev:
						mw_arr[n_mw_base + w60] = nxt
						changed = true
					if nxt != 0:
						var nlo := nxt & 0x3FFFFFFF
						var nhi := nxt >> 30
						var bc := pop[nlo & 0xFF] + pop[(nlo >> 8) & 0xFF] \
							+ pop[(nlo >> 16) & 0xFF] + pop[(nlo >> 24) & 0x3F]
						if nhi != 0:
							bc += pop[nhi & 0xFF] + pop[(nhi >> 8) & 0xFF] \
								+ pop[(nhi >> 16) & 0xFF] + pop[(nhi >> 24) & 0x3F]
						total += bc
						if bc == 1 and total == 1:
							if nlo != 0:
								single_p = w60 * 60 + debruijn[((nlo * 0x077CB531) & 0xFFFFFFFF) >> 27]
							else:
								single_p = w60 * 60 + 30 + debruijn[((nhi * 0x077CB531) & 0xFFFFFFFF) >> 27]
				if changed:
					ent_arr[nidx] = total
					if total == 0:
						col_arr[nidx] = -1
						return false
					col_arr[nidx] = single_p if total == 1 else -1
					if use_buckets and total >= 2 and total <= max_bucket:
						(_buckets[total] as Array).append(nidx)
						if total < _min_bucket_entropy:
							_min_bucket_entropy = total
					if use_dirty and dirty_stamp[nidx] != dirty_id:
						dirty_stamp[nidx] = dirty_id
						dirty_list.append(nidx)
					elif track_changes:
						changed_out.append(positions[nidx])
					if prop_stamp[nidx] != stamp:
						prop_stamp[nidx] = stamp
						if q_len >= prop_queue.size():
							prop_queue.resize(maxi(16, prop_queue.size() * 2))
							map_ref._prop_queue = prop_queue
						prop_queue[q_len] = nidx
						q_len += 1

	return true
