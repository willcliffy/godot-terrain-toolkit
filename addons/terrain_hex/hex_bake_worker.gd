extends RefCounted
## Pure thread-safe background chunk baker for HexTerrain.
## Consumes an immutable Snapshot dictionary constructed on the main thread and produces
## level caches, non-indexed mesh/collision arrays, and tree transforms with zero Node access.

const HexGeometry := preload("hex_geometry.gd")
const SQRT3 := 1.7320508
const DIRECTIONS: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, -1),
	Vector2i(-1, 0), Vector2i(-1, 1), Vector2i(0, 1),
]


class Eval extends RefCounted:
	var snap: Dictionary
	var hex_size: float
	var chunk_level: int
	var levels: int
	var step_height: float
	var smooth: bool
	var skirt_depth: float
	var has_lods: bool
	var noise: FastNoiseLite
	var tree_noise: FastNoiseLite
	var gradient: Gradient
	var zones: Array
	var tree_zones: Array
	var lattices: Dictionary
	var stamps: Dictionary
	var corner_cache: Dictionary

	var height_memo := {}
	var levels_cache := {}
	var hs_scratch := PackedFloat32Array([0, 0, 0, 0, 0, 0])
	var nbr_scratch := PackedFloat32Array([0, 0, 0, 0, 0, 0])
	var cp_scratch: Array[Vector3] = [
		Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
		Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
	]
	var blend_target := 0.0

	func _init(p_snap: Dictionary) -> void:
		snap = p_snap
		hex_size = snap["hex_size"]
		chunk_level = snap["chunk_level"]
		levels = snap["levels"]
		step_height = snap["step_height"]
		smooth = snap["smooth"]
		skirt_depth = snap["skirt_depth"]
		has_lods = snap["has_lods"]
		noise = snap["noise"]
		tree_noise = snap["tree_noise"]
		gradient = snap["color_gradient"]
		zones = snap["zones"]
		tree_zones = snap["tree_zones"]
		lattices = snap["lattices"]
		stamps = snap["stamps"]
		corner_cache = snap["corner_cache"].duplicate()

	func axial_to_world(q: int, r: int) -> Vector2:
		return Vector2(hex_size * (SQRT3 * q + (SQRT3 / 2.0) * r), hex_size * 1.5 * r)

	func world_to_axial(x: float, z: float) -> Vector2i:
		var qf := (SQRT3 / 3.0 * x - 1.0 / 3.0 * z) / hex_size
		var rf := (2.0 / 3.0 * z) / hex_size
		return _axial_round(qf, rf)

	func _axial_round(qf: float, rf: float) -> Vector2i:
		var xf := qf
		var zf := rf
		var yf := -xf - zf
		var rx := roundi(xf)
		var ry := roundi(yf)
		var rz := roundi(zf)
		var dx := absf(rx - xf)
		var dy := absf(ry - yf)
		var dz := absf(rz - zf)
		if dx > dy and dx > dz:
			rx = -ry - rz
		elif dy > dz:
			ry = -rx - rz
		else:
			rz = -rx - ry
		return Vector2i(rx, rz)

	func corner_offsets(size: float, theta: float) -> PackedVector2Array:
		var key := Vector2(size, theta)
		if corner_cache.has(key):
			return corner_cache[key]
		var out := PackedVector2Array()
		out.resize(6)
		for k in 6:
			var ang := theta + deg_to_rad(60.0 * k - 30.0)
			out[k] = Vector2(size * cos(ang), size * sin(ang))
		corner_cache[key] = out
		return out

	func chunk_cells(center: Vector2i) -> Array[Vector2i]:
		var stamp: Array[Vector2i] = stamps[chunk_level]
		var out: Array[Vector2i] = []
		out.resize(stamp.size())
		for i in stamp.size():
			out[i] = center + stamp[i]
		return out

	func macro_cells(center: Vector2i, lod: int) -> Array[Vector2i]:
		if lod <= 0:
			return chunk_cells(center)
		var L: Dictionary = lattices[lod]
		@warning_ignore("integer_division")
		var center_in_stride := Vector2i(
			(L.ld * center.x - L.lb * center.y) / L.det,
			(-L.lc * center.x + L.la * center.y) / L.det
		)
		var out: Array[Vector2i] = []
		for b in chunk_cells(center_in_stride):
			out.append(Vector2i(L.la * b.x + L.lb * b.y, L.lc * b.x + L.ld * b.y))
		return out

	func _noise_height_at(w: Vector2) -> float:
		var n := noise.get_noise_2d(w.x, w.y)
		var r := float(levels) / 2.0
		return clampf(n * float(levels), -r, r) * step_height

	func _zone_blend(p: Vector2) -> float:
		var best_w := 0.0
		blend_target = 0.0
		for z: Dictionary in zones:
			var w := 0.0
			var target := 0.0
			if z["kind"] == &"flatten":
				var c: Vector2 = z["center"]
				var d := 0.0
				if z["shape"] == 0:
					d = maxf(c.distance_to(p) - float(z["radius"]), 0.0)
				else:
					var ext: Vector2 = z["extents"]
					var dx := maxf(absf(p.x - c.x) - ext.x, 0.0)
					var dz := maxf(absf(p.y - c.y) - ext.y, 0.0)
					d = Vector2(dx, dz).length()
				if d <= 0.0:
					w = 1.0
				else:
					var f: float = z["falloff"]
					w = 1.0 - smoothstep(0.0, f, d) if f > 0.0 else 0.0
				if w > best_w:
					target = float(z["target"])
			else:
				var pts: PackedVector2Array = z["points"]
				if pts.size() >= 2:
					var half := float(z["road_width"]) * 0.5
					var falloff := float(z["falloff"])
					var bounds: Rect2 = z["bounds"]
					if bounds.grow(half + falloff).has_point(p):
						var res := _closest_polyline(p, pts, z["offsets"])
						var d: float = res.x
						if d <= half:
							w = 1.0
						elif falloff > 0.0:
							w = 1.0 - smoothstep(half, half + falloff, d)
						if w > best_w:
							target = _road_height_at_offset(z, res.y)
			if w > best_w:
				best_w = w
				blend_target = target
		return best_w

	static func _closest_polyline(p: Vector2, pts: PackedVector2Array, offsets: PackedFloat32Array) -> Vector2:
		var best_d2 := INF
		var best_off := 0.0
		for i in pts.size() - 1:
			var a := pts[i]
			var b := pts[i + 1]
			var ab := b - a
			var len2 := ab.length_squared()
			var t := 0.0 if len2 <= 1e-12 else clampf((p - a).dot(ab) / len2, 0.0, 1.0)
			var proj := a + ab * t
			var d2 := p.distance_squared_to(proj)
			if d2 < best_d2:
				best_d2 = d2
				best_off = lerpf(offsets[i], offsets[i + 1], t)
		return Vector2(sqrt(best_d2), best_off)

	static func _road_height_at_offset(z: Dictionary, off: float) -> float:
		var profile: PackedFloat32Array = z["profile"]
		var plen: float = z["profile_len"]
		if not z["follow_terrain"] or profile.size() < 2 or plen <= 0.0:
			return float(z["constant_height"])
		var t := clampf(off / plen, 0.0, 1.0) * float(profile.size() - 1)
		var i := int(t)
		var i1 := mini(i + 1, profile.size() - 1)
		return lerpf(profile[i], profile[i1], t - float(i))

	func baked_level(coord: Vector2i) -> int:
		var w := axial_to_world(coord.x, coord.y)
		var nat := HexGeometry.quantize_value(noise.get_noise_2d(w.x, w.y), levels)
		if zones.is_empty():
			return nat
		if _zone_blend(w) >= 0.5:
			return HexGeometry.level_for_height_value(blend_target, levels, step_height)
		return nat

	func level_at(coord: Vector2i) -> int:
		var cached = levels_cache.get(coord)
		if cached != null:
			return cached
		return baked_level(coord)

	func cell_height(coord: Vector2i) -> float:
		var cached = height_memo.get(coord)
		if cached != null:
			return cached
		var w := axial_to_world(coord.x, coord.y)
		var h := _noise_height_at(w)
		if not zones.is_empty():
			var bw := _zone_blend(w)
			if bw > 0.0:
				h = lerpf(h, blend_target, bw)
		height_memo[coord] = h
		return h

	func _cell_corner_heights(coord: Vector2i) -> PackedFloat32Array:
		if not smooth:
			hs_scratch.fill(float(level_at(coord)) * step_height)
			return hs_scratch
		var h := cell_height(coord)
		for j in 6:
			nbr_scratch[j] = cell_height(coord + DIRECTIONS[j])
		for k in 6:
			hs_scratch[k] = (h + nbr_scratch[(6 - k) % 6] + nbr_scratch[(7 - k) % 6]) / 3.0
		return hs_scratch

	func _macro_corner_heights(p: Vector2i, L: Dictionary) -> PackedFloat32Array:
		var h := cell_height(p)
		for j in 6:
			var d: Vector2i = DIRECTIONS[j]
			nbr_scratch[j] = cell_height(p + Vector2i(L.la * d.x + L.lb * d.y, L.lc * d.x + L.ld * d.y))
		for k in 6:
			hs_scratch[k] = (h + nbr_scratch[(6 - k) % 6] + nbr_scratch[(7 - k) % 6]) / 3.0
		return hs_scratch

	func _emit_top_fan(
		verts: PackedVector3Array,
		normals: PackedVector3Array,
		colors: PackedColorArray,
		cl: Vector2,
		offs: PackedVector2Array,
		hs: PackedFloat32Array,
		col: Color
	) -> void:
		var center_h := 0.0
		for k in 6:
			center_h += hs[k]
			cp_scratch[k] = Vector3(cl.x + offs[k].x, hs[k], cl.y + offs[k].y)
		center_h /= 6.0
		var center_v := Vector3(cl.x, center_h, cl.y)
		for k in 6:
			HexGeometry.add_face_static(verts, normals, colors, col, center_v, cp_scratch[(k + 1) % 6], cp_scratch[k], Vector3.UP)

	func _is_tree_skipped(w: Vector2) -> bool:
		for z: Dictionary in tree_zones:
			var c: Vector2 = z["center"]
			if z["shape"] == 0:
				if c.distance_to(w) <= float(z["radius"]):
					return true
			else:
				var ext: Vector2 = z["extents"]
				if absf(w.x - c.x) <= ext.x and absf(w.y - c.y) <= ext.y:
					return true
		return false

	func surface_height(x: float, z: float) -> float:
		var coord := world_to_axial(x, z)
		if not smooth:
			return float(level_at(coord)) * step_height
		var c := axial_to_world(coord.x, coord.y)
		var offs := corner_offsets(hex_size, 0.0)
		var hs := _cell_corner_heights(coord)
		var center_h := 0.0
		for k in 6:
			center_h += hs[k]
		center_h /= 6.0
		var deg := rad_to_deg(atan2(z - c.y, x - c.x))
		var sector := ((int(floor((deg + 30.0) / 60.0)) % 6) + 6) % 6
		var k1 := (sector + 1) % 6
		var v0 := offs[sector]
		var v1 := offs[k1]
		var v2 := Vector2(x, z) - c
		var d00 := v0.dot(v0)
		var d01 := v0.dot(v1)
		var d11 := v1.dot(v1)
		var d20 := v2.dot(v0)
		var d21 := v2.dot(v1)
		var denom := d00 * d11 - d01 * d01
		if absf(denom) < 1e-9:
			return center_h
		var w1 := (d11 * d20 - d01 * d21) / denom
		var w2 := (d00 * d21 - d01 * d20) / denom
		var w0 := 1.0 - w1 - w2
		return w0 * center_h + w1 * hs[sector] + w2 * hs[k1]

	func bake(center: Vector2i, lod: int) -> Dictionary:
		var origin := axial_to_world(center.x, center.y)
		if lod == 0:
			for coord in chunk_cells(center):
				levels_cache[coord] = baked_level(coord)

		var verts := PackedVector3Array()
		var normals := PackedVector3Array()
		var colors := PackedColorArray()

		if lod <= 0:
			var offs := corner_offsets(hex_size, 0.0)
			for coord in chunk_cells(center):
				var cl := axial_to_world(coord.x, coord.y) - origin
				var col := HexGeometry.color_for_level_value(level_at(coord), levels, gradient)
				_emit_top_fan(verts, normals, colors, cl, offs, _cell_corner_heights(coord), col)
				if not smooth:
					var own_h := cp_scratch[0].y
					for k in 6:
						var n_h := float(level_at(coord + DIRECTIONS[(6 - k) % 6])) * step_height
						if own_h <= n_h:
							continue
						var k1 := (k + 1) % 6
						var a_bot := Vector3(cp_scratch[k].x, n_h, cp_scratch[k].z)
						var b_bot := Vector3(cp_scratch[k1].x, n_h, cp_scratch[k1].z)
						var mid := (offs[k] + offs[k1]) * 0.5
						var outward := Vector3(mid.x, 0.0, mid.y)
						HexGeometry.add_face_static(verts, normals, colors, col, cp_scratch[k], a_bot, cp_scratch[k1], outward)
						HexGeometry.add_face_static(verts, normals, colors, col, cp_scratch[k1], a_bot, b_bot, outward)
		else:
			var L: Dictionary = lattices[lod]
			var w_stride := axial_to_world(L.la, L.lc)
			var offs := corner_offsets(w_stride.length() / SQRT3, atan2(w_stride.y, w_stride.x))
			for p in macro_cells(center, lod):
				var cl := axial_to_world(p.x, p.y) - origin
				var col := HexGeometry.color_for_level_value(level_at(p), levels, gradient)
				_emit_top_fan(verts, normals, colors, cl, offs, _macro_corner_heights(p, L), col)

		if has_lods and skirt_depth > 0.0:
			var L: Dictionary = lattices[lod]
			var w_stride := axial_to_world(L.la, L.lc)
			var size_s := hex_size if lod <= 0 else w_stride.length() / SQRT3
			var theta_s := 0.0 if lod <= 0 else atan2(w_stride.y, w_stride.x)
			var offs := corner_offsets(size_s, theta_s)
			var cells := macro_cells(center, lod)
			var member := {}
			for p in cells:
				member[p] = true
			for p in cells:
				var border_mask := 0
				for k in 6:
					var ed: Vector2i = DIRECTIONS[(6 - k) % 6]
					var noff := Vector2i(L.la * ed.x + L.lb * ed.y, L.lc * ed.x + L.ld * ed.y)
					if not member.has(p + noff):
						border_mask |= 1 << k
				if border_mask == 0:
					continue
				var hs := _cell_corner_heights(p) if lod <= 0 else _macro_corner_heights(p, L)
				var cl := axial_to_world(p.x, p.y) - origin
				var col := HexGeometry.color_for_level_value(level_at(p), levels, gradient)
				for k in 6:
					if (border_mask & (1 << k)) == 0:
						continue
					var k1 := (k + 1) % 6
					var h_k := hs[k]
					var h_n := hs[k1]
					var a_top := Vector3(cl.x + offs[k].x, h_k, cl.y + offs[k].y)
					var b_top := Vector3(cl.x + offs[k1].x, h_n, cl.y + offs[k1].y)
					var a_bot := Vector3(a_top.x, h_k - skirt_depth, a_top.z)
					var b_bot := Vector3(b_top.x, h_n - skirt_depth, b_top.z)
					var mid := (offs[k] + offs[k1]) * 0.5
					var outward := Vector3(mid.x, 0.0, mid.y)
					HexGeometry.add_face_static(verts, normals, colors, col, a_top, a_bot, b_top, outward)
					HexGeometry.add_face_static(verts, normals, colors, col, b_top, a_bot, b_bot, outward)

		var tree_transforms: Array[Transform3D] = []
		if lod == 0 and snap["has_tree_mesh"] and tree_noise != null:
			var density := float(snap["tree_density"])
			var scale_range: Vector2 = snap["tree_scale_range"]
			var tree_seed := int(snap["tree_seed"])
			for coord in chunk_cells(center):
				var w := axial_to_world(coord.x, coord.y)
				var roll := clampf((tree_noise.get_noise_2d(w.x, w.y) + 1.0) * 0.5, 0.0, 1.0)
				if roll > density:
					continue
				if _is_tree_skipped(w):
					continue
				if not zones.is_empty() and _zone_blend(w) >= 0.5:
					continue
				var h := Eval.eval_tree_hash(coord, tree_seed)
				var jitter := Vector2(h.x - 0.5, h.y - 0.5) * hex_size
				var pos := w + jitter
				var y := surface_height(pos.x, pos.y)
				var basis_t := Basis(Vector3.UP, h.z * TAU)
				var s := lerpf(scale_range.x, scale_range.y, h.w)
				basis_t = basis_t.scaled(Vector3(s, s, s))
				tree_transforms.append(Transform3D(basis_t, Vector3(pos.x - origin.x, y, pos.y - origin.y)))

		return {
			"center": center,
			"lod": lod,
			"key": Vector3i(center.x, center.y, lod),
			"levels_cache": levels_cache,
			"verts": verts,
			"normals": normals,
			"colors": colors,
			"tree_transforms": tree_transforms,
		}


	static func eval_tree_hash(coord: Vector2i, s: int) -> Vector4:
		return Vector4(
			_eval_hash01(coord.x, coord.y, s),
			_eval_hash01(coord.x, coord.y, s + 101),
			_eval_hash01(coord.x, coord.y, s + 202),
			_eval_hash01(coord.x, coord.y, s + 303),
		)

	static func _eval_hash01(x: int, y: int, s: int) -> float:
		var h := x * 374761393 + y * 668265263 + s * 2246822519
		h = (h ^ (h >> 13)) * 1274126177
		h = h ^ (h >> 16)
		return float(h & 0x7FFFFFFF) / float(0x7FFFFFFF)


static func bake_chunk(snap: Dictionary, center: Vector2i, lod: int) -> Dictionary:
	return Eval.new(snap).bake(center, lod)


static func tree_hash(coord: Vector2i, s: int) -> Vector4:
	return Eval.eval_tree_hash(coord, s)
