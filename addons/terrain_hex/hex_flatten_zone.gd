@tool
class_name HexFlattenZone3D
extends "hex_zone_3d.gd"

## A region that flattens HexTerrain's procedural heightmap toward a target
## height, so a prefab scene can sit on level ground. Drop one of these under
## a HexTerrain node, set its shape/height, and (optionally) parent the prefab
## under it.
##
## The node's XZ position is the zone center; Y is ignored for the test (set
## `height` for the flat level, or tick `auto_height` to adopt the natural terrain
## height at the center). Inside the core the ground is forced exactly to the
## target; across `falloff` (world units, just outside the core) it blends back to
## the untouched terrain so the pad eases into its surroundings instead of leaving
## a cliff.

## Blend band width (world units) just outside the core; 0 = hard edge.
@export var falloff := 8.0:
	set(value):
		falloff = maxf(value, 0.0)
		_notify()
## Target flat height (world Y). Ignored when `auto_height` is on.
@export var height := 0.0:
	set(value):
		height = value
		_notify()
## Snap the target to the nearest discrete elevation level (keeps the pad on a
## "nice" height and matches the topographic color band under it).
@export var snap_to_level := true:
	set(value):
		snap_to_level = value
		_notify()
## Adopt the natural terrain height at the zone center instead of using `height`.
@export var auto_height := false:
	set(value):
		auto_height = value
		_notify()
## Optional lower bound for the resolved target height (`-INF` = unbounded).
@export var min_height := -INF:
	set(value):
		min_height = value
		update_configuration_warnings()
		_notify()
## Optional upper bound for the resolved target height (`INF` = unbounded).
@export var max_height := INF:
	set(value):
		max_height = value
		update_configuration_warnings()
		_notify()
## When true (default), suppresses foliage and trees inside this flatten zone's core.
## Disable to shape terrain elevation without clearing foliage.
@export var clear_foliage := true:
	set(value):
		if clear_foliage == value:
			return
		clear_foliage = value
		_notify()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place HexFlattenZone3D as a descendant of a HexTerrain node.")
	if not is_nan(min_height) and not is_nan(max_height) and min_height > max_height:
		warnings.append("min_height (%s) is greater than max_height (%s); height clamping bounds are inverted." % [min_height, max_height])
	return warnings


## Resolves `raw_h` with height clamping and optional level snapping, handling
## inverted bounds and narrow bounds containing no discrete elevation step gracefully.
func resolve_target_height(raw_h: float, step_height: float) -> float:
	var lo := min_height
	var hi := max_height
	if not is_nan(lo) and not is_nan(hi) and lo > hi:
		var tmp := lo
		lo = hi
		hi = tmp
	var h := raw_h
	if not is_nan(lo) and h < lo:
		h = lo
	if not is_nan(hi) and h > hi:
		h = hi
	if snap_to_level and step_height > 0.0:
		var snapped := roundf(h / step_height) * step_height
		var has_lo := not is_nan(lo) and not is_inf(lo)
		var has_hi := not is_nan(hi) and not is_inf(hi)
		var clamped_ok := (not has_lo or snapped >= lo - 1e-6) and (not has_hi or snapped <= hi + 1e-6)
		if clamped_ok:
			h = snapped
		else:
			var min_step := ceilf(lo / step_height) * step_height if has_lo else -INF
			var max_step := floorf(hi / step_height) * step_height if has_hi else INF
			if min_step <= max_step + 1e-6:
				h = clampf(snapped, min_step, max_step)
			else:
				h = clampf(snapped, lo if has_lo else -INF, hi if has_hi else INF)
	return h


## Outer reach (core + falloff) from the center; used to find affected chunks.
func influence_radius() -> float:
	return super.influence_radius() + falloff


## Tight world-XZ AABB covering this zone's core and falloff band.
func influence_aabb() -> Rect2:
	return world_aabb_xz(falloff)


## Blend weight at world point p=(x, z): 1 inside the core, smoothstepped to 0
## across the falloff band, 0 beyond. Pure function of p, so chunk borders agree.
func weight_at(p: Vector2) -> float:
	var d := _distance_to_core(p)
	if d <= 0.0:
		return 1.0
	if falloff <= 0.0:
		return 0.0
	return 1.0 - smoothstep(0.0, falloff, d)


## Returns an immutable plain-data snapshot for thread-safe background baking.
func create_bake_snapshot(resolved_target: float) -> Dictionary:
	var yaw := effective_yaw_rad()
	return {
		"kind": &"flatten",
		"shape": shape,
		"center": center_world(),
		"radius": radius,
		"extents": extents,
		"cos_yaw": cos(yaw),
		"sin_yaw": sin(yaw),
		"bounds": influence_aabb(),
		"falloff": falloff,
		"target": resolved_target,
		"clear_foliage": clear_foliage,
	}
