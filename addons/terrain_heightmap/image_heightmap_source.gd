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
		_cached_image = null
		emit_changed()

## Direct Image heightmap (useful for procedural/headless generation without textures).
@export var image: Image = null:
	set(value):
		image = value
		_cached_image = null
		emit_changed()

## Horizontal footprint (width X, depth Z) of one heightmap tile centered at `(0, 0)`.
@export var terrain_size: Vector2 = Vector2(100.0, 100.0)
## Height added at pixel value 1.0 above `base_height`.
@export var max_height: float = 20.0
## Elevation corresponding to pixel value 0.0.
@export var base_height: float = 0.0
## Sampling behavior outside `[-terrain_size * 0.5, +terrain_size * 0.5]`.
@export var wrap_mode: WrapMode = WrapMode.CLAMP

var _cached_image: Image = null


func sample_height(x: float, z: float) -> float:
	var img := _ensure_cached_image()
	if img == null or terrain_size.x <= 0.0 or terrain_size.y <= 0.0:
		return base_height

	var iw := img.get_width()
	var ih := img.get_height()
	if iw <= 0 or ih <= 0:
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

	var h00 := img.get_pixel(x0, z0).r
	var h10 := img.get_pixel(x1, z0).r
	var h01 := img.get_pixel(x0, z1).r
	var h11 := img.get_pixel(x1, z1).r
	var sample := lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fz)
	return base_height + sample * max_height


func snapshot() -> HeightmapSource:
	var img := _ensure_cached_image()
	var copy := ImageHeightmapSource.new()
	copy.terrain_size = terrain_size
	copy.max_height = max_height
	copy.base_height = base_height
	copy.wrap_mode = wrap_mode
	if img != null and not img.is_empty():
		var img_copy := img.duplicate() as Image
		copy.image = img_copy
		copy._cached_image = img_copy
	return copy


func has_finite_bounds() -> bool:
	return wrap_mode == WrapMode.CLAMP


func get_bounds_rect() -> Rect2:
	if terrain_size.x <= 0.0 or terrain_size.y <= 0.0:
		return Rect2()
	return Rect2(-terrain_size * 0.5, terrain_size)


func _ensure_cached_image() -> Image:
	if _cached_image != null and not _cached_image.is_empty():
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
	return _cached_image
