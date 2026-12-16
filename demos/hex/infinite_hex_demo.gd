extends Node3D

const DemoAssets := preload("hex_demo_assets.gd")

@onready var terrain: HexTerrain = $HexTerrain
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD


func _ready() -> void:
	terrain.tree_mesh = DemoAssets.make_stylized_tree_mesh()
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-34.0, 48.0, 96.0), Vector3(12.0, 2.0, 2.0))
	_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_T:
		terrain.smooth = not terrain.smooth
		_update_hud()


func _process(_delta: float) -> void:
	_update_hud()


func _update_hud() -> void:
	if hud == null or terrain == null:
		return
	var mode := "Smooth" if terrain.smooth else "Stepped"
	hud.set_status("Mode: %s (T to toggle) | Active Chunks: %d | Parked: %d" % [
		mode, terrain.active_chunk_count(), terrain.parked_chunk_count()
	])


func configure_capture(shot_name: String) -> void:
	terrain.max_chunk_builds_per_frame = 100000
	if shot_name == "stepped":
		terrain.smooth = false
		camera.look_at_target(Vector3(-42.0, 44.0, 82.0), Vector3(12.0, 2.0, -4.0))
	else:
		terrain.smooth = true
		camera.look_at_target(Vector3(-34.0, 48.0, 96.0), Vector3(12.0, 2.0, 2.0))
	terrain.reconcile_now()


func is_capture_ready() -> bool:
	if not terrain.is_stream_settled() or terrain.has_pending_rebuilds():
		return false
	for key in terrain.get_active_chunk_keys():
		var ch := terrain.get_chunk_node(key)
		if ch == null or not ch.is_inside_tree():
			return false
	var road := terrain.get_node_or_null("Road")
	if road != null and road.has_pending_remesh():
		return false
	return true
