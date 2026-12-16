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


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place HexFlattenZone3D as a descendant of a HexTerrain node.")
	return warnings


## Outer reach (core + falloff) from the center; used to find affected chunks.
func influence_radius() -> float:
	return super.influence_radius() + falloff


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
	return {
		"kind": &"flatten",
		"shape": shape,
		"center": center_world(),
		"radius": radius,
		"extents": extents,
		"falloff": falloff,
		"target": resolved_target,
	}
