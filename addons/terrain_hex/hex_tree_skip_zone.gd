@tool
class_name HexTreeSkipZone3D
extends Node3D

## A region where HexTerrain should never place trees, independent of whether
## the terrain there is flattened (flatten zones already imply no trees; this
## is for anywhere else trees should stay out of — paths, spawn points, prop
## clearings). Drop one under a HexTerrain node and size it to the area to keep
## clear.
##
## The node's XZ position is the zone center; Y is ignored. Unlike
## HexFlattenZone3D there is no falloff/blend — a cell is either in the zone
## (no tree) or not.
##
## The zone only takes effect when it is a descendant of a HexTerrain node;
## it registers itself with that HexTerrain on entering the tree and pokes it
## to rebuild affected chunks' trees whenever a property or the transform
## changes.

enum Shape { CIRCLE, RECT }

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
		extents = value
		_notify()

## The owning HexTerrain (a node exposing _register_tree_zone), or null when unparented.
var _terrain: Node = null


func _enter_tree() -> void:
	_terrain = _find_terrain()
	if _terrain != null:
		_terrain._register_tree_zone(self)
	set_notify_transform(true)
	update_configuration_warnings()


func _exit_tree() -> void:
	if _terrain != null:
		_terrain._unregister_tree_zone(self)
		_terrain = null
	update_configuration_warnings()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place HexTreeSkipZone3D as a descendant of a HexTerrain node.")
	return warnings


## Moving the node in the editor re-evaluates placement at the new position.
func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_notify()


## Tell HexTerrain to rebuild trees this zone touches (no-op until registered).
func _notify() -> void:
	if _terrain != null:
		_terrain._tree_zone_changed(self)


## Walk ancestors for HexTerrain (duck-typed, to avoid a circular preload).
func _find_terrain() -> Node:
	var n := get_parent()
	while n != null:
		if n.has_method("_register_tree_zone"):
			return n
		n = n.get_parent()
	return null


## Zone center on the XZ plane, as (x, z).
func center_world() -> Vector2:
	return Vector2(global_position.x, global_position.z)


## Outer reach from the center; used by HexTerrain to find affected chunks.
func influence_radius() -> float:
	if shape == Shape.CIRCLE:
		return radius
	return extents.length()


## True when world point p=(x, z) falls inside this zone.
func contains(p: Vector2) -> bool:
	var c := center_world()
	if shape == Shape.CIRCLE:
		return c.distance_to(p) <= radius
	return absf(p.x - c.x) <= extents.x and absf(p.y - c.y) <= extents.y
