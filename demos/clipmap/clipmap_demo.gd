extends Node3D

@onready var terrain: ClipmapTerrain = $ClipmapTerrain
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD

var _frames: int = 0


func _ready() -> void:
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-90.0, 58.0, 120.0), Vector3(40.0, 14.0, -50.0))
	terrain.update_clipmap(true)
	_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.keycode == KEY_L:
			var next_debug := not terrain.settings.debug_lod_rings if terrain.settings != null else true
			terrain.set_debug_lod_rings(next_debug)
			_update_hud()


func _process(_delta: float) -> void:
	_frames += 1
	_update_hud()


func _update_hud() -> void:
	if hud == null or not hud.has_method("set_status") or terrain == null:
		return
	var s := terrain.settings
	var debug_state := "ON" if (s != null and s.debug_lod_rings) else "OFF"
	var rings := s.effective_ring_count() if s != null else 0
	var step := terrain.get_snap_step()
	var cam_pos := camera.global_position
	var ground_y := terrain.surface_height(cam_pos.x, cam_pos.z)
	hud.set_status("Rings: %d | Coarsest Step: %.0fm | LOD Debug [L]: %s | Ground Y: %.1fm" % [
		rings, step, debug_state, ground_y
	])


func configure_capture(shot_name: String) -> void:
	if shot_name == "lod_rings":
		terrain.set_debug_lod_rings(true)
		if camera.has_method("look_at_target"):
			camera.look_at_target(Vector3(-48.0, 118.0, 112.0), Vector3(8.0, 12.0, -8.0))
	else:
		terrain.set_debug_lod_rings(false)
		if camera.has_method("look_at_target"):
			camera.look_at_target(Vector3(-90.0, 58.0, 120.0), Vector3(40.0, 14.0, -50.0))
	terrain.update_clipmap(true)


func is_capture_ready() -> bool:
	if _frames < 8 or terrain.get_mesh() == null:
		return false
	if terrain.settings != null and terrain.settings.heightmap is NoiseTexture2D:
		return (terrain.settings.heightmap as NoiseTexture2D).get_image() != null
	return true
