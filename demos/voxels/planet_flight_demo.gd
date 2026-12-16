extends Node3D

@onready var planet: VoxelPlanet = $VoxelPlanet
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD

var _target_tier: StringName = &"mid"
var _frames := 0


func _ready() -> void:
	planet.viewer = camera
	planet.auto_update_lod = true
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(7500.0, 3400.0, 15200.0), Vector3(-400.0, -200.0, 0.0))
	planet.update_lod(camera.global_position - planet.global_position)


func _process(_delta: float) -> void:
	_frames += 1
	if hud != null and hud.has_method("set_status"):
		var dist := (camera.global_position - planet.global_position).length() - planet.config.radius
		hud.set_status("Tier: %s | Altitude: %.0f m | Hidden radius: %.0f m" % [
			String(planet.current_tier()).to_upper(), dist, planet.hidden_radius()
		])


func configure_capture(shot_name: String) -> void:
	if shot_name == "near":
		_target_tier = &"near"
		var d := planet.config.make_density()
		var dir := Vector3(0.25, 0.55, 0.80).normalized()
		var surf_r := d.radius + d.surface_height(dir)
		var cam_pos := dir * (surf_r + 220.0)
		var tangent := dir.cross(Vector3.UP).normalized()
		var target := dir * (surf_r + 40.0) + tangent * 450.0
		camera.global_position = cam_pos
		camera.look_at(target, dir)
	else:
		_target_tier = &"mid"
		if camera.has_method("look_at_target"):
			camera.look_at_target(Vector3(7500.0, 3400.0, 15200.0), Vector3(-400.0, -200.0, 0.0))
	planet.update_lod(camera.global_position - planet.global_position)


func is_capture_ready() -> bool:
	if _frames < 8:
		return false
	if _target_tier == &"near":
		var nt := planet.near_terrain()
		return planet.current_tier() == &"near" and nt != null and nt.is_idle() and planet.hidden_radius() > 0.0
	return planet.has_mid_mesh() and planet.current_tier() == &"mid"
