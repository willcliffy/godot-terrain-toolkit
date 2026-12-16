# Terrain Toolkit Discovery Inventory

> **Purpose:** Persistent codebase & repository discovery record for `godot-terrain-toolkit` so subagents and future sessions do not need to re-survey `active_projects`, `archived_projects`, git branches, or GitHub archives.
>
> **Captured:** 2026-12-15
> **Target Stack:** Godot `4.7.2` (standard, non-.NET), pure GDScript + `.gdshader` / `.glsl` compute shaders.

---

## 1. Environment & Toolchain Notes

- **Target Engine:** Godot `4.7.2-stable` (Forward Plus & Mobile compatibility where applicable; note `VoxelMarchingCubesGPU` requires Forward Plus or Mobile for `RenderingDevice` compute shaders, with CPU fallback).
- **Engine Launcher Pattern:** [`dph/godot.sh`](file:///C:/Users/Cliff/code/active_projects/dph/godot.sh) (and identical wrapper in `cold-beacon/godot.sh`) manages a self-contained Godot install under `$HOME/.local/share/godot/versions/${GODOT_VERSION:-4.7.2}/Godot_v4.7.2-stable_win64.exe` (on Windows/MSYS/Git Bash) with `_sc_` and export templates.
- **Existing Test Runner Patterns:**
  - **Unified `TestCase` runner:** [`dph/godot/tests/run.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/tests/run.gd) + [`dph/godot/tests/test_case.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/tests/test_case.gd) — extends `SceneTree`, discovers `test_*.gd` and `test_*` coroutine methods, supports `--filter=<substr>`, enforces a 60s timeout per test, prints `PASS` / `FAIL`, and exits `0`/`1`.
  - **Standalone `SceneTree` scripts:** [`cold-beacon/cold-beacon/addons/ColdBeacon/terrain/tests/test_world.gd`](file:///C:/Users/Cliff/code/active_projects/cold-beacon/cold-beacon/addons/ColdBeacon/terrain/tests/test_world.gd) — individual scripts invoked with `--headless --path ... -s ...` that return exit code `0`/`1`.

---

## 2. Canonical Sources by Target Addon

### 2.1 `terrain_voxels` — GPU & CPU Marching Cubes + Planet LOD

- **Canonical Source:** `C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/` (Godot 4.7, Forward Plus)
- **Why canonical:** Clean, modular, deterministic, multi-viewer streaming with `RenderingDevice` compute shader batching, VRAM budgeting, CPU strided collision/fallback, pluggable density sources, and a full automated test suite.

| Component | Source File | Lines | Notes / Key Symbols |
| :--- | :--- | :---: | :--- |
| Terrain streamer | [`terrain.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/terrain.gd) | 619 | `MarchingCubesTerrain` (`Node3D`); `PLANAR` & `SPHERICAL` streaming, multi-viewer `add_viewer()`/`remove_viewer()`, `render_meshes = false` dedicated-server collision mode, `WorkerThreadPool` density + GPU/CPU mesh queue |
| Settings resource | [`terrain_settings.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/terrain_settings.gd) | 43 | `TerrainSettings` (`Resource`); `StreamingShape { PLANAR, SPHERICAL }`, `chunk_voxels`, `voxel_size`, `view_distance`, `collision_distance`, `collision_stride` |
| Density base | [`density/density_source.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/density/density_source.gd) | 48 | `TerrainDensitySource` (`@abstract Resource`); `fill()`, `snapshot()`, `may_contain_surface()`, `has_unit_noise_bound()` |
| Heightmap density | [`density/heightmap_density.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/density/heightmap_density.gd) | 53 | `HeightmapDensity`; 2D noise heightfield converted to `h - y` density with early vertical culling |
| 3D noise density | [`density/noise3d_density.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/density/noise3d_density.gd) | 51 | `Noise3DDensity`; overhangs, arches, caves with optional `ground_falloff` |
| Planet density | [`density/planet_density.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/density/planet_density.gd) | 155 | `PlanetDensity`; spherical base surface + 3D detail noise + proven radial bounds culling |
| GPU mesher | [`marching_cubes/gpu_mesher.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/marching_cubes/gpu_mesher.gd) | 234 | `MarchingCubesGPU`; dedicated `RenderingDevice` thread, slot pool bounded by `DEFAULT_BUFFER_BUDGET_MIB = 128`, batched compute dispatch |
| Compute shader | [`marching_cubes/marching_cubes.glsl`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/marching_cubes/marching_cubes.glsl) | 80 | GLSL compute shader producing vertices + gradient normals from `n + 3` padded density grid |
| CPU mesher | [`marching_cubes/cpu_mesher.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/marching_cubes/cpu_mesher.gd) | 75 | `MarchingCubesCPU`; strided collision + non-GPU mesh fallback, `flat_normals()` |
| Lookup tables | [`marching_cubes/tables/tables.gd`](file:///C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/marching_cubes/tables/tables.gd) | 21 | `MarchingCubesTables`; tri-table offsets, lengths, lookup, edge corners |
| Planet LOD | `planet/` (`planet.gd`, `planet_config.gd`, `lod_tier.gd`, `planet_representation.gd`, `far_representation.gd`, `mid_representation.gd`, `mid_mesh_builder.gd`, `near_representation.gd`, `dvec3.gd`, `planet_surface.gdshader`, `atmosphere.gdshader`) | ~946 | `Planet` (`Node3D`), `PlanetConfig`, Far/Mid/Near LOD tiers wrapping `MarchingCubesTerrain` (`SPHERICAL` near tier), double-precision `dvec3` helpers, planet surface + atmosphere shaders |
| Existing tests | `C:/Users/Cliff/code/active_projects/dph/godot/tests/` | — | `run.gd`, `test_case.gd`, `test_planar_fixtures.gd`, `test_planet_density.gd`, `test_spherical_streaming.gd`, `test_planet_lod.gd`, `test_planet_look.gd`, `fixtures/planar_heightmap.tscn`, `fixtures/planar_noise3d.tscn`, `windowed/planar_gpu_check.gd` |

- **Migration notes for `terrain_voxels`:**
  - `MarchingCubesTerrain.generation_enabled()` currently checks `ProjectSettings.get_setting("terrain/marching_cubes_enabled", true)` — keep optional or default-true without requiring `dph` settings.
  - `Planet` expects a duck-typed `host` providing `try_acquire_near_slot(planet)` / `release_near_slot(planet)` for multi-planet GPU exclusivity; document this clearly or provide a sensible default when no host is passed.
  - Note: `dph` has additional branches (`llm/general-perf`, `milestone-2-targeting-peer-multiplayer`, `milestone-3-walkable-ships`), with `main` being the active integrated tree.
- **Older Ancestors (Reference Only, Superseded by `dph`):**
  - `C:/Users/Cliff/code/archived_projects/kitefall/alpha_1/v0.0.1` (Godot 4.6, pure GDScript): `addons/Tessellate/Terrain/` (`world.gd`, `marcher.gd`, `chunk.gd`, `params.gd`, `result.gd`, `terrain_container.gd`, `terrain_worker.gd`) — modified marching cubes driven by 2D `FastNoiseLite` heightfield; also contains grass (`grass_container.gd`, `worker.gd`) and tree scatter (`trees_container.gd` + 18 `tree_*.tscn` models).
  - `C:/Users/Cliff/code/archived_projects/kitefall/alpha_1/v0.0.0` (Godot 4.2 + Rust GDExtension): early `gpu.gd` + `marching_cubes.glsl`, Rust `world.rs` + `marching_cubes/`, `grass_2.gdshader`, `sky.gdshader`, `shape_gizmo_plugin.gd`, `dock.gd`.
  - `kitefall` git history `ad31610~1` (`alpha_0`): `v1`–`v6.3.2`, `_abandoned/v5_compute`, `_abandoned/v7_bevy` (Rust worker pool, SQLite `noise_db.rs`, Bevy prototype).
  - `active_projects/godot-demos` git branch `experiment/procedural-terrain`: `tiny-moba/addons/TerrainToolkit/cpu_terrain.gd` (`SimpleCPUTerrain`, port of Kitefall `v0.0.1`).
  - Uncloned GitHub duplicate: `willcliffy/godot-demo` (`Combat/godot/marching_cubes/` — older copy of Kitefall marching cubes).

---

### 2.2 `terrain_hex` — Hex-Grid Streamed Terrain

- **Canonical Source:** `C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/` (Godot 4.7)
- **Why canonical:** Strictly newer than [`cold-beacon/cold-beacon/addons/ColdBeacon/`](file:///C:/Users/Cliff/code/active_projects/cold-beacon/cold-beacon/addons/ColdBeacon/plugin.gd). A direct file diff showed only two differences: `plugin.gd` whitespace and [`world_geometry.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/world_geometry.gd), which adds two overridable extension seams (`base_noise(w: Vector2) -> float` and `cell_color(coord: Vector2i) -> Color`).

| Component | Source File | Lines | Notes / Key Symbols |
| :--- | :--- | :---: | :--- |
| Plugin entry | [`plugin.cfg`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/plugin.cfg), [`plugin.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/plugin.gd) | 40 | Registers `CBTerrainChunk`, `CBTerrainWorld`, `CBTerrainFlattenZone`, `CBTerrainRoadPath`, `CBTerrainTreeSkipZone` |
| Design doc | [`WORLD_PLAN.md`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/WORLD_PLAN.md) | 217 | Documents GBT sublattice partition (`M = [[2,1],[-1,3]]`, `det = 7`, level-2 = 49 cells), streaming, and LOD seams |
| Layer 1: Lattice | [`world_lattice.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/world_lattice.gd) | 313 | Pure pointy-top hex math (`axial_to_world`, `world_to_axial`, `_axial_round`, `chunk_of`, `chunk_cells`) and GBT sublattice partition |
| Layer 2: Geometry | [`world_geometry.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/world_geometry.gd) | 502 | Quantized/smoothed elevation, corner averaging, wall quads, `surface_height()`, flatten-zone blending, `base_noise()` & `cell_color()` virtual seams |
| Layer 3: Streamer | [`world.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/world.gd) | 762 | `@tool` node; single-LOD or banded `lod_distances`, byte-budgeted LRU parked-chunk cache (`cache_budget_mb`), MultiMesh tree scatter, zone registration, debug WASD/marker |
| Chunk node | [`chunk.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/chunk.gd) | 134 | Owns baked `ArrayMesh` (`Mesh`) + `StaticBody3D`/`ConcavePolygonShape3D` (`Body`) + optional `MultiMeshInstance3D` trees |
| Flatten zone | [`flatten_zone.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/flatten_zone.gd) | 108 | `FlattenZone3D` (`@tool`); smoothstep-blended rectangular/radial terrain flattening |
| Road path | [`road_path.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/road_path.gd) | 414 | `RoadPath3D` (`@tool Path3D`); low-passed terrain-following height profile + draped road ribbon mesh + zone flattening integration |
| Tree skip zone | [`tree_skip_zone.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/terrain/tree_skip_zone.gd) | 73 | `TreeSkipZone3D`; excludes MultiMesh trees from authored areas |
| Existing tests | `addons/ColdBeacon/terrain/tests/` | — | `test_partition.gd` (92), `test_world.gd` (93), `test_zone_edits.gd` (113), `test_road.gd` (115), `test_orphan_repro.gd` (59), `bench_terrain.gd` (69) |
| Consumer demos | [`island_plan.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/v0/terrain-demo/world/island_plan.gd), [`island_world.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/v0/terrain-demo/world/island_world.gd) | 98 / 149 | Subclasses `world.gd` via `base_noise()` / `cell_color()` for a bounded island with Meadow & Forest biome rings and build-time instrumentation |

- **Migration notes for `terrain_hex`:**
  - `world.gd` uses relative `preload("chunk.gd")`, while `plugin.gd` uses plugin-relative paths (`terrain/world.gd`) and `terrain/mountains.png` (check icon presence in `mobile-survival-craft/addons/ColdBeacon/terrain/`).
  - Non-Godot design ancestor: [`raylib-experiments-june-2026/world/DESIGN.md`](file:///C:/Users/Cliff/code/archived_projects/raylib-experiments-june-2026/world/DESIGN.md) (Zig + Raylib hex smoothed-elevation prototype).

---

### 2.3 `terrain_heightmap` — CPU Heightmap Terrain

- **Sources to Consolidate:**
  1. [`keydream/Client/addons/kilnwood/KilnwoodCPUTerrain/main.gd`](file:///C:/Users/Cliff/code/archived_projects/keydream/Client/addons/kilnwood/KilnwoodCPUTerrain/main.gd) (159 lines, Godot 4.5, identical to `tinymoba/addons/Kilnwood/KilnwoodCPUTerrain/main.gd` and `KilnwoodTerrain/main.gd`):
     - `@tool` `KilnwoodCpuTerrain` using `Thread` + `Semaphore`, `FastNoiseLite`, `CylindricalCursor` ([`cylindrical_cursor.gd`](file:///C:/Users/Cliff/code/archived_projects/keydream/Client/addons/kilnwood/KilnwoodCommon/cylindrical_cursor.gd)), distance-based subdivision LOD, `SurfaceTool` mesh baking, and `create_trimesh_collision()`.
     - **Known gaps to fix during consolidation:** `# TODO - free loaded chunks that are far away from the player` (chunks accumulate forever), LOD seams between adjacent chunks with different subdivision counts (no skirts/stitching), and thread uses `set_owner` deferred onto edited scene root.
  2. [`biomessandbox/addons/KilnwoodTerrain/main.gd`](file:///C:/Users/Cliff/code/archived_projects/biomessandbox/addons/KilnwoodTerrain/main.gd) (164 lines, Godot 4.5):
     - Same base as `KilnwoodTerrain`, adding `biome_noise` + `mountains_threshold` to swap between `meadows_material` and `mountains_material`.
  3. [`keydream/Client/addons/kilnwood/KilnwoodCPUTerrainSimple/main.gd`](file:///C:/Users/Cliff/code/archived_projects/keydream/Client/addons/kilnwood/KilnwoodCPUTerrainSimple/main.gd) (113 lines, Godot 4.5):
     - Reads a `Texture2D` heightmap `Image` on a worker thread, splits into `mesh_subdivisions x mesh_subdivisions` chunks with UVs and `create_trimesh_collision()`. Includes sample heightmaps `wgen_1.png` and `wgen_2.png` (keep in `demos/`, not `addons/`).
  4. `active_projects/godot-demos` git branch `experiment/procedural-terrain`, path `tiny-moba/terrain/heightmap_terrain.gd` (Godot 4.6):
     - Clean standalone `@tool` `HeightmapTerrain` (`Node3D`) reading `Texture2D` luminance into a configurable `mesh_resolution: Vector2i` `ArrayMesh` and generating a matching `HeightMapShape3D` collider (`1` data point per unit).
  5. [`keydream/Client/addons/kilnwood/KilnwoodCommon/terrain.tres`](file:///C:/Users/Cliff/code/archived_projects/keydream/Client/addons/kilnwood/KilnwoodCommon/terrain.tres):
     - `VisualShader` blending `FlatColor` and `SlopeColor` using `dot(view_normal, up)` (`StoneFloor` / `GrassCap`). Should be rewritten as a clean, documented `.gdshader` (using world-space normal rather than view-space hack if appropriate, or configurable).
  6. Early/small references:
     - [`archived_projects/godotterraindemo/terrain.gd`](file:///C:/Users/Cliff/code/archived_projects/godotterraindemo/terrain.gd) (minimal `FastNoiseLite` mesh) + [`terrain_visualized.gd`](file:///C:/Users/Cliff/code/archived_projects/godotterraindemo/terrain_visualized.gd) / `heightmap_visualizer.gd` (animated step-by-step vertex/edge mesh construction visualizer — neat inspiration for an optional demo scene).
     - [`archived_projects/halveim/terrain.gd`](file:///C:/Users/Cliff/code/archived_projects/halveim/terrain.gd) (single-mesh wrapping `Texture2D` heightmap).
     - [`archived_projects/new-game-project/terrain.gd`](file:///C:/Users/Cliff/code/archived_projects/new-game-project/terrain.gd) (minimal single-mesh `FastNoiseLite` + trimesh).
  - Uncloned GitHub duplicate: `willcliffy/godot-addons` (same `Kilnwood*` addons).

---

### 2.4 `terrain_clipmap` — Procedural GPU Clipmap Terrain

- **Source:** `C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/` (Godot 4.0 Forward Plus, cloned from `willcliffy/godot-clipmap-terrain`)
- **Inventory:**
  - [`map.gd`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/map.gd) (33 lines): Tracks `player` movement (`DIST_TO_SNAP = 20`), snaps `clipmap_mesh` XZ origin, updates `shader_parameter/uv` on `terrain_material.tres`. Note: `snap_step_vector = Vector3()` (zero vector; snapping does not quantize to grid texel/vertex step) and `const div = 400` is unused.
  - [`clipmap.gdshader`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/clipmap.gdshader) (23 lines): Vertex displacement (`VERTEX.y += texture(terrain_noise, xz_scale * (VERTEX.xz + uv)).r * height`) + `normal_map` in fragment.
  - [`clipmap_2.gdshader`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/clipmap_2.gdshader) (31 lines): Vertex displacement + finite-difference `NORMAL` computation from `heightmap` texture.
  - [`ground_collision.gd`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/ground_collision.gd) (33 lines): `@tool StaticBody3D` baking a static `HeightMapShape3D` from `terrain_noise.noise.get_seamless_image(...)`.
  - [`clipmap.obj`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/clipmap.obj) (~9.5 MB static OBJ mesh), [`terrain_material.tres`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/terrain_material.tres), [`terrain_noise.tres`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/terrain_noise.tres), [`terrain_normal.tres`](file:///C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/terrain_normal.tres).
- **Consolidation / Rewrite Scope:** Replace the 9.5 MB static `clipmap.obj` with a procedural nested-ring `ArrayMesh` generator in GDScript, fix grid-step snapping so vertices stay world-locked without swimming, upgrade shaders to Godot 4.7.2, and support local/rolling `HeightMapShape3D` collision + CPU `surface_height(x, z)`.

---

### 2.5 `terrain_wfc` — Chunked 3D Wave Function Collapse

- **Primary Algorithm Source:** `C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/` (Godot 4.2 + Rust `gdext`, cloned from `willcliffy/live-wave-function-collapse`; branches: `main`, `no-ui`, `rust`, `rust-simple`, `thread`, `ticks`).
  - **Rust core (`rust/src/`):**
    - [`driver.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/driver.rs) (137 lines): `LWFCDriver` (`Node3D`), background thread + mpsc channels, exported `map_size`, `chunk_size`, `chunk_overlap`, signals `map_initialized`, `map_completed`, `cells_changed`.
    - [`worker/collapser.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/worker/collapser.rs) (134 lines): State machine (`IDLE`, `PROCESSING`, `STOPPED`) driving `Map::collapse_next()`.
    - [`worker/map.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/worker/map.rs) (210 lines): 3D cell grid, overlapping chunk generation, resetting overlap regions and propagating constraints from neighboring chunks on chunk transitions.
    - [`worker/chunk.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/worker/chunk.rs) (246 lines): Lowest-entropy cell selection (with random tie-breaking), recursive neighbor propagation across 6 cardinal directions, overlap/neighbor queries.
    - [`worker/cell.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/worker/cell.rs) (104 lines): Weighted random prototype selection + `changes_from()` compatibility filtering.
    - [`worker/chunk_test.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/worker/chunk_test.rs): Rust unit tests for chunk bounds, overlaps, and neighbor propagation.
    - [`models/prototype.rs`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/rust/src/models/prototype.rs) (142 lines): Loads `prototype_data.json` (`mesh_name`, `mesh_rotation`, `posX/negX/posY/negY/posZ/negZ`, `constrain_to`, `constrain_from`, `weight`, `valid_neighbours`).
  - **Godot frontend (`godot/src/`):**
    - [`map_builder.gd`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/godot/src/map_builder.gd) (78 lines): Builds 3D grid of `Cell` nodes (with optional XZ jitter), drains up to 100 queued cell changes per frame.
    - [`cell.gd`](file:///C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/godot/src/cell.gd) (80 lines): Instantiates rotated meshes from `wfc_modules.glb` and drives constrain/expand/overconstrained highlight animations.
    - Note: `godot/wfc_modules.glb` is 18.8 MB and `godot/prototype_data.json` is 3.6 MB — too heavy for an addon demo; prefer the small sample tileset from `wave-function-collapse-go`.
- **Offline Pipeline & Lightweight Tileset Source:** `C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/` (Go + Blender + Godot 4.1, cloned from `willcliffy/wave-function-collapse-go`; branches: `main`, `adjacency-inspector`).
  - [`Golang/wfc.go`](file:///C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/Golang/wfc.go) (362 lines) + [`models.go`](file:///C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/Golang/models.go) (96 lines): Full-grid 3D WFC including `applyCustomConstraints()` (top/bottom layer constraints via `CONSTRAINT_TOP` / `CONSTRAINT_BOTTOM` and `p-1` air/empty sentinel). Note minor bug in `getMinEntropyCoords` (`x < wfc.size.Z`).
  - [`Godot/main.gd`](file:///C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/Godot/main.gd) (47 lines): Spawns rotated meshes from `wfc_modules.glb` (~23.6 KB) and `map.json`.
  - [`Blender/generate_adjacency_rules.py`](file:///C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/Blender/generate_adjacency_rules.py) (385 lines): Exports `prototype_data.json` + `wfc_modules.glb` from Blender meshes (`wfc_module_*`). **Licensing warning:** see Section 4 below.

---

## 3. Other Terrain-Adjacent Projects (Deferred / Reference Only)

- **Game-Specific Outdoor Dungeon Terrain:** `C:/Users/Cliff/code/active_projects/gauntlet` (Godot 4.7) — [`outdoor_voronoi_generator.gd`](file:///C:/Users/Cliff/code/active_projects/gauntlet/scripts/world/outdoor_voronoi_generator.gd), [`outdoor_mesa_generator.gd`](file:///C:/Users/Cliff/code/active_projects/gauntlet/scripts/world/outdoor_mesa_generator.gd), [`dungeon_terrain.gd`](file:///C:/Users/Cliff/code/active_projects/gauntlet/scripts/world/dungeon_terrain.gd), [`outdoor_dungeon_geometry.gd`](file:///C:/Users/Cliff/code/active_projects/gauntlet/scripts/world/outdoor_dungeon_geometry.gd) (plus branch `exp/outdoor-1-terraced-highlands`). Tightly coupled to Gauntlet's 25-room dungeon layout.
- **Semantic Map IR Demo:** `C:/Users/Cliff/code/archived_projects/open-gauntlet-terrain-demo` (Godot 4.7) — JSON semantic map IR -> deterministic blockout/macro terrain & visibility validation ([`README.md`](file:///C:/Users/Cliff/code/archived_projects/open-gauntlet-terrain-demo/README.md)).
- **Foliage / Grass / Scatter Prototypes (Candidate for future `terrain_scatter` addon):**
  - `C:/Users/Cliff/code/archived_projects/GrassDemo2` ([`grass_shader.tres`](file:///C:/Users/Cliff/code/archived_projects/GrassDemo2/grass_shader.tres), `grass_model.glb`, `grass.blend`).
  - `C:/Users/Cliff/code/archived_projects/kitefall/alpha_1/v0.0.1/godot/addons/Tessellate/Terrain/grass/` (`grass_container.gd`, `worker.gd`, `params.gd`) & `trees/` (`trees_container.gd` + 18 `tree_*.tscn` models).
  - `active_projects/godot-demos` branch `experiment/grass-and-props` commit `7fbef14~1` (deleted in `7fbef14`): 3-LOD MultiMesh grass (`grass_container.gd`, `grass_patch.gd`, `worker.gd`, `GrassShader.tres`, `grass_l0/l1/l2.obj`).
  - [`mobile-survival-craft/v0/first-playable/world/world_content_streamer.gd`](file:///C:/Users/Cliff/code/active_projects/mobile-survival-craft/v0/first-playable/world/world_content_streamer.gd) (351 lines): Deterministic pooled prop/resource node streaming around the player.
- **Research Workspace:** `C:/Users/Cliff/code/active_projects/world-generation-research` — literature map (72 papers) & research templates ([`STATUS.md`](file:///C:/Users/Cliff/code/active_projects/world-generation-research/STATUS.md)); no code yet.
- **Stubs / Minimal Experiments:** `archived_projects/forest-green` (`world.gd` 20 lines, flat tile spawner), `archived_projects/rd-tou` (`terrain_generator.gd` 7-line empty stub), `archived_projects/7-10` (empty `addons/gd-plugins` submodule).

---

## 4. Third-Party Code & Licensing Red Lines (Do Not Copy)

Agents working on `godot-terrain-toolkit` **must not copy** third-party addons or shaders into this repository:
1. **Yugen's `MarchingSquaresTerrain`** (`active_projects/godot-demos` remote branch `origin/experiment/terrain-plugin` and derived `tiny-moba/entities/world/ground.gdshader` on `experiment/combat`).
2. **`dreadpon.spatial_gardener`** (`archived_projects/kitefall` git history `ad31610~1:v6.3.2`).
3. **`wave-function-collapse-go/Blender/generate_adjacency_rules.py`:** [`wave-function-collapse-go/README.md`](file:///C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/README.md) states this script is *"a modified version of Martin Donald's Blender script, available to his Patreons"*. **Do not copy `generate_adjacency_rules.py` verbatim.** If a Blender exporter is included in `tools/blender/`, write a clean-room Blender Python script targeting our `prototype_data.json` schema (or confirm license/permission with the user first).
