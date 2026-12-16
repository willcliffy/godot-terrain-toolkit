# HexTerrain — Architecture & Partition Plan

`terrain_hex` implements a streamed, deterministic, pointy-top hex-grid terrain
node (`HexTerrain`) with per-chunk `HexTerrainChunk` nodes, using a GBT
(Generalized Balanced Ternary) sublattice partition.

Decisions: default chunk = **49 cells** (GBT level 2); chunks addressed by
**center-cell axial coord + LOD level**; **trimesh collision** baked per leaf
(LOD 0) chunk; **`HexTerrainChunk` is its own node/script**; smoothing / stepped
walls / `surface_height` query / color ramp / `@tool` preview / LRU parked-chunk
cache / flatten zones / road paths / tree-skip zones / multi-LOD macro bands.

---

## 1. The Partition Layer (`hex_lattice.gd`)

### 1.1 The sublattice

A chunk is the set of cells nearest (hex metric) to a point of a coarse
**sublattice** of the cell grid. The level-1 (7-cell "flower") sublattice is
generated, in axial `(q, r)`, by:

```text
g1 = (2, 1)      g2 = (-1, 3)        M = [[2, -1], [1, 3]]   det(M) = 7
```

`g2` is `g1` rotated 60°; both have world-length `sqrt(21) * hex_size`. The
level-2 (49-cell) sublattice is `M` applied twice:

```text
M2 = M * M = [[3, -5], [5, 8]]                 det(M2) = 49
inv(M2)    = (1/49) * [[8, 5], [-5, 3]]
```

A sublattice point is `P = i*g1' + j*g2'` with `g1' = (3, 5)`, `g2' = (-5, 8)`:
`P = (3i - 5j, 5i + 8j)`.

### 1.2 `cell -> chunk` (`chunk_of`)

Round a cell to its nearest sublattice point. The sublattice is itself a
triangular lattice, so "nearest point" is cube-rounding (`_axial_round`) done in
the *sublattice's* coordinate frame:

```gdscript
func _round_to_sublattice(c: Vector2i, la: int, lb: int, lc: int, ld: int, det: int) -> Vector2i:
    var i := float(ld * c.x - lb * c.y) / float(det)
    var j := float(-lc * c.x + la * c.y) / float(det)
    var ij := _axial_round(i, j)
    return Vector2i(la * ij.x + lb * ij.y, lc * ij.x + ld * ij.y)
```

This yields the Voronoi (nearest-point) partition: straight-edged hexagonal
chunks of `7^chunk_level` cells (49 at level 2).

### 1.3 `chunk -> cells` (`chunk_cells`)

Rather than hardcoding a stamp, `hex_lattice.gd` auto-calibrates `_ring` per
sublattice level until `_round_to_sublattice` captures all `7^n` cells at the
origin, then translates that cached stamp to any chunk center. This guarantees
`chunk_of` and `chunk_cells` are exact inverses regardless of boundary tie-breaks.

### 1.4 Streaming metric & multi-LOD bands

Chunk centers form a triangular lattice with spacing `7*sqrt(3)*hex_size` at
level 2. Both single-LOD (`lod_distances` empty, using `load_radius` /
`unload_radius`) and multi-LOD banded streaming (`lod_distances`) are supported:

- LOD `0` renders individual cells at full resolution and generates
  `StaticBody3D` / `ConcavePolygonShape3D` trimesh collision and `MultiMeshInstance3D`
  tree scatter.
- LOD `n > 0` renders smooth macro-hexes on the `M^n` stride lattice (same
  `~7^chunk_level` macro-hexes per chunk covering `7^n` times the area), with
  vertical border skirts (`skirt_depth`) and small downward offsets (`lod_y_sink`)
  to prevent seams and coplanar z-fighting.

---

## 2. Node / File Structure

```text
addons/terrain_hex/
  plugin.cfg              # Godot plugin manifest
  plugin.gd               # Registers custom types in editor
  icon.svg                # Node icon
  hex_lattice.gd          # Layer 1 (anonymous): hex math & GBT partition
  hex_geometry.gd         # Layer 2 (anonymous): elevation, zones, mesh bake, surface_height
  hex_terrain.gd          # Layer 3 (HexTerrain): streaming, LRU cache, zones, tree scatter
  hex_chunk.gd            # HexTerrainChunk: baked ArrayMesh + StaticBody3D + MultiMeshInstance3D
  hex_flatten_zone.gd     # HexFlattenZone3D: circular/rect terrain flattening with falloff
  hex_road_path.gd        # HexRoadPath3D: Path3D graded roadbed flattening + draped ribbon mesh
  hex_tree_skip_zone.gd   # HexTreeSkipZone3D: excludes MultiMesh trees from authored areas
  HEX_TERRAIN_PLAN.md     # This architecture document
  README.md               # Quickstart, API, and demo screenshots
```

---

## 3. Virtual Extension Seams

`HexTerrain` exposes two overridable methods on `hex_geometry.gd` so consumers
can subclass `HexTerrain` for bounded worlds, islands, or biomes without
duplicating meshing, collision, or streaming code:

1. `base_noise(w: Vector2) -> float`: raw terrain sample (~`[-1, 1]`) at world XZ.
2. `cell_color(coord: Vector2i) -> Color`: per-cell vertex color multiplier.

`HexTerrainChunk` reads geometry and `tree_transforms_for_chunk(center)` back
from its parent `HexTerrain`, keeping elevation and scatter single-sourced.
