extends RefCounted
## Pure thread-safe background chunk baker for HexTerrain.
## Consumes an immutable Snapshot dictionary constructed on the main thread and produces
## level caches, non-indexed mesh/collision arrays, playable vertex counts, tree transforms,
## and multi-layer foliage/impostor transforms with zero live Node or Gradient access.

const HexGeometry := preload("hex_geometry.gd")
const BiomeProfile := preload("hex_biome_profile.gd")
const FoliageLayer := preload("hex_foliage_layer.gd")

const SQRT3 := 1.7320508
const DIRECTIONS: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, -1),
	Vector2i(-1, 0), Vector2i(-1, 1), Vector2i(0, 1),
]


class CancelToken extends RefCounted:
	var cancelled: bool = false


class Eval extends RefCounted:
	var snap: Dictionary
	var hex_size: float
	var chunk_level: int
	var levels: int
	var step_height: float
	var smooth: bool
	var skirt_depth: float
	var lod_y_sink: float
	var has_lods: bool
	var noise: FastNoiseLite
	var tree_noise: FastNoiseLite
	var terrain_lut: PackedColorArray
	var biome: Dictionary
	var zones: Array
	var tree_zones: Array
	var foliage_layers: Array
	var lattices: Dictionary
	var stamps: Dictionary
	var corner_cache: Dictionary
	var plain_offsets: PackedVector2Array
	var has_clearing_zones: bool = true

	var height_memo := {}
	var corners_memo := {} # Vector2i -> PackedFloat32Array(6) for LOD 0 chunk cells
	var levels_cache := {}
	var hs_scratch := PackedFloat32Array([0, 0, 0, 0, 0, 0])
	var nbr_scratch := PackedFloat32Array([0, 0, 0, 0, 0, 0])
	var cp_scratch: Array[Vector3] = [
		Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
		Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
	]
	var _out_verts := PackedVector3Array()
	var _out_normals := PackedVector3Array()
	var _out_colors := PackedColorArray()
	var blend_target := 0.0

	func _init(p_snap: Dictionary) -> void:
		snap = p_snap
		hex_size = snap["hex_size"]
		chunk_level = snap["chunk_level"]
		levels = snap["levels"]
		step_height = snap["step_height"]
		smooth = snap["smooth"]
		skirt_depth = snap["skirt_depth"]
		lod_y_sink = float(snap.get("lod_y_sink", 0.05))
		has_lods = snap["has_lods"]
		noise = snap["noise"]
		tree_noise = snap["tree_noise"]
		terrain_lut = snap.get("terrain_lut", PackedColorArray())
		biome = snap.get("biome", {})
		zones = snap["zones"]
		tree_zones = snap["tree_zones"]
		foliage_layers = snap.get("foliage_layers", [])
		lattices = snap["lattices"]
		stamps = snap["stamps"]
		corner_cache = snap["corner_cache"].duplicate()
		plain_offsets = corner_offsets(hex_size, 0.0)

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

	func _base_noise(w: Vector2) -> float:
		var raw := noise.get_noise_2d(w.x, w.y)
		if not biome.is_empty():
			return BiomeProfile.shape_noise_from_snapshot(biome, raw, w)
		return raw

	func _noise_height_at(w: Vector2) -> float:
		var n := _base_noise(w)
		var r := float(levels) / 2.0
		return clampf(n * float(levels), -r, r) * step_height

	static func _rect_distance(p: Vector2, z: Dictionary) -> float:
		var c: Vector2 = z["center"]
		var d := p - c
		var cy: float = float(z.get("cos_yaw", 1.0))
		var sy: float = float(z.get("sin_yaw", 0.0))
		var lx := d.x * cy - d.y * sy
		var lz := d.x * sy + d.y * cy
		var ext: Vector2 = z["extents"]
		var qx := maxf(absf(lx) - ext.x, 0.0)
		var qz := maxf(absf(lz) - ext.y, 0.0)
		return Vector2(qx, qz).length()

	static func _zone_weight_and_target(p: Vector2, z: Dictionary) -> Vector2:
		var w := 0.0
		var target := 0.0
		if z["kind"] == &"flatten":
			var bounds: Rect2 = z["bounds"]
			if not bounds.has_point(p):
				return Vector2.ZERO
			var d := 0.0
			if z["shape"] == 0:
				var c: Vector2 = z["center"]
				d = maxf(c.distance_to(p) - float(z["radius"]), 0.0)
			else:
				d = _rect_distance(p, z)
			if d <= 0.0:
				w = 1.0
			else:
				var f: float = z["falloff"]
				w = 1.0 - smoothstep(0.0, f, d) if f > 0.0 else 0.0
			if w > 0.0:
				target = float(z["target"])
		else:
			var pts: PackedVector2Array = z["points"]
			if pts.size() >= 2:
				var half := float(z["road_width"]) * 0.5
				var falloff := float(z["falloff"])
				var inf_bounds: Rect2 = z.get("influence_bounds", (z["bounds"] as Rect2).grow(half + falloff))
				if inf_bounds.has_point(p):
					var res: Vector2
					var seg_grid: Dictionary = z.get("seg_grid", {})
					if not seg_grid.is_empty():
						res = _closest_polyline_grid(p, pts, z["offsets"], seg_grid, float(z.get("seg_cell_inv", 1.0 / 16.0)))
					else:
						res = _closest_polyline(p, pts, z["offsets"])
					var d: float = res.x
					if d <= half:
						w = 1.0
					elif falloff > 0.0 and d < half + falloff:
						w = 1.0 - smoothstep(half, half + falloff, d)
					if w > 0.0:
						target = _road_height_at_offset(z, res.y)
		return Vector2(w, target)

	func _zone_blend(p: Vector2) -> float:
		var best_w := 0.0
		var weight_sum := 0.0
		var target_sum := 0.0
		blend_target = 0.0
		for z: Dictionary in zones:
			var wt := _zone_weight_and_target(p, z)
			var w := wt.x
			if w <= 0.0:
				continue
			if w > best_w:
				best_w = w
			var qw := w * w
			weight_sum += qw
			target_sum += qw * wt.y
		if weight_sum > 0.0:
			blend_target = target_sum / weight_sum
		return best_w

	func _is_foliage_cleared(p: Vector2) -> bool:
		if not has_clearing_zones:
			return false
		for z: Dictionary in zones:
			if not bool(z.get("clear_foliage", true)):
				continue
			if z["kind"] == &"flatten":
				var bounds: Rect2 = z["bounds"]
				if not bounds.has_point(p):
					continue
				var thresh := float(z["falloff"]) * 0.5
				var d := 0.0
				if z["shape"] == 0:
					var c: Vector2 = z["center"]
					d = maxf(c.distance_to(p) - float(z["radius"]), 0.0)
				else:
					d = _rect_distance(p, z)
				if d <= thresh:
					return true
			else:
				var pts: PackedVector2Array = z["points"]
				if pts.size() < 2:
					continue
				var half := float(z["road_width"]) * 0.5
				var falloff := float(z["falloff"])
				var inf_bounds: Rect2 = z.get("influence_bounds", (z["bounds"] as Rect2).grow(half + falloff))
				if not inf_bounds.has_point(p):
					continue
				var thresh := half + falloff * 0.5
				var seg_grid: Dictionary = z.get("seg_grid", {})
				if not seg_grid.is_empty():
					var res := _closest_polyline_grid(p, pts, z["offsets"], seg_grid, float(z.get("seg_cell_inv", 1.0 / 16.0)))
					if res.x <= thresh:
						return true
				else:
					var res := _closest_polyline(p, pts, z["offsets"])
					if res.x <= thresh:
						return true
		return false

	static func _closest_polyline_grid(
		p: Vector2,
		pts: PackedVector2Array,
		offsets: PackedFloat32Array,
		seg_grid: Dictionary,
		cell_inv: float
	) -> Vector2:
		var gkey := Vector2i(floori(p.x * cell_inv), floori(p.y * cell_inv))
		var segs: PackedInt32Array = seg_grid.get(gkey, PackedInt32Array())
		if segs.is_empty():
			return Vector2(INF, 0.0)
		var best_d2 := INF
		var best_off := 0.0
		var px := p.x
		var py := p.y
		for seg_i in segs:
			var a := pts[seg_i]
			var b := pts[seg_i + 1]
			var abx := b.x - a.x
			var aby := b.y - a.y
			var len2 := abx * abx + aby * aby
			var t := 0.0
			if len2 > 1e-12:
				t = clampf(((px - a.x) * abx + (py - a.y) * aby) / len2, 0.0, 1.0)
			var dx := px - (a.x + abx * t)
			var dy := py - (a.y + aby * t)
			var d2 := dx * dx + dy * dy
			if d2 < best_d2:
				best_d2 = d2
				best_off = lerpf(offsets[seg_i], offsets[seg_i + 1], t)
		return Vector2(sqrt(best_d2), best_off)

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

	func _eval_cell_level_and_height(coord: Vector2i) -> int:
		var w := axial_to_world(coord.x, coord.y)
		var n := _base_noise(w)
		var lvl := HexGeometry.quantize_value(n, levels)
		var r := float(levels) / 2.0
		var h := clampf(n * float(levels), -r, r) * step_height
		if not zones.is_empty():
			var bw := _zone_blend(w)
			if bw > 0.0:
				h = lerpf(h, blend_target, bw)
				if bw >= 0.5:
					lvl = HexGeometry.level_for_height_value(blend_target, levels, step_height)
		height_memo[coord] = h
		return lvl

	func baked_level(coord: Vector2i) -> int:
		var w := axial_to_world(coord.x, coord.y)
		var nat := HexGeometry.quantize_value(_base_noise(w), levels)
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

	func _cell_color(coord: Vector2i) -> Color:
		var lvl := level_at(coord)
		var r := float(levels) / 2.0
		var t := clampf((float(lvl) + r) / (2.0 * r), 0.0, 1.0) if r > 0.0 else 0.0
		if not biome.is_empty():
			var h := cell_height(coord) if smooth else float(lvl) * step_height
			var w := axial_to_world(coord.x, coord.y)
			return BiomeProfile.color_from_snapshot(biome, t, h, w, terrain_lut)
		if not terrain_lut.is_empty():
			return BiomeProfile.sample_lut(terrain_lut, t)
		return BiomeProfile.default_elevation_color(t)

	func _cell_corner_heights(coord: Vector2i) -> PackedFloat32Array:
		var cached = corners_memo.get(coord)
		if cached != null:
			return cached
		if not smooth:
			hs_scratch.fill(float(level_at(coord)) * step_height)
			return hs_scratch
		var h := cell_height(coord)
		var n0 := cell_height(Vector2i(coord.x + 1, coord.y))
		var n1 := cell_height(Vector2i(coord.x + 1, coord.y - 1))
		var n2 := cell_height(Vector2i(coord.x, coord.y - 1))
		var n3 := cell_height(Vector2i(coord.x - 1, coord.y))
		var n4 := cell_height(Vector2i(coord.x - 1, coord.y + 1))
		var n5 := cell_height(Vector2i(coord.x, coord.y + 1))
		var inv3 := 1.0 / 3.0
		hs_scratch[0] = (h + n0 + n1) * inv3
		hs_scratch[1] = (h + n5 + n0) * inv3
		hs_scratch[2] = (h + n4 + n5) * inv3
		hs_scratch[3] = (h + n3 + n4) * inv3
		hs_scratch[4] = (h + n2 + n3) * inv3
		hs_scratch[5] = (h + n1 + n2) * inv3
		return hs_scratch

	func _macro_corner_heights(p: Vector2i, L: Dictionary) -> PackedFloat32Array:
		var h := cell_height(p)
		var la: int = L.la
		var lb: int = L.lb
		var lc: int = L.lc
		var ld: int = L.ld
		var n0 := cell_height(Vector2i(p.x + la, p.y + lc))
		var n1 := cell_height(Vector2i(p.x + la - lb, p.y + lc - ld))
		var n2 := cell_height(Vector2i(p.x - lb, p.y - ld))
		var n3 := cell_height(Vector2i(p.x - la, p.y - lc))
		var n4 := cell_height(Vector2i(p.x - la + lb, p.y - lc + ld))
		var n5 := cell_height(Vector2i(p.x + lb, p.y + ld))
		var inv3 := 1.0 / 3.0
		hs_scratch[0] = (h + n0 + n1) * inv3
		hs_scratch[1] = (h + n5 + n0) * inv3
		hs_scratch[2] = (h + n4 + n5) * inv3
		hs_scratch[3] = (h + n3 + n4) * inv3
		hs_scratch[4] = (h + n2 + n3) * inv3
		hs_scratch[5] = (h + n1 + n2) * inv3
		return hs_scratch

	func _emit_top_fan_indexed(
		vi: int,
		cl: Vector2,
		offs: PackedVector2Array,
		hs: PackedFloat32Array,
		col: Color
	) -> int:
		var h0 := hs[0]
		var h1 := hs[1]
		var h2 := hs[2]
		var h3 := hs[3]
		var h4 := hs[4]
		var h5 := hs[5]
		var center_h := (h0 + h1 + h2 + h3 + h4 + h5) * (1.0 / 6.0)
		var cx := cl.x
		var cz := cl.y
		var center_v := Vector3(cx, center_h, cz)
		cp_scratch[0] = Vector3(cx + offs[0].x, h0, cz + offs[0].y)
		cp_scratch[1] = Vector3(cx + offs[1].x, h1, cz + offs[1].y)
		cp_scratch[2] = Vector3(cx + offs[2].x, h2, cz + offs[2].y)
		cp_scratch[3] = Vector3(cx + offs[3].x, h3, cz + offs[3].y)
		cp_scratch[4] = Vector3(cx + offs[4].x, h4, cz + offs[4].y)
		cp_scratch[5] = Vector3(cx + offs[5].x, h5, cz + offs[5].y)
		for k in 6:
			var va := cp_scratch[k]
			var vb := cp_scratch[(k + 1) % 6]
			var nrm := (vb - center_v).cross(va - center_v).normalized()
			_out_verts[vi] = center_v
			_out_verts[vi + 1] = va
			_out_verts[vi + 2] = vb
			_out_normals[vi] = nrm
			_out_normals[vi + 1] = nrm
			_out_normals[vi + 2] = nrm
			_out_colors[vi] = col
			_out_colors[vi + 1] = col
			_out_colors[vi + 2] = col
			vi += 3
		return vi

	func _is_tree_skipped(w: Vector2) -> bool:
		for z: Dictionary in tree_zones:
			var bounds: Rect2 = z["bounds"]
			if not bounds.has_point(w):
				continue
			if z["shape"] == 0:
				var c: Vector2 = z["center"]
				if c.distance_to(w) <= float(z["radius"]):
					return true
			else:
				if _rect_distance(w, z) <= 0.0:
					return true
		return false

	## Returns Vector4(normal.x, normal.y, normal.z, height_y) at world (x, z).
	func surface_normal_and_height(x: float, z: float) -> Vector4:
		var coord := world_to_axial(x, z)
		if not smooth:
			return Vector4(0.0, 1.0, 0.0, float(level_at(coord)) * step_height)
		var c := axial_to_world(coord.x, coord.y)
		var offs := plain_offsets
		var hs := _cell_corner_heights(coord)
		var center_h := (hs[0] + hs[1] + hs[2] + hs[3] + hs[4] + hs[5]) * (1.0 / 6.0)
		var dx := x - c.x
		var dz := z - c.y
		var sector := int(floor((atan2(dz, dx) * (3.0 / PI)) + 0.5))
		sector = ((sector % 6) + 6) % 6
		var k1 := (sector + 1) % 6
		var o2 := offs[sector]
		var o1 := offs[k1]
		var d20 := dx * o2.x + dz * o2.y
		var d21 := dx * o1.x + dz * o1.y
		var inv_r2 := 1.0 / (hex_size * hex_size * 0.75)
		var w1 := (d20 - 0.5 * d21) * inv_r2
		var w2 := (d21 - 0.5 * d20) * inv_r2
		var h := (1.0 - w1 - w2) * center_h + w1 * hs[sector] + w2 * hs[k1]
		var nrm := Vector3(o1.x, hs[k1] - center_h, o1.y).cross(Vector3(o2.x, hs[sector] - center_h, o2.y))
		if nrm.length_squared() < 1e-12:
			nrm = Vector3.UP
		else:
			if nrm.y < 0.0:
				nrm = -nrm
			nrm = nrm.normalized()
		return Vector4(nrm.x, nrm.y, nrm.z, h)

	func _chunk_reach(lod: int) -> float:
		var part: Dictionary = lattices[lod + chunk_level]
		var stride: Dictionary = lattices[lod]
		return axial_to_world(part.la, part.lc).length() / SQRT3 \
			+ 2.0 * axial_to_world(stride.la, stride.lc).length() + hex_size * 2.0

	func bake(center: Vector2i, lod: int, cancel_token: CancelToken = null) -> Dictionary:
		var key := Vector3i(center.x, center.y, lod)
		if cancel_token != null and cancel_token.cancelled:
			return {"cancelled": true, "key": key}

		var origin := axial_to_world(center.x, center.y)
		var reach := _chunk_reach(lod)
		var chunk_bounds := Rect2(origin - Vector2(reach, reach), Vector2(reach * 2.0, reach * 2.0))

		var all_zones := zones
		var all_tree_zones := tree_zones
		var culled_zones: Array = []
		var any_clear := false
		for z: Dictionary in all_zones:
			var b: Rect2 = z.get("influence_bounds", z["bounds"])
			if b.intersects(chunk_bounds):
				culled_zones.append(z)
				if bool(z.get("clear_foliage", true)):
					any_clear = true
		var culled_tree_zones: Array = []
		for tz: Dictionary in all_tree_zones:
			var b: Rect2 = tz["bounds"]
			if b.intersects(chunk_bounds):
				culled_tree_zones.append(tz)
		zones = culled_zones
		tree_zones = culled_tree_zones
		has_clearing_zones = any_clear

		var result := _bake_culled(center, lod, origin, cancel_token)
		zones = all_zones
		tree_zones = all_tree_zones
		has_clearing_zones = true
		return result

	func _bake_culled(center: Vector2i, lod: int, origin: Vector2, cancel_token: CancelToken) -> Dictionary:
		var key := Vector3i(center.x, center.y, lod)
		if cancel_token != null and cancel_token.cancelled:
			return {"cancelled": true, "key": key}

		_out_verts = PackedVector3Array()
		_out_normals = PackedVector3Array()
		_out_colors = PackedColorArray()

		if lod <= 0:
			var cells := chunk_cells(center)
			for coord in cells:
				levels_cache[coord] = _eval_cell_level_and_height(coord)
			var offs := plain_offsets
			var top_vcount := cells.size() * 18
			_out_verts.resize(top_vcount)
			_out_normals.resize(top_vcount)
			_out_colors.resize(top_vcount)
			var vi := 0
			for coord in cells:
				var cl := axial_to_world(coord.x, coord.y) - origin
				var col := _cell_color(coord)
				var hs := _cell_corner_heights(coord)
				if smooth:
					corners_memo[coord] = hs.duplicate()
				vi = _emit_top_fan_indexed(vi, cl, offs, hs, col)
			if not smooth:
				for coord in cells:
					var cl := axial_to_world(coord.x, coord.y) - origin
					var col := _cell_color(coord)
					var own_h := float(level_at(coord)) * step_height
					for k in 6:
						var n_h := float(level_at(coord + DIRECTIONS[(6 - k) % 6])) * step_height
						if own_h <= n_h:
							continue
						var k1 := (k + 1) % 6
						var a_top := Vector3(cl.x + offs[k].x, own_h, cl.y + offs[k].y)
						var b_top := Vector3(cl.x + offs[k1].x, own_h, cl.y + offs[k1].y)
						var a_bot := Vector3(a_top.x, n_h, a_top.z)
						var b_bot := Vector3(b_top.x, n_h, b_top.z)
						var mid := (offs[k] + offs[k1]) * 0.5
						var outward := Vector3(mid.x, 0.0, mid.y)
						HexGeometry.add_face_static(_out_verts, _out_normals, _out_colors, col, a_top, a_bot, b_top, outward)
						HexGeometry.add_face_static(_out_verts, _out_normals, _out_colors, col, b_top, a_bot, b_bot, outward)
		else:
			var L: Dictionary = lattices[lod]
			var w_stride := axial_to_world(L.la, L.lc)
			var offs := corner_offsets(w_stride.length() / SQRT3, atan2(w_stride.y, w_stride.x))
			var mcells := macro_cells(center, lod)
			var top_vcount := mcells.size() * 18
			_out_verts.resize(top_vcount)
			_out_normals.resize(top_vcount)
			_out_colors.resize(top_vcount)
			var vi := 0
			for p in mcells:
				var cl := axial_to_world(p.x, p.y) - origin
				var col := _cell_color(p)
				vi = _emit_top_fan_indexed(vi, cl, offs, _macro_corner_heights(p, L), col)

		var playable_vert_count := _out_verts.size()

		if cancel_token != null and cancel_token.cancelled:
			return {"cancelled": true, "key": key}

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
				var col := _cell_color(p)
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
					HexGeometry.add_face_static(_out_verts, _out_normals, _out_colors, col, a_top, a_bot, b_top, outward)
					HexGeometry.add_face_static(_out_verts, _out_normals, _out_colors, col, b_top, a_bot, b_bot, outward)

		if cancel_token != null and cancel_token.cancelled:
			return {"cancelled": true, "key": key}

		var tree_transforms: Array[Transform3D] = []
		if lod == 0 and snap["has_tree_mesh"] and tree_noise != null:
			tree_transforms = _eval_legacy_trees(center, origin)

		var foliage_transforms: Dictionary = {}
		for layer_idx in foliage_layers.size():
			if cancel_token != null and cancel_token.cancelled:
				return {"cancelled": true, "key": key}
			var layer_snap: Dictionary = foliage_layers[layer_idx]
			if not _layer_active_for_lod(layer_snap, lod):
				continue
			foliage_transforms[layer_idx] = _eval_foliage_layer(center, lod, origin, layer_snap)

		return {
			"cancelled": false,
			"center": center,
			"lod": lod,
			"key": key,
			"levels_cache": levels_cache,
			"verts": _out_verts,
			"normals": _out_normals,
			"colors": _out_colors,
			"playable_vert_count": playable_vert_count,
			"tree_transforms": tree_transforms,
			"foliage_transforms": foliage_transforms,
		}

	func _eval_legacy_trees(center: Vector2i, origin: Vector2) -> Array[Transform3D]:
		var out: Array[Transform3D] = []
		var density := float(snap["tree_density"])
		if density <= 0.0:
			return out
		var scale_range: Vector2 = snap["tree_scale_range"]
		var tree_seed := int(snap["tree_seed"])
		var min_h := float(snap.get("tree_min_height", -INF))
		var max_h := float(snap.get("tree_max_height", INF))
		var max_slope := float(snap.get("tree_max_slope_deg", 90.0))
		var min_ny := cos(deg_to_rad(max_slope)) - 1e-5
		var check_slope := max_slope < 89.999
		var use_frontier := bool(snap.get("tree_respect_frontier_fade", true)) and not biome.is_empty()

		for coord in chunk_cells(center):
			var w := axial_to_world(coord.x, coord.y)
			var h := Eval.eval_tree_hash(coord, tree_seed)
			var jitter := Vector2(h.x - 0.5, h.y - 0.5) * hex_size
			var pos := w + jitter
			var eff_density := density
			if use_frontier:
				eff_density *= BiomeProfile.frontier_density_from_snapshot(biome, pos)
				if eff_density <= 0.0:
					continue
			var roll := clampf((tree_noise.get_noise_2d(w.x, w.y) + 1.0) * 0.5, 0.0, 1.0)
			if roll > eff_density:
				continue
			if _is_tree_skipped(pos):
				continue
			if not zones.is_empty() and _is_foliage_cleared(pos):
				continue
			var sn := surface_normal_and_height(pos.x, pos.y)
			var y := sn.w
			if y < min_h or y > max_h:
				continue
			if check_slope and sn.y < min_ny:
				continue
			var basis_t := Basis(Vector3.UP, h.z * TAU)
			var s := lerpf(scale_range.x, scale_range.y, h.w)
			basis_t = basis_t.scaled(Vector3(s, s, s))
			out.append(Transform3D(basis_t, Vector3(pos.x - origin.x, y, pos.y - origin.y)))
		return out

	static func _layer_active_for_lod(layer_snap: Dictionary, lod: int) -> bool:
		if not bool(layer_snap.get("enabled", true)):
			return false
		if float(layer_snap.get("density", 0.0)) <= 0.0:
			return false
		if lod <= 0:
			return bool(layer_snap.get("has_mesh", false))
		return lod <= int(layer_snap.get("max_lod", 0)) and bool(layer_snap.get("has_impostor_mesh", false))

	func _eval_foliage_layer(center: Vector2i, lod: int, origin: Vector2, layer_snap: Dictionary) -> Array[Transform3D]:
		var out: Array[Transform3D] = []
		var is_coarse := lod >= 1
		var base_density := float(layer_snap["density"])
		if is_coarse:
			base_density *= float(layer_snap["impostor_density_scale"])
		if base_density <= 0.0:
			return out

		var layer_noise: FastNoiseLite = layer_snap["noise"]
		var active_noise: FastNoiseLite = layer_noise if layer_noise != null else tree_noise
		var seed_base := int(layer_snap["seed_offset"])
		if active_noise != null:
			seed_base += active_noise.seed

		var scale_range: Vector2 = layer_snap["scale_range"]
		var min_h := float(layer_snap["min_height"])
		var max_h := float(layer_snap["max_height"])
		var max_slope := float(layer_snap["max_slope_deg"])
		var min_ny := cos(deg_to_rad(max_slope)) - 1e-5
		var check_slope := max_slope < 89.999
		var align_normal := bool(layer_snap["align_to_normal"]) and not is_coarse
		var respect_skip := bool(layer_snap["respect_skip_zones"])
		var respect_flatten := bool(layer_snap["respect_flatten_zones"])
		var respect_frontier := bool(layer_snap["respect_frontier_fade"]) and not biome.is_empty()
		var samples := int(layer_snap["impostor_samples_per_cell"]) if is_coarse else 1
		var y_comp := lod_y_sink * float(lod) if is_coarse else 0.0

		var jitter_span := hex_size
		var cells: Array[Vector2i]
		if is_coarse:
			var L: Dictionary = lattices[lod]
			var w_stride := axial_to_world(L.la, L.lc)
			jitter_span = w_stride.length() / SQRT3
			cells = macro_cells(center, lod)
		else:
			cells = chunk_cells(center)

		for coord in cells:
			var w := axial_to_world(coord.x, coord.y)
			for s_idx in samples:
				var sample_seed := seed_base + s_idx * 997
				var h := Eval.eval_tree_hash(coord, sample_seed)
				var jitter := Vector2(h.x - 0.5, h.y - 0.5) * jitter_span
				var pos := w + jitter

				var eff_density := base_density * FoliageLayer.radial_fade_from_snapshot(layer_snap, pos)
				if respect_frontier:
					eff_density *= BiomeProfile.frontier_density_from_snapshot(biome, pos)
				if eff_density <= 0.0:
					continue
				eff_density = minf(eff_density, 1.0)

				var roll: float
				if active_noise != null:
					var sample_pt := pos if is_coarse else w
					roll = clampf((active_noise.get_noise_2d(sample_pt.x, sample_pt.y) + 1.0) * 0.5, 0.0, 1.0)
				else:
					roll = _eval_hash01(coord.x, coord.y, sample_seed + 404)
				if roll > eff_density:
					continue

				if respect_skip and _is_tree_skipped(pos):
					continue
				if respect_flatten and not zones.is_empty() and _is_foliage_cleared(pos):
					continue

				var sn := surface_normal_and_height(pos.x, pos.y)
				var y := sn.w
				if y < min_h or y > max_h:
					continue
				if check_slope and sn.y < min_ny:
					continue

				var yaw := h.z * TAU
				var sc := lerpf(scale_range.x, scale_range.y, h.w)
				var basis_t: Basis
				if align_normal:
					basis_t = Eval.align_basis_to_normal(Vector3(sn.x, sn.y, sn.z), yaw, sc)
				else:
					basis_t = Basis(Vector3.UP, yaw).scaled(Vector3(sc, sc, sc))
				out.append(Transform3D(basis_t, Vector3(pos.x - origin.x, y + y_comp, pos.y - origin.y)))
		return out

	static func align_basis_to_normal(nrm: Vector3, yaw: float, scale_val: float) -> Basis:
		var up := nrm.normalized()
		if up.length_squared() < 1e-6 or up.y < -0.999:
			up = Vector3.UP
		var tilt := Basis(Quaternion(Vector3.UP, up))
		var b := tilt * Basis(Vector3.UP, yaw)
		return b.scaled(Vector3(scale_val, scale_val, scale_val))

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


static func bake_chunk(snap: Dictionary, center: Vector2i, lod: int, cancel_token: CancelToken = null) -> Dictionary:
	return Eval.new(snap).bake(center, lod, cancel_token)


static func tree_hash(coord: Vector2i, s: int) -> Vector4:
	return Eval.eval_tree_hash(coord, s)


static func hash01(x: int, y: int, s: int) -> float:
	return Eval._eval_hash01(x, y, s)


static func align_basis(nrm: Vector3, yaw: float, scale_val: float) -> Basis:
	return Eval.align_basis_to_normal(nrm, yaw, scale_val)
