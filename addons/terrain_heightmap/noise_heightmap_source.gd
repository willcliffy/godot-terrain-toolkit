@tool
class_name NoiseHeightmapSource
extends "heightmap_source.gd"
## Procedural heightmap source driven by a 2D Noise resource (FastNoiseLite).

## 2D Noise resource evaluated at `(x, z)` in terrain-local space.
@export var noise: Noise = _create_default_noise()
## Base elevation added to all sampled heights.
@export var base_height: float = 0.0
## Vertical scale applied to raw noise values (typically in [-1, 1]).
@export var amplitude: float = 24.0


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


func snapshot() -> HeightmapSource:
	return duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as HeightmapSource
