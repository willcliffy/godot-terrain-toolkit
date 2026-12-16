@tool
class_name IslandPlan
extends Resource

## Seeded, pure-on-read world-plan functions for the bounded island & biomes demo.
## Island shape, biome weights, palette, and scatter density are derived from
## world XZ every time without duplicating HexTerrain's meshing or streaming.

@export var seed: int = 424242
@export var biome_noise: FastNoiseLite

@export_group("Island")
@export var playable_radius: float = 240.0
@export var ocean_radius: float = 300.0
@export var coast_jitter_amplitude: float = 14.0
@export_range(-1.0, 0.0) var ocean_noise_floor: float = -0.98
@export var sea_level: float = -6.5

@export_group("Biomes")
@export var biome_border_radius: float = 135.0
@export var biome_border_jitter: float = 24.0
@export var biome_blend_width: float = 14.0
@export var meadow_color: Color = Color(0.46, 0.58, 0.18, 1.0)
@export var forest_color: Color = Color(0.11, 0.30, 0.14, 1.0)
@export_range(0.0, 1.0) var meadow_tree_density: float = 0.08
@export_range(0.0, 1.0) var forest_tree_density: float = 0.38

var _runtime_biome_noise: FastNoiseLite
var _runtime_noise_seed: int = -2147483648


func island_weight(world_xz: Vector2) -> float:
	var jitter := _plan_noise(world_xz + Vector2(417.0, -233.0)) * coast_jitter_amplitude
	var coast_start := playable_radius + jitter
	var coast_end := maxf(ocean_radius + jitter, coast_start + 1.0)
	return _smoothstep(coast_start, coast_end, world_xz.length())


func masked_noise(raw_noise: float, world_xz: Vector2) -> float:
	return lerpf(raw_noise, ocean_noise_floor, island_weight(world_xz))


func biome_border_at(world_xz: Vector2) -> float:
	return biome_border_radius + _plan_noise(world_xz) * biome_border_jitter


## 0 = Meadow, 1 = Forest, with the transition spread over biome_blend_width.
func forest_weight(world_xz: Vector2) -> float:
	var half_blend := biome_blend_width * 0.5
	var border := biome_border_at(world_xz)
	return _smoothstep(border - half_blend, border + half_blend, world_xz.length())


func biome_name(world_xz: Vector2) -> String:
	return "Forest" if forest_weight(world_xz) >= 0.5 else "Meadow"


func ground_color(world_xz: Vector2, elevation_t: float = 0.5) -> Color:
	var color := meadow_color.lerp(forest_color, forest_weight(world_xz))
	var shade := lerpf(0.86, 1.08, clampf(elevation_t, 0.0, 1.0))
	return Color(color.r * shade, color.g * shade, color.b * shade, color.a)


func tree_density_at(world_xz: Vector2) -> float:
	if world_xz.length() > playable_radius + 8.0:
		return 0.0
	return lerpf(meadow_tree_density, forest_tree_density, forest_weight(world_xz))


func _plan_noise(world_xz: Vector2) -> float:
	return _get_runtime_biome_noise().get_noise_2d(world_xz.x, world_xz.y)


func _get_runtime_biome_noise() -> FastNoiseLite:
	var wanted_seed := seed + 7919
	if _runtime_biome_noise == null or _runtime_noise_seed != wanted_seed:
		if biome_noise != null:
			_runtime_biome_noise = biome_noise.duplicate(true) as FastNoiseLite
		else:
			_runtime_biome_noise = FastNoiseLite.new()
			_runtime_biome_noise.noise_type = FastNoiseLite.TYPE_PERLIN
			_runtime_biome_noise.frequency = 0.004
			_runtime_biome_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
			_runtime_biome_noise.fractal_octaves = 3
		_runtime_biome_noise.seed = wanted_seed
		_runtime_noise_seed = wanted_seed
	return _runtime_biome_noise


func _smoothstep(edge_a: float, edge_b: float, value: float) -> float:
	if is_equal_approx(edge_a, edge_b):
		return 1.0 if value >= edge_b else 0.0
	var t := clampf((value - edge_a) / (edge_b - edge_a), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)
