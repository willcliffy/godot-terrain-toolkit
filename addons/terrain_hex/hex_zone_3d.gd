@tool
class_name HexZone3D
extends Node3D

## Shared base class for circular or axis-aligned rectangular world-XZ zones
## attached under a HexTerrain node (HexFlattenZone3D and HexTreeSkipZone3D).
##
## Discovers its owning ancestor HexTerrain on entering the tree and notifies it
## whenever shape/size properties or global transform change.

enum Shape { CIRCLE, RECT }

## Zone footprint shape on the XZ plane.
@export var shape: Shape = Shape.CIRCLE:
	set(value):
		shape = value
		_notify()
## CIRCLE: radius in world units.
@export var radius := 20.0:
	set(value):
		radius = maxf(value, 0.0)
		_notify()
## RECT: half-extents on X/Z in world units.
@export var extents := Vector2(20.0, 20.0):
	set(value):
		extents = Vector2(maxf(value.x, 0.0), maxf(value.y, 0.0))
		_notify()

## Owning ancestor HexTerrain node, or null when unparented.
var _terrain: Node = null


func _enter_tree() -> void:
	_terrain = _find_terrain()
	if _terrain != null:
		_terrain.call(_terrain_register_method(), self)
	set_notify_transform(true)
	update_configuration_warnings()


func _exit_tree() -> void:
	if _terrain != null:
		_terrain.call(_terrain_unregister_method(), self)
		_terrain = null
	update_configuration_warnings()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_notify()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place %s as a descendant of a HexTerrain node." % get_class())
	return warnings


func _terrain_register_method() -> StringName:
	return &"_register_zone"


func _terrain_unregister_method() -> StringName:
	return &"_unregister_zone"


func _terrain_changed_method() -> StringName:
	return &"_zone_changed"


func _notify() -> void:
	if _terrain != null:
		_terrain.call(_terrain_changed_method(), self)


func _find_terrain() -> Node:
	var hook := _terrain_register_method()
	var n := get_parent()
	while n != null:
		if n.has_method(hook):
			return n
		n = n.get_parent()
	return null


## Zone center on the XZ plane, as `(x, z)`.
func center_world() -> Vector2:
	return Vector2(global_position.x, global_position.z)


## Outer reach from `center_world()`; overridden when falloff applies.
func influence_radius() -> float:
	if shape == Shape.CIRCLE:
		return radius
	return extents.length()


## Signed-clamped distance outside the core boundary (`0.0` everywhere inside).
func _distance_to_core(p: Vector2) -> float:
	var c := center_world()
	if shape == Shape.CIRCLE:
		return maxf(c.distance_to(p) - radius, 0.0)
	var dx := maxf(absf(p.x - c.x) - extents.x, 0.0)
	var dz := maxf(absf(p.y - c.y) - extents.y, 0.0)
	return Vector2(dx, dz).length()
