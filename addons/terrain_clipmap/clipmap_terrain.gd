@tool
class_name ClipmapTerrain
extends Node3D
## Procedural GPU geometry clipmap terrain with world-locked vertex snapping,
## matching CPU surface_height() queries, and rolling HeightMapShape3D collision.

signal regenerated
signal collision_updated(center: Vector2)

const MeshBuilder := preload("clipmap_mesh_builder.gd")
const DEFAULT_SHADER := preload("clipmap.gdshader")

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

## Optional Node3D to center the clipmap and rolling collision around.
## When null at runtime, automatically tracks the viewport's active Camera3D.
@export var viewer: Node3D

## Optional custom ShaderMaterial. When null, an internal ShaderMaterial using clipmap.gdshader is managed.
@export var material_override: ShaderMaterial:
	set(value):
		material_override = value
		_sync_material()

@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		if _collision_body != null:
			_collision_body.collision_layer = collision_layer

@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		if _collision_body != null:
			_collision_body.collision_mask = collision_mask

## Automatically tracks viewer snapping and rolling collision every frame.
@export var auto_update: bool = true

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

var _built_resolution: int = -1
var _built_ring_count: int = -1
var _built_cell_size: float = -1.0
var _built_height_margin: float = -1.0

var _has_collision: bool = false
var _collision_center: Vector2 = Vector2.ZERO
var _last_snap_xz: Vector2 = Vector2.ZERO
var _mesh_dirty: bool = true
var _cache_dirty: bool = true
var _collision_dirty: bool = true


func _ready() -> void:
	_ensure_nodes()
	if settings != null and not settings.changed.is_connected(_on_settings_changed):
		settings.changed.connect(_on_settings_changed)
	regenerate()


func _process(_delta: float) -> void:
	if not auto_update:
		return
	if Engine.is_editor_hint() and viewer == null:
		return
	if _mesh_dirty:
		_rebuild_mesh()
	if _cache_dirty:
		_ensure_heightmap_cache()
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
	_ensure_nodes()
	if _mesh_dirty or _mesh == null:
		_rebuild_mesh()
	if _cache_dirty:
		_ensure_heightmap_cache()

	var target_world := _resolve_viewer_world_position()
	var snap_xz := snap_position(target_world)
	_last_snap_xz = snap_xz
	_mesh_instance.position = Vector3(snap_xz.x, 0.0, snap_xz.y)

	var mat := get_shader_material()
	if mat != null:
		var origin_xz := Vector2(global_position.x, global_position.z) if is_inside_tree() else Vector2(position.x, position.z)
		mat.set_shader_parameter("world_offset", origin_xz + snap_xz)

	var s := _active_settings()
	if s.collision_enabled:
		var cs := maxf(0.1, s.collision_cell_size)
		var desired_center := Vector2(snappedf(target_world.x, cs), snappedf(target_world.z, cs))
		var threshold := maxf(cs * 2.0, float(s.collision_radius_cells) * cs * 0.25)
		if force_collision or _collision_dirty or not _has_collision or desired_center.distance_to(_collision_center) >= threshold:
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
	var s := _active_settings()
	if _cache_dirty or _cached_heights.is_empty():
		_ensure_heightmap_cache()
	if _cached_heights.is_empty() or _cached_width <= 0 or _cached_height <= 0:
		return s.height_offset

	var u := fposmod(x * s.world_uv_scale, 1.0)
	var v := fposmod(z * s.world_uv_scale, 1.0)
	var fx := u * float(_cached_width) - 0.5
	var fy := v * float(_cached_height) - 0.5
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var tx := fx - float(x0)
	var ty := fy - float(y0)

	var ix0 := posmod(x0, _cached_width)
	var ix1 := posmod(x0 + 1, _cached_width)
	var iy0 := posmod(y0, _cached_height)
	var iy1 := posmod(y0 + 1, _cached_height)
	var w := _cached_width

	var h00 := _cached_heights[iy0 * w + ix0]
	var h10 := _cached_heights[iy0 * w + ix1]
	var h01 := _cached_heights[iy1 * w + ix0]
	var h11 := _cached_heights[iy1 * w + ix1]
	var h := lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), ty)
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


func _rebuild_mesh() -> void:
	var s := _active_settings()
	var res := s.effective_grid_resolution()
	var rings := s.effective_ring_count()
	var cell := maxf(0.01, s.base_cell_size)
	var y_margin := maxf(absf(s.height_scale) * 2.0 + absf(s.height_offset) + 32.0, 128.0)

	if _mesh != null and res == _built_resolution and rings == _built_ring_count and is_equal_approx(cell, _built_cell_size) and y_margin <= _built_height_margin:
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
	var origin_xz := Vector2(global_position.x, global_position.z) if is_inside_tree() else Vector2(position.x, position.z)
	mat.set_shader_parameter("world_offset", origin_xz + _last_snap_xz)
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
		return

	if img.is_compressed():
		img = img.duplicate()
		img.decompress()

	var w := img.get_width()
	var h := img.get_height()
	var data := PackedFloat32Array()
	data.resize(w * h)
	for py in range(h):
		var row_base := py * w
		for px in range(w):
			data[row_base + px] = img.get_pixel(px, py).r

	_cached_heights = data
	_cached_width = w
	_cached_height = h
	_cached_heightmap_tex = tex


func _rebuild_collision(world_center: Vector2) -> void:
	_ensure_nodes()
	var s := _active_settings()
	var radius := maxi(4, s.collision_radius_cells)
	var cs := maxf(0.1, s.collision_cell_size)
	var side := radius * 2 + 1

	var data := PackedFloat32Array()
	data.resize(side * side)
	var half_span := float(side - 1) * 0.5
	for iz in range(side):
		var wz := world_center.y + (float(iz) - half_span) * cs
		var row_base := iz * side
		for ix in range(side):
			var wx := world_center.x + (float(ix) - half_span) * cs
			data[row_base + ix] = surface_height(wx, wz)

	var shape := _collision_shape.shape as HeightMapShape3D
	if shape == null:
		shape = HeightMapShape3D.new()
		_collision_shape.shape = shape
	shape.map_width = side
	shape.map_depth = side
	shape.map_data = data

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


func _on_settings_changed() -> void:
	var s := _active_settings()
	var required_margin := maxf(absf(s.height_scale) * 2.0 + absf(s.height_offset) + 32.0, 128.0)
	if (
		s.effective_grid_resolution() != _built_resolution
		or s.effective_ring_count() != _built_ring_count
		or not is_equal_approx(maxf(0.01, s.base_cell_size), _built_cell_size)
		or required_margin > _built_height_margin
	):
		_mesh_dirty = true
	if _active_heightmap() != _cached_heightmap_tex:
		_cache_dirty = true
	_collision_dirty = true
	_sync_material()
	if Engine.is_editor_hint() and is_inside_tree():
		if _mesh_dirty:
			_rebuild_mesh()
		if _cache_dirty:
			_ensure_heightmap_cache()
		update_clipmap(true)


func _on_heightmap_changed() -> void:
	_cache_dirty = true
	_collision_dirty = true
	_sync_material()
