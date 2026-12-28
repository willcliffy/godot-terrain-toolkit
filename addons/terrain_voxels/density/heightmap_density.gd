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

	var dx := dims.x
	var dy := dims.y
	var dz := dims.z
	var ox := origin.x
	var oy := origin.y
	var oz := origin.z
	var n_src := noise
	var base_h := base_height
	var amp_h := amplitude

	var heights := PackedFloat32Array()
	heights.resize(dx * dz)
	var h_min := INF
	var h_max := -INF
	if n_src != null:
		var idx := 0
		for z in dz:
			var wz := oz + float(z) * spacing
			var wx := ox
			for x in dx:
				var h := base_h + amp_h * n_src.get_noise_2d(wx, wz)
				heights[idx] = h
				if h < h_min:
					h_min = h
				if h > h_max:
					h_max = h
				idx += 1
				wx += spacing
	else:
		heights.fill(base_h)
		h_min = base_h
		h_max = base_h

	if bottom_height > h_max or top_height < h_min:
		return PackedFloat32Array()

	var out := PackedFloat32Array()
	out.resize(dx * dy * dz)
	var i := 0
	for z in dz:
		var row := dx * z
		for y in dy:
			var wy := oy + float(y) * spacing
			for x in dx:
				out[i] = heights[row + x] - wy
				i += 1
	return out
