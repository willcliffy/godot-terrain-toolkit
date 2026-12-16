extends Node3D

@onready var terrain: VoxelTerrain = $Terrain
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD

var _chunks_completed := 0
var _frames := 0


func _ready() -> void:
	terrain.chunk_mesh_completed.connect(func(_k: Vector3i, _has_geo: bool) -> void:
		_chunks_completed += 1
	)
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-34.0, 26.0, 42.0), Vector3(18.0, 2.0, -22.0))


func _process(_delta: float) -> void:
	_frames += 1
	if hud != null and hud.has_method("set_status"):
		hud.set_status("Backend: %s | Chunks meshed: %d" % [terrain.meshing_backend().to_upper(), _chunks_completed])


func configure_capture(shot_name: String) -> void:
	if shot_name == "closeup" and camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-18.0, 22.0, 28.0), Vector3(8.0, 4.0, -6.0))
	elif camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-34.0, 26.0, 42.0), Vector3(18.0, 2.0, -22.0))


func is_capture_ready() -> bool:
	if _frames < 10 or _chunks_completed == 0:
		return false
	return terrain.is_idle() and terrain.covered_radius(terrain.to_local(camera.global_position)) >= 96.0
