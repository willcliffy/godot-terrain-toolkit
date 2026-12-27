@tool
extends "hex_lattice.gd"

const BiomeProfileScript := preload("hex_biome_profile.gd")
const LodClipShader := preload("hex_lod_clip.gdshader")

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
		_terrain_lut_dirty = true
		if is_inside_tree():
			_rebuild_resident_meshes()
## Optional reusable biome & terrain-styling resource controlling noise shaping
## (ridge blending & radial frontier fade), palette overrides, regional tinting,
## and water/shoreline coloring across sync and async paths.
@export var biome_profile: HexBiomeProfile:
	set(value):
		if value == biome_profile:
			return
		if biome_profile != null and biome_profile.changed.is_connected(_on_biome_profile_changed):
			biome_profile.changed.disconnect(_on_biome_profile_changed)
		biome_profile = value
		if biome_profile != null and not biome_profile.changed.is_connected(_on_biome_profile_changed):
			biome_profile.changed.connect(_on_biome_profile_changed)
		_invalidate_heights()
		if is_inside_tree():
			_rebuild()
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

## One StandardMaterial3D shared by LOD 0 (and textured / single-LOD) chunk meshes.
var _material: StandardMaterial3D

## Per-LOD ShaderMaterials using hex_lod_clip.gdshader for untextured coarse LODs (lod >= 1).
var _lod_materials: Dictionary = {} # int (lod) -> ShaderMaterial

## Precomputed LUT for `color_gradient` so sync and async color sampling stay identical.
var _terrain_lut: PackedColorArray = PackedColorArray()
var _terrain_lut_dirty: bool = true

## Lazily-refreshed spatial index over `_zones` (coarse XZ grid + per-zone AABBs).
const _ZONE_GRID_CELL := 32.0
var _zone_index_dirty: bool = true
var _zone_entries: Array = [] # Array of {"zone": Node, "aabb": Rect2, "clear_foliage": bool}
var _zone_grid: Dictionary = {} # Vector2i -> Array[int] (indices into _zone_entries)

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
	_terrain_lut_dirty = true


func _on_biome_profile_changed() -> void:
	_invalidate_heights()


## Drop all memoized heights. MUST be called whenever anything cell_height
## reads changes: the zone list or any zone's properties/transform (hex_terrain.gd's
## zone-edit path), or the noise/params (the _rebuild paths).
func _invalidate_heights() -> void:
	_height_memo.clear()
	_height_memo_warm.clear()
	_zone_target_cache.clear()
	_zone_index_dirty = true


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
	# Discrete levels can't blend; snap the whole core to the blended target's band.
	if _zone_blend(w) >= 0.5:
		return level_for_height(_blend_target)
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
			h = lerpf(h, _blend_target, bw)
	if _height_memo.size() >= _HEIGHT_MEMO_HALF:
		_height_memo_warm = _height_memo
		_height_memo = {}
	_height_memo[coord] = h
	return h


## Evaluates both discrete level and continuous height for `coord` in one noise + zone pass.
func _eval_cell_level_and_height(coord: Vector2i) -> Vector2:
	var w := axial_to_world(coord.x, coord.y)
	var n := base_noise(w)
	var nat_level := quantize(n)
	var r := float(levels) / 2.0
	var h := clampf(n * float(levels), -r, r) * step_height
	var lvl := nat_level
	if not _zones.is_empty():
		var bw := _zone_blend(w)
		if bw > 0.0:
			h = lerpf(h, _blend_target, bw)
			if bw >= 0.5:
				lvl = level_for_height(_blend_target)
	if _height_memo.size() >= _HEIGHT_MEMO_HALF:
		_height_memo_warm = _height_memo
		_height_memo = {}
	_height_memo[coord] = h
	return Vector2(float(lvl), h)


## Overridable raw terrain sample. Consumers can subclass HexTerrain and
## override this method to shape the shared height source without copying the
## mesh, collision, or surface-query paths.
func base_noise(w: Vector2) -> float:
	var raw := noise.get_noise_2d(w.x, w.y)          # ~[-1, 1]
	if biome_profile != null:
		return biome_profile.shape_noise(raw, w)
	return raw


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

## Continuous blended target height from the last `_zone_blend` call.
## Member-return avoids per-call Array allocations in the hot height loop.
var _blend_target: float = 0.0


func _invalidate_zone_index() -> void:
	_zone_index_dirty = true


func _ensure_zone_index() -> void:
	if not _zone_index_dirty:
		return
	_zone_index_dirty = false
	_zone_entries.clear()
	_zone_grid.clear()
	for z in _zones:
		if not is_instance_valid(z) or not z.is_inside_tree():
			continue
		var aabb: Rect2
		if z.has_method("influence_aabb"):
			aabb = z.influence_aabb()
		else:
			var c: Vector2 = z.center_world()
			var r: float = z.influence_radius()
			aabb = Rect2(c.x - r, c.y - r, r * 2.0, r * 2.0)
		var clears := true
		if "clear_foliage" in z:
			clears = bool(z.clear_foliage)
		var idx := _zone_entries.size()
		_zone_entries.append({
			"zone": z,
			"aabb": aabb,
			"clear_foliage": clears,
		})
		var min_cx := floori(aabb.position.x / _ZONE_GRID_CELL)
		var max_cx := floori((aabb.position.x + aabb.size.x) / _ZONE_GRID_CELL)
		var min_cz := floori(aabb.position.y / _ZONE_GRID_CELL)
		var max_cz := floori((aabb.position.y + aabb.size.y) / _ZONE_GRID_CELL)
		for cx in range(min_cx, max_cx + 1):
			for cz in range(min_cz, max_cz + 1):
				var key := Vector2i(cx, cz)
				if not _zone_grid.has(key):
					_zone_grid[key] = [idx]
				else:
					(_zone_grid[key] as Array).append(idx)


## Smooth multi-zone blend at world point `p`: returns the maximum weight across
## overlapping zones (0 when none reach `p`) and writes the smooth quadratic-weighted
## average target height into `_blend_target`. Uses the coarse XZ spatial index +
## AABB early-out to avoid O(zones) scans per vertex/cell.
func _zone_blend(p: Vector2) -> float:
	_blend_target = 0.0
	if _zones.is_empty():
		return 0.0
	_ensure_zone_index()
	var cell_key := Vector2i(floori(p.x / _ZONE_GRID_CELL), floori(p.y / _ZONE_GRID_CELL))
	var candidates = _zone_grid.get(cell_key)
	if candidates == null:
		return 0.0
	var best_w := 0.0
	var weight_sum := 0.0
	var target_sum := 0.0
	for idx: int in candidates:
		var entry: Dictionary = _zone_entries[idx]
		var aabb: Rect2 = entry["aabb"]
		if not aabb.has_point(p):
			continue
		var z = entry["zone"]
		var w: float = z.weight_at(p)
		if w <= 0.0:
			continue
		if w > best_w:
			best_w = w
		var qw := w * w
		weight_sum += qw
		target_sum += qw * _zone_target_at(z, p)
	if weight_sum > 0.0:
		_blend_target = target_sum / weight_sum
	return best_w


## Resolve a zone's effective target height: its `height`, or the natural terrain
## height at its center when `auto_height`, optionally clamped and snapped to a level.
func _zone_target(z) -> float:
	if z.auto_height and _zone_target_cache.has(z):
		return _zone_target_cache[z]
	var h: float = z.height
	if z.auto_height:
		var c: Vector2 = z.center_world()
		var cell := world_to_axial(c.x, c.y)
		h = _noise_height_at(axial_to_world(cell.x, cell.y))
	if z.has_method("resolve_target_height"):
		h = z.resolve_target_height(h, step_height)
	elif z.snap_to_level:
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


## True when world point w is inside any flatten/road zone's flattened core.
func _is_flattened(w: Vector2) -> bool:
	if _zones.is_empty():
		return false
	return _zone_blend(w) >= 0.5


## True when world point w is inside a foliage-clearing flatten zone or roadbed core.
func _is_foliage_cleared(w: Vector2) -> bool:
	if _zones.is_empty():
		return false
	_ensure_zone_index()
	var cell_key := Vector2i(floori(w.x / _ZONE_GRID_CELL), floori(w.y / _ZONE_GRID_CELL))
	var candidates = _zone_grid.get(cell_key)
	if candidates == null:
		return false
	for idx: int in candidates:
		var entry: Dictionary = _zone_entries[idx]
		if not bool(entry["clear_foliage"]):
			continue
		var aabb: Rect2 = entry["aabb"]
		if not aabb.has_point(w):
			continue
		if float(entry["zone"].weight_at(w)) >= 0.5:
			return true
	return false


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
	var n0 := cell_height(Vector2i(coord.x + 1, coord.y))
	var n1 := cell_height(Vector2i(coord.x + 1, coord.y - 1))
	var n2 := cell_height(Vector2i(coord.x, coord.y - 1))
	var n3 := cell_height(Vector2i(coord.x - 1, coord.y))
	var n4 := cell_height(Vector2i(coord.x - 1, coord.y + 1))
	var n5 := cell_height(Vector2i(coord.x, coord.y + 1))
	var inv3 := 1.0 / 3.0
	_hs_scratch[0] = (h + n0 + n1) * inv3
	_hs_scratch[1] = (h + n5 + n0) * inv3
	_hs_scratch[2] = (h + n4 + n5) * inv3
	_hs_scratch[3] = (h + n3 + n4) * inv3
	_hs_scratch[4] = (h + n2 + n3) * inv3
	_hs_scratch[5] = (h + n1 + n2) * inv3
	return _hs_scratch


## _cell_corner_heights at a macro stride: corner k of the macro-hex at p
## averages the continuous heights of the three macro-hexes meeting there
## (the batch form of _macro_corner_height). Same shared scratch buffer.
func _macro_corner_heights(p: Vector2i, L: Dictionary) -> PackedFloat32Array:
	var h := cell_height(p)
	var la: int = L.la
	var lb: int = L.lb
	var lc: int = L.lc
	var ld: int = L.ld
	var n0 := cell_height(Vector2i(p.x + la, p.y + lc))
	var n1 := cell_height(Vector2i(p.x + la - lb, p.y + lc - ld))
	var n2 := cell_height(Vector2i(p.x - lb, p.y - ld))
	var n3 := cell_height(Vector2i(p.x - la, p.y - lc))
	var n4 := cell_height(Vector2i(p.x - la + lb, p.y - lc + ld))
	var n5 := cell_height(Vector2i(p.x + lb, p.y + ld))
	var inv3 := 1.0 / 3.0
	_hs_scratch[0] = (h + n0 + n1) * inv3
	_hs_scratch[1] = (h + n5 + n0) * inv3
	_hs_scratch[2] = (h + n4 + n5) * inv3
	_hs_scratch[3] = (h + n3 + n4) * inv3
	_hs_scratch[4] = (h + n2 + n3) * inv3
	_hs_scratch[5] = (h + n1 + n2) * inv3
	return _hs_scratch


# =====================================================================
# Mesh build. Non-indexed, flat-shaded; vertices baked local to a chunk origin.
# Chunk nodes call bake_chunk_mesh; this layer owns the per-cell emission.
# =====================================================================

## Bake a chunk's geometry into a fresh ArrayMesh, local to `origin` (world XZ
## of the chunk center, for float precision far from the world center).
func bake_chunk_mesh(center: Vector2i, origin: Vector2, lod: int = 0) -> ArrayMesh:
	return bake_chunk_geometry(center, origin, lod)["mesh"]


## Bake a chunk's geometry and return `{"mesh": ArrayMesh, "playable_vert_count": int}`.
## `playable_vert_count` marks where top/wall vertices end before downward border skirts,
## allowing collision builders to exclude skirt triangles cleanly.
func bake_chunk_geometry(center: Vector2i, origin: Vector2, lod: int = 0) -> Dictionary:
	var buf := _MeshBuf.new()
	var has_skirt := not lod_distances.is_empty() and skirt_depth > 0.0
	var bstamp: Dictionary = _border_stamp(chunk_level) if has_skirt else {}
	var skirt_vcount: int = int(bstamp.get("edge_count", 0)) * 6 if has_skirt else 0
	var playable_vert_count := 0
	var skirt_cells: Array[Vector2i] = []
	var skirt_offs := PackedVector2Array()
	var skirt_L: Dictionary = {}

	if lod <= 0:
		# Full-res path: pre-allocate top-fan (+ skirt when smooth) buffers and emit indexed triangles.
		var offs := corner_offsets(hex_size, 0.0)
		var cells := chunk_cells(center)
		var top_vcount := cells.size() * 18
		var pre_total := top_vcount + (skirt_vcount if smooth else 0)
		buf.verts.resize(pre_total)
		buf.normals.resize(pre_total)
		buf.colors.resize(pre_total)
		var vi := 0
		for coord in cells:
			var cl := axial_to_world(coord.x, coord.y) - origin
			var col := cell_color(coord)
			vi = _emit_top_fan_indexed(buf, vi, cl, offs, _cell_corner_heights(coord), col)
		if not smooth:
			for coord in cells:
				var cl := axial_to_world(coord.x, coord.y) - origin
				var col := cell_color(coord)
				var own_h := float(level_at(coord)) * step_height
				for k in 6:
					var n_h := float(level_at(coord + edge_neighbor_dir(k))) * step_height
					if own_h <= n_h:
						continue
					var k1 := (k + 1) % 6
					var a_top := Vector3(cl.x + offs[k].x, own_h, cl.y + offs[k].y)
					var b_top := Vector3(cl.x + offs[k1].x, own_h, cl.y + offs[k1].y)
					var a_bot := Vector3(a_top.x, n_h, a_top.z)
					var b_bot := Vector3(b_top.x, n_h, b_top.z)
					var mid := (offs[k] + offs[k1]) * 0.5
					var outward := Vector3(mid.x, 0.0, mid.y)
					_add_face(buf, col, a_top, a_bot, b_top, outward)
					_add_face(buf, col, b_top, a_bot, b_bot, outward)
			playable_vert_count = buf.verts.size()
			if has_skirt:
				buf.verts.resize(playable_vert_count + skirt_vcount)
				buf.normals.resize(playable_vert_count + skirt_vcount)
				buf.colors.resize(playable_vert_count + skirt_vcount)
		else:
			playable_vert_count = top_vcount
		skirt_cells = cells
		skirt_offs = offs
	else:
		# Coarse path: one smooth macro-hex per stride-lattice point.
		var L := _lattice(lod)
		var geom := _macro_geom(lod)
		var offs := corner_offsets(geom.size, geom.theta)
		var mcells := _macro_cells(center, lod)
		var top_vcount := mcells.size() * 18
		buf.verts.resize(top_vcount + skirt_vcount)
		buf.normals.resize(top_vcount + skirt_vcount)
		buf.colors.resize(top_vcount + skirt_vcount)
		var vi := 0
		for p in mcells:
			var cl := axial_to_world(p.x, p.y) - origin
			var col := cell_color(p)
			vi = _emit_top_fan_indexed(buf, vi, cl, offs, _macro_corner_heights(p, L), col)
		playable_vert_count = top_vcount
		skirt_cells = mcells
		skirt_offs = offs
		skirt_L = L

	if has_skirt and skirt_vcount > 0:
		_emit_skirt_indexed(buf, playable_vert_count, skirt_cells, bstamp, skirt_offs, lod, skirt_L, origin)

	var mesh := ArrayMesh.new()
	if not buf.verts.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = buf.verts
		arrays[Mesh.ARRAY_NORMAL] = buf.normals
		arrays[Mesh.ARRAY_COLOR] = buf.colors
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return {
		"mesh": mesh,
		"playable_vert_count": playable_vert_count,
	}


func _emit_skirt_indexed(
	buf: _MeshBuf,
	vi: int,
	cells: Array[Vector2i],
	bstamp: Dictionary,
	offs: PackedVector2Array,
	lod: int,
	L: Dictionary,
	origin: Vector2
) -> int:
	var b_indices: PackedInt32Array = bstamp["indices"]
	var b_masks: PackedByteArray = bstamp["masks"]
	var sdepth := skirt_depth
	var verts := buf.verts
	var normals := buf.normals
	var colors := buf.colors
	for bi in b_indices.size():
		var p := cells[b_indices[bi]]
		var border_mask := int(b_masks[bi])
		var hs := _cell_corner_heights(p) if lod <= 0 else _macro_corner_heights(p, L)
		var cl := axial_to_world(p.x, p.y) - origin
		var col := cell_color(p)
		for k in 6:
			if (border_mask & (1 << k)) == 0:
				continue
			var k1 := (k + 1) % 6
			var h_k := hs[k]
			var h_n := hs[k1]
			var ok := offs[k]
			var ok1 := offs[k1]
			var a_top := Vector3(cl.x + ok.x, h_k, cl.y + ok.y)
			var b_top := Vector3(cl.x + ok1.x, h_n, cl.y + ok1.y)
			var a_bot := Vector3(a_top.x, h_k - sdepth, a_top.z)
			var b_bot := Vector3(b_top.x, h_n - sdepth, b_top.z)
			var mid_x := ok.x + ok1.x
			var mid_z := ok.y + ok1.y
			var nrm := (a_bot - a_top).cross(b_top - a_top)
			if nrm.x * mid_x + nrm.z * mid_z < 0.0:
				var u := (-nrm).normalized()
				verts[vi] = a_top; verts[vi + 1] = a_bot; verts[vi + 2] = b_top
				verts[vi + 3] = b_top; verts[vi + 4] = a_bot; verts[vi + 5] = b_bot
				normals[vi] = u; normals[vi + 1] = u; normals[vi + 2] = u
				normals[vi + 3] = u; normals[vi + 4] = u; normals[vi + 5] = u
			else:
				var u := nrm.normalized()
				verts[vi] = a_top; verts[vi + 1] = b_top; verts[vi + 2] = a_bot
				verts[vi + 3] = b_top; verts[vi + 4] = b_bot; verts[vi + 5] = a_bot
				normals[vi] = u; normals[vi + 1] = u; normals[vi + 2] = u
				normals[vi + 3] = u; normals[vi + 4] = u; normals[vi + 5] = u
			colors[vi] = col; colors[vi + 1] = col; colors[vi + 2] = col
			colors[vi + 3] = col; colors[vi + 4] = col; colors[vi + 5] = col
			vi += 6
	return vi


func _emit_top_fan_indexed(
	buf: _MeshBuf,
	vi: int,
	cl: Vector2,
	offs: PackedVector2Array,
	hs: PackedFloat32Array,
	col: Color
) -> int:
	var h0 := hs[0]
	var h1 := hs[1]
	var h2 := hs[2]
	var h3 := hs[3]
	var h4 := hs[4]
	var h5 := hs[5]
	var center_h := (h0 + h1 + h2 + h3 + h4 + h5) * (1.0 / 6.0)
	var cx := cl.x
	var cz := cl.y
	var center_v := Vector3(cx, center_h, cz)
	_cp_scratch[0] = Vector3(cx + offs[0].x, h0, cz + offs[0].y)
	_cp_scratch[1] = Vector3(cx + offs[1].x, h1, cz + offs[1].y)
	_cp_scratch[2] = Vector3(cx + offs[2].x, h2, cz + offs[2].y)
	_cp_scratch[3] = Vector3(cx + offs[3].x, h3, cz + offs[3].y)
	_cp_scratch[4] = Vector3(cx + offs[4].x, h4, cz + offs[4].y)
	_cp_scratch[5] = Vector3(cx + offs[5].x, h5, cz + offs[5].y)
	for k in 6:
		var va := _cp_scratch[k]
		var vb := _cp_scratch[(k + 1) % 6]
		var nrm := (vb - center_v).cross(va - center_v).normalized()
		buf.verts[vi] = center_v
		buf.verts[vi + 1] = va
		buf.verts[vi + 2] = vb
		buf.normals[vi] = nrm
		buf.normals[vi + 1] = nrm
		buf.normals[vi + 2] = nrm
		buf.colors[vi] = col
		buf.colors[vi + 1] = col
		buf.colors[vi + 2] = col
		vi += 3
	return vi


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


## Overridable per-cell color seam. The default preserves the elevation ramp
## (and applies `biome_profile` palette, regional tint, and water/shoreline
## coloring when attached); bounded-world consumers can still override it.
func cell_color(coord: Vector2i) -> Color:
	var lvl := level_at(coord)
	var t := _level_t(lvl)
	var terrain_lut := _get_terrain_gradient_lut()
	if biome_profile != null:
		var h := cell_height(coord) if smooth else float(lvl) * step_height
		var w := axial_to_world(coord.x, coord.y)
		return biome_profile.evaluate_color(t, h, w, terrain_lut)
	if not terrain_lut.is_empty():
		return BiomeProfileScript.sample_lut(terrain_lut, t)
	return BiomeProfileScript.default_elevation_color(t)


func _get_terrain_gradient_lut() -> PackedColorArray:
	if _terrain_lut_dirty:
		_terrain_lut = BiomeProfileScript.build_gradient_lut(color_gradient)
		_terrain_lut_dirty = false
	return _terrain_lut


## Color (vertex-color multiplier) for a cell's elevation level. Samples
## color_gradient at the level's normalized position [0, 1]; falls back to the
## built-in dark-green -> green -> tan ramp when no gradient is assigned.
static func color_for_level_value(level: int, num_levels: int, gradient: Gradient) -> Color:
	var r := float(num_levels) / 2.0
	var t := clampf((float(level) + r) / (2.0 * r), 0.0, 1.0) if r > 0.0 else 0.0
	if gradient != null:
		return gradient.sample(t)
	return BiomeProfileScript.default_elevation_color(t)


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


## Returns the appropriate material for a chunk at `lod`:
## - LOD 0, textured ground mode, or single-LOD mode use the standard material.
## - Untextured multi-LOD coarse chunks (`lod >= 1`) use the per-LOD inner-clip
##   shader material so coarse rings never poke through finer nearby chunks.
func get_material_for_lod(lod: int) -> Material:
	if lod <= 0 or ground_texture != null or lod_distances.is_empty():
		return get_material()
	var sm: ShaderMaterial = _lod_materials.get(lod)
	if sm == null:
		sm = ShaderMaterial.new()
		sm.shader = LodClipShader
		var base := get_material()
		sm.set_shader_parameter("roughness_val", base.roughness)
		sm.set_shader_parameter("metallic_val", base.metallic)
		sm.set_shader_parameter("inner_clip_radius", 0.0)
		sm.set_shader_parameter("viewer_xz", Vector2.ZERO)
		_lod_materials[lod] = sm
	return sm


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
	for sm: ShaderMaterial in _lod_materials.values():
		if sm != null:
			sm.set_shader_parameter("roughness_val", _material.roughness)
			sm.set_shader_parameter("metallic_val", _material.metallic)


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
	var offs := _plain_offsets if not _plain_offsets.is_empty() else corner_offsets(hex_size, 0.0)

	var hs := _cell_corner_heights(coord)
	var center_h := (hs[0] + hs[1] + hs[2] + hs[3] + hs[4] + hs[5]) * (1.0 / 6.0)

	# Fan sector: triangle k spans corners k..k+1 (corner k at 60k-30 degrees).
	var dx := x - c.x
	var dz := z - c.y
	var t_s := dx * INV_SQRT3
	var sector: int
	if dx >= 0.0:
		if dz < -t_s:
			sector = 5
		elif dz < t_s:
			sector = 0
		else:
			sector = 1 if dx > 0.0 else (2 if dz > 0.0 else 0)
	elif dz < t_s:
		sector = 4
	elif dz < -t_s:
		sector = 3
	else:
		sector = 2
	var k1 := (sector + 1) % 6

	# Equilateral sector: d00 = d11 = R^2, d01 = 0.5 * R^2, denom = 0.75 * R^4.
	var v0 := offs[sector]
	var v1 := offs[k1]
	var d20 := dx * v0.x + dz * v0.y
	var d21 := dx * v1.x + dz * v1.y
	var inv_r2 := _inv_075_r2
	var w1 := (d20 - 0.5 * d21) * inv_r2
	var w2 := (d21 - 0.5 * d20) * inv_r2
	return (1.0 - w1 - w2) * center_h + w1 * hs[sector] + w2 * hs[k1]


## Local upward-pointing unit surface normal at world (x, z), matching the
## drawn mesh triangle in smooth mode and returning Vector3.UP in stepped mode.
func surface_normal(x: float, z: float) -> Vector3:
	if not smooth:
		return Vector3.UP
	var coord := world_to_axial(x, z)
	var c := axial_to_world(coord.x, coord.y)
	var offs := _plain_offsets if not _plain_offsets.is_empty() else corner_offsets(hex_size, 0.0)
	var hs := _cell_corner_heights(coord)
	var center_h := (hs[0] + hs[1] + hs[2] + hs[3] + hs[4] + hs[5]) * (1.0 / 6.0)
	var dx := x - c.x
	var dz := z - c.y
	var t_s := dx * INV_SQRT3
	var sector: int
	if dx >= 0.0:
		if dz < -t_s:
			sector = 5
		elif dz < t_s:
			sector = 0
		else:
			sector = 1 if dx > 0.0 else (2 if dz > 0.0 else 0)
	elif dz < t_s:
		sector = 4
	elif dz < -t_s:
		sector = 3
	else:
		sector = 2
	var k1 := (sector + 1) % 6
	var o1 := offs[k1]
	var o2 := offs[sector]
	var nrm := Vector3(o1.x, hs[k1] - center_h, o1.y).cross(Vector3(o2.x, hs[sector] - center_h, o2.y))
	if nrm.length_squared() < 1e-12:
		return Vector3.UP
	if nrm.y < 0.0:
		nrm = -nrm
	return nrm.normalized()


## Evaluates both `surface_height(x, z)` and `surface_normal(x, z)` in one lookup.
## Returns Vector4(normal.x, normal.y, normal.z, height_y).
func _surface_normal_and_height(x: float, z: float) -> Vector4:
	var coord := world_to_axial(x, z)
	if not smooth:
		return Vector4(0.0, 1.0, 0.0, float(level_at(coord)) * step_height)
	var c := axial_to_world(coord.x, coord.y)
	var offs := _plain_offsets if not _plain_offsets.is_empty() else corner_offsets(hex_size, 0.0)
	var hs := _cell_corner_heights(coord)
	var center_h := (hs[0] + hs[1] + hs[2] + hs[3] + hs[4] + hs[5]) * (1.0 / 6.0)
	var dx := x - c.x
	var dz := z - c.y
	var t_s := dx * INV_SQRT3
	var sector: int
	if dx >= 0.0:
		if dz < -t_s:
			sector = 5
		elif dz < t_s:
			sector = 0
		else:
			sector = 1 if dx > 0.0 else (2 if dz > 0.0 else 0)
	elif dz < t_s:
		sector = 4
	elif dz < -t_s:
		sector = 3
	else:
		sector = 2
	var k1 := (sector + 1) % 6
	var o2 := offs[sector]
	var o1 := offs[k1]
	var d20 := dx * o2.x + dz * o2.y
	var d21 := dx * o1.x + dz * o1.y
	var inv_r2 := _inv_075_r2
	var w1 := (d20 - 0.5 * d21) * inv_r2
	var w2 := (d21 - 0.5 * d20) * inv_r2
	var h := (1.0 - w1 - w2) * center_h + w1 * hs[sector] + w2 * hs[k1]
	var nrm := Vector3(o1.x, hs[k1] - center_h, o1.y).cross(Vector3(o2.x, hs[sector] - center_h, o2.y))
	if nrm.length_squared() < 1e-12:
		nrm = Vector3.UP
	else:
		if nrm.y < 0.0:
			nrm = -nrm
		nrm = nrm.normalized()
	return Vector4(nrm.x, nrm.y, nrm.z, h)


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
