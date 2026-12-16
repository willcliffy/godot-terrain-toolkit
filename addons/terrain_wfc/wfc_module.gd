class_name WfcModule
extends Resource
## Authoring unit for 3D Wave Function Collapse.
## Defines a modular mesh or scene, its spawn weight, Y-rotation allowance,
## 6-face socket tags, and vertical boundary constraints.

@export var id: String = ""
@export var mesh: Mesh = null
@export var scene: PackedScene = null
@export_range(0.001, 1000.0, 0.01) var weight: float = 1.0
@export var allow_rotations: bool = true
@export var is_empty: bool = false

@export_group("Face Sockets")
@export var pos_x: String = ""
@export var neg_x: String = ""
@export var pos_y: String = ""
@export var neg_y: String = ""
@export var pos_z: String = ""
@export var neg_z: String = ""

@export_group("Boundary Constraints")
## Allowed values: "", "top", "bottom", "ground"
@export var constrain_to: String = ""
## Allowed values: "", "top", "bottom", "ground"
@export var constrain_from: String = ""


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
