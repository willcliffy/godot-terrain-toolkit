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
		_inv_sx = 1.0 / terrain_size.x if terrain_size.x > 0.0 else 0.0
		_inv_sz = 1.0 / terrain_size.y if terrain_size.y > 0.0 else 0.0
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
var _cached_fw: float = 0.0
var _cached_fh: float = 0.0
var _cached_w_mask: int = -1
var _cached_h_mask: int = -1
var _inv_sx: float = 0.01
var _inv_sz: float = 0.01


func _clear_cached_image() -> void:
	_cached_image = null
	_cached_heights = PackedFloat32Array()
	_cached_width = 0
	_cached_height = 0
	_cached_fw = 0.0
	_cached_fh = 0.0
	_cached_w_mask = -1
	_cached_h_mask = -1


func _update_cache_dims(w: int, h: int) -> void:
	_cached_width = w
	_cached_height = h
	_cached_fw = float(w)
	_cached_fh = float(h)
	_cached_w_mask = (w - 1) if (w > 0 and (w & (w - 1)) == 0) else -1
	_cached_h_mask = (h - 1) if (h > 0 and (h & (h - 1)) == 0) else -1


func sample_height(x: float, z: float) -> float:
	if _cached_heights.is_empty():
		if _ensure_cached_image() == null:
			return base_height
	var iw := _cached_width
	var ih := _cached_height
	if iw <= 0 or ih <= 0 or _inv_sx <= 0.0 or _inv_sz <= 0.0:
		return base_height

	var u := x * _inv_sx + 0.5
	var v := z * _inv_sz + 0.5

	var x0: int
	var z0: int
	var x1: int
	var z1: int
	var fx: float
	var fz: float

	if wrap_mode == WrapMode.REPEAT:
		u -= floorf(u)
		v -= floorf(v)
		var px := u * _cached_fw
		var pz := v * _cached_fh
		var ix := floori(px)
		var iz := floori(pz)
		if _cached_w_mask >= 0:
			x0 = ix & _cached_w_mask
			x1 = (ix + 1) & _cached_w_mask
		else:
			x0 = posmod(ix, iw)
			x1 = x0 + 1 if x0 + 1 < iw else 0
		if _cached_h_mask >= 0:
			z0 = iz & _cached_h_mask
			z1 = (iz + 1) & _cached_h_mask
		else:
			z0 = posmod(iz, ih)
			z1 = z0 + 1 if z0 + 1 < ih else 0
		fx = px - float(ix)
		fz = pz - float(iz)
	else:
		u = clampf(u, 0.0, 1.0)
		v = clampf(v, 0.0, 1.0)
		var px := u * (_cached_fw - 1.0)
		var pz := v * (_cached_fh - 1.0)
		x0 = clampi(floori(px), 0, iw - 1)
		z0 = clampi(floori(pz), 0, ih - 1)
		x1 = mini(x0 + 1, iw - 1)
		z1 = mini(z0 + 1, ih - 1)
		fx = px - float(x0)
		fz = pz - float(z0)

	var heights := _cached_heights
	var r0 := z0 * iw
	var r1 := z1 * iw
	var h := lerpf(lerpf(heights[r0 + x0], heights[r0 + x1], fx), lerpf(heights[r1 + x0], heights[r1 + x1], fx), fz)
	return base_height + h * max_height


func sample_normal(x: float, z: float, step: float = 0.5) -> Vector3:
	if _cached_heights.is_empty():
		if _ensure_cached_image() == null:
			return Vector3.UP
	var iw := _cached_width
	var ih := _cached_height
	if iw <= 0 or ih <= 0 or _inv_sx <= 0.0 or _inv_sz <= 0.0:
		return Vector3.UP

	var h_step := maxf(step, 0.001)
	var heights := _cached_heights
	var scale_h := max_height
	var inv_sx := _inv_sx
	var inv_sz := _inv_sz
	var u_c := x * inv_sx + 0.5
	var v_c := z * inv_sz + 0.5
	var du := h_step * inv_sx
	var dv := h_step * inv_sz
	var inv_2h := 0.5 / h_step

	var h_px: float
	var h_nx: float
	var h_pz: float
	var h_nz: float

	if wrap_mode == WrapMode.REPEAT:
		var fw := _cached_fw
		var fh := _cached_fh
		var wm := _cached_w_mask
		var hm := _cached_h_mask

		# Center Z row (shared by x+step and x-step)
		var vc := v_c - floorf(v_c)
		var pzc := vc * fh
		var izc := floori(pzc)
		var z0c := (izc & hm) if hm >= 0 else posmod(izc, ih)
		var z1c := ((izc + 1) & hm) if hm >= 0 else (z0c + 1 if z0c + 1 < ih else 0)
		var fzc := pzc - float(izc)
		var r0c := z0c * iw
		var r1c := z1c * iw

		# x + step
		var up := u_c + du
		up -= floorf(up)
		var pxp := up * fw
		var ixp := floori(pxp)
		var x0p := (ixp & wm) if wm >= 0 else posmod(ixp, iw)
		var x1p := ((ixp + 1) & wm) if wm >= 0 else (x0p + 1 if x0p + 1 < iw else 0)
		var fxp := pxp - float(ixp)
		var a0 := heights[r0c + x0p]
		var a1 := heights[r1c + x0p]
		var ha := a0 + (heights[r0c + x1p] - a0) * fxp
		var hb := a1 + (heights[r1c + x1p] - a1) * fxp
		h_px = ha + (hb - ha) * fzc

		# x - step
		var un := u_c - du
		un -= floorf(un)
		var pxn := un * fw
		var ixn := floori(pxn)
		var x0n := (ixn & wm) if wm >= 0 else posmod(ixn, iw)
		var x1n := ((ixn + 1) & wm) if wm >= 0 else (x0n + 1 if x0n + 1 < iw else 0)
		var fxn := pxn - float(ixn)
		a0 = heights[r0c + x0n]
		a1 = heights[r1c + x0n]
		ha = a0 + (heights[r0c + x1n] - a0) * fxn
		hb = a1 + (heights[r1c + x1n] - a1) * fxn
		h_nx = ha + (hb - ha) * fzc

		# Center X col (shared by z+step and z-step)
		var uc := u_c - floorf(u_c)
		var pxc := uc * fw
		var ixc := floori(pxc)
		var x0c := (ixc & wm) if wm >= 0 else posmod(ixc, iw)
		var x1c := ((ixc + 1) & wm) if wm >= 0 else (x0c + 1 if x0c + 1 < iw else 0)
		var fxc := pxc - float(ixc)

		# z + step
		var vp := v_c + dv
		vp -= floorf(vp)
		var pzp := vp * fh
		var izp := floori(pzp)
		var z0p := (izp & hm) if hm >= 0 else posmod(izp, ih)
		var z1p := ((izp + 1) & hm) if hm >= 0 else (z0p + 1 if z0p + 1 < ih else 0)
		var fzp := pzp - float(izp)
		var rp0 := z0p * iw
		var rp1 := z1p * iw
		a0 = heights[rp0 + x0c]
		a1 = heights[rp1 + x0c]
		ha = a0 + (heights[rp0 + x1c] - a0) * fxc
		hb = a1 + (heights[rp1 + x1c] - a1) * fxc
		h_pz = ha + (hb - ha) * fzp

		# z - step
		var vn := v_c - dv
		vn -= floorf(vn)
		var pzn := vn * fh
		var izn := floori(pzn)
		var z0n := (izn & hm) if hm >= 0 else posmod(izn, ih)
		var z1n := ((izn + 1) & hm) if hm >= 0 else (z0n + 1 if z0n + 1 < ih else 0)
		var fzn := pzn - float(izn)
		var rn0 := z0n * iw
		var rn1 := z1n * iw
		a0 = heights[rn0 + x0c]
		a1 = heights[rn1 + x0c]
		ha = a0 + (heights[rn0 + x1c] - a0) * fxc
		hb = a1 + (heights[rn1 + x1c] - a1) * fxc
		h_nz = ha + (hb - ha) * fzn
	else:
		var fw1 := _cached_fw - 1.0
		var fh1 := _cached_fh - 1.0
		var max_x := iw - 1
		var max_z := ih - 1

		var pzc := clampf(v_c, 0.0, 1.0) * fh1
		var z0c := clampi(floori(pzc), 0, max_z)
		var z1c := mini(z0c + 1, max_z)
		var fzc := pzc - float(z0c)
		var r0c := z0c * iw
		var r1c := z1c * iw

		var pxp := clampf(u_c + du, 0.0, 1.0) * fw1
		var x0p := clampi(floori(pxp), 0, max_x)
		var x1p := mini(x0p + 1, max_x)
		var fxp := pxp - float(x0p)
		var a0 := heights[r0c + x0p]
		var a1 := heights[r1c + x0p]
		var ha := a0 + (heights[r0c + x1p] - a0) * fxp
		var hb := a1 + (heights[r1c + x1p] - a1) * fxp
		h_px = ha + (hb - ha) * fzc

		var pxn := clampf(u_c - du, 0.0, 1.0) * fw1
		var x0n := clampi(floori(pxn), 0, max_x)
		var x1n := mini(x0n + 1, max_x)
		var fxn := pxn - float(x0n)
		a0 = heights[r0c + x0n]
		a1 = heights[r1c + x0n]
		ha = a0 + (heights[r0c + x1n] - a0) * fxn
		hb = a1 + (heights[r1c + x1n] - a1) * fxn
		h_nx = ha + (hb - ha) * fzc

		var pxc := clampf(u_c, 0.0, 1.0) * fw1
		var x0c := clampi(floori(pxc), 0, max_x)
		var x1c := mini(x0c + 1, max_x)
		var fxc := pxc - float(x0c)

		var pzp := clampf(v_c + dv, 0.0, 1.0) * fh1
		var z0p := clampi(floori(pzp), 0, max_z)
		var z1p := mini(z0p + 1, max_z)
		var fzp := pzp - float(z0p)
		var rp0 := z0p * iw
		var rp1 := z1p * iw
		a0 = heights[rp0 + x0c]
		a1 = heights[rp1 + x0c]
		ha = a0 + (heights[rp0 + x1c] - a0) * fxc
		hb = a1 + (heights[rp1 + x1c] - a1) * fxc
		h_pz = ha + (hb - ha) * fzp

		var pzn := clampf(v_c - dv, 0.0, 1.0) * fh1
		var z0n := clampi(floori(pzn), 0, max_z)
		var z1n := mini(z0n + 1, max_z)
		var fzn := pzn - float(z0n)
		var rn0 := z0n * iw
		var rn1 := z1n * iw
		a0 = heights[rn0 + x0c]
		a1 = heights[rn1 + x0c]
		ha = a0 + (heights[rn0 + x1c] - a0) * fxc
		hb = a1 + (heights[rn1 + x1c] - a1) * fxc
		h_nz = ha + (hb - ha) * fzn

	var dx := (h_px - h_nx) * scale_h * inv_2h
	var dz := (h_pz - h_nz) * scale_h * inv_2h
	var inv_len := 1.0 / sqrt(dx * dx + 1.0 + dz * dz)
	return Vector3(-dx * inv_len, inv_len, -dz * inv_len)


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
	var wm := _cached_w_mask
	var hm := _cached_h_mask
	for xi in gw:
		var u := (origin_x + float(xi) * step_x) * inv_sx + 0.5
		if is_repeat:
			u -= floorf(u)
			var px := u * fiw
			var ix := floori(px)
			if wm >= 0:
				x0_arr[xi] = ix & wm
				x1_arr[xi] = (ix + 1) & wm
			else:
				var x0 := posmod(ix, iw)
				x0_arr[xi] = x0
				x1_arr[xi] = x0 + 1 if x0 + 1 < iw else 0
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
			v -= floorf(v)
			var pz := v * fih
			var iz := floori(pz)
			if hm >= 0:
				z0 = iz & hm
				z1 = (iz + 1) & hm
			else:
				z0 = posmod(iz, ih)
				z1 = z0 + 1 if z0 + 1 < ih else 0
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
	_update_cache_dims(w, h)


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
	_update_cache_dims(prepared.get_width(), prepared.get_height())
	_cached_heights = prepared.get_data().to_float32_array()
	return _cached_image
