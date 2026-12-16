extends Control

const DEMO_CATALOG := [
	{
		"addon": "terrain_voxels",
		"title": "Voxels — Planar Heightmap",
		"desc": "GPU/CPU marching cubes driven by 2D noise density.",
		"scene": "res://demos/voxels/planar_heightmap_demo.tscn",
	},
	{
		"addon": "terrain_voxels",
		"title": "Voxels — 3D Caves & Overhangs",
		"desc": "Full 3D noise density with arches, overhangs, and caves.",
		"scene": "res://demos/voxels/planar_caves_demo.tscn",
	},
	{
		"addon": "terrain_voxels",
		"title": "Voxels — Spherical Planet LOD",
		"desc": "Far/Mid/Near LOD transitions wrapping spherical marching cubes.",
		"scene": "res://demos/voxels/planet_flight_demo.tscn",
	},
	{
		"addon": "terrain_hex",
		"title": "Hex — Infinite Streamed Terrain",
		"desc": "GBT hex chunks, multi-LOD, LRU cache, roads, flatten & skip zones.",
		"scene": "res://demos/hex/infinite_hex_demo.tscn",
	},
	{
		"addon": "terrain_hex",
		"title": "Hex — Island & Biomes",
		"desc": "Bounded island mask and biome bands via HexTerrain extension seams.",
		"scene": "res://demos/hex/island_biomes_demo.tscn",
	},
	{
		"addon": "terrain_heightmap",
		"title": "Heightmap — Streamed Noise LOD",
		"desc": "Threaded CPU heightmap chunks with hysteresis unload and edge skirts.",
		"scene": "res://demos/heightmap/noise_lod_demo.tscn",
	},
	{
		"addon": "terrain_heightmap",
		"title": "Heightmap — Image Heightmap",
		"desc": "Texture2D heightmap mesh with matching HeightMapShape3D collider.",
		"scene": "res://demos/heightmap/image_heightmap_demo.tscn",
	},
	{
		"addon": "terrain_clipmap",
		"title": "Clipmap — Procedural GPU Flyover",
		"desc": "Nested LOD rings with world-locked snapping and vertex displacement.",
		"scene": "res://demos/clipmap/clipmap_demo.tscn",
	},
	{
		"addon": "terrain_wfc",
		"title": "WFC — Chunked 3D Terrain & Castles",
		"desc": "Pure-GDScript chunked 3D WFC with Godot-native adjacency builder.",
		"scene": "res://demos/wfc/wfc_demo.tscn",
	},
]

@onready var _demo_list: VBoxContainer = %DemoList


func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_populate_demos()


func _populate_demos() -> void:
	for child in _demo_list.get_children():
		child.queue_free()

	for entry in DEMO_CATALOG:
		var scene_path: String = entry["scene"]
		var available := ResourceLoader.exists(scene_path)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 12)
		_demo_list.add_child(row)

		var btn := Button.new()
		btn.custom_minimum_size = Vector2(280, 36)
		btn.text = entry["title"]
		btn.disabled = not available
		if available:
			btn.pressed.connect(func() -> void:
				get_tree().change_scene_to_file(scene_path)
			)
		row.add_child(btn)

		var desc := Label.new()
		desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		desc.text = entry["desc"] if available else "[Coming in later milestone] %s" % entry["desc"]
		desc.modulate = Color.WHITE if available else Color(0.65, 0.68, 0.74, 0.8)
		row.add_child(desc)
