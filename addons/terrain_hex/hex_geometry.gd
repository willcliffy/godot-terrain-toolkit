@tool
extends "hex_lattice.gd"

## Elevation + mesh geometry — layer 2 of HexTerrain (see
## hex_lattice.gd for the file layout).
##
## Everything here is a pure function of cell coordinates and the registered
## flatten zones, so chunk borders always agree: the mesh bake, the trimesh
## collision, and the surface_height query all route through the same
## corner_height / cell_height. Streaming state (which chunks exist) lives in
## hex_terrain.gd; this layer only reaches it through the level_at / _rebuild /
## _rebuild_resident_meshes virtual hooks.

@export_group("Elevation")
## Discrete elevation steps mapped from base noise across [-levels/2, +levels/2].
@export var levels := 10:
	set(value):
		value = maxi(value, 1)
		if value == levels:
			return
		levels = value
		_invalidate_heights()
		if is_inside_tree():
			_rebuild()
## World units per elevation level.
@export var step_height := 4.0:
	set(value):
		value = maxf(value, 0.01)
		if is_equal_approx(value, step_height):
			return
		step_height = value
		_invalidate_heights()
		if is_inside_tree():
			_rebuild()
## Smoothed vs. stepped view. Toggling at runtime (T key) or in the inspector
## re-bakes every resident chunk's mesh in place.
@export var smooth := true:
	set(value):
		if value == smooth:
			return
		smooth = value
		if is_inside_tree():
			_rebuild_resident_meshes()
## FastNoiseLite driving terrain elevation (seed/frequency/octaves on the resource).
@export var noise: FastNoiseLite:
	set(value):
		if value == noise:
			return
		if noise != null and noise.changed.is_connected(_on_noise_resource_changed):
			noise.changed.disconnect(_on_noise_resource_changed)
		noise = value
		if noise != null and not noise.changed.is_connected(_on_noise_resource_changed):
			noise.changed.connect(_on_noise_resource_changed)
		_invalidate_heights()
		if is_inside_tree():
			_rebuild()

@export_group("Appearance")
## Optional ground albedo texture. Mapped with WORLD triplanar projection (no
## baked UVs), so it stays seamless across chunk borders despite per-chunk local
## mesh origins, and wraps over slopes/walls. The gradient below multiplies it.
@export var ground_texture: Texture2D:
	set(value):
		ground_texture = value
		_refresh_material()
## Color multiplier by elevation, sampled 0..1 from lowest to highest level and
## baked into vertex colors (multiplies the texture; is the color outright when
## no texture is set). When null, the built-in dark-green->tan ramp is used.
@export var color_gradient: Gradient:
	set(value):
		if value == color_gradient:
			return
		if color_gradient != null and color_gradient.changed.is_connected(_on_gradient_resource_changed):
			color_gradient.changed.disconnect(_on_gradient_resource_changed)
		color_gradient = value
		if color_gradient != null and not color_gradient.changed.is_connected(_on_gradient_resource_changed):
			color_gradient.changed.connect(_on_gradient_resource_changed)
		if is_inside_tree():
			_rebuild_resident_meshes()
## Triplanar tiling for ground_texture, in UV repeats per world unit. Material-
## only, so changing it is instant (no re-bake).
@export var texture_scale := 0.1:
	set(value):
		texture_scale = value
		_refresh_material()

@export_group("LOD")
## Outer world-distance radius of each LOD band, finest first. Index = LOD level:
## entry 0 is the radius of the full-res ring (LOD 0, the only ring with collision),
## entry 1 the next coarser ring's outer edge, etc. A LOD-n chunk is meshed on the
## level-n GBT sublattice (macro-hexes 7^(n/2)x larger), so every ring carries the
## same ~7^chunk_level macro-hexes while covering 7x more ground per level — the
## triangle budget per chunk stays flat as distance grows.
## EMPTY = single-LOD mode: falls back to load_radius/unload_radius and behaves
## exactly as the pre-LOD streamer (no macro chunks, no skirts). The default is
## banded, so those radii are inert until this is cleared.
@export var lod_distances: PackedFloat32Array = [80.0, 200.0, 480.0]:
	set(value):
		lod_distances = value
		if is_inside_tree():
			_rebuild()
## Depth (world units) of the vertical apron dropped around every chunk's outer
## border, hiding the cracks where two LOD rings (sampled at different strides)
## abut. Only emitted in multi-LOD mode. Same-LOD borders never crack (shared
## macro-corners are a symmetric average), so the skirt there just hangs hidden.
@export var skirt_depth := 8.0:
	set(value):
		skirt_depth = value
		if is_inside_tree():
			_rebuild_resident_meshes()
## Downward offset (world units) applied per LOD ring: a lod-n chunk sits at
## y = -n * this. Adjacent LOD bands overlap by design (see hex_terrain.gd's
## _wanted_chunks), and wherever the fine and coarse tops coincide EXACTLY —
## flatten-zone/road cores, clamped peaks and valley floors — the coplanar pair
## z-fights; the sink keeps them apart. Coarse rings are visual-only (no
## collision, no height queries), so nothing but the pixels moves.
## Imperceptible at LOD distances.
@export var lod_y_sink := 0.05:
	set(value):
		lod_y_sink = value
		if is_inside_tree():
			_rebuild()

## Active HexFlattenZone3D / HexRoadPath3D descendants; registered and consumed by
## hex_terrain.gd, read here by the height functions. Kept as a plain Array
## (duck-typed) to avoid a circular preload with hex_flatten_zone.gd.
var _zones: Array = []

## One StandardMaterial3D shared by every chunk mesh.
var _material: StandardMaterial3D

## Memo for cell_height, keyed by cell coord. cell_height is the hottest pure
## function (noise sample + zone scan + possibly a road curve query) and corner
## smoothing recomputes each cell ~18x per bake; the memo collapses that to
## once. Cleared by _invalidate_heights whenever the inputs change (rebuild,
## zone edits), and wholesale when it outgrows its cap so an ever-streaming
## world can't grow it without bound.
var _height_memo := {}
var _height_memo_warm := {}
const _HEIGHT_MEMO_CAP := 65536
const _HEIGHT_MEMO_HALF := 32768
var _zone_target_cache := {}
var _cp_scratch: Array[Vector3] = [
	Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
	Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
]


class _MeshBuf:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()


## Streaming hook implemented by hex_terrain.gd; no-op here (see _rebuild).
func _rebuild_resident_meshes() -> void:
	pass


func _on_noise_resource_changed() -> void:
	pass


func _on_gradient_resource_changed() -> void:
	pass


## Drop all memoized heights. MUST be called whenever anything cell_height
## reads changes: the zone list or any zone's properties/transform (hex_terrain.gd's
## zone-edit path), or the noise/params (the _rebuild paths).
func _invalidate_heights() -> void:
	_height_memo.clear()
	_height_memo_warm.clear()
	_zone_target_cache.clear()


## Ensure there is a noise resource: a default Perlin + fBM if unset.
func _ensure_noise() -> void:
	if noise == null:
		noise = FastNoiseLite.new()
		noise.noise_type = FastNoiseLite.TYPE_PERLIN
		noise.fractal_type = FastNoiseLite.FRACTAL_FBM
		noise.fractal_octaves = 5
		noise.frequency = 0.01
		noise.seed = 1337


# =====================================================================
# Elevation — pure function of (q, r) so chunk borders match.
# =====================================================================

## Map a noise value (~[-1, 1]) to a discrete level in [-levels/2, levels/2].
static func quantize_value(value: float, num_levels: int) -> int:
	var t := clampf(value, -0.999999, 0.999999)
	var r := float(num_levels) / 2.0
	return clampi(int(t * num_levels), int(-r), int(r))


func quantize(value: float) -> int:
	return quantize_value(value, levels)


## Discrete elevation level for ANY coordinate. This base implementation always
## recomputes; hex_terrain.gd overrides it to read the resident chunk's cache first
## (falling back here), preserving the seamless-border invariant either way.
func level_at(coord: Vector2i) -> int:
	return baked_level(coord)


## The level a freshly-built cell gets: quantized noise, overridden by any flatten
## zone covering the cell core. Chunk caches store this; level_at falls back to it.
func baked_level(coord: Vector2i) -> int:
	var w := axial_to_world(coord.x, coord.y)
	var nat := quantize(base_noise(w))
	if _zones.is_empty():
		return nat
	# Discrete levels can't blend; snap the whole core to the target's band.
	if _zone_blend(w) >= 0.5:
		return level_for_height(_zone_target_at(_blend_zone, w))
	return nat


## Continuous (un-quantized) elevation of a cell, in world Y. Same noise and
## scale as the discrete levels, but WITHOUT the integer rounding — this is what
## removes the terracing in smooth mode. Pure function of (q, r), so chunk
## borders still match. Flatten zones lerp it toward their target height.
func cell_height(coord: Vector2i) -> float:
	var cached = _height_memo.get(coord)
	if cached != null:
		return cached
	cached = _height_memo_warm.get(coord)
	if cached != null:
		if _height_memo.size() < _HEIGHT_MEMO_HALF:
			_height_memo[coord] = cached
		return cached
	var w := axial_to_world(coord.x, coord.y)
	var h := _noise_height_at(w)
	if not _zones.is_empty():
		var bw := _zone_blend(w)
		if bw > 0.0:
			h = lerpf(h, _zone_target_at(_blend_zone, w), bw)
	if _height_memo.size() >= _HEIGHT_MEMO_HALF:
		_height_memo_warm = _height_memo
		_height_memo = {}
	_height_memo[coord] = h
	return h


## Overridable raw terrain sample. Consumers can subclass HexTerrain and
## override this method to shape the shared height source without copying the
## mesh, collision, or surface-query paths.
func base_noise(w: Vector2) -> float:
	return noise.get_noise_2d(w.x, w.y)          # ~[-1, 1]


## Raw noise-driven continuous height at world (x, z) — the unflattened terrain.
func _noise_height_at(w: Vector2) -> float:
	var n := base_noise(w)
	var r := float(levels) / 2.0
	return clampf(n * float(levels), -r, r) * step_height


## Nearest discrete level to a continuous world-Y height (inverse of level*step).
static func level_for_height_value(h: float, num_levels: int, step: float) -> int:
	var r := float(num_levels) / 2.0
	return clampi(roundi(h / step), int(-r), int(r))


func level_for_height(h: float) -> int:
	return level_for_height_value(h, levels, step_height)


# =====================================================================
# Flatten zones — HexFlattenZone3D / HexRoadPath3D descendants that force the
# heightmap toward a target height so prefabs can sit on level ground. They
# inject into cell_height / baked_level above, so the flattening shows up in
# the mesh, the trimesh collision, AND the surface_height query for free (all
# route through those two). Registration + scoped rebakes live in hex_terrain.gd.
# =====================================================================

## Winner of the last _zone_blend call (null when no zone reached the point).
## Member-return rather than an allocated [zone, weight] pair: _zone_blend runs
## per cell on every height-memo miss, so the per-call Array showed up in bakes.
var _blend_zone = null


## The greatest blend weight of any zone at world point p (0 when none reach it),
## leaving the winning zone in _blend_zone. One pass so the winning weight — for
## roads a curve closest-point query — is never computed twice.
func _zone_blend(p: Vector2) -> float:
	_blend_zone = null
	var best_w := 0.0
	for z in _zones:
		var w: float = z.weight_at(p)
		if w > best_w:
			best_w = w
			_blend_zone = z
	return best_w


## Resolve a zone's effective target height: its `height`, or the natural terrain
## height at its center when `auto_height`, optionally snapped to a level.
func _zone_target(z) -> float:
	if z.auto_height and _zone_target_cache.has(z):
		return _zone_target_cache[z]
	var h: float = z.height
	if z.auto_height:
		var c: Vector2 = z.center_world()
		var cell := world_to_axial(c.x, c.y)
		h = _noise_height_at(axial_to_world(cell.x, cell.y))
	if z.snap_to_level:
		h = round(h / step_height) * step_height
	if z.auto_height:
		_zone_target_cache[z] = h
	return h


## Per-point variant: zones that grade along their length (HexRoadPath3D) expose
## target_height_at(p); area zones fall back to the single _zone_target height.
func _zone_target_at(z, w: Vector2) -> float:
	if z.has_method("target_height_at"):
		return z.target_height_at(w)
	return _zone_target(z)


## True when world point w is inside a flatten zone's flattened core (same
## weight >= 0.5 threshold baked_level uses to snap terrain flat).
func _is_flattened(w: Vector2) -> bool:
	if _zones.is_empty():
		return false
	return _zone_blend(w) >= 0.5


# =====================================================================
# Corner heights. One height function used everywhere — the mesh and the
# surface query BOTH route through corner_height so stepped/smoothed stay
# in lockstep. Never call smoothed_corner_height directly from those.
# =====================================================================

## Height (world Y) of corner k of the cell at coord.
func corner_height(coord: Vector2i, k: int) -> float:
	if smooth:
		return smoothed_corner_height(coord, k)
	return float(level_at(coord)) * step_height


## Smoothed height of corner k: the average CONTINUOUS height of the three hexes
## meeting at that corner. Averaging continuous (un-quantized) cell heights —
## rather than rounded levels — is what makes the surface smooth instead of
## terraced. The average is symmetric across a shared corner, so adjacent cells
## agree on its height and slopes join crack-free, including across chunk borders.
func smoothed_corner_height(coord: Vector2i, k: int) -> float:
	# Corner-neighbor index math per hex_lattice.gd's correspondence note.
	var na: Vector2i = DIRECTIONS[(6 - k) % 6]
	var nb: Vector2i = DIRECTIONS[(7 - k) % 6]
	return (cell_height(coord) + cell_height(coord + na) + cell_height(coord + nb)) / 3.0


## Scratch buffers for the batched corner-height helpers below, which return
## _hs_scratch directly. Reused so the bake loop allocates nothing per cell.
var _hs_scratch := PackedFloat32Array([0, 0, 0, 0, 0, 0])
var _nbr_scratch := PackedFloat32Array([0, 0, 0, 0, 0, 0])


## All six corner heights of the cell at coord, batched — this is the hottest
## loop in a bake. Returns a SHARED scratch buffer; copy the values out before
## the next call. Stepped mode is a single level lookup (every corner of a
## stepped cell sits at the cell's level); smooth mode fetches the 7 cell
## heights involved (center + 6 neighbors) once each, where six separate
## smoothed_corner_height calls would fetch them 18 times.
func _cell_corner_heights(coord: Vector2i) -> PackedFloat32Array:
	if not smooth:
		_hs_scratch.fill(float(level_at(coord)) * step_height)
		return _hs_scratch
	var h := cell_height(coord)
	for j in 6:
		_nbr_scratch[j] = cell_height(coord + DIRECTIONS[j])
	for k in 6:
		# Same neighbor indices as smoothed_corner_height (and same summation
		# order, so the two stay float-identical).
		_hs_scratch[k] = (h + _nbr_scratch[(6 - k) % 6] + _nbr_scratch[(7 - k) % 6]) / 3.0
	return _hs_scratch


## _cell_corner_heights at a macro stride: corner k of the macro-hex at p
## averages the continuous heights of the three macro-hexes meeting there
## (the batch form of _macro_corner_height). Same shared scratch buffer.
func _macro_corner_heights(p: Vector2i, L: Dictionary) -> PackedFloat32Array:
	var h := cell_height(p)
	for j in 6:
		_nbr_scratch[j] = cell_height(p + _apply_lattice(L, DIRECTIONS[j]))
	for k in 6:
		_hs_scratch[k] = (h + _nbr_scratch[(6 - k) % 6] + _nbr_scratch[(7 - k) % 6]) / 3.0
	return _hs_scratch


# =====================================================================
# Mesh build. Non-indexed, flat-shaded; vertices baked local to a chunk origin.
# Chunk nodes call bake_chunk_mesh; this layer owns the per-cell emission.
# =====================================================================

## Bake a chunk's geometry into a fresh ArrayMesh, local to `origin` (world XZ
## of the chunk center, for float precision far from the world center).
func bake_chunk_mesh(center: Vector2i, origin: Vector2, lod: int = 0) -> ArrayMesh:
	var buf := _MeshBuf.new()
	if lod <= 0:
		# Full-res path: per-cell top fan + (stepped) wall quads.
		var offs := corner_offsets(hex_size, 0.0)
		for coord in chunk_cells(center):
			_emit_cell(buf, coord, origin, offs)
	else:
		# Coarse path: one smooth macro-hex per stride-lattice point. Always
		# smooth (no walls) — point-sampling discrete bands at a coarse stride
		# aliases badly; the continuous height downsamples cleanly.
		var L := _lattice(lod)
		var geom := _macro_geom(lod)
		var offs := corner_offsets(geom.size, geom.theta)
		for p in _macro_cells(center, lod):
			_emit_macro_cell(buf, p, L, offs, origin)
	# Skirts only matter where LOD rings of different stride abut; skip them in
	# single-LOD mode so the original frontier look is untouched.
	if not lod_distances.is_empty():
		_emit_skirt(buf, center, lod, origin)
	var mesh := ArrayMesh.new()
	if not buf.verts.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = buf.verts
		arrays[Mesh.ARRAY_NORMAL] = buf.normals
		arrays[Mesh.ARRAY_COLOR] = buf.colors
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## Emit a hex top fan (center vertex = average of the six corners) and return
## the shared 6-element corner buffer — the shared core of _emit_cell and _emit_macro_cell.
## `hs` is consumed before returning, so passing the shared scratch is safe.
func _emit_top_fan(buf: _MeshBuf, cl: Vector2, offs: PackedVector2Array, hs: PackedFloat32Array, col: Color) -> Array[Vector3]:
	var center_h := 0.0
	for k in 6:
		center_h += hs[k]
		_cp_scratch[k] = Vector3(cl.x + offs[k].x, hs[k], cl.y + offs[k].y)
	center_h /= 6.0
	var center_v := Vector3(cl.x, center_h, cl.y)
	# Wind (center, k+1, k) so the face normal points up.
	for k in 6:
		_add_face(buf, col, center_v, _cp_scratch[(k + 1) % 6], _cp_scratch[k], Vector3.UP)
	return _cp_scratch


## Emit one cell's top fan + wall quads into `buf` (local to origin).
## `offs` is corner_offsets(hex_size, 0.0), hoisted to bake_chunk_mesh.
func _emit_cell(buf: _MeshBuf, coord: Vector2i, origin: Vector2, offs: PackedVector2Array) -> void:
	var cl := axial_to_world(coord.x, coord.y) - origin   # chunk-local XZ center
	var col := cell_color(coord)
	var cp := _emit_top_fan(buf, cl, offs, _cell_corner_heights(coord), col)

	# Wall quads close vertical steps between cells. Only stepped mode needs
	# them; smoothed mode is one continuous heightmap with no steps. Stepped
	# corners all sit at the cell's level, so one height per cell and one per
	# neighbor decide each wall.
	if smooth:
		return
	var own_h := cp[0].y
	for k in 6:
		var n_h := float(level_at(coord + edge_neighbor_dir(k))) * step_height
		if own_h <= n_h:
			continue
		var k1 := (k + 1) % 6
		var a_bot := Vector3(cp[k].x, n_h, cp[k].z)
		var b_bot := Vector3(cp[k1].x, n_h, cp[k1].z)
		# Outward = from cell center toward the shared edge midpoint.
		var mid := (offs[k] + offs[k1]) * 0.5
		var outward := Vector3(mid.x, 0.0, mid.y)
		_add_face(buf, col, cp[k], a_bot, cp[k1], outward)
		_add_face(buf, col, cp[k1], a_bot, b_bot, outward)


## Emit one macro-hex (a hex on the level-`lod` sublattice, centered at the real
## cell coord `p`) as a smooth top fan. Mirrors _emit_cell's smooth branch but at
## the coarse stride; `L`/`offs` are per-chunk invariants hoisted to bake_chunk_mesh.
func _emit_macro_cell(buf: _MeshBuf, p: Vector2i, L: Dictionary, offs: PackedVector2Array, origin: Vector2) -> void:
	var cl := axial_to_world(p.x, p.y) - origin
	var col := cell_color(p)
	_emit_top_fan(buf, cl, offs, _macro_corner_heights(p, L), col)


## Drop a vertical apron of depth `skirt_depth` along every edge on the chunk's
## outer border (an edge whose stride-neighbor macro-cell is in another chunk).
## Works for any lod: lod-0 uses real cells + corner_height, coarser lods use the
## macro stride + macro corner heights, so the apron always tracks the drawn top.
func _emit_skirt(buf: _MeshBuf, center: Vector2i, lod: int, origin: Vector2) -> void:
	if skirt_depth <= 0.0:
		return
	var L := _lattice(lod)
	var geom := _macro_geom(lod)
	var offs := corner_offsets(geom.size, geom.theta)   # lod 0 geom == plain hex
	var cells := _macro_cells(center, lod)
	var member := {}
	for p in cells:
		member[p] = true
	for p in cells:
		var border_mask := 0
		for k in 6:
			var noff := _apply_lattice(L, edge_neighbor_dir(k))
			if not member.has(p + noff):
				border_mask |= 1 << k
		if border_mask == 0:
			continue
		var hs := _cell_corner_heights(p) if lod <= 0 else _macro_corner_heights(p, L)
		var c := axial_to_world(p.x, p.y)
		var cl := c - origin
		var col := cell_color(p)
		for k in 6:
			if (border_mask & (1 << k)) == 0:
				continue
			var k1 := (k + 1) % 6
			var h_k := hs[k]
			var h_n := hs[k1]
			var a_top := Vector3(cl.x + offs[k].x, h_k, cl.y + offs[k].y)
			var b_top := Vector3(cl.x + offs[k1].x, h_n, cl.y + offs[k1].y)
			var a_bot := Vector3(a_top.x, h_k - skirt_depth, a_top.z)
			var b_bot := Vector3(b_top.x, h_n - skirt_depth, b_top.z)
			# Outward = cell center toward the shared edge midpoint (as the walls).
			var mid := (offs[k] + offs[k1]) * 0.5
			var outward := Vector3(mid.x, 0.0, mid.y)
			_add_face(buf, col, a_top, a_bot, b_top, outward)
			_add_face(buf, col, b_top, a_bot, b_bot, outward)


## World-Y of corner k of the (macro-)hex at p, routed to the matching height
## function for the lod so skirts line up with the baked top exactly.
func _hex_corner_height(p: Vector2i, k: int, lod: int, L: Dictionary) -> float:
	if lod <= 0:
		return corner_height(p, k)
	return _macro_corner_height(p, k, L)


## Scale + orientation of a macro-hex at stride level `lod`, derived from where the
## stride neighbor (1,0) lands in world: |w| is the macro center spacing (so the
## hex radius is |w|/sqrt(3)), atan2(w) its rotation. lod 0 => size hex_size, no
## rotation, matching corner_offsets(hex_size, 0.0).
func _macro_geom(lod: int) -> Dictionary:
	var L := _lattice(lod)
	var w := axial_to_world(L.la, L.lc)
	return {"size": w.length() / SQRT3, "theta": atan2(w.y, w.x)}


## Smoothed height of macro-corner k: average CONTINUOUS height of the three macro-
## hexes meeting there (this hex + the two stride-neighbors touching the corner).
## Symmetric across a shared macro-corner, so same-LOD chunks join crack-free, the
## coarse analog of smoothed_corner_height.
func _macro_corner_height(p: Vector2i, k: int, L: Dictionary) -> float:
	# Corner-neighbor index math per hex_lattice.gd's correspondence note.
	var na := _apply_lattice(L, DIRECTIONS[(6 - k) % 6])
	var nb := _apply_lattice(L, DIRECTIONS[(7 - k) % 6])
	return (cell_height(p) + cell_height(p + na) + cell_height(p + nb)) / 3.0


## Add one flat-shaded triangle to packed arrays, orienting it so its normal agrees with ref.
static func add_face_static(
	verts: PackedVector3Array,
	normals: PackedVector3Array,
	colors: PackedColorArray,
	col: Color,
	v0: Vector3,
	v1: Vector3,
	v2: Vector3,
	ref: Vector3
) -> void:
	var nrm := (v1 - v0).cross(v2 - v0)
	if nrm.dot(ref) < 0.0:
		var tmp := v1
		v1 = v2
		v2 = tmp
		nrm = -nrm
	# Godot treats CLOCKWISE winding as the front face, opposite the standard CCW
	# the cross product assumes — emit reversed (v0, v2, v1) so the lit side is visible.
	var unit_nrm := nrm.normalized()
	verts.push_back(v0)
	verts.push_back(v2)
	verts.push_back(v1)
	normals.push_back(unit_nrm)
	normals.push_back(unit_nrm)
	normals.push_back(unit_nrm)
	colors.push_back(col)
	colors.push_back(col)
	colors.push_back(col)


## Add one flat-shaded triangle to `buf`, orienting it so its normal agrees with ref.
func _add_face(buf: _MeshBuf, col: Color, v0: Vector3, v1: Vector3, v2: Vector3, ref: Vector3) -> void:
	add_face_static(buf.verts, buf.normals, buf.colors, col, v0, v1, v2, ref)


## Overridable per-cell color seam. The default preserves the elevation ramp;
## bounded-world consumers can supply biome palettes without copying emission.
func cell_color(coord: Vector2i) -> Color:
	return _color_for_level(level_at(coord))


## Color (vertex-color multiplier) for a cell's elevation level. Samples
## color_gradient at the level's normalized position [0, 1]; falls back to the
## built-in dark-green -> green -> tan ramp when no gradient is assigned.
static func color_for_level_value(level: int, num_levels: int, gradient: Gradient) -> Color:
	var r := float(num_levels) / 2.0
	var t := clampf((float(level) + r) / (2.0 * r), 0.0, 1.0) if r > 0.0 else 0.0
	if gradient != null:
		return gradient.sample(t)
	var low := Color(0.05, 0.20, 0.05)
	var mid := Color(0.22, 0.50, 0.16)
	var high := Color(0.78, 0.70, 0.50)
	if t < 0.5:
		return low.lerp(mid, t * 2.0)
	return mid.lerp(high, (t - 0.5) * 2.0)


func _color_for_level(level: int) -> Color:
	return color_for_level_value(level, levels, color_gradient)


## Normalize a discrete level to [0, 1] across the full elevation range
## [-levels/2, levels/2], so gradient position 0 is the lowest land and 1 the
## highest, regardless of `levels`.
func _level_t(level: int) -> float:
	var r := float(levels) / 2.0
	if r <= 0.0:
		return 0.0
	return clampf((float(level) + r) / (2.0 * r), 0.0, 1.0)


## Lazily create the one shared chunk material, then (re)apply its settings.
func get_material() -> StandardMaterial3D:
	if _material == null:
		_material = StandardMaterial3D.new()
		_refresh_material()
	return _material


## Apply texture + triplanar tiling to the shared material. Vertex colors always
## multiply the albedo (the gradient); the optional texture is world-triplanar so
## it tiles by global position and stays seamless across chunks.
func _refresh_material() -> void:
	if _material == null:
		return
	_material.vertex_color_use_as_albedo = true
	_material.albedo_texture = ground_texture
	var has_tex := ground_texture != null
	_material.uv1_triplanar = has_tex
	_material.uv1_world_triplanar = has_tex
	_material.uv1_scale = Vector3(texture_scale, texture_scale, texture_scale)


# =====================================================================
# Surface query — the hook for runtime prop placement. Pure (level_at-based),
# so it answers for any world point even if its chunk is not resident.
# =====================================================================

## Height of the surface at world (x, z), reproducing the drawn mesh exactly
## (routes through the same corner heights, so it matches in both modes).
func surface_height(x: float, z: float) -> float:
	var coord := world_to_axial(x, z)
	# Stepped mode draws every cell as a flat top at its level (steps are closed
	# by vertical walls), so the surface height is the cell's height outright.
	if not smooth:
		return float(level_at(coord)) * step_height
	var c := axial_to_world(coord.x, coord.y)   # cell center (x, z)
	var offs := corner_offsets(hex_size, 0.0)

	var hs := _cell_corner_heights(coord)
	var center_h := 0.0
	for k in 6:
		center_h += hs[k]
	center_h /= 6.0

	# Fan sector: triangle k spans corners k..k+1 (corner k at 60k-30 degrees).
	var deg := rad_to_deg(atan2(z - c.y, x - c.x))
	var sector := int(floor((deg + 30.0) / 60.0))
	sector = ((sector % 6) + 6) % 6
	var k1 := (sector + 1) % 6

	# Barycentric weights of (x, z) in triangle [center, corner k, corner k+1].
	var v0 := offs[sector]
	var v1 := offs[k1]
	var v2 := Vector2(x, z) - c
	var d00 := v0.dot(v0)
	var d01 := v0.dot(v1)
	var d11 := v1.dot(v1)
	var d20 := v2.dot(v0)
	var d21 := v2.dot(v1)
	var denom := d00 * d11 - d01 * d01
	if absf(denom) < 1e-9:
		return center_h
	var w1 := (d11 * d20 - d01 * d21) / denom
	var w2 := (d00 * d21 - d01 * d20) / denom
	var w0 := 1.0 - w1 - w2
	return w0 * center_h + w1 * hs[sector] + w2 * hs[k1]


## Ensures the terrain noise resource is initialized (creating the default Perlin fBM if unset).
func ensure_noise() -> void:
	_ensure_noise()


## Returns the natural (unflattened) noise elevation at world `(x, z)`.
func sample_base_height(world_xz: Vector2) -> float:
	_ensure_noise()
	return _noise_height_at(world_xz)


## Maps discrete elevation level `level` into normalized `[0, 1]` gradient space.
func level_fraction(level: int) -> float:
	return _level_t(level)


## Returns true if world `(x, z)` lies inside a flatten zone or roadbed core.
func is_point_flattened(world_xz: Vector2) -> bool:
	return _is_flattened(world_xz)
