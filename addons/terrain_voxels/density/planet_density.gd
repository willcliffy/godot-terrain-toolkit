@tool
class_name VoxelPlanetDensity
extends VoxelDensitySource
## Spherical density source: a closed planet of `radius` centred on the origin of
## planet-local space, with a noise-displaced surface and optional 3D detail.
##
## density(p) = (radius + surface_height(dir) - |p|) / falloff + detail_amplitude * detail_noise(p)
## with dir = p / |p|. Positive density is solid (see VoxelDensitySource).
##
## `radius + surface_height(dir)` is the *base surface*. With detail off and an iso
## level of 0 the voxel surface lies on it; detail noise displaces the voxel surface
## from it to form overhangs, arches and caves (voxel terrain only).
##
## For ridged or continent-like surfaces, configure the `surface_noise` resource's own
## fractal settings (for example `FastNoiseLite.FRACTAL_RIDGED`) instead of adding a
## second noise, so the radius bound stays a single unit-range test per noise.
##
## fill(), surface_height() and the bound queries only read state, so they are safe
## to call from worker threads.

## Distance from the planet center to the base surface where surface noise is 0.
@export var radius: float = 1000.0:
	set(value):
		if radius == value:
			return
		radius = value
		emit_changed()
## Noise sampled at `dir * radius` to displace the base surface. Null disables it.
@export var surface_noise: Noise:
	set(value):
		if surface_noise == value:
			return
		surface_noise = value
		emit_changed()
## Base-surface height change (in meters) per unit of surface noise.
@export var surface_amplitude: float = 0.0:
	set(value):
		if surface_amplitude == value:
			return
		surface_amplitude = value
		emit_changed()
## 3D noise sampled at the planet-local point. Null, or a zero `detail_amplitude`,
## disables detail.
@export var detail_noise: Noise:
	set(value):
		if detail_noise == value:
			return
		detail_noise = value
		emit_changed()
## Density change per unit of detail noise.
@export var detail_amplitude: float = 0.0:
	set(value):
		if detail_amplitude == value:
			return
		detail_amplitude = value
		emit_changed()
## Distance (in meters) over which the radial term changes density by 1. Must be > 0;
## other values are a configuration error (fill() returns no terrain and the bounds
## are unknown).
@export var falloff: float = 1.0:
	set(value):
		if falloff == value:
			return
		falloff = value
		emit_changed()

func snapshot() -> VoxelDensitySource:
	return duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as VoxelDensitySource

func sample(local_pos: Vector3) -> float:
	if not falloff > 0.0:
		return 0.0
	var r := local_pos.length()
	var dir := local_pos / r if r > 0.0 else Vector3.UP
	var base := radius
	if surface_noise != null and surface_amplitude != 0.0:
		base += surface_amplitude * surface_noise.get_noise_3dv(dir * radius)
	var d := (base - r) / falloff
	if _detail_enabled():
		d += detail_amplitude * detail_noise.get_noise_3dv(local_pos)
	return d

## Height of the base surface above `radius` in direction `dir` (need not be unit length).
func surface_height(dir: Vector3) -> float:
	if surface_noise == null:
		return 0.0
	return surface_amplitude * surface_noise.get_noise_3dv(dir.normalized() * radius)

## Whether surface_radius_bounds() holds for every point and any iso level. False when
## falloff <= 0 or a noise in use is not proven to stay in [-1, 1].
func has_proven_bounds() -> bool:
	if not falloff > 0.0:
		push_error("VoxelPlanetDensity: falloff must be > 0 (got %s)" % falloff)
		return false
	return _noises_bounded()

## Vector2(min_radius, max_radius) of the voxel surface for `iso_level`: every point
## nearer the center than min_radius is solid and every point farther than max_radius
## is air. Meaningful only when has_proven_bounds() is true; otherwise returns
## Vector2(-INF, INF), which culls nothing.
func surface_radius_bounds(iso_level: float) -> Vector2:
	if not falloff > 0.0 or not _noises_bounded():
		return Vector2(-INF, INF)
	return Vector2(_min_radius(iso_level), _max_radius(iso_level))

## False only when bounds are proven and `aabb` lies wholly inside min_radius (all
## solid) or wholly outside max_radius (all air).
func may_contain_surface(aabb: AABB, iso_level: float) -> bool:
	if not falloff > 0.0 or not _noises_bounded():
		return true
	return _aabb_may_contain(aabb.abs(), iso_level)

func fill(origin: Vector3, spacing: float, dims: Vector3i, iso_level: float) -> PackedFloat32Array:
	if not falloff > 0.0:
		push_error("VoxelPlanetDensity: falloff must be > 0 (got %s)" % falloff)
		return PackedFloat32Array()
	if _noises_bounded():
		var region := AABB(origin, Vector3(dims - Vector3i.ONE) * spacing).abs()
		if not _aabb_may_contain(region, iso_level):
			return PackedFloat32Array()

	var use_surface := surface_noise != null and surface_amplitude != 0.0
	var use_detail := _detail_enabled()
	var s_noise := surface_noise
	var s_amp := surface_amplitude
	var d_noise := detail_noise
	var d_amp := detail_amplitude
	var rad := radius
	var inv_falloff := 1.0 / falloff
	var ox := origin.x
	var oy := origin.y
	var oz := origin.z
	var dx := dims.x
	var dy := dims.y
	var dz := dims.z
	var out := PackedFloat32Array()
	out.resize(dx * dy * dz)
	var has_solid := false
	var has_air := false
	var i := 0
	var ex := ox + float(dx - 1) * spacing
	var ey := oy + float(dy - 1) * spacing
	var ez := oz + float(dz - 1) * spacing
	var may_hit_origin := (minf(ox, ex) <= 0.0 and maxf(ox, ex) >= 0.0) \
		and (minf(oy, ey) <= 0.0 and maxf(oy, ey) >= 0.0) \
		and (minf(oz, ez) <= 0.0 and maxf(oz, ez) >= 0.0)

	if use_surface and use_detail and not may_hit_origin:
		for z in dz:
			var wz := oz + float(z) * spacing
			var wz2 := wz * wz
			for y in dy:
				var wy := oy + float(y) * spacing
				var wyz2 := wy * wy + wz2
				var wx := ox
				for x in dx:
					var r := sqrt(wx * wx + wyz2)
					var scale_r := rad / r
					var base := rad + s_amp * s_noise.get_noise_3d(wx * scale_r, wy * scale_r, wz * scale_r)
					var d := (base - r) * inv_falloff + d_amp * d_noise.get_noise_3d(wx, wy, wz)
					out[i] = d
					if d < iso_level:
						has_air = true
					else:
						has_solid = true
					i += 1
					wx += spacing
	elif use_surface and not use_detail and not may_hit_origin:
		for z in dz:
			var wz := oz + float(z) * spacing
			var wz2 := wz * wz
			for y in dy:
				var wy := oy + float(y) * spacing
				var wyz2 := wy * wy + wz2
				var wx := ox
				for x in dx:
					var r := sqrt(wx * wx + wyz2)
					var scale_r := rad / r
					var d := (rad + s_amp * s_noise.get_noise_3d(wx * scale_r, wy * scale_r, wz * scale_r) - r) * inv_falloff
					out[i] = d
					if d < iso_level:
						has_air = true
					else:
						has_solid = true
					i += 1
					wx += spacing
	elif not use_surface and use_detail:
		for z in dz:
			var wz := oz + float(z) * spacing
			var wz2 := wz * wz
			for y in dy:
				var wy := oy + float(y) * spacing
				var wyz2 := wy * wy + wz2
				var wx := ox
				for x in dx:
					var r := sqrt(wx * wx + wyz2)
					var d := (rad - r) * inv_falloff + d_amp * d_noise.get_noise_3d(wx, wy, wz)
					out[i] = d
					if d < iso_level:
						has_air = true
					else:
						has_solid = true
					i += 1
					wx += spacing
	elif not use_surface and not use_detail:
		for z in dz:
			var wz := oz + float(z) * spacing
			var wz2 := wz * wz
			for y in dy:
				var wy := oy + float(y) * spacing
				var wyz2 := wy * wy + wz2
				var wx := ox
				for x in dx:
					var d := (rad - sqrt(wx * wx + wyz2)) * inv_falloff
					out[i] = d
					if d < iso_level:
						has_air = true
					else:
						has_solid = true
					i += 1
					wx += spacing
	else:
		for z in dz:
			var wz := oz + float(z) * spacing
			var wz2 := wz * wz
			for y in dy:
				var wy := oy + float(y) * spacing
				var wyz2 := wy * wy + wz2
				var wx := ox
				for x in dx:
					var r := sqrt(wx * wx + wyz2)
					var base := rad
					if use_surface:
						if r > 0.0:
							var scale_r := rad / r
							base += s_amp * s_noise.get_noise_3d(wx * scale_r, wy * scale_r, wz * scale_r)
						else:
							base += s_amp * s_noise.get_noise_3d(0.0, rad, 0.0)
					var d := (base - r) * inv_falloff
					if use_detail:
						d += d_amp * d_noise.get_noise_3d(wx, wy, wz)
					out[i] = d
					if d < iso_level:
						has_air = true
					else:
						has_solid = true
					i += 1
					wx += spacing
	if not (has_air and has_solid):
		return PackedFloat32Array()
	return out

func _detail_enabled() -> bool:
	return detail_noise != null and detail_amplitude != 0.0

# Each noise in use must pass the shared unit-range test. A disabled term is exactly
# zero, which is proven. An amplitude alone is never treated as a bound.
func _noises_bounded() -> bool:
	if surface_noise != null and surface_amplitude != 0.0 \
			and not VoxelDensitySource.has_unit_noise_bound(surface_noise):
		return false
	if _detail_enabled() and not VoxelDensitySource.has_unit_noise_bound(detail_noise):
		return false
	return true

# Computed in double precision (GDScript float); only the public Vector2 is float32.
func _min_radius(iso_level: float) -> float:
	return radius - _surface_range() - falloff * (_detail_range() + iso_level)

func _max_radius(iso_level: float) -> float:
	return radius + _surface_range() + falloff * (_detail_range() - iso_level)

func _surface_range() -> float:
	return absf(surface_amplitude) if surface_noise != null else 0.0

func _detail_range() -> float:
	return absf(detail_amplitude) if _detail_enabled() else 0.0

func _aabb_may_contain(aabb: AABB, iso_level: float) -> bool:
	var lo := aabb.position
	var hi := aabb.end
	# Squared distances (in doubles) from the origin to the box's nearest point and
	# to its farthest corner.
	var near_sq := 0.0
	var far_sq := 0.0
	for axis in 3:
		var a: float = lo[axis]
		var b: float = hi[axis]
		var n := clampf(0.0, a, b)
		var f := maxf(absf(a), absf(b))
		near_sq += n * n
		far_sq += f * f
	if sqrt(far_sq) < _min_radius(iso_level):
		return false
	if sqrt(near_sq) > _max_radius(iso_level):
		return false
	return true
