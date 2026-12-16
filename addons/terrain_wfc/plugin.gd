@tool
extends EditorPlugin


func _enter_tree() -> void:
	var icon_path: String = (get_script() as Script).resource_path.get_base_dir().path_join("icon.svg")
	var icon: Texture2D = ResourceLoader.load(icon_path) as Texture2D if ResourceLoader.exists(icon_path) else null
	add_custom_type("WfcTerrain", "Node3D", preload("wfc_terrain.gd"), icon)


func _exit_tree() -> void:
	remove_custom_type("WfcTerrain")
