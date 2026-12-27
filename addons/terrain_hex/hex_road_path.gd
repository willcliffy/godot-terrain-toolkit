@tool
class_name HexRoadPath3D
extends Path3D

## A road drawn as a Path3D over HexTerrain. Control-point Y is ignored — all
## queries run against an internal Y-flattened copy of the curve (_flat_curve),
## so points dropped onto sloped ground in the editor behave as if authored on
## the y=0 plane. The road's height comes from a baked, low-passed profile of
## the natural terrain along the curve (follow_terrain, the default) or from a
## constant `height`.
##
## Terrain flattening rides the existing zone system: the node registers with
## the ancestor HexTerrain through the same duck-typed interface as
## HexFlattenZone3D (weight_at / center_world / influence_radius), so the
## terrain mesh, trimesh collision, surface_height queries, and tree exclusion
## along the roadbed all pick the road up with no HexTerrain-side special
## casing. On top of that it exposes target_height_at(p) — a per-point target
## HexTerrain prefers over the single-height _zone_target — so the roadbed can
## grade along its length.
##
## The visible road surface is a generated ribbon (a MeshInstance3D child this
## node owns and rebuilds itself): cross-sections sampled along the curve at
## mesh_step, draped at the same profile height the flattening targets, lifted
## by surface_offset so it never z-fights the terrain. No collision of its own —
## the flattened terrain trimesh underneath is the road's walking surface.
##
## Keep the node upright (yaw-only rotation, uniform scale 1): the flattening
## math works on XZ distances to the curve.

## Full width (world units) of the flat roadbed core, centered on the curve.
@export var road_width := 8.0:
	set(value):
		road_width = maxf(value, 0.0)
		_notify()
## Blend band width (world units) just outside the core, easing the roadbed
## into the surrounding terrain; 0 = hard shoulder.
@export var falloff := 8.0:
	set(value):
		falloff = maxf(value, 0.0)
		_notify()

@export_group("Height")
## Grade along the natural terrain: bake a low-passed height profile of the
## unflattened ground along the curve, and target that per point. Off = the
## whole road sits at the constant `height`.
@export var follow_terrain := true:
	set(value):
		follow_terrain = value
		_notify()
## Constant target height (world Y) when follow_terrain is off.
@export var height := 0.0:
	set(value):
		height = value
		_notify()
## Snap the constant height to the nearest elevation level (constant mode only;
## a graded profile would terrace if snapped).
@export var snap_to_level := true:
	set(value):
		snap_to_level = value
		_notify()
## Arc-length spacing (world units) between height-profile samples.
@export var profile_step := 4.0:
	set(value):
		profile_step = maxf(value, 0.5)
		_notify()
## Box-blur passes over the profile samples. More passes = gentler grades that
## cut deeper through bumps; 0 copies the terrain exactly.
@export_range(0, 32) var smoothing_passes := 4:
	set(value):
		smoothing_passes = maxi(value, 0)
		_notify()
## Optional lower bound clamped on road elevation profiles before and after smoothing (`-INF` = unbounded).
@export var min_height := -INF:
	set(value):
		min_height = value
		update_configuration_warnings()
		_notify()
## Optional upper bound clamped on road elevation profiles before and after smoothing (`INF` = unbounded).
@export var max_height := INF:
	set(value):
		max_height = value
		update_configuration_warnings()
		_notify()

@export_group("Mesh")
## Generates the visual road ribbon MeshInstance3D child. Disable for grading-only roads.
@export var generate_mesh := true:
	set(value):
		if generate_mesh == value:
			return
		generate_mesh = value
		if not generate_mesh:
			_remesh_queued = false
			_clear_road_mesh()
		else:
			_queue_remesh()
## Material for the ribbon. Null = a plain asphalt-gray StandardMaterial3D.
## UVs: u spans the width 0..1, v is arc length / texture_length.
@export var road_material: Material:
	set(value):
		road_material = value
		_queue_remesh()
## Lift of the ribbon above the flattened terrain (prevents z-fighting).
@export var surface_offset := 0.08:
	set(value):
		surface_offset = value
		_queue_remesh()
## Arc-length spacing (world units) between ribbon cross-sections.
@export var mesh_step := 2.0:
	set(value):
		mesh_step = maxf(value, 0.25)
		_queue_remesh()
## World units of road length per UV.y repeat of road_material.
@export var texture_length := 8.0:
	set(value):
		texture_length = maxf(value, 0.01)
		_queue_remesh()

## The owning HexTerrain (a node exposing _register_zone), or null when unparented.
var _terrain: Node = null

## Generated ribbon child. Never serialized (owner stays null).
var _mesh_instance: MeshInstance3D
var _default_material: StandardMaterial3D
var _remesh_queued := false

## Lazily rebuilt caches (see _refresh_cache): the Y-flattened query curve,
## world-XZ bounds of its baked points for weight_at's early-out, and the
## graded height profile, sampled uniformly over the baked length.
var _dirty := true
var _flat_curve: Curve3D
var _bounds := Rect2()
var _profile := PackedFloat32Array()
var _profile_len := 0.0
var _query_pts := PackedVector2Array()
var _query_offsets := PackedFloat32Array()
var _seg_grid: Dictionary = {} # Vector2i -> PackedInt32Array of segment start indices
const _SEG_GRID_CELL := 16.0
const _SEG_GRID_INV := 1.0 / 16.0
var _last_seg_p := Vector2.INF
var _last_seg_res := Vector2(INF, 0.0)

## 1-entry memo of the last closest-offset query. The zone pipeline asks
## weight_at(p) and then target_height_at(p) for the SAME point (HexTerrain's
## _zone_blend, then _zone_target_at on the winner); both reduce to the curve's
## closest offset, and each get_closest_offset is a linear scan of the baked
## polyline — the memo collapses the pair to one scan per cell.
var _last_query := Vector3.INF
var _last_offset := 0.0


func _init() -> void:
	# Path3D re-emits its Curve3D's changed signal; redrawing the path in the
	# editor invalidates caches and rebakes affected chunks live.
	curve_changed.connect(_notify)


func _enter_tree() -> void:
	_terrain = _find_terrain()
	if _terrain != null:
		_terrain._register_zone(self)
	set_notify_transform(true)
	_dirty = true
	_queue_remesh()


func _exit_tree() -> void:
	if _terrain != null:
		_terrain._unregister_zone(self)
		_terrain = null


## Moving the node re-grades and re-flattens at the new position.
func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_notify()


## Invalidate caches, queue a ribbon rebuild, and tell HexTerrain to rebuild the
## chunks this road touches (no-op until registered).
func _notify() -> void:
	_dirty = true
	_queue_remesh()
	if _terrain != null:
		_terrain._zone_changed(self)


## Walk ancestors for HexTerrain (duck-typed, to avoid a circular preload).
func _find_terrain() -> Node:
	var n := get_parent()
	while n != null:
		if n.has_method("_register_zone"):
			return n
		n = n.get_parent()
	return null


# =====================================================================
# Zone interface — what HexTerrain._zone_blend / _apply_zone_edits consume.
# =====================================================================

## Blend weight at world point p=(x, z): 1 within road_width/2 of the curve,
## smoothstepped to 0 across the falloff band. Pure function of p while the
## curve is static, so chunk borders agree.
func weight_at(p: Vector2) -> float:
	if curve == null or curve.point_count < 2:
		return 0.0
	_refresh_if_dirty()
	var half := road_width * 0.5
	var reach := half + falloff
	# Cheap reject: this runs per cell per chunk build across the whole terrain.
	if not _bounds.grow(reach).has_point(p):
		return 0.0
	var res := _closest_query_polyline(p)
	var d := res.x
	if d > reach:
		return 0.0
	if d <= half:
		return 1.0
	if falloff <= 0.0:
		return 0.0
	return 1.0 - smoothstep(half, half + falloff, d)


## Per-point target height HexTerrain prefers over the flat _zone_target: the
## graded profile at p's closest arc-length offset, or the constant height.
func target_height_at(p: Vector2) -> float:
	if not follow_terrain:
		return _constant_height()
	_refresh_if_dirty()
	if _profile.size() < 2 or _flat_curve == null:
		return _constant_height()
	var res := _closest_query_polyline(p)
	if res.x < INF:
		return _height_at_offset(res.y)
	return _height_at_offset(_closest_offset(_to_plane(p)))


## Zone center on the XZ plane: the middle of the curve's bounds. Only used
## (with influence_radius) to find affected chunks, so coarse is fine.
func center_world() -> Vector2:
	_refresh_if_dirty()
	return _bounds.get_center()


## Outer reach from center_world: bounds half-diagonal + width + falloff.
func influence_radius() -> float:
	_refresh_if_dirty()
	return _bounds.size.length() * 0.5 + road_width * 0.5 + falloff


## Tight world-XZ AABB covering this road's bed and falloff shoulders.
func influence_aabb() -> Rect2:
	_refresh_if_dirty()
	return _bounds.grow(road_width * 0.5 + falloff)


# =====================================================================
# Curve queries + caches. All XZ: query points drop onto the y=0 plane and are
# matched against _flat_curve (the authored curve with control-point Y zeroed),
# so distances and offsets are true plan-view measurements no matter where the
# editor dropped the points vertically.
# =====================================================================

## World XZ point -> local-space point on the y=0 query plane.
func _to_plane(p: Vector2) -> Vector3:
	var lp := to_local(Vector3(p.x, 0.0, p.y))
	lp.y = 0.0
	return lp


## XZ distance from world point p to the curve.
func _xz_distance(p: Vector2) -> float:
	_refresh_if_dirty()
	if _flat_curve == null:
		return INF
	var lp := _to_plane(p)
	return lp.distance_to(_flat_curve.sample_baked(_closest_offset(lp)))


## Arc-length offset of the curve point closest to local plane point lp,
## memoized for the immediately repeated query (see _last_query).
func _closest_offset(lp: Vector3) -> float:
	if lp != _last_query:
		_last_query = lp
		_last_offset = _flat_curve.get_closest_offset(lp)
	return _last_offset


## Returns the horizontal world-XZ distance from `world_xz` to the centerline of this road.
func distance_to_road(world_xz: Vector2) -> float:
	return _xz_distance(world_xz)


## Returns true if a deferred road ribbon remesh is queued.
func has_pending_remesh() -> bool:
	return _remesh_queued


## Returns an immutable plain-data snapshot (decimated world polyline + spatial segment grid + profile)
## for thread-safe background baking.
func create_bake_snapshot() -> Dictionary:
	_refresh_if_dirty()
	var grid_copy: Dictionary = {}
	for k in _seg_grid:
		grid_copy[k] = (_seg_grid[k] as PackedInt32Array).duplicate()
	return {
		"kind": &"road",
		"points": _query_pts.duplicate(),
		"offsets": _query_offsets.duplicate(),
		"seg_grid": grid_copy,
		"seg_cell_inv": _SEG_GRID_INV,
		"total_len": _query_offsets[_query_offsets.size() - 1] if not _query_offsets.is_empty() else 0.0,
		"bounds": _bounds,
		"influence_bounds": _bounds.grow(road_width * 0.5 + falloff),
		"profile": _profile.duplicate(),
		"profile_len": _profile_len,
		"road_width": road_width,
		"falloff": falloff,
		"follow_terrain": follow_terrain,
		"constant_height": _constant_height(),
		"clear_foliage": true,
	}


## Fast O(1)-grid closest polyline query returning Vector2(distance, arc_offset).
## Returns Vector2(INF, 0.0) when `p` falls in an empty grid cell outside reach.
func _closest_query_polyline(p: Vector2) -> Vector2:
	if p == _last_seg_p:
		return _last_seg_res
	_last_seg_p = p
	var key := Vector2i(floori(p.x * _SEG_GRID_INV), floori(p.y * _SEG_GRID_INV))
	var segs: PackedInt32Array = _seg_grid.get(key, PackedInt32Array())
	if segs.is_empty():
		_last_seg_res = Vector2(INF, 0.0)
		return _last_seg_res
	var best_d2 := INF
	var best_off := 0.0
	var px := p.x
	var py := p.y
	for seg_i in segs:
		var a := _query_pts[seg_i]
		var b := _query_pts[seg_i + 1]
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
			best_off = lerpf(_query_offsets[seg_i], _query_offsets[seg_i + 1], t)
	_last_seg_res = Vector2(sqrt(best_d2), best_off)
	return _last_seg_res


func _refresh_if_dirty() -> void:
	if _dirty:
		_refresh_cache()


## Rebake the world-XZ bounds (weight_at's early-out) and, in follow_terrain
## mode, the height profile: the natural (unflattened) terrain height sampled
## every profile_step along the arc length, box-blurred smoothing_passes times
## so the road grades gently instead of copying every bump. Sampling
## _noise_height_at directly (not cell_height) keeps the profile independent
## of the road's own flattening — no feedback, no zone-ordering issues.
func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place HexRoadPath3D as a descendant of a HexTerrain node.")
	if curve == null or curve.point_count < 2:
		warnings.append("Assign a Curve3D with at least 2 points.")
	if not is_nan(min_height) and not is_nan(max_height) and min_height > max_height:
		warnings.append("min_height (%s) is greater than max_height (%s); height clamping bounds are inverted." % [min_height, max_height])
	return warnings


func _clamp_height(h: float) -> float:
	var lo := min_height
	var hi := max_height
	if not is_nan(lo) and not is_nan(hi) and lo > hi:
		var tmp := lo
		lo = hi
		hi = tmp
	if not is_nan(lo) and h < lo:
		h = lo
	if not is_nan(hi) and h > hi:
		h = hi
	return h


func _refresh_cache() -> void:
	_flat_curve = null
	_bounds = Rect2()
	_profile = PackedFloat32Array()
	_profile_len = 0.0
	_query_pts = PackedVector2Array()
	_query_offsets = PackedFloat32Array()
	_seg_grid.clear()
	_last_query = Vector3.INF
	_last_seg_p = Vector2.INF
	if not is_inside_tree():
		return
	_dirty = false
	if curve == null or curve.point_count < 2:
		return
	# The Y-flattened query curve: the authored control points (and handles)
	# projected onto the local y=0 plane.
	_flat_curve = Curve3D.new()
	_flat_curve.bake_interval = curve.bake_interval
	for i in curve.point_count:
		var pos := curve.get_point_position(i)
		var pin := curve.get_point_in(i)
		var pout := curve.get_point_out(i)
		pos.y = 0.0
		pin.y = 0.0
		pout.y = 0.0
		_flat_curve.add_point(pos, pin, pout)

	var baked := _flat_curve.get_baked_points()
	var n_baked := baked.size()
	if n_baked >= 2:
		var raw_pts := PackedVector2Array()
		var raw_offs := PackedFloat32Array()
		raw_pts.resize(n_baked)
		raw_offs.resize(n_baked)
		var acc := 0.0
		for i in n_baked:
			var wp := to_global(baked[i])
			var xz := Vector2(wp.x, wp.z)
			raw_pts[i] = xz
			if i == 0:
				_bounds = Rect2(xz, Vector2.ZERO)
			else:
				_bounds = _bounds.expand(xz)
				acc += raw_pts[i - 1].distance_to(xz)
			raw_offs[i] = acc

		# Decimate over-dense baked points while keeping chord error <= 0.05m and max segment <= 2.0m.
		var qpts := PackedVector2Array()
		var qoffs := PackedFloat32Array()
		qpts.append(raw_pts[0])
		qoffs.append(raw_offs[0])
		var anchor_idx := 0
		var max_chord_err2 := 0.05 * 0.05
		var max_seg_len := 2.0
		for i in range(1, n_baked - 1):
			var seg_len := raw_offs[i] - raw_offs[anchor_idx]
			var keep := seg_len >= max_seg_len
			if not keep:
				var a := raw_pts[anchor_idx]
				var b := raw_pts[i + 1]
				var ab := b - a
				var ab2 := ab.length_squared()
				var p := raw_pts[i]
				var t := clampf((p - a).dot(ab) / ab2, 0.0, 1.0) if ab2 > 1e-12 else 0.0
				if p.distance_squared_to(a + ab * t) > max_chord_err2:
					keep = true
			if keep:
				qpts.append(raw_pts[i])
				qoffs.append(raw_offs[i])
				anchor_idx = i
		qpts.append(raw_pts[n_baked - 1])
		qoffs.append(raw_offs[n_baked - 1])
		_query_pts = qpts
		_query_offsets = qoffs

		# Build coarse 16m 2D spatial grid mapping cell -> segment indices within reach (half + falloff).
		var reach := road_width * 0.5 + falloff + 0.01
		var tmp_grid: Dictionary = {}
		for seg_i in _query_pts.size() - 1:
			var a := _query_pts[seg_i]
			var b := _query_pts[seg_i + 1]
			var min_cx := floori((minf(a.x, b.x) - reach) * _SEG_GRID_INV)
			var max_cx := floori((maxf(a.x, b.x) + reach) * _SEG_GRID_INV)
			var min_cz := floori((minf(a.y, b.y) - reach) * _SEG_GRID_INV)
			var max_cz := floori((maxf(a.y, b.y) + reach) * _SEG_GRID_INV)
			for cx in range(min_cx, max_cx + 1):
				for cz in range(min_cz, max_cz + 1):
					var gkey := Vector2i(cx, cz)
					var arr: Array = tmp_grid.get(gkey, [])
					if arr.is_empty():
						tmp_grid[gkey] = arr
					arr.append(seg_i)
		for gkey in tmp_grid:
			_seg_grid[gkey] = PackedInt32Array(tmp_grid[gkey])
	_profile_len = _flat_curve.get_baked_length()
	if not follow_terrain or _terrain == null or _profile_len <= 0.0:
		return
	_terrain.ensure_noise()
	var n := maxi(int(ceil(_profile_len / profile_step)) + 1, 2)
	_profile.resize(n)
	for i in n:
		var lp: Vector3 = _flat_curve.sample_baked(_profile_len * float(i) / float(n - 1))
		var wp := to_global(lp)
		_profile[i] = _clamp_height(_terrain.sample_base_height(Vector2(wp.x, wp.z)))
	for _pass in smoothing_passes:
		var prev := _profile[0]
		for i in range(1, n - 1):
			var cur := _profile[i]
			_profile[i] = (prev + 2.0 * cur + _profile[i + 1]) * 0.25
			prev = cur
	for i in n:
		_profile[i] = _clamp_height(_profile[i])


## Road height at arc-length offset `off`: lerped profile sample, or the
## constant height when there is no profile.
func _height_at_offset(off: float) -> float:
	if _profile.size() < 2 or _profile_len <= 0.0:
		return _constant_height()
	var t := clampf(off / _profile_len, 0.0, 1.0) * float(_profile.size() - 1)
	var i := int(t)
	var i1 := mini(i + 1, _profile.size() - 1)
	return lerpf(_profile[i], _profile[i1], t - float(i))


## The constant-mode target: `height`, snapped to HexTerrain's elevation step
## when snap_to_level (mirrors HexTerrain._zone_target's snapping).
func _constant_height() -> float:
	var h := _clamp_height(height)
	if snap_to_level and _terrain != null:
		var s: float = _terrain.step_height
		if s > 0.0:
			var snapped := roundf(h / s) * s
			var lo := min_height
			var hi := max_height
			if not is_nan(lo) and not is_nan(hi) and lo > hi:
				var tmp := lo
				lo = hi
				hi = tmp
			var has_lo := not is_nan(lo) and not is_inf(lo)
			var has_hi := not is_nan(hi) and not is_inf(hi)
			if (not has_lo or snapped >= lo - 1e-6) and (not has_hi or snapped <= hi + 1e-6):
				return snapped
			var min_step := ceilf(lo / s) * s if has_lo else -INF
			var max_step := floorf(hi / s) * s if has_hi else INF
			if min_step <= max_step + 1e-6:
				return clampf(snapped, min_step, max_step)
			return clampf(snapped, lo if has_lo else -INF, hi if has_hi else INF)
	return h


func _clear_road_mesh() -> void:
	if _mesh_instance != null and is_instance_valid(_mesh_instance):
		if _mesh_instance.get_parent() == self:
			remove_child(_mesh_instance)
		_mesh_instance.queue_free()
	_mesh_instance = null
	var existing := get_node_or_null("RoadMesh")
	if existing != null and existing is MeshInstance3D:
		remove_child(existing)
		existing.queue_free()


# =====================================================================
# Ribbon mesh — the visible road surface. Deferred + coalesced, since curve
# edits arrive as bursts of curve_changed while dragging.
# =====================================================================

func _queue_remesh() -> void:
	if not generate_mesh:
		_clear_road_mesh()
		return
	if _remesh_queued:
		return
	_remesh_queued = true
	_remesh.call_deferred()


func _remesh() -> void:
	_remesh_queued = false
	if not is_inside_tree():
		return
	if not generate_mesh:
		_clear_road_mesh()
		return
	if _mesh_instance == null:
		_mesh_instance = MeshInstance3D.new()
		_mesh_instance.name = "RoadMesh"
		add_child(_mesh_instance)
	_refresh_if_dirty()
	var length := _profile_len
	if _flat_curve == null or _terrain == null or length <= 0.0:
		_mesh_instance.mesh = null
		return

	var half := road_width * 0.5
	var steps := maxi(int(ceil(length / mesh_step)), 1)
	var vert_count := steps * 6
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	verts.resize(vert_count)
	normals.resize(vert_count)
	uvs.resize(vert_count)

	var vi := 0
	var prev_l := Vector3.ZERO
	var prev_r := Vector3.ZERO
	var prev_v := 0.0
	for i in steps + 1:
		var off := length * float(i) / float(steps)
		# Cross-section: center + XZ tangent (central difference of world-space
		# samples) -> lateral edge points, draped at the graded height.
		var wc := to_global(_flat_curve.sample_baked(off))
		var wa := to_global(_flat_curve.sample_baked(minf(off + 0.5, length)))
		var wb := to_global(_flat_curve.sample_baked(maxf(off - 0.5, 0.0)))
		var tang := Vector2(wa.x - wb.x, wa.z - wb.z)
		if tang.length_squared() < 1e-8:
			tang = Vector2.RIGHT
		var perp := Vector2(-tang.y, tang.x).normalized() * half
		var y := _height_at_offset(off) + surface_offset
		var c := Vector2(wc.x, wc.z)
		var l := to_local(Vector3(c.x + perp.x, y, c.y + perp.y))
		var r := to_local(Vector3(c.x - perp.x, y, c.y - perp.y))
		var v := off / texture_length
		if i > 0:
			vi = _write_face(verts, normals, uvs, vi, prev_l, prev_r, l, Vector2(0.0, prev_v), Vector2(1.0, prev_v), Vector2(0.0, v))
			vi = _write_face(verts, normals, uvs, vi, prev_r, r, l, Vector2(1.0, prev_v), Vector2(1.0, v), Vector2(0.0, v))
		prev_l = l
		prev_r = r
		prev_v = v

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_mesh_instance.mesh = mesh
	_mesh_instance.material_override = _material()


## Write one flat-shaded, up-facing triangle (clockwise front-face emission, plus UVs).
func _write_face(
	verts: PackedVector3Array,
	normals: PackedVector3Array,
	uvs: PackedVector2Array,
	vi: int,
	v0: Vector3,
	v1: Vector3,
	v2: Vector3,
	uv0: Vector2,
	uv1: Vector2,
	uv2: Vector2
) -> int:
	var nrm := (v1 - v0).cross(v2 - v0)
	if nrm.y < 0.0:
		var tv := v1
		v1 = v2
		v2 = tv
		var tuv := uv1
		uv1 = uv2
		uv2 = tuv
		nrm = -nrm
	var unit_nrm := nrm.normalized()
	verts[vi] = v0
	verts[vi + 1] = v2
	verts[vi + 2] = v1
	normals[vi] = unit_nrm
	normals[vi + 1] = unit_nrm
	normals[vi + 2] = unit_nrm
	uvs[vi] = uv0
	uvs[vi + 1] = uv2
	uvs[vi + 2] = uv1
	return vi + 3


func _material() -> Material:
	if road_material != null:
		return road_material
	if _default_material == null:
		_default_material = StandardMaterial3D.new()
		_default_material.albedo_color = Color(0.26, 0.25, 0.24)
		_default_material.roughness = 1.0
	return _default_material
