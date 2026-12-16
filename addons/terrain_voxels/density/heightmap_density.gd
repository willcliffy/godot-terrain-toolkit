@tool
extends VoxelDensitySource
class_name VoxelHeightmapDensity
## A 2D noise heightmap: solid below the surface, air above it. No overhangs or caves.

## 2D Noise resource evaluated at `(x, z)` in world space.
@export var noise: Noise = FastNoiseLite.new():
	set(value):
		if noise == value:
			return
		noise = value
		emit_changed()
## World-space height of a noise value of 0.
@export var base_height: float = 0.0:
	set(value):
		if base_height == value:
			return
		base_height = value
		emit_changed()
## World-space height change per unit of noise.
@export var amplitude: float = 16.0:
	set(value):
		if amplitude == value:
			return
		amplitude = value
		emit_changed()

func snapshot() -> VoxelDensitySource:
	return duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as VoxelDensitySource

func height_at(x: float, z: float) -> float:
	if noise == null:
		return base_height
	return base_height + amplitude * noise.get_noise_2d(x, z)

func sample(local_pos: Vector3) -> float:
	return height_at(local_pos.x, local_pos.z) - local_pos.y

func _has_unit_noise_bound() -> bool:
	return VoxelDensitySource.has_unit_noise_bound(noise)

func fill(origin: Vector3, spacing: float, dims: Vector3i, iso_level: float) -> PackedFloat32Array:
	# Density is h - y, so compare heights with the region shifted by iso.
	var bottom_height := origin.y + iso_level
	var top_height := bottom_height + (dims.y - 1) * spacing
	if _has_unit_noise_bound():
		var height_range := absf(amplitude)
		if bottom_height > base_height + height_range or top_height < base_height - height_range:
			return PackedFloat32Array()

	var heights := PackedFloat32Array()
	heights.resize(dims.x * dims.z)
	var h_min := INF
	var h_max := -INF
	for z in dims.z:
		for x in dims.x:
			var h := height_at(origin.x + x * spacing, origin.z + z * spacing)
			heights[x + dims.x * z] = h
			h_min = minf(h_min, h)
			h_max = maxf(h_max, h)

	if bottom_height > h_max or top_height < h_min:
		return PackedFloat32Array()

	var out := PackedFloat32Array()
	out.resize(dims.x * dims.y * dims.z)
	var i := 0
	for z in dims.z:
		var row := dims.x * z
		for y in dims.y:
			var wy := origin.y + y * spacing
			for x in dims.x:
				out[i] = heights[row + x] - wy
				i += 1
	return out
