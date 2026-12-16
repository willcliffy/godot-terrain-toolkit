extends VoxelDensitySource
class_name VoxelNoise3DDensity
## Full 3D noise: supports overhangs, arches and caves.
##
## density = amplitude * noise(p) + (ground_height - p.y) / ground_falloff
##
## The ground term pulls the field toward solid below ground_height and air above it,
## so the result still reads as terrain. Set ground_falloff to 0 for pure noise
## (floating blobs that fill every vertical chunk layer).

@export var noise: Noise = FastNoiseLite.new()
@export var amplitude: float = 1.0
@export var ground_height: float = 0.0
## Distance (in meters) over which the ground term changes by 1. Larger values give
## taller, more cave-heavy terrain. 0 disables the ground term.
@export var ground_falloff: float = 16.0

func snapshot() -> VoxelDensitySource:
	return duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as VoxelDensitySource

func fill(origin: Vector3, spacing: float, dims: Vector3i, iso_level: float) -> PackedFloat32Array:
	var top := origin.y + (dims.y - 1) * spacing
	var amp := absf(amplitude)
	if ground_falloff > 0.0:
		# Density is bounded by +-amp plus the ground term at the region's top or bottom.
		if amp + (ground_height - origin.y) / ground_falloff < iso_level:
			return PackedFloat32Array()
		if -amp + (ground_height - top) / ground_falloff > iso_level:
			return PackedFloat32Array()

	var out := PackedFloat32Array()
	out.resize(dims.x * dims.y * dims.z)
	var has_solid := false
	var has_air := false
	var i := 0
	for z in dims.z:
		var wz := origin.z + z * spacing
		for y in dims.y:
			var wy := origin.y + y * spacing
			var ground := (ground_height - wy) / ground_falloff if ground_falloff > 0.0 else 0.0
			for x in dims.x:
				var d := amplitude * noise.get_noise_3d(origin.x + x * spacing, wy, wz) + ground
				out[i] = d
				if d < iso_level:
					has_air = true
				else:
					has_solid = true
				i += 1
	if not (has_air and has_solid):
		return PackedFloat32Array()
	return out
