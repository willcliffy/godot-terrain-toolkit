@tool
class_name WfcModule
extends Resource
## Authoring unit for 3D Wave Function Collapse.
## Defines a modular mesh or scene, its spawn weight, Y-rotation allowance,
## 6-face socket tags, and vertical boundary constraints.

@export var id: String = "":
	set(value):
		if id == value:
			return
		id = value
		emit_changed()
@export var mesh: Mesh = null:
	set(value):
		if mesh == value:
			return
		mesh = value
		emit_changed()
@export var scene: PackedScene = null:
	set(value):
		if scene == value:
			return
		scene = value
		emit_changed()
@export_range(0.001, 1000.0, 0.01) var weight: float = 1.0:
	set(value):
		if weight == value:
			return
		weight = value
		emit_changed()
@export var allow_rotations: bool = true:
	set(value):
		if allow_rotations == value:
			return
		allow_rotations = value
		emit_changed()
@export var is_empty: bool = false:
	set(value):
		if is_empty == value:
			return
		is_empty = value
		emit_changed()
## Opt-in: flatten `scene` into a single ArrayMesh during adjacency building so it can
## use MultiMeshInstance3D batching and trimesh collision instead of instantiating scene nodes.
@export var extract_mesh_from_scene: bool = false:
	set(value):
		if extract_mesh_from_scene == value:
			return
		extract_mesh_from_scene = value
		emit_changed()
## Controls whether instances of this module cast shadows in MultiMesh batches.
@export var cast_shadow: bool = true:
	set(value):
		if cast_shadow == value:
			return
		cast_shadow = value
		emit_changed()

@export_group("Face Sockets")
@export var pos_x: String = "":
	set(value):
		if pos_x == value:
			return
		pos_x = value
		emit_changed()
@export var neg_x: String = "":
	set(value):
		if neg_x == value:
			return
		neg_x = value
		emit_changed()
@export var pos_y: String = "":
	set(value):
		if pos_y == value:
			return
		pos_y = value
		emit_changed()
@export var neg_y: String = "":
	set(value):
		if neg_y == value:
			return
		neg_y = value
		emit_changed()
@export var pos_z: String = "":
	set(value):
		if pos_z == value:
			return
		pos_z = value
		emit_changed()
@export var neg_z: String = "":
	set(value):
		if neg_z == value:
			return
		neg_z = value
		emit_changed()

@export_group("Boundary Constraints")
## Allowed values: "", "top", "bottom", "ground"
@export var constrain_to: String = "":
	set(value):
		if constrain_to == value:
			return
		constrain_to = value
		emit_changed()
## Allowed values: "", "top", "bottom", "ground"
@export var constrain_from: String = "":
	set(value):
		if constrain_from == value:
			return
		constrain_from = value
		emit_changed()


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
