@tool
class_name WfcPrototype
extends Resource
## Expanded, oriented WFC prototype generated from a WfcModule or loaded from JSON.
## Direction index convention (Godot Y-up):
##   0: +X (Right), 1: -Z (Forward), 2: -X (Left), 3: +Z (Back), 4: +Y (Up), 5: -Y (Down).

@export var id: String = ""
@export var module_id: String = ""
@export var mesh_name: String = ""
@export var mesh: Mesh = null
@export var scene: PackedScene = null
@export_range(0, 3, 1) var mesh_rotation: int = 0
@export var weight: float = 1.0
@export var is_empty: bool = false
@export var cast_shadow: bool = true

@export_group("Face Sockets")
@export var pos_x: String = ""
@export var neg_x: String = ""
@export var pos_y: String = ""
@export var neg_y: String = ""
@export var pos_z: String = ""
@export var neg_z: String = ""

@export_group("Boundary Constraints")
@export var constrain_to: String = ""
@export var constrain_from: String = ""

@export_group("Adjacency")
@export var valid_neighbors: Array[PackedStringArray] = []

## Runtime integer neighbor indices matching the parent WfcTileset.prototypes array.
var valid_neighbor_indices: Array[PackedInt32Array] = []


func get_face_tag(dir_idx: int) -> String:
	match dir_idx:
		0:
			return pos_x
		1:
			return neg_z
		2:
			return neg_x
		3:
			return pos_z
		4:
			return pos_y
		5:
			return neg_y
	return ""


func set_face_tag(dir_idx: int, tag: String) -> void:
	match dir_idx:
		0:
			pos_x = tag
		1:
			neg_z = tag
		2:
			neg_x = tag
		3:
			pos_z = tag
		4:
			pos_y = tag
		5:
			neg_y = tag


func ensure_neighbor_slots() -> void:
	while valid_neighbors.size() < 6:
		valid_neighbors.append(PackedStringArray())
	while valid_neighbor_indices.size() < 6:
		valid_neighbor_indices.append(PackedInt32Array())
