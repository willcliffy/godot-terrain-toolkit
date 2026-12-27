@tool
extends VoxelDensitySource
class_name VoxelNoise3DDensity
## Full 3D noise: supports overhangs, arches and caves.
##
## density = amplitude * noise(p) + (ground_height - p.y) / ground_falloff
##
## The ground term pulls the field toward solid below ground_height and air above it,
## so the result still reads as terrain. Set ground_falloff to 0 for pure noise
## (floating blobs that fill every vertical chunk layer).

## 3D Noise resource sampled in world space.
@export var noise: Noise = FastNoiseLite.new():
	set(value):
		if noise == value:
			return
		noise = value
		emit_changed()
## Density contribution per unit of noise.
@export var amplitude: float = 1.0:
	set(value):
		if amplitude == value:
			return
		amplitude = value
		emit_changed()
## World-space Y where the ground bias term equals zero.
@export var ground_height: float = 0.0:
	set(value):
		if ground_height == value:
			return
		ground_height = value
		emit_changed()
## Distance (in meters) over which the ground term changes by 1. Larger values give
## taller, more cave-heavy terrain. 0 disables the ground term.
@export var ground_falloff: float = 16.0:
	set(value):
		if ground_falloff == value:
			return
		ground_falloff = value
		emit_changed()

func snapshot() -> VoxelDensitySource:
	return duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as VoxelDensitySource

func sample(local_pos: Vector3) -> float:
	var n := noise.get_noise_3dv(local_pos) if noise != null else 0.0
	var ground := (ground_height - local_pos.y) / ground_falloff if ground_falloff > 0.0 else 0.0
	return amplitude * n + ground

func fill(origin: Vector3, spacing: float, dims: Vector3i, iso_level: float) -> PackedFloat32Array:
	var has_noise := noise != null
	var top := origin.y + (dims.y - 1) * spacing
	var amp := absf(amplitude) if (has_noise and VoxelDensitySource.has_unit_noise_bound(noise)) else INF
	if ground_falloff > 0.0 and amp < INF:
		# Density is bounded by +-amp plus the ground term at the region's top or bottom.
		if amp + (ground_height - origin.y) / ground_falloff < iso_level:
			return PackedFloat32Array()
		if -amp + (ground_height - top) / ground_falloff > iso_level:
			return PackedFloat32Array()
	elif ground_falloff > 0.0 and not has_noise:
		if (ground_height - origin.y) / ground_falloff < iso_level:
			return PackedFloat32Array()
		if (ground_height - top) / ground_falloff > iso_level:
			return PackedFloat32Array()

	var dx := dims.x
	var dy := dims.y
	var dz := dims.z
	var ox := origin.x
	var oy := origin.y
	var oz := origin.z
	var n_src := noise
	var amp_v := amplitude
	var g_height := ground_height
	var inv_falloff := (1.0 / ground_falloff) if ground_falloff > 0.0 else 0.0
	var out := PackedFloat32Array()
	out.resize(dx * dy * dz)
	var has_solid := false
	var has_air := false
	var i := 0
	if has_noise:
		for z in dz:
			var wz := oz + float(z) * spacing
			for y in dy:
				var wy := oy + float(y) * spacing
				var ground := (g_height - wy) * inv_falloff
				for x in dx:
					var d := amp_v * n_src.get_noise_3d(ox + float(x) * spacing, wy, wz) + ground
					out[i] = d
					if d < iso_level:
						has_air = true
					else:
						has_solid = true
					i += 1
	else:
		for z in dz:
			for y in dy:
				var wy := oy + float(y) * spacing
				var ground := (g_height - wy) * inv_falloff
				if ground < iso_level:
					has_air = true
				else:
					has_solid = true
				for x in dx:
					out[i] = ground
					i += 1
	if not (has_air and has_solid):
		return PackedFloat32Array()
	return out
