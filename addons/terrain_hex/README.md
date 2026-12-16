# `terrain_hex` — GBT Hex-Grid Streamed Terrain

Self-contained Godot 4.7+ addon for deterministic, pointy-top hex-grid terrain streaming around a moving `viewer` (or active `Camera3D`). Uses a **Generalized Balanced Ternary (GBT)** sublattice partition (`M = [[2, -1], [1, 3]]`, `det = 7`), supporting async `WorkerThreadPool` chunk baking with two-generation bounded height memoization, multi-band LOD macro-hexes, an LRU parked-chunk cache, smooth/stepped runtime switching, trimesh collision, `surface_height(x, z)` queries, `HexZone3D` flatten/skip zones, terrain-following road paths, and MultiMesh tree scatter.

![Infinite Hex Terrain with Graded Road](../../docs/screenshots/hex/infinite_smooth_road.png)

## Quickstart

1. Copy `addons/terrain_hex/` into your project's `addons/` folder and enable **Terrain Hex** in **Project -> Project Settings -> Plugins** (optional if using `class_name` directly).
2. Add a `HexTerrain` (`Node3D`) to your scene and assign its `viewer` (e.g. your player or `Camera3D`; leave `null` to track active `Camera3D` at runtime or world origin in editor).
3. Optionally assign a `FastNoiseLite` to `noise` (a default 5-octave Perlin fBM is created if unset), a `Gradient` to `color_gradient`, and a `Mesh` + `FastNoiseLite` to `tree_mesh` / `tree_noise`.
4. Drop any of these optional modifiers as children/descendants of `HexTerrain`:
   - `HexFlattenZone3D` (extends `HexZone3D`: `CIRCLE` or `RECT` pad with smoothstep falloff)
   - `HexRoadPath3D` (`Path3D` that grades along terrain and drapes a road ribbon mesh)
   - `HexTreeSkipZone3D` (extends `HexZone3D`: `CIRCLE` or `RECT` tree-exclusion region)
5. Toggle `terrain.smooth` at runtime (wired to `T` in the included demos under `demos/hex/`) to switch between smooth slopes and stepped terraced cliffs.

## Public Classes

| Class | Base | Purpose |
| :--- | :--- | :--- |
| `HexTerrain` | `Node3D` | Main terrain node: async/sync streaming, multi-LOD bands, LRU cache, zone registration, tree scatter, `surface_height(x, z)` |
| `HexTerrainChunk` | `Node3D` | Per-chunk node owning baked `ArrayMesh`, `StaticBody3D` + `ConcavePolygonShape3D` (LOD 0), and `MultiMeshInstance3D` trees |
| `HexZone3D` | `Node3D` | Shared base class for circular (`CIRCLE`) and rectangular (`RECT`) XZ zones (`shape`, `radius`, `extents`) |
| `HexFlattenZone3D` | `HexZone3D` | Smoothstep-blended terrain flattening zone |
| `HexRoadPath3D` | `Path3D` | Terrain-following graded road flattener + draped ribbon `MeshInstance3D` |
| `HexTreeSkipZone3D` | `HexZone3D` | Excludes MultiMesh trees from authored areas without altering terrain height |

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

### Streaming, LOD, Collision & Editor
- `viewer: Node3D` — Streaming target on the XZ plane (`null` tracks active `Camera3D` at runtime or world origin in editor).
- `lod_distances: PackedFloat32Array = [80.0, 200.0, 480.0]` — Outer world radii for each LOD band (`0` = full-res with collision & trees; `1+` = visual macro-hexes). Clear to `[]` for single-LOD mode using `load_radius` / `unload_radius`.
- `load_radius: float = 150.0` / `unload_radius: float = 250.0` — Single-LOD hysteresis radii (when `lod_distances` is empty).
- `async_streaming: bool = true` / `max_jobs: int = 0` — Enables `WorkerThreadPool` background chunk baking over immutable zone/road/noise snapshots (`0` = CPU cores - 1).
- `max_chunk_builds_per_frame: int = 2` — Per-frame chunk upload/build budget.
- `cache_budget_mb: int = 64` — Byte budget for parked (hidden, collision-disabled) chunks kept for instant 1-frame revival (`0` disables caching).
- `skirt_depth: float = 8.0` / `lod_y_sink: float = 0.05` — Border apron depth and per-LOD vertical sink to hide multi-LOD seams.
- `generate_collision: bool = true`, `collision_layer: int = 1`, `collision_mask: int = 1` — LOD 0 `StaticBody3D` / `ConcavePolygonShape3D` controls.
- `preview_in_editor: bool = true`, `auto_regenerate: bool = false`, `regenerate_trigger: bool = false` — `@tool` editor preview and resource-change rebuild controls.

### Public API & Signals (`HexTerrain`)
- **Signals:** `regenerated()`, `chunk_loaded(key: Vector3i)`, `chunk_unloaded(key: Vector3i)`.
- **Methods:** `regenerate()`, `reconcile_now()`, `active_chunk_count()`, `parked_chunk_count()`, `is_stream_settled()`, `has_pending_rebuilds()`, `get_active_chunk_keys()`, `get_chunk_node(key)`, `sample_base_height(world_xz)`, `level_fraction(level)`, `is_point_flattened(world_xz)`, `is_tree_skipped(world_xz)`, `partition_ring()`, `ensure_noise()`.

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
