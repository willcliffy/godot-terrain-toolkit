extends Node3D

@onready var terrain: HeightmapTerrain = $HeightmapTerrain
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD

var _frames: int = 0


func _ready() -> void:
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-85.0, 58.0, 110.0), Vector3(30.0, 8.0, -35.0))
	_update_hud()


func _process(_delta: float) -> void:
	_frames += 1
	_update_hud()


func _update_hud() -> void:
	if hud == null or terrain == null or camera == null:
		return
	var pos := camera.global_position
	var ground_y := terrain.surface_height(pos.x, pos.z)
	hud.set_status("Streamed LOD | Active Chunks: %d | Cam: (%.0f, %.0f, %.0f) | Surface Y: %.1f" % [
		terrain.active_chunk_count(), pos.x, pos.y, pos.z, ground_y
	])


func configure_capture(shot_name: String) -> void:
	terrain.uploads_per_frame = 32
	if shot_name == "closeup" or shot_name == "lod_closeup":
		camera.look_at_target(Vector3(18.0, 34.0, 52.0), Vector3(-24.0, 14.0, -18.0))
	else:
		camera.look_at_target(Vector3(-85.0, 58.0, 110.0), Vector3(30.0, 8.0, -35.0))
	_frames = 0


func is_capture_ready() -> bool:
	return _frames >= 5 and terrain.is_idle() and terrain.active_chunk_count() > 0
