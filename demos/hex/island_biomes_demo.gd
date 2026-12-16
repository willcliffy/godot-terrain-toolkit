extends Node3D

const DemoAssets := preload("hex_demo_assets.gd")

@onready var terrain: IslandWorld = $IslandWorld
@onready var camera: Camera3D = $FlyCamera
@onready var water: MeshInstance3D = $Water
@onready var hud: CanvasLayer = $DemoHUD


func _ready() -> void:
	terrain.tree_mesh = DemoAssets.make_stylized_tree_mesh()
	if terrain.island_plan != null:
		water.position.y = terrain.island_plan.sea_level
	if camera.has_method("look_at_target"):
		camera.look_at_target(Vector3(-75.0, 108.0, 265.0), Vector3(0.0, -4.0, 5.0))
	_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_T:
		terrain.smooth = not terrain.smooth
		_update_hud()


func _process(_delta: float) -> void:
	_update_hud()


func _update_hud() -> void:
	if hud == null or terrain == null or terrain.island_plan == null:
		return
	var cam_xz := Vector2(camera.global_position.x, camera.global_position.z)
	var biome := terrain.island_plan.biome_name(cam_xz)
	var mode := "Smooth" if terrain.smooth else "Stepped"
	hud.set_status("Biome under camera: %s | Mode: %s (T to toggle) | Chunks: %d" % [
		biome, mode, terrain.active_chunk_count()
	])


func configure_capture(_shot_name: String) -> void:
	terrain.max_chunk_builds_per_frame = 100000
	terrain.smooth = true
	camera.look_at_target(Vector3(-75.0, 108.0, 265.0), Vector3(0.0, -4.0, 5.0))
	terrain.reconcile_now()


func is_capture_ready() -> bool:
	if not terrain.is_stream_settled() or terrain.has_pending_rebuilds():
		return false
	for key in terrain.get_active_chunk_keys():
		var ch := terrain.get_chunk_node(key)
		if ch == null or not ch.is_inside_tree():
			return false
	return true
