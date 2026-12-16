extends RefCounted
## Internal bitmask-backed WFC cell.
## Stores prototype possibilities as a PackedInt32Array with 30 bits per word
## to avoid signed-bit overflow and eliminate array/dictionary allocations during propagation.

const BITS_PER_WORD := 30
static var _POP8 := PackedByteArray()

var position: Vector3i
var mask: PackedInt32Array
var entropy: int = 0
var collapsed_index: int = -1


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
	_recount()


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
	var c := 0
	var v := single_bit_val
	if (v & 0xFFFF) == 0:
		c += 16
		v >>= 16
	if (v & 0xFF) == 0:
		c += 8
		v >>= 8
	if (v & 0xF) == 0:
		c += 4
		v >>= 4
	if (v & 0x3) == 0:
		c += 2
		v >>= 2
	if (v & 0x1) == 0:
		c += 1
	return c
