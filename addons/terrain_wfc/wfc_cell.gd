extends RefCounted
## Internal bitmask-backed WFC cell.
## Stores prototype possibilities as a PackedInt32Array with 30 bits per word
## to avoid signed-bit overflow and eliminate array/dictionary allocations during propagation.

const BITS_PER_WORD := 30
static var _DEBRUIJN32 := PackedByteArray([
	0, 1, 28, 2, 29, 14, 24, 3, 30, 22, 20, 15, 25, 17, 4, 8,
	31, 27, 13, 23, 21, 19, 16, 7, 26, 12, 18, 6, 11, 5, 10, 9,
])
static var _POP8 := PackedByteArray()

var position: Vector3i
var mask: PackedInt32Array
var bits60: int = 0
var entropy: int = 0
var collapsed_index: int = -1


static func preinit_tables() -> void:
	_get_pop8()


static func _get_pop8() -> PackedByteArray:
	if _POP8.is_empty():
		var lut := PackedByteArray()
		lut.resize(256)
		for i in 256:
			var c := 0
			var v := i
			while v != 0:
				c += v & 1
				v >>= 1
			lut[i] = c
		_POP8 = lut
	return _POP8


func _init(pos: Vector3i, initial_mask: PackedInt32Array) -> void:
	position = pos
	set_mask(initial_mask)


func set_mask(new_mask: PackedInt32Array) -> void:
	mask = new_mask.duplicate()
	if mask.size() == 1:
		bits60 = mask[0]
	elif mask.size() == 2:
		bits60 = mask[0] | (mask[1] << 30)
	else:
		bits60 = 0
	_recount()


func set_bits60(new_bits: int) -> void:
	bits60 = new_bits
	var lo := new_bits & 0x3FFFFFFF
	var hi := new_bits >> 30
	mask[0] = lo
	if mask.size() > 1:
		mask[1] = hi
	if new_bits == 0:
		entropy = 0
		collapsed_index = -1
		return
	var pop := _POP8
	var total := int(pop[lo & 0xFF]) + int(pop[(lo >> 8) & 0xFF]) \
		+ int(pop[(lo >> 16) & 0xFF]) + int(pop[(lo >> 24) & 0x3F])
	if hi != 0:
		total += int(pop[hi & 0xFF]) + int(pop[(hi >> 8) & 0xFF]) \
			+ int(pop[(hi >> 16) & 0xFF]) + int(pop[(hi >> 24) & 0x3F])
	entropy = total
	if total == 1:
		if lo != 0:
			collapsed_index = _DEBRUIJN32[((lo * 0x077CB531) & 0xFFFFFFFF) >> 27]
		else:
			collapsed_index = 30 + _DEBRUIJN32[((hi * 0x077CB531) & 0xFFFFFFFF) >> 27]
	else:
		collapsed_index = -1


## Syncs cached fields from flat WfcMap arrays without re-running popcount/CTZ.
func sync_from_u60(new_bits: int, new_entropy: int, new_collapsed: int) -> void:
	bits60 = new_bits
	entropy = new_entropy
	collapsed_index = new_collapsed
	mask[0] = new_bits & 0x3FFFFFFF
	if mask.size() > 1:
		mask[1] = new_bits >> 30


## Syncs cached fields from flat 60-bit multi-word WfcMap storage.
func sync_from_mw60(mw_arr: PackedInt64Array, base_w: int, wc60: int, new_entropy: int, new_collapsed: int) -> void:
	entropy = new_entropy
	collapsed_index = new_collapsed
	var m_size := mask.size()
	for w60 in wc60:
		var word := mw_arr[base_w + w60]
		var m_idx := w60 * 2
		if m_idx < m_size:
			mask[m_idx] = word & 0x3FFFFFFF
		if m_idx + 1 < m_size:
			mask[m_idx + 1] = word >> 30
	bits60 = mw_arr[base_w] if wc60 == 1 else 0


func is_collapsed() -> bool:
	return entropy == 1


func is_contradiction() -> bool:
	return entropy == 0


func intersect_mask(allowed: PackedInt32Array) -> int:
	## Intersects `mask` with `allowed` in place.
	## Returns: 0 if unchanged, 1 if narrowed (>= 1 remaining), -1 if contradiction (0 remaining).
	var changed := false
	for w in mask.size():
		var prev := mask[w]
		var next := prev & allowed[w]
		if next != prev:
			mask[w] = next
			changed = true
	if not changed:
		return 0
	if mask.size() == 1:
		bits60 = mask[0]
	elif mask.size() == 2:
		bits60 = mask[0] | (mask[1] << 30)
	_recount()
	if entropy == 0:
		return -1
	return 1


func collapse_weighted(weights: PackedFloat32Array, rng: RandomNumberGenerator) -> int:
	if entropy <= 0:
		return -1
	if entropy == 1 and collapsed_index >= 0:
		return collapsed_index

	var total_weight := 0.0
	var last_idx := -1
	for w in mask.size():
		var word := mask[w]
		var base := w * BITS_PER_WORD
		while word != 0:
			var lsb := word & -word
			var bit := _ctz30(lsb)
			var idx := base + bit
			if idx < weights.size():
				total_weight += weights[idx]
				last_idx = idx
			word &= word - 1

	if last_idx == -1:
		return -1

	var chosen := last_idx
	if total_weight > 0.0 and entropy > 1:
		var pick := rng.randf() * total_weight
		for w in mask.size():
			var word := mask[w]
			var base := w * BITS_PER_WORD
			var found := false
			while word != 0:
				var lsb := word & -word
				var bit := _ctz30(lsb)
				var idx := base + bit
				if idx < weights.size():
					pick -= weights[idx]
					if pick <= 0.0:
						chosen = idx
						found = true
						break
				word &= word - 1
			if found:
				break

	collapse_to(chosen)
	return chosen


func collapse_to(proto_idx: int) -> void:
	for w in mask.size():
		mask[w] = 0
	var word_idx := proto_idx / BITS_PER_WORD
	var bit := proto_idx % BITS_PER_WORD
	if word_idx >= 0 and word_idx < mask.size():
		mask[word_idx] = 1 << bit
	bits60 = (1 << proto_idx) if proto_idx >= 0 and proto_idx < 60 else 0
	entropy = 1
	collapsed_index = proto_idx


func get_possible_indices() -> PackedInt32Array:
	var out := PackedInt32Array()
	for w in mask.size():
		var word := mask[w]
		var base := w * BITS_PER_WORD
		while word != 0:
			var lsb := word & -word
			var bit := _ctz30(lsb)
			out.append(base + bit)
			word &= word - 1
	return out


func _recount() -> void:
	var pop := _POP8 if not _POP8.is_empty() else _get_pop8()
	var total := 0
	var single := -1
	for w in mask.size():
		var word := mask[w]
		if word == 0:
			continue
		var bits := int(pop[word & 0xFF]) + int(pop[(word >> 8) & 0xFF]) \
			+ int(pop[(word >> 16) & 0xFF]) + int(pop[(word >> 24) & 0x3F])
		total += bits
		if bits == 1 and total == 1:
			single = w * BITS_PER_WORD + _ctz30(word)
	entropy = total
	collapsed_index = single if total == 1 else -1


static func make_empty_mask(word_count: int) -> PackedInt32Array:
	var arr := PackedInt32Array()
	arr.resize(word_count)
	arr.fill(0)
	return arr


static func make_full_mask(proto_count: int) -> PackedInt32Array:
	var word_count := maxi(1, ceili(float(proto_count) / float(BITS_PER_WORD)))
	var arr := PackedInt32Array()
	arr.resize(word_count)
	arr.fill(0)
	for i in proto_count:
		var w := i / BITS_PER_WORD
		var b := i % BITS_PER_WORD
		arr[w] |= (1 << b)
	return arr


static func word_count_for(proto_count: int) -> int:
	return maxi(1, ceili(float(proto_count) / float(BITS_PER_WORD)))


static func set_bit(arr: PackedInt32Array, proto_idx: int) -> void:
	var w := proto_idx / BITS_PER_WORD
	var b := proto_idx % BITS_PER_WORD
	if w >= 0 and w < arr.size():
		arr[w] |= (1 << b)


static func clear_bit(arr: PackedInt32Array, proto_idx: int) -> void:
	var w := proto_idx / BITS_PER_WORD
	var b := proto_idx % BITS_PER_WORD
	if w >= 0 and w < arr.size():
		arr[w] &= ~(1 << b)


static func has_bit(arr: PackedInt32Array, proto_idx: int) -> bool:
	var w := proto_idx / BITS_PER_WORD
	var b := proto_idx % BITS_PER_WORD
	if w < 0 or w >= arr.size():
		return false
	return (arr[w] & (1 << b)) != 0


static func _ctz30(single_bit_val: int) -> int:
	return _DEBRUIJN32[((single_bit_val * 0x077CB531) & 0xFFFFFFFF) >> 27]
