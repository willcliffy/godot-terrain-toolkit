@tool
extends EditorPlugin
## Terrain Clipmap plugin entry point.
## Registers ClipmapTerrain as a custom Node3D type; ClipmapSettings is exposed via class_name.


func _enter_tree() -> void:
	add_custom_type("ClipmapTerrain", "Node3D", preload("clipmap_terrain.gd"), null)


func _exit_tree() -> void:
	remove_custom_type("ClipmapTerrain")
