@tool
class_name ImageHeightmapSource
extends "heightmap_source.gd"
## Image/Texture2D heightmap source with bilinear interpolation and CLAMP/REPEAT wrapping.
##
## Maps terrain-local XZ space centered at `(0, 0)` spanning `terrain_size` into
## normalized image UVs `[0, 1]`. Calling `snapshot()` extracts and caches a
## decompressed `FORMAT_RF` `Image` on the main thread so worker threads never
## touch GPU `Texture2D` resources.

enum WrapMode {
	## Clamps out-of-bounds UVs to the border pixels of the heightmap.
	CLAMP,
	## Tiles the heightmap periodically across XZ space.
	REPEAT,
}

## Optional Texture2D heightmap (takes priority when `image` is not directly set).
@export var texture: Texture2D = null:
	set(value):
		texture = value
		_clear_cached_image()
		emit_changed()

## Direct Image heightmap (useful for procedural/headless generation without textures).
@export var image: Image = null:
	set(value):
		image = value
		_clear_cached_image()
		emit_changed()

## Horizontal footprint (width X, depth Z) of one heightmap tile centered at `(0, 0)`.
@export var terrain_size: Vector2 = Vector2(100.0, 100.0):
	set(value):
		if terrain_size == value:
			return
		terrain_size = value
		emit_changed()
## Height added at pixel value 1.0 above `base_height`.
@export var max_height: float = 20.0:
	set(value):
		if max_height == value:
			return
		max_height = value
		emit_changed()
## Elevation corresponding to pixel value 0.0.
@export var base_height: float = 0.0:
	set(value):
		if base_height == value:
			return
		base_height = value
		emit_changed()
## Sampling behavior outside `[-terrain_size * 0.5, +terrain_size * 0.5]`.
@export var wrap_mode: WrapMode = WrapMode.CLAMP:
	set(value):
		if wrap_mode == value:
			return
		wrap_mode = value
		emit_changed()

var _cached_image: Image = null
var _cached_heights: PackedFloat32Array = PackedFloat32Array()
var _cached_width: int = 0
var _cached_height: int = 0


func _clear_cached_image() -> void:
	_cached_image = null
	_cached_heights = PackedFloat32Array()
	_cached_width = 0
	_cached_height = 0


func sample_height(x: float, z: float) -> float:
	if _cached_heights.is_empty():
		if _ensure_cached_image() == null:
			return base_height
	var iw := _cached_width
	var ih := _cached_height
	if iw <= 0 or ih <= 0 or terrain_size.x <= 0.0 or terrain_size.y <= 0.0:
		return base_height

	var u := (x / terrain_size.x) + 0.5
	var v := (z / terrain_size.y) + 0.5

	var x0: int
	var z0: int
	var x1: int
	var z1: int
	var fx: float
	var fz: float

	if wrap_mode == WrapMode.REPEAT:
		u = fposmod(u, 1.0)
		v = fposmod(v, 1.0)
		var px := u * float(iw)
		var pz := v * float(ih)
		var ix := floori(px)
		var iz := floori(pz)
		x0 = posmod(ix, iw)
		z0 = posmod(iz, ih)
		x1 = (x0 + 1) % iw
		z1 = (z0 + 1) % ih
		fx = px - float(ix)
		fz = pz - float(iz)
	else:
		u = clampf(u, 0.0, 1.0)
		v = clampf(v, 0.0, 1.0)
		var px := u * float(iw - 1)
		var pz := v * float(ih - 1)
		x0 = clampi(floori(px), 0, iw - 1)
		z0 = clampi(floori(pz), 0, ih - 1)
		x1 = mini(x0 + 1, iw - 1)
		z1 = mini(z0 + 1, ih - 1)
		fx = px - float(x0)
		fz = pz - float(z0)

	var r0 := z0 * iw
	var r1 := z1 * iw
	var h00 := _cached_heights[r0 + x0]
	var h10 := _cached_heights[r0 + x1]
	var h01 := _cached_heights[r1 + x0]
	var h11 := _cached_heights[r1 + x1]
	var sample := lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fz)
	return base_height + sample * max_height


func sample_grid(
	origin_x: float,
	origin_z: float,
	step_x: float,
	step_z: float,
	gw: int,
	gh: int
) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(gw * gh)
	if _cached_heights.is_empty() and _ensure_cached_image() == null:
		out.fill(base_height)
		return out
	var iw := _cached_width
	var ih := _cached_height
	if iw <= 0 or ih <= 0 or terrain_size.x <= 0.0 or terrain_size.y <= 0.0:
		out.fill(base_height)
		return out

	var heights := _cached_heights
	var inv_sx := 1.0 / terrain_size.x
	var inv_sz := 1.0 / terrain_size.y
	var base := base_height
	var scale_h := max_height
	var is_repeat := wrap_mode == WrapMode.REPEAT
	var fiw := float(iw) if is_repeat else float(iw - 1)
	var fih := float(ih) if is_repeat else float(ih - 1)

	var x0_arr := PackedInt32Array()
	var x1_arr := PackedInt32Array()
	var fx_arr := PackedFloat32Array()
	x0_arr.resize(gw)
	x1_arr.resize(gw)
	fx_arr.resize(gw)
	for xi in gw:
		var u := (origin_x + float(xi) * step_x) * inv_sx + 0.5
		if is_repeat:
			u = fposmod(u, 1.0)
			var px := u * fiw
			var ix := floori(px)
			var x0 := posmod(ix, iw)
			x0_arr[xi] = x0
			x1_arr[xi] = (x0 + 1) % iw
			fx_arr[xi] = px - float(ix)
		else:
			u = clampf(u, 0.0, 1.0)
			var px := u * fiw
			var x0 := clampi(floori(px), 0, iw - 1)
			x0_arr[xi] = x0
			x1_arr[xi] = mini(x0 + 1, iw - 1)
			fx_arr[xi] = px - float(x0)

	for zi in gh:
		var v := (origin_z + float(zi) * step_z) * inv_sz + 0.5
		var z0: int
		var z1: int
		var fz: float
		if is_repeat:
			v = fposmod(v, 1.0)
			var pz := v * fih
			var iz := floori(pz)
			z0 = posmod(iz, ih)
			z1 = (z0 + 1) % ih
			fz = pz - float(iz)
		else:
			v = clampf(v, 0.0, 1.0)
			var pz := v * fih
			z0 = clampi(floori(pz), 0, ih - 1)
			z1 = mini(z0 + 1, ih - 1)
			fz = pz - float(z0)
		var r0 := z0 * iw
		var r1 := z1 * iw
		var out_row := zi * gw
		for xi in gw:
			var x0 := x0_arr[xi]
			var x1 := x1_arr[xi]
			var fx := fx_arr[xi]
			var h0 := lerpf(heights[r0 + x0], heights[r0 + x1], fx)
			var h1 := lerpf(heights[r1 + x0], heights[r1 + x1], fx)
			out[out_row + xi] = base + lerpf(h0, h1, fz) * scale_h
	return out


func snapshot() -> HeightmapSource:
	var img := _ensure_cached_image()
	var copy := ImageHeightmapSource.new()
	copy.terrain_size = terrain_size
	copy.max_height = max_height
	copy.base_height = base_height
	copy.wrap_mode = wrap_mode
	if img != null and not img.is_empty():
		var img_copy := img.duplicate() as Image
		copy._set_snapshot_cache(img_copy, _cached_heights, _cached_width, _cached_height)
	return copy


func _set_snapshot_cache(img_copy: Image, heights: PackedFloat32Array, w: int, h: int) -> void:
	image = img_copy
	_cached_image = img_copy
	_cached_heights = heights.duplicate()
	_cached_width = w
	_cached_height = h


func has_finite_bounds() -> bool:
	return wrap_mode == WrapMode.CLAMP


func get_bounds_rect() -> Rect2:
	if terrain_size.x <= 0.0 or terrain_size.y <= 0.0:
		return Rect2()
	return Rect2(-terrain_size * 0.5, terrain_size)


func _ensure_cached_image() -> Image:
	if _cached_image != null and not _cached_image.is_empty() and not _cached_heights.is_empty():
		return _cached_image

	var src_img: Image = image
	if src_img == null and texture != null:
		src_img = texture.get_image()
	if src_img == null or src_img.is_empty():
		return null

	var prepared := src_img.duplicate() as Image
	if prepared.is_compressed():
		prepared.decompress()
	if prepared.get_format() != Image.FORMAT_RF:
		prepared.convert(Image.FORMAT_RF)
	_cached_image = prepared
	_cached_width = prepared.get_width()
	_cached_height = prepared.get_height()
	_cached_heights = prepared.get_data().to_float32_array()
	return _cached_image
