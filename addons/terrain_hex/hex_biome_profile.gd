@tool
class_name HexBiomeProfile
extends Resource

## Reusable, editor-reactive biome and terrain-styling resource for HexTerrain.
## Controls noise shaping (ridge blending & radial soft frontier falloff),
## elevation gradient palettes (via thread-safe precomputed LUTs), regional
## noise tinting, and water/shoreline coloring consistently across sync and
## async worker paths.

const DEFAULT_LUT_SIZE := 256

@export_group("Water & Shoreline")
## Enables seabed and shoreline elevation coloring around `sea_level`.
@export var water_enabled: bool = false:
	set(value):
		if water_enabled == value:
			return
		water_enabled = value
		emit_changed()
## World-Y water level. Non-finite values disable water/shoreline coloring.
@export var sea_level: float = 0.0:
	set(value):
		if _float_same(sea_level, value):
			return
		sea_level = value
		emit_changed()
## Elevation band above `sea_level` that smoothly transitions from shore to land.
@export var shore_width: float = 1.5:
	set(value):
		value = maxf(value, 0.0)
		if _float_same(shore_width, value):
			return
		shore_width = value
		emit_changed()
## Base color below `sea_level` (progressively darkened with water depth).
@export var seabed_color: Color = Color(0.10, 0.24, 0.34, 1.0):
	set(value):
		if seabed_color == value:
			return
		seabed_color = value
		emit_changed()
## Depth range (world units below `sea_level`) over which seabed darkens.
@export var seabed_depth_range: float = 12.0:
	set(value):
		value = maxf(value, 0.01)
		if _float_same(seabed_depth_range, value):
			return
		seabed_depth_range = value
		emit_changed()
## Color at `sea_level`, blending smoothly into land color across `shore_width`.
@export var shore_color: Color = Color(0.76, 0.70, 0.50, 1.0):
	set(value):
		if shore_color == value:
			return
		shore_color = value
		emit_changed()

@export_group("Land Palette & Regional Tinting")
## Optional elevation gradient overriding HexTerrain's default color_gradient.
@export var color_gradient: Gradient = null:
	set(value):
		if color_gradient == value:
			return
		if color_gradient != null and color_gradient.changed.is_connected(_on_subresource_changed):
			color_gradient.changed.disconnect(_on_subresource_changed)
		color_gradient = value
		if color_gradient != null and not color_gradient.changed.is_connected(_on_subresource_changed):
			color_gradient.changed.connect(_on_subresource_changed)
		_lut_dirty = true
		emit_changed()
## Optional 2D noise driving regional tinting (e.g. moisture / biome variation).
@export var region_noise: FastNoiseLite = null:
	set(value):
		if region_noise == value:
			return
		if region_noise != null and region_noise.changed.is_connected(_on_subresource_changed):
			region_noise.changed.disconnect(_on_subresource_changed)
		region_noise = value
		if region_noise != null and not region_noise.changed.is_connected(_on_subresource_changed):
			region_noise.changed.connect(_on_subresource_changed)
		emit_changed()
## Target color blended across land surfaces according to `region_noise`.
@export var region_tint_color: Color = Color(0.32, 0.45, 0.28, 1.0):
	set(value):
		if region_tint_color == value:
			return
		region_tint_color = value
		emit_changed()
## Maximum blend strength of regional tinting across land surfaces.
@export_range(0.0, 1.0) var region_tint_strength: float = 0.0:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if _float_same(region_tint_strength, value):
			return
		region_tint_strength = value
		emit_changed()

@export_group("Noise Shaping")
## Weight blending raw terrain noise toward ridged/crested landforms (0 = raw, 1 = full ridge).
@export_range(0.0, 1.0) var ridge_weight: float = 0.0:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if _float_same(ridge_weight, value):
			return
		ridge_weight = value
		emit_changed()

@export_group("Radial Frontier Fade")
## World-XZ origin for radial frontier shaping and foliage density falloff.
@export var frontier_origin: Vector2 = Vector2.ZERO:
	set(value):
		if frontier_origin == value:
			return
		frontier_origin = value
		emit_changed()
## Inner radius where frontier falloff begins (0..1 transition starts here).
@export var frontier_start_radius: float = 0.0:
	set(value):
		value = maxf(value, 0.0)
		if _float_same(frontier_start_radius, value):
			return
		frontier_start_radius = value
		emit_changed()
## Outer radius where frontier falloff reaches full strength.
## Disabled whenever `frontier_end_radius <= frontier_start_radius`.
@export var frontier_end_radius: float = 0.0:
	set(value):
		value = maxf(value, 0.0)
		if _float_same(frontier_end_radius, value):
			return
		frontier_end_radius = value
		emit_changed()
## Target noise value biased toward as distance approaches `frontier_end_radius`.
@export_range(-1.0, 1.0) var frontier_target_noise: float = -1.0:
	set(value):
		value = clampf(value, -1.0, 1.0)
		if _float_same(frontier_target_noise, value):
			return
		frontier_target_noise = value
		emit_changed()
## Strength of the frontier noise bias (0 = height unaffected, 1 = full bias at outer radius).
@export_range(0.0, 1.0) var frontier_bias_strength: float = 1.0:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if _float_same(frontier_bias_strength, value):
			return
		frontier_bias_strength = value
		emit_changed()

var _lut: PackedColorArray = PackedColorArray()
var _lut_dirty: bool = true


func _on_subresource_changed() -> void:
	_lut_dirty = true
	emit_changed()


static func _float_same(a: float, b: float) -> bool:
	if is_nan(a) and is_nan(b):
		return true
	if is_inf(a) or is_inf(b):
		return a == b
	return is_equal_approx(a, b)


## Precomputes a thread-safe color lookup table from `gradient` on the main thread.
static func build_gradient_lut(gradient: Gradient, sample_count: int = DEFAULT_LUT_SIZE) -> PackedColorArray:
	var lut := PackedColorArray()
	if gradient == null:
		return lut
	var n := maxi(sample_count, 2)
	lut.resize(n)
	var inv := 1.0 / float(n - 1)
	for i in n:
		lut[i] = gradient.sample(float(i) * inv)
	return lut


## Samples a precomputed gradient LUT with linear interpolation.
static func sample_lut(lut: PackedColorArray, t: float) -> Color:
	var n := lut.size()
	if n == 0:
		return default_elevation_color(t)
	if n == 1:
		return lut[0]
	var f := clampf(t, 0.0, 1.0) * float(n - 1)
	var i0 := int(f)
	var i1 := mini(i0 + 1, n - 1)
	return lut[i0].lerp(lut[i1], f - float(i0))


## Built-in fallback elevation color ramp (dark green -> mid green -> tan).
static func default_elevation_color(t: float) -> Color:
	t = clampf(t, 0.0, 1.0)
	var low := Color(0.05, 0.20, 0.05)
	var mid := Color(0.22, 0.50, 0.16)
	var high := Color(0.78, 0.70, 0.50)
	if t < 0.5:
		return low.lerp(mid, t * 2.0)
	return mid.lerp(high, (t - 0.5) * 2.0)


## Returns the cached LUT for this profile's `color_gradient` (empty if unset).
func get_gradient_lut() -> PackedColorArray:
	if _lut_dirty:
		_lut = build_gradient_lut(color_gradient)
		_lut_dirty = false
	return _lut


## Smooth frontier factor in [0, 1]: 0 inside `frontier_start_radius`, 1 at/beyond `frontier_end_radius`.
## Returns 0 when frontier fade is disabled (`frontier_end_radius <= frontier_start_radius`).
func frontier_factor(world_xz: Vector2) -> float:
	if frontier_end_radius <= frontier_start_radius:
		return 0.0
	var d := world_xz.distance_to(frontier_origin)
	return smoothstep(frontier_start_radius, frontier_end_radius, d)


## Smooth radial density multiplier in [0, 1]: 1 inside `frontier_start_radius`, 0 at/beyond `frontier_end_radius`.
func frontier_density_multiplier(world_xz: Vector2) -> float:
	return 1.0 - frontier_factor(world_xz)


## Shapes a raw noise value (~[-1, 1]) with ridge shaping and radial frontier bias, bounded to [-1, 1].
func shape_noise(raw_n: float, world_xz: Vector2) -> float:
	var n := clampf(raw_n, -1.0, 1.0)
	if ridge_weight > 0.0:
		var ridged := 1.0 - 2.0 * absf(n)
		n = lerpf(n, ridged, ridge_weight)
	if frontier_end_radius > frontier_start_radius and frontier_bias_strength > 0.0:
		var f := frontier_factor(world_xz) * frontier_bias_strength
		n = lerpf(n, frontier_target_noise, f)
	return clampf(n, -1.0, 1.0)


## Evaluates final vertex color on the main thread using cached LUTs.
func evaluate_color(
	level_t: float,
	height_y: float,
	world_xz: Vector2,
	fallback_lut: PackedColorArray = PackedColorArray()
) -> Color:
	var own_lut := get_gradient_lut()
	var active_lut := own_lut if not own_lut.is_empty() else fallback_lut
	return evaluate_color_values(
		level_t,
		height_y,
		world_xz,
		active_lut,
		region_noise,
		region_tint_color,
		region_tint_strength,
		water_enabled,
		sea_level,
		shore_width,
		seabed_color,
		seabed_depth_range,
		shore_color
	)


## Creates an immutable plain-data snapshot with a precomputed gradient LUT and duplicated
## `region_noise` for thread-safe background worker baking.
func create_bake_snapshot(fallback_gradient: Gradient = null) -> Dictionary:
	var active_lut := get_gradient_lut().duplicate()
	if active_lut.is_empty() and fallback_gradient != null:
		active_lut = build_gradient_lut(fallback_gradient)
	return {
		"water_enabled": water_enabled,
		"sea_level": sea_level,
		"shore_width": shore_width,
		"seabed_color": seabed_color,
		"seabed_depth_range": seabed_depth_range,
		"shore_color": shore_color,
		"gradient_lut": active_lut,
		"region_noise": region_noise.duplicate(true) if region_noise != null else null,
		"region_tint_color": region_tint_color,
		"region_tint_strength": region_tint_strength,
		"ridge_weight": ridge_weight,
		"frontier_origin": frontier_origin,
		"frontier_start_radius": frontier_start_radius,
		"frontier_end_radius": frontier_end_radius,
		"frontier_target_noise": frontier_target_noise,
		"frontier_bias_strength": frontier_bias_strength,
	}


static func frontier_factor_from_snapshot(snap: Dictionary, world_xz: Vector2) -> float:
	if snap.is_empty():
		return 0.0
	var start_r: float = snap["frontier_start_radius"]
	var end_r: float = snap["frontier_end_radius"]
	if end_r <= start_r:
		return 0.0
	var origin: Vector2 = snap["frontier_origin"]
	return smoothstep(start_r, end_r, world_xz.distance_to(origin))


static func frontier_density_from_snapshot(snap: Dictionary, world_xz: Vector2) -> float:
	return 1.0 - frontier_factor_from_snapshot(snap, world_xz)


static func shape_noise_from_snapshot(snap: Dictionary, raw_n: float, world_xz: Vector2) -> float:
	if snap.is_empty():
		return raw_n
	var n := clampf(raw_n, -1.0, 1.0)
	var rw: float = snap["ridge_weight"]
	if rw > 0.0:
		var ridged := 1.0 - 2.0 * absf(n)
		n = lerpf(n, ridged, rw)
	var start_r: float = snap["frontier_start_radius"]
	var end_r: float = snap["frontier_end_radius"]
	var bias: float = snap["frontier_bias_strength"]
	if end_r > start_r and bias > 0.0:
		var origin: Vector2 = snap["frontier_origin"]
		var f := smoothstep(start_r, end_r, world_xz.distance_to(origin)) * bias
		n = lerpf(n, float(snap["frontier_target_noise"]), f)
	return clampf(n, -1.0, 1.0)


static func color_from_snapshot(
	snap: Dictionary,
	level_t: float,
	height_y: float,
	world_xz: Vector2,
	fallback_lut: PackedColorArray = PackedColorArray()
) -> Color:
	if snap.is_empty():
		return sample_lut(fallback_lut, level_t)
	var lut: PackedColorArray = snap["gradient_lut"]
	var active_lut := lut if not lut.is_empty() else fallback_lut
	return evaluate_color_values(
		level_t,
		height_y,
		world_xz,
		active_lut,
		snap["region_noise"],
		snap["region_tint_color"],
		float(snap["region_tint_strength"]),
		bool(snap["water_enabled"]),
		float(snap["sea_level"]),
		float(snap["shore_width"]),
		snap["seabed_color"],
		float(snap["seabed_depth_range"]),
		snap["shore_color"]
	)


static func evaluate_color_values(
	level_t: float,
	height_y: float,
	world_xz: Vector2,
	lut: PackedColorArray,
	reg_noise: FastNoiseLite,
	reg_tint_color: Color,
	reg_tint_strength: float,
	p_water_enabled: bool,
	p_sea_level: float,
	p_shore_width: float,
	p_seabed_color: Color,
	p_seabed_depth_range: float,
	p_shore_color: Color
) -> Color:
	var land_col := sample_lut(lut, level_t)
	if reg_noise != null and reg_tint_strength > 0.0:
		var rn := clampf((reg_noise.get_noise_2d(world_xz.x, world_xz.y) + 1.0) * 0.5, 0.0, 1.0)
		land_col = land_col.lerp(reg_tint_color, rn * reg_tint_strength)

	if p_water_enabled and is_finite(p_sea_level):
		if height_y < p_sea_level:
			var depth := p_sea_level - height_y
			var depth_t := clampf(depth / maxf(p_seabed_depth_range, 0.01), 0.0, 1.0)
			var deep := Color(
				p_seabed_color.r * 0.35,
				p_seabed_color.g * 0.35,
				p_seabed_color.b * 0.35,
				p_seabed_color.a
			)
			return p_seabed_color.lerp(deep, depth_t)
		if p_shore_width > 0.0 and height_y < p_sea_level + p_shore_width:
			var shore_t := smoothstep(0.0, p_shore_width, height_y - p_sea_level)
			return p_shore_color.lerp(land_col, shore_t)

	return land_col
