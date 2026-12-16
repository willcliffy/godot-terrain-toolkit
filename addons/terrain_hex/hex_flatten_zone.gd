@tool
class_name HexFlattenZone3D
extends Node3D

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
##
## The zone only takes effect when it is a descendant of a HexTerrain node;
## it registers itself with that HexTerrain on entering the tree and pokes it to
## rebuild the affected chunks whenever a property or the transform changes.

enum Shape { CIRCLE, RECT }

@export var shape: Shape = Shape.CIRCLE:
	set(value):
		shape = value
		_notify()
## CIRCLE: core radius in world units (flat out to here, then falloff beyond).
@export var radius := 20.0:
	set(value):
		radius = maxf(value, 0.0)
		_notify()
## RECT: core half-extents on X/Z in world units.
@export var extents := Vector2(20.0, 20.0):
	set(value):
		extents = value
		_notify()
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

## The owning HexTerrain (a node exposing _register_zone), or null when unparented.
var _terrain: Node = null


func _enter_tree() -> void:
	_terrain = _find_terrain()
	if _terrain != null:
		_terrain._register_zone(self)
	set_notify_transform(true)
	update_configuration_warnings()


func _exit_tree() -> void:
	if _terrain != null:
		_terrain._unregister_zone(self)
		_terrain = null
	update_configuration_warnings()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place HexFlattenZone3D as a descendant of a HexTerrain node.")
	return warnings


## Moving the node in the editor re-flattens at the new position.
func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_notify()


## Tell HexTerrain to rebuild chunks this zone touches (no-op until registered).
func _notify() -> void:
	if _terrain != null:
		_terrain._zone_changed(self)


## Walk ancestors for HexTerrain (duck-typed, to avoid a circular preload).
func _find_terrain() -> Node:
	var n := get_parent()
	while n != null:
		if n.has_method("_register_zone"):
			return n
		n = n.get_parent()
	return null


## Zone center on the XZ plane, as (x, z).
func center_world() -> Vector2:
	return Vector2(global_position.x, global_position.z)


## Outer reach (core + falloff) from the center; used to find affected chunks.
func influence_radius() -> float:
	if shape == Shape.CIRCLE:
		return radius + falloff
	return extents.length() + falloff


## Blend weight at world point p=(x, z): 1 inside the core, smoothstepped to 0
## across the falloff band, 0 beyond. Pure function of p, so chunk borders agree.
func weight_at(p: Vector2) -> float:
	var c := center_world()
	if shape == Shape.CIRCLE:
		var d := c.distance_to(p)
		if d <= radius:
			return 1.0
		if falloff <= 0.0:
			return 0.0
		return 1.0 - smoothstep(radius, radius + falloff, d)
	# RECT: distance to the box, 0 inside.
	var dx := maxf(absf(p.x - c.x) - extents.x, 0.0)
	var dz := maxf(absf(p.y - c.y) - extents.y, 0.0)
	var d := Vector2(dx, dz).length()
	if d <= 0.0:
		return 1.0
	if falloff <= 0.0:
		return 0.0
	return 1.0 - smoothstep(0.0, falloff, d)
