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

@export_group("Mesh")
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
	var d := _xz_distance(p)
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


## Returns an immutable plain-data snapshot (baked world polyline + profile) for thread-safe baking.
func create_bake_snapshot() -> Dictionary:
	_refresh_if_dirty()
	var world_pts := PackedVector2Array()
	var offsets := PackedFloat32Array()
	if _flat_curve != null:
		var baked := _flat_curve.get_baked_points()
		world_pts.resize(baked.size())
		offsets.resize(baked.size())
		var acc := 0.0
		for i in baked.size():
			var wp := to_global(baked[i])
			var xz := Vector2(wp.x, wp.z)
			world_pts[i] = xz
			if i > 0:
				acc += world_pts[i - 1].distance_to(xz)
			offsets[i] = acc
	return {
		"kind": &"road",
		"points": world_pts,
		"offsets": offsets,
		"total_len": offsets[offsets.size() - 1] if not offsets.is_empty() else 0.0,
		"bounds": _bounds,
		"profile": _profile.duplicate(),
		"profile_len": _profile_len,
		"road_width": road_width,
		"falloff": falloff,
		"follow_terrain": follow_terrain,
		"constant_height": _constant_height(),
	}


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
	return warnings


func _refresh_cache() -> void:
	_flat_curve = null
	_bounds = Rect2()
	_profile = PackedFloat32Array()
	_profile_len = 0.0
	_last_query = Vector3.INF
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
	var first := true
	for lp in _flat_curve.get_baked_points():
		var wp := to_global(lp)
		var xz := Vector2(wp.x, wp.z)
		if first:
			_bounds = Rect2(xz, Vector2.ZERO)
			first = false
		else:
			_bounds = _bounds.expand(xz)
	_profile_len = _flat_curve.get_baked_length()
	if not follow_terrain or _terrain == null or _profile_len <= 0.0:
		return
	_terrain.ensure_noise()
	var n := maxi(int(ceil(_profile_len / profile_step)) + 1, 2)
	_profile.resize(n)
	for i in n:
		var lp: Vector3 = _flat_curve.sample_baked(_profile_len * float(i) / float(n - 1))
		var wp := to_global(lp)
		_profile[i] = _terrain.sample_base_height(Vector2(wp.x, wp.z))
	for _pass in smoothing_passes:
		var prev := _profile[0]
		for i in range(1, n - 1):
			var cur := _profile[i]
			_profile[i] = (prev + 2.0 * cur + _profile[i + 1]) * 0.25
			prev = cur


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
	if snap_to_level and _terrain != null:
		var s: float = _terrain.step_height
		if s > 0.0:
			return round(height / s) * s
	return height


# =====================================================================
# Ribbon mesh — the visible road surface. Deferred + coalesced, since curve
# edits arrive as bursts of curve_changed while dragging.
# =====================================================================

func _queue_remesh() -> void:
	if _remesh_queued:
		return
	_remesh_queued = true
	_remesh.call_deferred()


func _remesh() -> void:
	_remesh_queued = false
	if not is_inside_tree():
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
