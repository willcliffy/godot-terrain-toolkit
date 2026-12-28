@tool
extends Node3D

## Hex-grid math + GBT sublattice partition — layer 1 of HexTerrain.
##
## HexTerrain is one node split across an inheritance chain, one concern per
## file (each layer only calls downward or into virtual hooks):
##   hex_lattice.gd  (this file) — pointy-top hex math and the GBT
##       (Generalized Balanced Ternary) sublattice partition: a chunk is the
##       ~7^chunk_level cells nearest a coarse-lattice point. See HEX_TERRAIN_PLAN.md.
##   hex_geometry.gd — elevation, flatten-zone blending, corner heights,
##       mesh baking, colors/material, and the surface-height query.
##   hex_terrain.gd  — the scene node (HexTerrain): streaming, chunk lifecycle,
##       LRU cache, zone/tree registration, tree placement, and debug aids.
##
## Everything in this layer is pure math over cell coordinates: no chunks, no
## noise, no child nodes.

## Center-to-corner hex size, world units.
@export var hex_size := 2.0:
	set(value):
		value = maxf(value, 0.05)
		if is_equal_approx(value, hex_size):
			return
		hex_size = value
		_inv_hex_size = 1.0 / hex_size
		_inv_075_r2 = 1.0 / (hex_size * hex_size * 0.75)
		_corner_offsets_cache.clear()
		_plain_offsets = PackedVector2Array()
		if is_inside_tree():
			_rebuild()

## GBT sublattice level: a chunk is the ~7^chunk_level cells nearest a coarse
## lattice point (1 -> 7-cell, 2 -> 49-cell, 3 -> 343-cell, ...). Higher = fewer,
## larger chunks (heavier per-build mesh + collision; consider lowering
## max_chunk_builds_per_frame). Changing it recomputes the partition and rebuilds.
@export var chunk_level := 2:
	set(value):
		value = maxi(value, 1)
		if value == chunk_level and _det != 0:
			return
		chunk_level = value
		_recompute_lattice()
		if is_inside_tree():
			_rebuild()

const SQRT3 := 1.7320508
const INV_SQRT3 := 0.5773502691896257

## Neighbor offsets, fixed order. MUST stay paired with corner angles and the
## smoothing/wall index math (CRITICAL INVARIANT — see the corner/neighbor
## correspondence note at the bottom of this file).
const DIRECTIONS: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, -1),
	Vector2i(-1, 0), Vector2i(-1, 1), Vector2i(0, 1),
]

## GBT sublattice generator: M = [[2,-1],[1,3]] (columns g1=(2,1), g2=(-1,3)),
## det(M) = 7. The partition uses M^chunk_level; _la.._ld are that matrix's
## entries [[a,b],[c,d]], _det = 7^chunk_level (cells per chunk), and _ring bounds
## the candidate box in chunk_cells. Defaults are the level-2 (49-cell) values so
## chunk_of works on a freshly-constructed HexTerrain before _recompute_lattice runs.
var _la := 3
var _lb := -5
var _lc := 5
var _ld := 8
var _det := 49
var _ring := 4

## Cache of M^n descriptors for arbitrary sublattice levels, keyed by level n ->
## {la, lb, lc, ld, det, ring}. The chunk_level entry mirrors _la.._ring above;
## LOD uses the higher-level entries (mesh stride n, partition n+chunk_level).
var _lattices := {}

## Owned-offset stamp per sublattice level (see chunk_cells).
var _stamps := {}

## Precomputed border cell indices and 6-bit border edge masks per sublattice level.
var _border_stamps := {}

## Cached inverse hex_size constants for fast surface queries.
var _inv_hex_size := 0.5
var _inv_075_r2 := 1.0 / (2.0 * 2.0 * 0.75)

## corner_offsets results, keyed by Vector2(size, theta).
var _corner_offsets_cache := {}
## Fast direct cache for plain unrotated hex corner offsets (theta = 0).
var _plain_offsets := PackedVector2Array()


## Streaming hook implemented by hex_terrain.gd (the node layer); a no-op here so
## setters in the math layers can request a rebuild without knowing streaming.
func _rebuild() -> void:
	pass


## Returns the half-width of the GBT partition stamp candidate box for the current `chunk_level`.
func partition_ring() -> int:
	return _ring


# =====================================================================
# Partition layer (HEX_TERRAIN_PLAN.md §1).
# A chunk is the cells nearest (hex metric) to a level-n sublattice point.
# =====================================================================

## Compute the partition matrix M^chunk_level (and derived det/ring) by repeated
## integer 2x2 multiplication of M = [[2,-1],[1,3]]. Cheap; called on _ready and
## whenever chunk_level changes.
##
## _ring (the half-width of the candidate box the stamp scans) is auto-calibrated
## rather than derived from a covering-radius formula: grow it until the central
## chunk captures all _det owned cells. chunk_of never assigns a foreign cell to
## this center, so the owned-count is monotonic in _ring and caps exactly at _det
## — the first ring that hits _det is the minimal correct box at any level.
func _recompute_lattice() -> void:
	_lattices.clear()
	_stamps.clear()
	_border_stamps.clear()
	var L := _lattice(chunk_level)
	_la = L.la
	_lb = L.lb
	_lc = L.lc
	_ld = L.ld
	_det = L.det
	_ring = L.ring


## M^n descriptor (cached). Computes the partition matrix by repeated integer 2x2
## multiplication of M = [[2,-1],[1,3]], its det (= 7^n cells), and the calibrated
## candidate-box ring (see _recompute_lattice's note). n = 0 is identity (the
## cell grid itself), used as the lod-0 stride.
func _lattice(n: int) -> Dictionary:
	n = maxi(n, 0)
	if _lattices.has(n):
		return _lattices[n]
	var a := 2
	var b := -1
	var c := 1
	var d := 3
	var ra := 1
	var rb := 0
	var rc := 0
	var rd := 1
	for _i in n:
		var na := ra * a + rb * c
		var nb := ra * b + rb * d
		var nc := rc * a + rd * c
		var nd := rc * b + rd * d
		ra = na
		rb = nb
		rc = nc
		rd = nd
	var det := ra * rd - rb * rc
	# Auto-size the candidate box: grow until the central chunk captures all `det`
	# owned cells (first ring to hit det is the minimal correct box at any level).
	var ring := maxi(int(floor(sqrt(float(det)) / 2.0)), 1)
	while _count_owned_in(ra, rb, rc, rd, det, ring) < det and ring < det:
		ring += 1
	var L := {"la": ra, "lb": rb, "lc": rc, "ld": rd, "det": det, "ring": ring}
	_lattices[n] = L
	return L


## Count cells in the box [-ring, ring]^2 owned by the chunk centered at origin,
## for the given matrix. Used only to calibrate a level's ring.
func _count_owned_in(la: int, lb: int, lc: int, ld: int, det: int, ring: int) -> int:
	var n := 0
	var zero := Vector2i.ZERO
	for dq in range(-ring, ring + 1):
		for dr in range(-ring, ring + 1):
			if _round_to_sublattice(Vector2i(dq, dr), la, lb, lc, ld, det) == zero:
				n += 1
	return n


## Round a cell to its nearest point of the sublattice given by an explicit matrix.
## Shared core of chunk_of / chunk_of_level.
func _round_to_sublattice(c: Vector2i, la: int, lb: int, lc: int, ld: int, det: int) -> Vector2i:
	# Cell -> fractional sublattice coords via inv(M^n) = (1/det)[[ld, -lb], [-lc, la]].
	var i := float(ld * c.x - lb * c.y) / float(det)
	var j := float(-lc * c.x + la * c.y) / float(det)
	# The sublattice is itself triangular, so nearest point = cube-rounding in
	# sublattice coords, mapped back via M^n.
	var ij := _axial_round(i, j)
	return Vector2i(la * ij.x + lb * ij.y, lc * ij.x + ld * ij.y)


## The chunk owning a cell at the default (chunk_level) partition. Inverse of
## chunk_cells by construction.
func chunk_of(c: Vector2i) -> Vector2i:
	return _round_to_sublattice(c, _la, _lb, _lc, _ld, _det)


## chunk_of at an arbitrary partition level (used by LOD streaming, where a LOD-n
## ring partitions at level n + chunk_level).
func chunk_of_level(c: Vector2i, level: int) -> Vector2i:
	var L := _lattice(level)
	return _round_to_sublattice(c, L.la, L.lb, L.lc, L.ld, L.det)


## Apply a lattice matrix to a vector (sublattice index -> cell coord).
func _apply_lattice(L: Dictionary, v: Vector2i) -> Vector2i:
	return Vector2i(L.la * v.x + L.lb * v.y, L.lc * v.x + L.ld * v.y)


## Apply the inverse lattice matrix. EXACT only when v lies on the sublattice (an
## integer multiple), which is always the case where this is called (chunk centers
## are higher-level sublattice points). Integer division is therefore lossless.
func _apply_inv_lattice(L: Dictionary, v: Vector2i) -> Vector2i:
	@warning_ignore("integer_division")
	return Vector2i((L.ld * v.x - L.lb * v.y) / L.det, (-L.lc * v.x + L.la * v.y) / L.det)


## The macro-cells (mesh-stride sublattice points, as real cell coords) a LOD-`lod`
## chunk owns. A LOD-n chunk spans `chunk_level` sublattice levels above its stride,
## so its macro-cells are exactly the level-`chunk_level` partition of the center —
## computed in the stride frame by reusing chunk_cells, then lifted by M^lod. For
## lod 0 this is just chunk_cells(center) (the full-res path).
func _macro_cells(center: Vector2i, lod: int) -> Array[Vector2i]:
	if lod <= 0:
		return chunk_cells(center)
	var L := _lattice(lod)
	var center_in_stride := _apply_inv_lattice(L, center)
	var out: Array[Vector2i] = []
	for b in chunk_cells(center_in_stride):
		out.append(_apply_lattice(L, b))
	return out


## Every cell coordinate in the chunk centered at `center`: the owned-offset
## stamp translated to the center. The stamp is enumerated by filtering through
## the same rounding chunk_of uses (never hardcoded), so chunk_of/chunk_cells
## are perfect inverses regardless of boundary tie-breaks; the rounding is
## linear and centers are exact sublattice points, so the stamp is translation-
## invariant and computed once per level (test_partition round-trips this).
func chunk_cells(center: Vector2i) -> Array[Vector2i]:
	var stamp: Array[Vector2i] = _stamp(chunk_level)
	var out: Array[Vector2i] = []
	out.resize(stamp.size())
	for i in stamp.size():
		out[i] = center + stamp[i]
	return out


## The det(M^n) cell offsets owned by the chunk at the origin (cached per level):
## the calibrated candidate box, filtered through the partition rounding.
func _stamp(n: int) -> Array[Vector2i]:
	if _stamps.has(n):
		return _stamps[n]
	var L := _lattice(n)
	var out: Array[Vector2i] = []
	for dq in range(-L.ring, L.ring + 1):
		for dr in range(-L.ring, L.ring + 1):
			var off := Vector2i(dq, dr)
			if _round_to_sublattice(off, L.la, L.lb, L.lc, L.ld, L.det) == Vector2i.ZERO:
				out.append(off)
	_stamps[n] = out
	return out


## Precomputed border-cell indices (into `_stamp(n)`) and 6-bit border-edge masks
## for chunk level `n`. Translation- and GBT-lattice-invariant across all LODs.
func _border_stamp(n: int) -> Dictionary:
	if _border_stamps.has(n):
		return _border_stamps[n]
	var stamp: Array[Vector2i] = _stamp(n)
	var member := {}
	for off in stamp:
		member[off] = true
	var indices := PackedInt32Array()
	var masks := PackedByteArray()
	var edge_count := 0
	for i in stamp.size():
		var off := stamp[i]
		var mask := 0
		for k in 6:
			if not member.has(off + DIRECTIONS[(6 - k) % 6]):
				mask |= 1 << k
				edge_count += 1
		if mask != 0:
			indices.append(i)
			masks.append(mask)
	var entry := {
		"indices": indices,
		"masks": masks,
		"edge_count": edge_count,
	}
	_border_stamps[n] = entry
	return entry


## World-space spacing between adjacent chunk centers = the world length of the
## first sublattice generator g1' = (_la, _lc). (Level 2: 7*sqrt(3)*hex_size.)
func chunk_spacing() -> float:
	return axial_to_world(_la, _lc).length()


## Hex (axial) distance from the origin to (di, dj).
func _hex_dist(di: int, dj: int) -> int:
	return (absi(di) + absi(dj) + absi(di + dj)) / 2


# =====================================================================
# Hex grid math — pointy-top hexes, hex_size = center-to-corner.
# =====================================================================

## Axial (q, r) -> world center on the X/Z plane, returned as (x, z).
func axial_to_world(q: int, r: int) -> Vector2:
	return Vector2(hex_size * (SQRT3 * q + (SQRT3 / 2.0) * r), hex_size * 1.5 * r)


## World X/Z -> axial (q, r) via cube rounding.
func world_to_axial(x: float, z: float) -> Vector2i:
	var qf := (SQRT3 / 3.0 * x - 1.0 / 3.0 * z) * _inv_hex_size
	var rf := (2.0 / 3.0 * z) * _inv_hex_size
	return _axial_round(qf, rf)


## Exact pointy-top hex fan sector (0..5) for local offset `(dx, dz)` without `atan2`.
## Matches `((int(floor((atan2(dz, dx) * (3.0 / PI)) + 0.5)) % 6) + 6) % 6`.
static func _sector_for_offset(dx: float, dz: float) -> int:
	var t := dx * INV_SQRT3
	if dx >= 0.0:
		if dz < -t:
			return 5
		if dz < t:
			return 0
		return 1 if dx > 0.0 else (2 if dz > 0.0 else 0)
	if dz < t:
		return 4
	if dz < -t:
		return 3
	return 2


## Round fractional axial coords to the nearest cell: round in cube space,
## then reset the component with the largest rounding error so x + y + z = 0.
func _axial_round(qf: float, rf: float) -> Vector2i:
	var xf := qf
	var zf := rf
	var yf := -xf - zf
	var rx := roundi(xf)
	var ry := roundi(yf)
	var rz := roundi(zf)
	var dx := absf(rx - xf)
	var dy := absf(ry - yf)
	var dz := absf(rz - zf)
	if dx > dy and dx > dz:
		rx = -ry - rz
	elif dy > dz:
		ry = -rx - rz
	else:
		rz = -rx - ry
	return Vector2i(rx, rz)


## Six corner offsets (world XZ, relative to the hex center) for a hex of the
## given circumradius and rotation, cached so the trig runs once per (size,
## rotation) instead of once per cell. Plain hex corners are
## corner_offsets(hex_size, 0.0); macro-hexes pass their stride geometry
## (hex_geometry._macro_geom).
func corner_offsets(size: float, theta: float) -> PackedVector2Array:
	if theta == 0.0 and size == hex_size:
		if _plain_offsets.is_empty():
			_plain_offsets = _build_corner_offsets(hex_size, 0.0)
		return _plain_offsets
	var key := Vector2(size, theta)
	if _corner_offsets_cache.has(key):
		return _corner_offsets_cache[key]
	var out := _build_corner_offsets(size, theta)
	_corner_offsets_cache[key] = out
	return out


static func _build_corner_offsets(size: float, theta: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(6)
	for k in 6:
		var ang := theta + deg_to_rad(60.0 * k - 30.0)
		out[k] = Vector2(size * cos(ang), size * sin(ang))
	return out


# ---------------------------------------------------------------------
# Corner/neighbor correspondence (CRITICAL INVARIANT).
# Corner k sits at angle 60k - 30 degrees (see corner_offsets); the neighbor
# across the edge between corners k and k+1 is DIRECTIONS[(6 - k) % 6], and
# the two neighbors touching corner k are DIRECTIONS[(6 - k) % 6] and
# DIRECTIONS[(7 - k) % 6]. Corner smoothing (hex_geometry.gd's corner-height
# helpers) inlines that index math in the hottest bake loops — keep the two in
# lockstep with any change here.
# ---------------------------------------------------------------------

## Neighbor across the edge between corners k and k+1.
func edge_neighbor_dir(k: int) -> Vector2i:
	return DIRECTIONS[(6 - k) % 6]
