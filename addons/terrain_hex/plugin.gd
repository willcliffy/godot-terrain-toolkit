@tool
extends EditorPlugin

const ICON := preload("icon.svg")


func _enter_tree() -> void:
	add_custom_type("HexTerrain", "Node3D", preload("hex_terrain.gd"), ICON)
	add_custom_type("HexTerrainChunk", "Node3D", preload("hex_chunk.gd"), ICON)
	add_custom_type("HexFlattenZone3D", "Node3D", preload("hex_flatten_zone.gd"), ICON)
	add_custom_type("HexRoadPath3D", "Path3D", preload("hex_road_path.gd"), ICON)
	add_custom_type("HexTreeSkipZone3D", "Node3D", preload("hex_tree_skip_zone.gd"), ICON)


func _exit_tree() -> void:
	remove_custom_type("HexTerrain")
	remove_custom_type("HexTerrainChunk")
	remove_custom_type("HexFlattenZone3D")
	remove_custom_type("HexRoadPath3D")
	remove_custom_type("HexTreeSkipZone3D")
