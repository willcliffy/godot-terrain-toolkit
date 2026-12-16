extends Camera3D
## Lightweight free-fly camera for terrain demos.
## Right-click (or toggle with Tab) captures mouse look; WASD + Q/E moves; Shift boosts.

@export var move_speed: float = 28.0
@export var boost_multiplier: float = 3.5
@export var mouse_sensitivity: float = 0.0025
@export var allow_escape_to_launcher: bool = true

var _yaw: float = 0.0
var _pitch: float = 0.0
var _mouse_captured: bool = false


func _ready() -> void:
	var euler := rotation
	_yaw = euler.y
	_pitch = euler.x


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_set_mouse_captured(mb.pressed)
	elif event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.keycode == KEY_TAB:
			_set_mouse_captured(not _mouse_captured)
		elif key.keycode == KEY_ESCAPE:
			if _mouse_captured:
				_set_mouse_captured(false)
			elif allow_escape_to_launcher and ResourceLoader.exists("res://demos/launcher/launcher.tscn"):
				get_tree().change_scene_to_file("res://demos/launcher/launcher.tscn")
	elif event is InputEventMouseMotion and _mouse_captured:
		var mm := event as InputEventMouseMotion
		_yaw -= mm.relative.x * mouse_sensitivity
		_pitch = clampf(_pitch - mm.relative.y * mouse_sensitivity, -1.48, 1.48)
		rotation = Vector3(_pitch, _yaw, 0.0)


func _process(delta: float) -> void:
	var dir := Vector3.ZERO
	if Input.is_key_pressed(KEY_W):
		dir -= global_transform.basis.z
	if Input.is_key_pressed(KEY_S):
		dir += global_transform.basis.z
	if Input.is_key_pressed(KEY_A):
		dir -= global_transform.basis.x
	if Input.is_key_pressed(KEY_D):
		dir += global_transform.basis.x
	if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE):
		dir += Vector3.UP
	if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_C):
		dir += Vector3.DOWN

	if dir != Vector3.ZERO:
		var speed := move_speed * (boost_multiplier if Input.is_key_pressed(KEY_SHIFT) else 1.0)
		global_position += dir.normalized() * speed * delta


func look_at_target(pos: Vector3, target: Vector3) -> void:
	global_position = pos
	look_at(target, Vector3.UP)
	var euler := rotation
	_yaw = euler.y
	_pitch = euler.x


func _set_mouse_captured(captured: bool) -> void:
	_mouse_captured = captured
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if captured else Input.MOUSE_MODE_VISIBLE
