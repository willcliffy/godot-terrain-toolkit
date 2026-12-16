extends Node3D

const DemoTileset := preload("wfc_demo_tileset.gd")

@onready var terrain: WfcTerrain = $WfcTerrain
@onready var camera: Camera3D = $FlyCamera
@onready var hud: CanvasLayer = $DemoHUD

var _live_button: Button


func _ready() -> void:
	if terrain.tileset == null:
		terrain.tileset = DemoTileset.create_terrain_castle_tileset()
	_setup_action_buttons()
	terrain.generation_completed.connect(_on_generation_completed)
	terrain.generate()
	_frame_overview()
	_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.keycode == KEY_R:
			_trigger_new_seed()
		elif key.keycode == KEY_L:
			_toggle_live_mode()


func _process(_delta: float) -> void:
	if terrain != null and terrain.is_generating():
		_update_hud()


func _setup_action_buttons() -> void:
	if hud == null:
		return
	var panel := PanelContainer.new()
	panel.position = Vector2(16, 92)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.12, 0.78)
	style.corner_radius_top_left = 6
	style.corner_radius_top_right = 6
	style.corner_radius_bottom_left = 6
	style.corner_radius_bottom_right = 6
	style.content_margin_left = 10
	style.content_margin_right = 10
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	panel.add_theme_stylebox_override("panel", style)
	hud.add_child(panel)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	panel.add_child(hbox)

	var seed_btn := Button.new()
	seed_btn.text = "New Seed (R)"
	seed_btn.pressed.connect(_trigger_new_seed)
	hbox.add_child(seed_btn)

	_live_button = Button.new()
	_live_button.toggle_mode = true
	_live_button.button_pressed = terrain.live_mode
	_live_button.text = "Live Collapse: %s (L)" % ("ON" if terrain.live_mode else "OFF")
	_live_button.pressed.connect(_toggle_live_mode)
	hbox.add_child(_live_button)


func _trigger_new_seed() -> void:
	terrain.seed += 1
	terrain.generate()
	_update_hud()


func _toggle_live_mode() -> void:
	terrain.live_mode = not terrain.live_mode
	if _live_button != null:
		_live_button.button_pressed = terrain.live_mode
		_live_button.text = "Live Collapse: %s (L)" % ("ON" if terrain.live_mode else "OFF")
	terrain.generate()
	_update_hud()


func _on_generation_completed(_success: bool) -> void:
	_update_hud()


func _update_hud() -> void:
	if hud == null or terrain == null:
		return
	var stats := terrain.get_stats()
	var mode := "Live" if terrain.live_mode else "Chunked"
	hud.set_status("Mode: %s | Seed: %d | Cells: %d/%d | Retries: %d | Time: %.1f ms" % [
		mode,
		terrain.seed,
		int(stats.get("collapsed_cells", 0)),
		int(stats.get("total_cells", 0)),
		int(stats.get("retries", 0)),
		float(stats.get("elapsed_ms", 0.0)),
	])


func _map_center() -> Vector3:
	var csize := terrain.tileset.cell_size if terrain.tileset != null else Vector3(2, 2, 2)
	return Vector3(terrain.map_size) * csize * 0.5


func _frame_overview() -> void:
	var center := _map_center()
	camera.look_at_target(center + Vector3(16.0, 14.0, 18.0), center + Vector3(0.0, -2.0, 0.0))


func _find_focal_castle_cell() -> Vector3:
	var csize := terrain.tileset.cell_size
	var best_score := -1.0
	var best_pos := _map_center()
	var center_xz := Vector2(terrain.map_size.x * 0.5, terrain.map_size.z * 0.5)

	for x in range(1, terrain.map_size.x - 1):
		for y in range(1, terrain.map_size.y):
			for z in range(1, terrain.map_size.z - 1):
				var p := terrain.get_cell_prototype(Vector3i(x, y, z))
				if p == null or p.is_empty:
					continue
				var score := 0.0
				if p.module_id == "keep_roof" or p.module_id == "keep_body":
					score = 10.0
				elif p.module_id == "castle_arch":
					score = 8.0
				elif p.module_id == "castle_corner" or p.module_id == "battlement_corner_cap":
					score = 6.0
				elif p.module_id == "castle_wall" or p.module_id == "sloped_ramp":
					score = 4.0
				if score <= 0.0:
					continue
				var dist := Vector2(float(x), float(z)).distance_to(center_xz)
				score -= dist * 0.25
				if score > best_score:
					best_score = score
					best_pos = (Vector3(x, y, z) + Vector3(0.5, 0.35, 0.5)) * csize
	return best_pos


func configure_capture(shot_name: String) -> void:
	if terrain.tileset == null:
		terrain.tileset = DemoTileset.create_terrain_castle_tileset()
	terrain.live_mode = false
	terrain.use_worker_thread = false

	if shot_name == "alt_seed":
		terrain.seed = 2077
		terrain.generate_sync()
		var center := _map_center()
		camera.look_at_target(center + Vector3(-16.5, 13.5, 17.5), center + Vector3(0.0, -2.0, 0.0))
	elif shot_name == "closeup":
		terrain.seed = 1042
		terrain.generate_sync()
		var target := _find_focal_castle_cell()
		var offset := Vector3(8.5, 5.5, 9.5)
		if target.x > _map_center().x:
			offset.x = -8.5
		if target.z > _map_center().z:
			offset.z = -9.5
		camera.look_at_target(target + offset, target)
	else:
		terrain.seed = 1042
		terrain.generate_sync()
		_frame_overview()
	_update_hud()


func is_capture_ready() -> bool:
	if terrain == null or terrain.is_generating():
		return false
	var stats := terrain.get_stats()
	return int(stats.get("collapsed_cells", 0)) > 0
