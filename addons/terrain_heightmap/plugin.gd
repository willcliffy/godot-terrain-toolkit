@tool
extends EditorPlugin

const TERRAIN_SCRIPT := preload("heightmap_terrain.gd")


func _enter_tree() -> void:
	add_custom_type("HeightmapTerrain", "Node3D", TERRAIN_SCRIPT, null)


func _exit_tree() -> void:
	remove_custom_type("HeightmapTerrain")
