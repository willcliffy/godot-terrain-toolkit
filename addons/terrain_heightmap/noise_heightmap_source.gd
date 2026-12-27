@tool
class_name NoiseHeightmapSource
extends "heightmap_source.gd"
## Procedural heightmap source driven by a 2D Noise resource (FastNoiseLite).

## 2D Noise resource evaluated at `(x, z)` in terrain-local space.
@export var noise: Noise = _create_default_noise():
	set(value):
		if noise == value:
			return
		noise = value
		emit_changed()
## Base elevation added to all sampled heights.
@export var base_height: float = 0.0:
	set(value):
		if base_height == value:
			return
		base_height = value
		emit_changed()
## Vertical scale applied to raw noise values (typically in [-1, 1]).
@export var amplitude: float = 24.0:
	set(value):
		if amplitude == value:
			return
		amplitude = value
		emit_changed()


static func _create_default_noise() -> FastNoiseLite:
	var fnl := FastNoiseLite.new()
	fnl.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fnl.frequency = 0.008
	fnl.fractal_type = FastNoiseLite.FRACTAL_FBM
	fnl.fractal_octaves = 4
	return fnl


func sample_height(x: float, z: float) -> float:
	if noise == null:
		return base_height
	return base_height + amplitude * noise.get_noise_2d(x, z)


func sample_grid(
	origin_x: float,
	origin_z: float,
	step_x: float,
	step_z: float,
	gw: int,
	gh: int
) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(gw * gh)
	var n := noise
	var base := base_height
	if n == null:
		out.fill(base)
		return out
	var amp := amplitude
	for zi in gh:
		var wz := origin_z + float(zi) * step_z
		var row := zi * gw
		for xi in gw:
			out[row + xi] = base + amp * n.get_noise_2d(origin_x + float(xi) * step_x, wz)
	return out


func snapshot() -> HeightmapSource:
	return duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as HeightmapSource
