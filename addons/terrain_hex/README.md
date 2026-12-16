# `terrain_hex` — GBT Hex-Grid Streamed Terrain

Self-contained Godot 4.7+ addon for deterministic, pointy-top hex-grid terrain streaming around a moving focus. Uses a **Generalized Balanced Ternary (GBT)** sublattice partition (`M = [[2, -1], [1, 3]]`, `det = 7`), supporting multi-band LOD macro-hexes, an LRU parked-chunk cache, smooth/stepped runtime switching, trimesh collision, `surface_height(x, z)` queries, flatten zones, terrain-following road paths, and MultiMesh tree scatter.

![Infinite Hex Terrain with Graded Road](../../docs/screenshots/hex/infinite_smooth_road.png)

## Quickstart

1. Copy `addons/terrain_hex/` into your project's `addons/` folder and enable **Terrain Hex** in **Project -> Project Settings -> Plugins** (optional if using `class_name` directly).
2. Add a `HexTerrain` (`Node3D`) to your scene and assign its `focus` (e.g. your player or `Camera3D`; leave `null` to stream around the world origin).
3. Optionally assign a `FastNoiseLite` to `noise` (a default 5-octave Perlin fBM is created if unset), a `Gradient` to `color_gradient`, and a `Mesh` + `FastNoiseLite` to `tree_mesh` / `tree_noise`.
4. Drop any of these optional modifiers as children/descendants of `HexTerrain`:
   - `HexFlattenZone3D` (`CIRCLE` or `RECT` pad with smoothstep falloff)
   - `HexRoadPath3D` (`Path3D` that grades along terrain and drapes a road ribbon mesh)
   - `HexTreeSkipZone3D` (`CIRCLE` or `RECT` tree-exclusion region)
5. Press `T` at runtime to toggle between `smooth` slopes and `stepped` terraced cliffs with wall quads.

## Public Classes

| Class | Base | Purpose |
| :--- | :--- | :--- |
| `HexTerrain` | `Node3D` | Main terrain node: streaming, multi-LOD bands, LRU cache, zone registration, tree scatter, `surface_height(x, z)` |
| `HexTerrainChunk` | `Node3D` | Per-chunk node owning baked `ArrayMesh`, `StaticBody3D` + `ConcavePolygonShape3D` (LOD 0), and `MultiMeshInstance3D` trees |
| `HexFlattenZone3D` | `Node3D` | Smoothstep-blended circular or rectangular terrain flattening zone |
| `HexRoadPath3D` | `Path3D` | Terrain-following graded road flattener + draped ribbon `MeshInstance3D` |
| `HexTreeSkipZone3D` | `Node3D` | Excludes MultiMesh trees from authored areas without altering terrain height |

## Key Exported Properties (`HexTerrain`)

### Grid & Partition
- `hex_size: float = 2.0` — Center-to-corner radius of each pointy-top hex cell in world units.
- `chunk_level: int = 2` — GBT sublattice level (`7^chunk_level` cells per chunk: `1 -> 7`, `2 -> 49`, `3 -> 343`).

### Elevation & Appearance
- `levels: int = 10` — Number of discrete elevation steps (`[-levels/2, levels/2]`).
- `step_height: float = 4.0` — World-Y height per discrete level.
- `smooth: bool = true` — Smooth corner-averaged slopes (`true`) vs. flat terraced hexes with vertical walls (`false`).
- `noise: FastNoiseLite` — Heightfield noise source.
- `color_gradient: Gradient` — Optional elevation color ramp (`null` uses built-in green-to-tan ramp).
- `ground_texture: Texture2D` / `texture_scale: float = 0.1` — Optional world-triplanar albedo texture.

### Streaming, LOD & Cache
- `focus: Node3D` — Streaming target on the XZ plane (`null` centers on `(0, 0)`).
- `lod_distances: PackedFloat32Array = [80.0, 200.0, 480.0]` — Outer world radii for each LOD band (`0` = full-res with collision & trees; `1+` = visual macro-hexes). Clear to `[]` for single-LOD mode using `load_radius` / `unload_radius`.
- `load_radius: float = 150.0` / `unload_radius: float = 250.0` — Single-LOD hysteresis radii (when `lod_distances` is empty).
- `max_chunk_builds_per_frame: int = 2` — Per-frame chunk generation budget.
- `cache_budget_mb: int = 64` — Byte budget for parked (hidden, collision-disabled) chunks kept for instant 1-frame revival (`0` disables caching).
- `skirt_depth: float = 8.0` / `lod_y_sink: float = 0.05` — Border apron depth and per-LOD vertical sink to hide multi-LOD seams.

### Trees
- `tree_mesh: Mesh`, `tree_noise: FastNoiseLite`, `tree_density: float = 0.3`, `tree_scale_range: Vector2 = Vector2(0.8, 1.2)` — Deterministic per-cell MultiMesh tree scatter (LOD 0 only, automatically skips flattened cores and `HexTreeSkipZone3D`).

## Subclass Extension Seams

Subclass `HexTerrain` and override these virtual methods (no mesh/streaming duplication needed):

- `base_noise(w: Vector2) -> float` — Shape the raw height sample (~`[-1, 1]`) at world `(x, z)` (e.g., island radial falloff mask).
- `cell_color(coord: Vector2i) -> Color` — Return per-cell vertex color (e.g., biome tinting).

See `demos/hex/island_biomes_demo.tscn` (`IslandWorld` + `IslandPlan`) for a complete working example.

## Screenshots

| Smooth + Graded Road | Stepped Cliffs (`T` toggle) | Island & Biomes Subclass |
| :---: | :---: | :---: |
| ![Smooth](../../docs/screenshots/hex/infinite_smooth_road.png) | ![Stepped](../../docs/screenshots/hex/stepped_cliffs.png) | ![Island](../../docs/screenshots/hex/island_biomes.png) |
