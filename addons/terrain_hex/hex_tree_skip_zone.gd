@tool
class_name HexTreeSkipZone3D
extends "hex_zone_3d.gd"

## A region where HexTerrain should never place trees, independent of whether
## the terrain there is flattened (flatten zones already imply no trees; this
## is for anywhere else trees should stay out of — paths, spawn points, prop
## clearings). Drop one under a HexTerrain node and size it to the area to keep
## clear.


func _terrain_register_method() -> StringName:
	return &"_register_tree_zone"


func _terrain_unregister_method() -> StringName:
	return &"_unregister_tree_zone"


func _terrain_changed_method() -> StringName:
	return &"_tree_zone_changed"


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if _terrain == null:
		warnings.append("Place HexTreeSkipZone3D as a descendant of a HexTerrain node.")
	return warnings


## Tight world-XZ AABB covering this skip zone's footprint.
func influence_aabb() -> Rect2:
	return world_aabb_xz(0.0)


## True when world point p=(x, z) falls inside this zone.
func contains(p: Vector2) -> bool:
	return _distance_to_core(p) <= 0.0


## Returns an immutable plain-data snapshot for thread-safe background baking.
func create_bake_snapshot() -> Dictionary:
	var yaw := effective_yaw_rad()
	return {
		"shape": shape,
		"center": center_world(),
		"radius": radius,
		"extents": extents,
		"cos_yaw": cos(yaw),
		"sin_yaw": sin(yaw),
		"bounds": influence_aabb(),
	}
