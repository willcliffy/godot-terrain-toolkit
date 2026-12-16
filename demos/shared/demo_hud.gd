extends CanvasLayer
## Minimal overlay HUD showing demo title, controls, and a Back to Launcher button.

@export var title_text: String = "Terrain Demo"
@export var controls_text: String = "WASD/QE: Move | Shift: Fast | Right-Click / Tab: Look | Esc: Launcher"

var _info_label: Label


func _ready() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(16, 16)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.12, 0.78)
	style.corner_radius_top_left = 6
	style.corner_radius_top_right = 6
	style.corner_radius_bottom_left = 6
	style.corner_radius_bottom_right = 6
	style.content_margin_left = 12
	style.content_margin_right = 12
	style.content_margin_top = 8
	style.content_margin_bottom = 8
	panel.add_theme_stylebox_override("panel", style)
	add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 4)
	panel.add_child(vbox)

	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 12)
	vbox.add_child(header)

	var title := Label.new()
	title.text = title_text
	title.add_theme_font_size_override("font_size", 16)
	header.add_child(title)

	if ResourceLoader.exists("res://demos/launcher/launcher.tscn"):
		var back := Button.new()
		back.text = "Launcher"
		back.pressed.connect(func() -> void:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			get_tree().change_scene_to_file("res://demos/launcher/launcher.tscn")
		)
		header.add_child(back)

	_info_label = Label.new()
	_info_label.text = controls_text
	_info_label.add_theme_font_size_override("font_size", 12)
	_info_label.modulate = Color(0.82, 0.86, 0.92, 1.0)
	vbox.add_child(_info_label)


func set_status(text: String) -> void:
	if _info_label != null:
		_info_label.text = "%s\n%s" % [controls_text, text]
