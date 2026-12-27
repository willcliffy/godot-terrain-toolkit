@tool
class_name HexFoliageLayer
extends Resource

## Reusable foliage scatter layer resource for HexTerrain.
## Supports per-layer mesh, noise/hash distribution, elevation and slope filters,
## surface-normal alignment, zone/frontier/radial-fade constraints, and optional
## coarse-LOD impostor meshes.

@export var enabled: bool = true:
	set(value):
		if enabled == value:
			return
		enabled = value
		emit_changed()

@export_group("Appearance & Distribution")
## Primary mesh instanced on LOD 0 chunks.
@export var mesh: Mesh = null:
	set(value):
		if mesh == value:
			return
		mesh = value
		emit_changed()
## Optional 2D noise driving placement probability. Falls back to terrain `tree_noise`,
## or deterministic per-cell hashing if both are unset.
@export var noise: FastNoiseLite = null:
	set(value):
		if noise == value:
			return
		if noise != null and noise.changed.is_connected(_on_noise_changed):
			noise.changed.disconnect(_on_noise_changed)
		noise = value
		if noise != null and not noise.changed.is_connected(_on_noise_changed):
			noise.changed.connect(_on_noise_changed)
		emit_changed()
## Base fraction (0..1) of eligible cells receiving an instance.
@export_range(0.0, 1.0) var density: float = 0.25:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if _float_same(density, value):
			return
		density = value
		emit_changed()
## Random uniform scale range (min, max) per instance.
@export var scale_range: Vector2 = Vector2(0.8, 1.2):
	set(value):
		if scale_range == value:
			return
		scale_range = value
		emit_changed()
## Deterministic seed offset differentiating this layer from sibling layers.
@export var seed_offset: int = 0:
	set(value):
		if seed_offset == value:
			return
		seed_offset = value
		emit_changed()
## Shadow casting toggle for close-range LOD 0 instances.
@export var cast_shadow: bool = true:
	set(value):
		if cast_shadow == value:
			return
		cast_shadow = value
		emit_changed()

@export_group("Placement Filters")
## Minimum world-Y surface elevation allowed (`-INF` = unbounded).
@export var min_height: float = -INF:
	set(value):
		if _float_same(min_height, value):
			return
		min_height = value
		emit_changed()
## Maximum world-Y surface elevation allowed (`INF` = unbounded).
@export var max_height: float = INF:
	set(value):
		if _float_same(max_height, value):
			return
		max_height = value
		emit_changed()
## Maximum allowed surface slope in degrees (0 = strictly flat, 90 = any slope).
@export_range(0.0, 90.0) var max_slope_deg: float = 90.0:
	set(value):
		value = clampf(value, 0.0, 90.0)
		if _float_same(max_slope_deg, value):
			return
		max_slope_deg = value
		emit_changed()
## Align instance +Y axis to local surface normal (for ground cover/rocks) vs upright +Y (for trees).
@export var align_to_normal: bool = false:
	set(value):
		if align_to_normal == value:
			return
		align_to_normal = value
		emit_changed()
## Exclude instances falling inside HexTreeSkipZone3D regions.
@export var respect_skip_zones: bool = true:
	set(value):
		if respect_skip_zones == value:
			return
		respect_skip_zones = value
		emit_changed()
## Exclude instances falling inside foliage-clearing flatten zones or roads.
@export var respect_flatten_zones: bool = true:
	set(value):
		if respect_flatten_zones == value:
			return
		respect_flatten_zones = value
		emit_changed()
## Multiply density by the attached HexBiomeProfile's global frontier fade.
@export var respect_frontier_fade: bool = true:
	set(value):
		if respect_frontier_fade == value:
			return
		respect_frontier_fade = value
		emit_changed()

@export_group("Radial Fade")
## Independent per-layer radial fade XZ origin.
@export var radial_fade_origin: Vector2 = Vector2.ZERO:
	set(value):
		if radial_fade_origin == value:
			return
		radial_fade_origin = value
		emit_changed()
## Inner radius where per-layer radial fade starts (multiplier = 1.0 inside).
@export var radial_fade_start_radius: float = 0.0:
	set(value):
		value = maxf(value, 0.0)
		if _float_same(radial_fade_start_radius, value):
			return
		radial_fade_start_radius = value
		emit_changed()
## Outer radius where per-layer radial fade reaches 0.0. Disabled when <= start radius.
@export var radial_fade_end_radius: float = 0.0:
	set(value):
		value = maxf(value, 0.0)
		if _float_same(radial_fade_end_radius, value):
			return
		radial_fade_end_radius = value
		emit_changed()

@export_group("Coarse LOD Impostor")
## Maximum LOD level rendered for this layer (0 = LOD 0 only; >= 1 enables coarse impostors for 1..max_lod).
@export var max_lod: int = 0:
	set(value):
		value = maxi(value, 0)
		if max_lod == value:
			return
		max_lod = value
		emit_changed()
## Lightweight alternate mesh rendered on coarse LODs (`1..max_lod`).
@export var impostor_mesh: Mesh = null:
	set(value):
		if impostor_mesh == value:
			return
		impostor_mesh = value
		emit_changed()
## Multiplier applied to `density` on coarse LODs (`1..max_lod`).
@export_range(0.0, 10.0) var impostor_density_scale: float = 1.0:
	set(value):
		value = maxf(value, 0.0)
		if _float_same(impostor_density_scale, value):
			return
		impostor_density_scale = value
		emit_changed()
## Number of candidate samples evaluated per macro-hex cell on coarse LODs.
@export_range(1, 16) var impostor_samples_per_cell: int = 1:
	set(value):
		value = clampi(value, 1, 16)
		if impostor_samples_per_cell == value:
			return
		impostor_samples_per_cell = value
		emit_changed()
## Shadow casting toggle for coarse-LOD impostor instances.
@export var impostor_cast_shadow: bool = false:
	set(value):
		if impostor_cast_shadow == value:
			return
		impostor_cast_shadow = value
		emit_changed()


func _on_noise_changed() -> void:
	emit_changed()


static func _float_same(a: float, b: float) -> bool:
	if is_nan(a) and is_nan(b):
		return true
	if is_inf(a) or is_inf(b):
		return a == b
	return is_equal_approx(a, b)


## Returns the mesh to instance at `lod` (`mesh` for LOD 0, `impostor_mesh` for 1..max_lod), or null.
func mesh_for_lod(lod: int) -> Mesh:
	if not enabled:
		return null
	if lod <= 0:
		return mesh
	if lod <= max_lod:
		return impostor_mesh
	return null


## Returns whether shadow casting is enabled for `lod`.
func casts_shadow_for_lod(lod: int) -> bool:
	return cast_shadow if lod <= 0 else impostor_cast_shadow


## Returns true when this layer is enabled and supplies a mesh for `lod`.
func is_active_for_lod(lod: int) -> bool:
	return mesh_for_lod(lod) != null and density > 0.0


## Per-layer radial density multiplier in [0, 1]. Returns 1.0 when disabled.
func radial_fade_multiplier(world_xz: Vector2) -> float:
	if radial_fade_end_radius <= radial_fade_start_radius:
		return 1.0
	return 1.0 - smoothstep(radial_fade_start_radius, radial_fade_end_radius, world_xz.distance_to(radial_fade_origin))


static func radial_fade_from_snapshot(snap: Dictionary, world_xz: Vector2) -> float:
	var start_r: float = snap["radial_fade_start_radius"]
	var end_r: float = snap["radial_fade_end_radius"]
	if end_r <= start_r:
		return 1.0
	var origin: Vector2 = snap["radial_fade_origin"]
	return 1.0 - smoothstep(start_r, end_r, world_xz.distance_to(origin))


## Builds an immutable snapshot for thread-safe background chunk baking.
func create_bake_snapshot() -> Dictionary:
	return {
		"enabled": enabled,
		"has_mesh": mesh != null,
		"has_impostor_mesh": impostor_mesh != null,
		"noise": noise.duplicate(true) if noise != null else null,
		"noise_seed": noise.seed if noise != null else 0,
		"density": density,
		"scale_range": scale_range,
		"seed_offset": seed_offset,
		"min_height": min_height,
		"max_height": max_height,
		"max_slope_deg": max_slope_deg,
		"align_to_normal": align_to_normal,
		"respect_skip_zones": respect_skip_zones,
		"respect_flatten_zones": respect_flatten_zones,
		"respect_frontier_fade": respect_frontier_fade,
		"radial_fade_origin": radial_fade_origin,
		"radial_fade_start_radius": radial_fade_start_radius,
		"radial_fade_end_radius": radial_fade_end_radius,
		"max_lod": max_lod,
		"impostor_density_scale": impostor_density_scale,
		"impostor_samples_per_cell": impostor_samples_per_cell,
	}
