extends Node3D

@onready var terrain: HeightmapTerrain = $HeightmapTerrain
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD

var _frames: int = 0


func _ready() -> void:
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-125.0, 92.0, 138.0), Vector3(0.0, 10.0, 0.0))
	_update_hud()


func _process(_delta: float) -> void:
	_frames += 1
	_update_hud()


func _update_hud() -> void:
	if hud == null or terrain == null or camera == null:
		return
	var pos := camera.global_position
	var ground_y := terrain.surface_height(pos.x, pos.z)
	hud.set_status("Finite Image (160x160 mesh + HeightMapShape3D) | Cam: (%.0f, %.0f, %.0f) | Surface Y: %.1f" % [
		pos.x, pos.y, pos.z, ground_y
	])


func configure_capture(shot_name: String) -> void:
	if shot_name == "closeup" and camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-42.0, 44.0, 56.0), Vector3(12.0, 14.0, -14.0))
	elif camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-125.0, 92.0, 138.0), Vector3(0.0, 10.0, 0.0))
	_frames = 0


func is_capture_ready() -> bool:
	return _frames >= 5 and terrain.active_chunk_count() > 0
