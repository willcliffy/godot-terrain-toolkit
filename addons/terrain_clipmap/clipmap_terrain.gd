@tool
class_name ClipmapTerrain
extends Node3D
## Procedural GPU geometry clipmap terrain with world-locked vertex snapping,
## matching CPU surface_height() queries, and rolling HeightMapShape3D collision.

signal regenerated
signal collision_updated(center: Vector2)

const MeshBuilder := preload("clipmap_mesh_builder.gd")
const DEFAULT_SHADER := preload("clipmap.gdshader")

@export_group("Configuration")
## ClipmapSettings resource controlling grid resolution, rings, heightmap, and rolling collision.
## When null, internal default settings with a procedural NoiseTexture2D fallback are used.
@export var settings: ClipmapSettings:
	set(value):
		if settings == value:
			return
		if settings != null and settings.changed.is_connected(_on_settings_changed):
			settings.changed.disconnect(_on_settings_changed)
		settings = value
		if settings != null and not settings.changed.is_connected(_on_settings_changed):
			settings.changed.connect(_on_settings_changed)
		_invalidate_all()
		update_configuration_warnings()

## Optional Node3D to center the clipmap and rolling collision around.
## When null at runtime, automatically tracks the viewport's active Camera3D.
@export var viewer: Node3D:
	set(value):
		if viewer == value:
			return
		viewer = value
		update_configuration_warnings()

## Automatically tracks viewer snapping and rolling collision every frame.
@export var auto_update: bool = true

@export_group("Rendering")
## Optional custom ShaderMaterial. When null, an internal ShaderMaterial using clipmap.gdshader is managed.
@export var material_override: ShaderMaterial:
	set(value):
		material_override = value
		_sync_material()

@export_group("Collision")
## Enables a rolling HeightMapShape3D StaticBody3D centered around the active viewer.
@export var generate_collision: bool = true:
	set(value):
		if generate_collision == value:
			return
		generate_collision = value
		_collision_dirty = true
		if not generate_collision:
			_clear_collision()
## Physics layers assigned to the rolling HeightMapShape3D collision body.
@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		if _collision_body != null:
			_collision_body.collision_layer = collision_layer

## Physics layers scanned by the rolling HeightMapShape3D collision body.
@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		if _collision_body != null:
			_collision_body.collision_mask = collision_mask

@export_group("Editor")
## Generates initial clipmap mesh/material preview when opened in the Godot editor.
@export var preview_in_editor: bool = true:
	set(value):
		if preview_in_editor == value:
			return
		preview_in_editor = value
		if Engine.is_editor_hint() and is_inside_tree():
			set_process(preview_in_editor)
			if preview_in_editor:
				regenerate()
## Automatically updates mesh, shader uniforms, and collision when `settings` emits `changed`.
@export var auto_regenerate: bool = true
## Inspector one-shot trigger to rebuild mesh, heightmap cache, and collision.
@export var regenerate_trigger: bool = false:
	set(value):
		regenerate_trigger = false
		if value and is_inside_tree():
			regenerate()

var _mesh_instance: MeshInstance3D
var _mesh: ArrayMesh
var _internal_material: ShaderMaterial
var _collision_body: StaticBody3D
var _collision_shape: CollisionShape3D

var _fallback_settings: ClipmapSettings
var _fallback_heightmap: NoiseTexture2D
var _bound_heightmap: Texture2D
var _cached_heightmap_tex: Texture2D
var _cached_heights: PackedFloat32Array = PackedFloat32Array()
var _cached_width: int = 0
var _cached_height: int = 0
var _cached_fw: float = 0.0
var _cached_fh: float = 0.0
var _cached_w_mask: int = -1
var _cached_h_mask: int = -1
var _collision_data: PackedFloat32Array = PackedFloat32Array()
var _col_ix0: PackedInt32Array = PackedInt32Array()
var _col_ix1: PackedInt32Array = PackedInt32Array()
var _col_tx: PackedFloat32Array = PackedFloat32Array()
var _last_collision_params: Array = []

var _built_resolution: int = -1
var _built_ring_count: int = -1
var _built_cell_size: float = -1.0
var _built_height_margin: float = -1.0

var _has_collision: bool = false
var _collision_center: Vector2 = Vector2.ZERO
var _last_snap_xz: Vector2 = Vector2(INF, INF)
var _last_viewer_world: Vector3 = Vector3(INF, INF, INF)
var _last_self_pos: Vector3 = Vector3(INF, INF, INF)
var _mesh_dirty: bool = true
var _cache_dirty: bool = true
var _collision_dirty: bool = true


func _ready() -> void:
	_ensure_nodes()
	if settings != null and not settings.changed.is_connected(_on_settings_changed):
		settings.changed.connect(_on_settings_changed)
	if Engine.is_editor_hint() and not preview_in_editor:
		set_process(false)
		return
	regenerate()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if settings == null:
		warnings.append("Assign a ClipmapSettings resource (or default fallback noise settings will be used).")
	elif settings.heightmap == null:
		warnings.append("ClipmapSettings.heightmap is null; an internal procedural fallback noise texture will be used.")
	if viewer == null:
		warnings.append("viewer is unset; runtime tracks the active Camera3D while editor updates pause.")
	if not transform.basis.get_rotation_quaternion().is_equal_approx(Quaternion.IDENTITY) \
			or not (is_equal_approx(scale.x, scale.y) and is_equal_approx(scale.x, scale.z)):
		warnings.append("Non-identity rotation or non-uniform scale shifts GPU clipmap vertices relative to surface_height(x, z).")
	return warnings


func _process(_delta: float) -> void:
	if not auto_update:
		return
	if Engine.is_editor_hint() and viewer == null:
		return
	update_clipmap(_collision_dirty)


## Rebuilds the procedural clipmap mesh (if parameters changed), refreshes the CPU height cache,
## syncs shader uniforms, snaps to the viewer, and updates rolling collision.
func regenerate() -> void:
	_ensure_nodes()
	_rebuild_mesh()
	_cache_dirty = true
	_ensure_heightmap_cache()
	_sync_material()
	update_clipmap(true)
	regenerated.emit()


## Snaps the clipmap mesh origin to multiples of coarsest_step() around the active viewer
## and updates rolling HeightMapShape3D collision when the viewer moves past threshold.
func update_clipmap(force_collision: bool = false) -> void:
	if _mesh_instance == null or _collision_body == null or _collision_shape == null:
		_ensure_nodes()
	if _mesh_dirty or _mesh == null:
		_rebuild_mesh()
	if _cache_dirty:
		_ensure_heightmap_cache()

	var target_world := _resolve_viewer_world_position()
	var self_pos := global_position if is_inside_tree() else position
	if (
		not force_collision
		and not _collision_dirty
		and (not generate_collision or _has_collision)
		and (generate_collision or not _has_collision)
		and target_world == _last_viewer_world
		and self_pos == _last_self_pos
	):
		return
	_last_viewer_world = target_world
	_last_self_pos = self_pos

	var snap_xz := snap_position(target_world)
	if snap_xz != _last_snap_xz:
		_last_snap_xz = snap_xz
		_mesh_instance.position = Vector3(snap_xz.x, 0.0, snap_xz.y)

	var s := _active_settings()
	if generate_collision:
		var cs := maxf(0.1, s.collision_cell_size)
		var desired_center := Vector2(snappedf(target_world.x, cs), snappedf(target_world.z, cs))
		var threshold := maxf(cs * 2.0, float(s.collision_radius_cells) * cs * 0.25)
		if force_collision or _collision_dirty or not _has_collision or desired_center.distance_squared_to(_collision_center) >= threshold * threshold:
			_rebuild_collision(desired_center)
	elif _has_collision:
		_clear_collision()


## Returns the quantized local XZ snap origin for a world position.
func snap_position(world_pos: Vector3) -> Vector2:
	var step := get_snap_step()
	var local_pos := to_local(world_pos) if is_inside_tree() else (world_pos - position)
	return Vector2(snappedf(local_pos.x, step), snappedf(local_pos.z, step))


## Returns the vertex spacing of the coarsest clipmap ring.
func get_snap_step() -> float:
	return _active_settings().coarsest_step()


## Samples terrain height in world space using the exact same UV wrap and bilinear texel-center
## interpolation math as clipmap.gdshader. Headless-safe.
func surface_height(x: float, z: float) -> float:
	var s := settings if settings != null else _active_settings()
	if _cache_dirty or _cached_heights.is_empty():
		_ensure_heightmap_cache()
	if _cached_heights.is_empty() or _cached_width <= 0 or _cached_height <= 0:
		return s.height_offset

	var uv_scale := s.world_uv_scale
	var u := x * uv_scale
	u -= floorf(u)
	var v := z * uv_scale
	v -= floorf(v)
	var fx := u * _cached_fw - 0.5
	var fy := v * _cached_fh - 0.5
	var x0 := floori(fx)
	var y0 := floori(fy)
	var tx := fx - float(x0)
	var ty := fy - float(y0)

	var w := _cached_width
	var ix0: int
	var ix1: int
	var w_mask := _cached_w_mask
	if w_mask >= 0:
		ix0 = x0 & w_mask
		ix1 = (x0 + 1) & w_mask
	else:
		ix0 = posmod(x0, w)
		ix1 = ix0 + 1 if ix0 + 1 < w else 0

	var iy0: int
	var iy1: int
	var h_mask := _cached_h_mask
	if h_mask >= 0:
		iy0 = y0 & h_mask
		iy1 = (y0 + 1) & h_mask
	else:
		var ch := _cached_height
		iy0 = posmod(y0, ch)
		iy1 = iy0 + 1 if iy0 + 1 < ch else 0

	var r0 := iy0 * w
	var r1 := iy1 * w
	var heights := _cached_heights
	var h := lerpf(lerpf(heights[r0 + ix0], heights[r0 + ix1], tx), lerpf(heights[r1 + ix0], heights[r1 + ix1], tx), ty)
	return h * s.height_scale + s.height_offset


## Convenience toggle for debug LOD-ring visualization without rebuilding geometry.
func set_debug_lod_rings(enabled: bool) -> void:
	var s := _active_settings()
	if s.debug_lod_rings != enabled:
		s.debug_lod_rings = enabled
	var mat := get_shader_material()
	if mat != null:
		mat.set_shader_parameter("debug_lod_rings", enabled)


func get_mesh() -> ArrayMesh:
	return _mesh


func get_mesh_instance() -> MeshInstance3D:
	return _mesh_instance


func get_collision_body() -> StaticBody3D:
	return _collision_body


func get_collision_center() -> Vector2:
	return _collision_center


func get_shader_material() -> ShaderMaterial:
	if material_override != null:
		return material_override
	if _internal_material == null:
		_internal_material = ShaderMaterial.new()
		_internal_material.shader = DEFAULT_SHADER
	return _internal_material


func _active_settings() -> ClipmapSettings:
	if settings != null:
		return settings
	if _fallback_settings == null:
		_fallback_settings = ClipmapSettings.new()
	return _fallback_settings


func _active_heightmap() -> Texture2D:
	var s := _active_settings()
	if s.heightmap != null:
		return s.heightmap
	if _fallback_heightmap == null:
		var noise := FastNoiseLite.new()
		noise.seed = 42
		noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		noise.fractal_type = FastNoiseLite.FRACTAL_FBM
		noise.fractal_octaves = 5
		noise.frequency = 0.012
		_fallback_heightmap = NoiseTexture2D.new()
		_fallback_heightmap.width = 512
		_fallback_heightmap.height = 512
		_fallback_heightmap.seamless = true
		_fallback_heightmap.seamless_blend_skirt = 0.15
		_fallback_heightmap.noise = noise
	return _fallback_heightmap


func _ensure_nodes() -> void:
	if _mesh_instance == null:
		_mesh_instance = get_node_or_null("ClipmapMesh") as MeshInstance3D
		if _mesh_instance == null:
			_mesh_instance = MeshInstance3D.new()
			_mesh_instance.name = "ClipmapMesh"
			add_child(_mesh_instance)

	if _collision_body == null:
		_collision_body = get_node_or_null("ClipmapCollision") as StaticBody3D
		if _collision_body == null:
			_collision_body = StaticBody3D.new()
			_collision_body.name = "ClipmapCollision"
			add_child(_collision_body)
		_collision_body.collision_layer = collision_layer
		_collision_body.collision_mask = collision_mask

	if _collision_shape == null and _collision_body != null:
		_collision_shape = _collision_body.get_node_or_null("HeightMapShape") as CollisionShape3D
		if _collision_shape == null:
			_collision_shape = CollisionShape3D.new()
			_collision_shape.name = "HeightMapShape"
			_collision_body.add_child(_collision_shape)


func _required_height_margin(s: ClipmapSettings) -> float:
	return maxf(absf(s.height_scale) * 2.0 + absf(s.height_offset) + 32.0, 128.0)


func _rebuild_mesh() -> void:
	var s := _active_settings()
	var res := s.effective_grid_resolution()
	var rings := s.effective_ring_count()
	var cell := maxf(0.01, s.base_cell_size)
	var y_margin := _required_height_margin(s)

	if _mesh != null and res == _built_resolution and rings == _built_ring_count and is_equal_approx(cell, _built_cell_size):
		if y_margin > _built_height_margin:
			var aabb := _mesh.custom_aabb
			aabb.position.y = -y_margin
			aabb.size.y = y_margin * 2.0
			_mesh.custom_aabb = aabb
			_built_height_margin = y_margin
			if _mesh_instance != null:
				_mesh_instance.custom_aabb = aabb
		_mesh_dirty = false
		return

	_mesh = MeshBuilder.build(res, rings, cell, y_margin)
	_built_resolution = res
	_built_ring_count = rings
	_built_cell_size = cell
	_built_height_margin = y_margin
	_mesh_dirty = false

	if _mesh_instance != null:
		_mesh_instance.mesh = _mesh
		_mesh_instance.custom_aabb = _mesh.custom_aabb
		_sync_material()


func _sync_material() -> void:
	var mat := get_shader_material()
	if mat == null:
		return
	var s := _active_settings()
	var tex := _active_heightmap()
	mat.set_shader_parameter("heightmap", tex)
	mat.set_shader_parameter("height_scale", s.height_scale)
	mat.set_shader_parameter("height_offset", s.height_offset)
	mat.set_shader_parameter("world_uv_scale", s.world_uv_scale)
	mat.set_shader_parameter("debug_lod_rings", s.debug_lod_rings)
	if _cached_width > 0 and _cached_height > 0:
		mat.set_shader_parameter("inv_heightmap_size", Vector2(1.0 / _cached_fw, 1.0 / _cached_fh))
	if _mesh_instance != null:
		_mesh_instance.material_override = mat


func _ensure_heightmap_cache() -> void:
	_cache_dirty = false
	var tex := _active_heightmap()
	if tex != _bound_heightmap:
		if _bound_heightmap != null and _bound_heightmap.changed.is_connected(_on_heightmap_changed):
			_bound_heightmap.changed.disconnect(_on_heightmap_changed)
		_bound_heightmap = tex
		if _bound_heightmap != null and not _bound_heightmap.changed.is_connected(_on_heightmap_changed):
			_bound_heightmap.changed.connect(_on_heightmap_changed)

	if tex == null:
		_cached_heights = PackedFloat32Array()
		_cached_width = 0
		_cached_height = 0
		_cached_heightmap_tex = null
		return

	var img := tex.get_image()
	# NoiseTexture2D generates asynchronously; fall back to synchronous noise image for frame-0 / headless queries.
	if img == null and tex is NoiseTexture2D:
		var nt := tex as NoiseTexture2D
		if nt.noise != null:
			var w := maxi(nt.width, 1)
			var h := maxi(nt.height, 1)
			if nt.seamless:
				img = nt.noise.get_seamless_image(w, h, nt.invert, nt.in_3d_space, nt.seamless_blend_skirt, nt.normalize)
			else:
				img = nt.noise.get_image(w, h, nt.invert, nt.in_3d_space, nt.normalize)

	if img == null or img.is_empty():
		_cached_heights = PackedFloat32Array()
		_cached_width = 0
		_cached_height = 0
		_cached_heightmap_tex = null
		if not (tex is NoiseTexture2D):
			push_warning("ClipmapTerrain: heightmap texture returned an empty or unreadable image.")
		return

	if img.is_compressed() or img.get_format() != Image.FORMAT_RF:
		img = img.duplicate()
		if img.is_compressed():
			img.decompress()
		if img.get_format() != Image.FORMAT_RF:
			img.convert(Image.FORMAT_RF)

	_cached_width = img.get_width()
	_cached_height = img.get_height()
	_cached_fw = float(_cached_width)
	_cached_fh = float(_cached_height)
	_cached_w_mask = (_cached_width - 1) if (_cached_width > 0 and (_cached_width & (_cached_width - 1)) == 0) else -1
	_cached_h_mask = (_cached_height - 1) if (_cached_height > 0 and (_cached_height & (_cached_height - 1)) == 0) else -1
	_cached_heights = img.get_data().to_float32_array()
	_cached_heightmap_tex = tex


func _rebuild_collision(world_center: Vector2) -> void:
	_ensure_nodes()
	if _cache_dirty or _cached_heights.is_empty():
		_ensure_heightmap_cache()
	var s := _active_settings()
	var radius := maxi(4, s.collision_radius_cells)
	var cs := maxf(0.1, s.collision_cell_size)
	var side := radius * 2 + 1

	var count := side * side
	if _collision_data.size() != count:
		_collision_data.resize(count)
	var half_span := float(side - 1) * 0.5
	var h_scale := s.height_scale
	var h_off := s.height_offset
	if _cached_heights.is_empty() or _cached_width <= 0 or _cached_height <= 0:
		_collision_data.fill(h_off)
	else:
		var cw := _cached_width
		var ch := _cached_height
		var fw := _cached_fw
		var fh := _cached_fh
		var w_mask := _cached_w_mask
		var h_mask := _cached_h_mask
		var uv_scale := s.world_uv_scale
		var heights := _cached_heights
		var start_x := world_center.x - half_span * cs
		var start_z := world_center.y - half_span * cs
		# Precompute X-axis wrapped indices & interpolation weights once for all rows.
		if _col_ix0.size() != side:
			_col_ix0.resize(side)
			_col_ix1.resize(side)
			_col_tx.resize(side)
		var ix0_arr := _col_ix0
		var ix1_arr := _col_ix1
		var tx_arr := _col_tx
		for ix in range(side):
			var u := (start_x + float(ix) * cs) * uv_scale
			u -= floorf(u)
			var fx := u * fw - 0.5
			var x0 := floori(fx)
			if w_mask >= 0:
				ix0_arr[ix] = x0 & w_mask
				ix1_arr[ix] = (x0 + 1) & w_mask
			else:
				var m0 := posmod(x0, cw)
				ix0_arr[ix] = m0
				ix1_arr[ix] = m0 + 1 if m0 + 1 < cw else 0
			tx_arr[ix] = fx - float(x0)
		for iz in range(side):
			var v := (start_z + float(iz) * cs) * uv_scale
			v -= floorf(v)
			var fy := v * fh - 0.5
			var y0 := floori(fy)
			var ty := fy - float(y0)
			var iy0: int
			var iy1: int
			if h_mask >= 0:
				iy0 = y0 & h_mask
				iy1 = (y0 + 1) & h_mask
			else:
				iy0 = posmod(y0, ch)
				iy1 = iy0 + 1 if iy0 + 1 < ch else 0
			var row0 := iy0 * cw
			var row1 := iy1 * cw
			var out_row := iz * side
			for ix in range(side):
				var tx := tx_arr[ix]
				var ix0 := ix0_arr[ix]
				var ix1 := ix1_arr[ix]
				var h0 := lerpf(heights[row0 + ix0], heights[row0 + ix1], tx)
				var h1 := lerpf(heights[row1 + ix0], heights[row1 + ix1], tx)
				_collision_data[out_row + ix] = lerpf(h0, h1, ty) * h_scale + h_off

	var shape := _collision_shape.shape as HeightMapShape3D
	if shape == null:
		shape = HeightMapShape3D.new()
		_collision_shape.shape = shape
	if shape.map_width != side:
		shape.map_width = side
	if shape.map_depth != side:
		shape.map_depth = side
	shape.map_data = _collision_data

	_collision_shape.scale = Vector3.ONE if is_equal_approx(cs, 1.0) else Vector3(cs, 1.0, cs)
	if is_inside_tree():
		var local_c := to_local(Vector3(world_center.x, 0.0, world_center.y))
		_collision_body.position = Vector3(local_c.x, 0.0, local_c.z)
	else:
		_collision_body.position = Vector3(world_center.x - position.x, 0.0, world_center.y - position.z)

	_collision_center = world_center
	_has_collision = true
	_collision_dirty = false
	collision_updated.emit(world_center)


func _clear_collision() -> void:
	if _collision_shape != null:
		_collision_shape.shape = null
	_has_collision = false
	_collision_dirty = false


func _resolve_viewer_world_position() -> Vector3:
	if is_instance_valid(viewer):
		return viewer.global_position if viewer.is_inside_tree() else viewer.position
	if is_inside_tree() and not Engine.is_editor_hint():
		var vp := get_viewport()
		if vp != null:
			var cam := vp.get_camera_3d()
			if is_instance_valid(cam):
				return cam.global_position
	return global_position if is_inside_tree() else position


func _invalidate_all() -> void:
	_mesh_dirty = true
	_cache_dirty = true
	_collision_dirty = true
	_last_viewer_world = Vector3(INF, INF, INF)


func _on_settings_changed() -> void:
	update_configuration_warnings()
	if not auto_regenerate:
		return
	var s := _active_settings()
	var required_margin := _required_height_margin(s)
	if (
		s.effective_grid_resolution() != _built_resolution
		or s.effective_ring_count() != _built_ring_count
		or not is_equal_approx(maxf(0.01, s.base_cell_size), _built_cell_size)
		or required_margin > _built_height_margin
	):
		_mesh_dirty = true
	var tex := _active_heightmap()
	if tex != _cached_heightmap_tex:
		_cache_dirty = true
	var collision_params := [
		s.height_scale,
		s.height_offset,
		s.world_uv_scale,
		generate_collision,
		s.collision_radius_cells,
		s.collision_cell_size,
		tex,
	]
	if collision_params != _last_collision_params:
		_last_collision_params = collision_params
		_collision_dirty = true
	_sync_material()
	if Engine.is_editor_hint() and is_inside_tree() and preview_in_editor:
		update_clipmap(_collision_dirty)


func _on_heightmap_changed() -> void:
	_cache_dirty = true
	_collision_dirty = true
	_sync_material()
