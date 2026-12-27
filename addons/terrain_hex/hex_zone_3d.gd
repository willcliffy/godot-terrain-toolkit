@tool
class_name HexZone3D
extends Node3D

## Shared base class for circular or oriented rectangular world-XZ zones
## attached under a HexTerrain node (HexFlattenZone3D and HexTreeSkipZone3D).
##
## Discovers its owning ancestor HexTerrain on entering the tree and notifies it
## whenever shape/size/orientation properties or global transform change.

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
## RECT: half-extents on local X/Z in world units.
@export var extents := Vector2(20.0, 20.0):
	set(value):
		extents = Vector2(maxf(value.x, 0.0), maxf(value.y, 0.0))
		_notify()
## RECT: additional yaw rotation around +Y in degrees (combined with node Y rotation).
@export_range(-180.0, 180.0, 0.1, "suffix:deg") var yaw_degrees := 0.0:
	set(value):
		if is_equal_approx(yaw_degrees, value):
			return
		yaw_degrees = value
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


## Effective yaw angle around +Y in radians (`yaw_degrees` plus node Y rotation).
func effective_yaw_rad() -> float:
	var node_yaw := global_rotation.y if is_inside_tree() else rotation.y
	return deg_to_rad(yaw_degrees) + node_yaw


## Tight world-XZ axis-aligned bounding box of this zone, expanded by `pad`.
func world_aabb_xz(pad: float = 0.0) -> Rect2:
	var c := center_world()
	var p := maxf(pad, 0.0)
	if shape == Shape.CIRCLE:
		var r := radius + p
		return Rect2(c.x - r, c.y - r, r * 2.0, r * 2.0)
	var yaw := effective_yaw_rad()
	var cy := absf(cos(yaw))
	var sy := absf(sin(yaw))
	var hx := cy * extents.x + sy * extents.y + p
	var hz := sy * extents.x + cy * extents.y + p
	return Rect2(c.x - hx, c.y - hz, hx * 2.0, hz * 2.0)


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
	var d := p - c
	var yaw := effective_yaw_rad()
	var lx := d.x
	var lz := d.y
	if not is_zero_approx(yaw):
		var cy := cos(yaw)
		var sy := sin(yaw)
		# Inverse of Basis(Vector3.UP, yaw):
		# world = (lx * cos + lz * sin, -lx * sin + lz * cos)
		lx = d.x * cy - d.y * sy
		lz = d.x * sy + d.y * cy
	var qx := maxf(absf(lx) - extents.x, 0.0)
	var qz := maxf(absf(lz) - extents.y, 0.0)
	return Vector2(qx, qz).length()
