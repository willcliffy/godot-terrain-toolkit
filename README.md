# Godot Terrain Toolkit

A collection of **five standalone, pure-GDScript terrain addons** for **Godot 4.7.2** (Forward+), complete with playable 3D demos, a unified headless + GPU test suite, and MIT licensing.

---

## Addons at a Glance

| Addon | Main Node(s) | Rendering & Meshing | Collision | Streaming / LOD | Editor Preview | Best For |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| [**`terrain_voxels`**](addons/terrain_voxels/README.md) | `VoxelTerrain`, `VoxelPlanet` | GPU Marching Cubes (`RenderingDevice` dual-bank compute) + throttled CPU fallback | `ConcavePolygonShape3D` (strided chunks; near-planet collision) | `PLANAR` / `SPHERICAL` chunks around `viewer` + 3-tier `VoxelPlanet` LOD | `@tool` `preview_in_editor` + `regenerate_trigger` | Caves, overhangs, destructible/3D fields, full planets |
| [**`terrain_hex`**](addons/terrain_hex/README.md) | `HexTerrain`, `HexBiomeProfile`, `HexFoliageLayer`, `HexZone3D`, `HexFlattenZone3D`, `HexRoadPath3D`, `HexTreeSkipZone3D` | `WorkerThreadPool` async baked hex `ArrayMesh` (smooth or stepped, biome/water styling, multi-layer foliage + coarse-LOD impostors) | Playable-surface `ConcavePolygonShape3D` on LOD 0 (skirts excluded) | Single-LOD or banded GBT macro-hex LOD + inner-clip shader around `viewer` + LRU cache | `@tool` `preview_in_editor` + `regenerate_trigger` | Stylized strategy/adventure maps, terraced cliffs, authored roads & pads |
| [**`terrain_heightmap`**](addons/terrain_heightmap/README.md) | `HeightmapTerrain`, `NoiseHeightmapSource`, `ImageHeightmapSource` | Threaded CPU grid `ArrayMesh` with edge skirts + optional slope shader | `HeightMapShape3D` or trimesh (`FINITE`); distance-gated trimesh (`STREAMED`) | `FINITE` single mesh (honoring shifted bounds) or `STREAMED` LOD around `viewer` | `@tool` mode-filtered Inspector + `regenerate_trigger` | Classic 2.5D heightfields, authored elevation images, low-end compatibility |
| [**`terrain_clipmap`**](addons/terrain_clipmap/README.md) | `ClipmapTerrain`, `ClipmapSettings` | Procedural GPU nested LOD rings (`ArrayMesh`) + mipmapped vertex-displacement shader | Rolling `HeightMapShape3D` around `viewer` (matching CPU `surface_height`) | World-locked quantized snapping around `viewer` / `Camera3D` | `@tool` live updates via `ClipmapSettings` | Vast open-world draw distances with constant vertex count |
| [**`terrain_wfc`**](addons/terrain_wfc/README.md) | `WfcTerrain`, `WfcTileset`, `WfcModule`, `WfcAdjacencyBuilder`, `WfcSceneMeshExtractor` | Shadow-partitioned `MultiMeshInstance3D` batched modular meshes & extracted scenes (+ batched `live_mode`) | Per-chunk `ConcavePolygonShape3D` (sync or frame-budgeted) | Deterministic 1D-grid / entropy-bucketed 3D AC-3 WFC solver with cell pinning & horizontal capping (`WorkerThreadPool` optional) | `@tool` + `regenerate_trigger` | Procedural castles, cliffs, ruins, and modular 3D block worlds |

---

## Showcase

### `terrain_voxels` — GPU Marching Cubes & Planet LOD
| Planar Heightmap | 3D Caves & Overhangs | Spherical Planet LOD |
| :---: | :---: | :---: |
| ![Planar Heightmap](docs/screenshots/voxels/planar_heightmap.png) | ![Planar Caves](docs/screenshots/voxels/planar_caves.png) | ![Planet Approach](docs/screenshots/voxels/planet_approach.png) |

### `terrain_hex` — GBT Streamed Hex Terrain & Authoring Zones
| Infinite Smooth + Graded Road | Stepped Cliffs (`T` Toggle) | Island & Biomes Subclass |
| :---: | :---: | :---: |
| ![Smooth Hex](docs/screenshots/hex/infinite_smooth_road.png) | ![Stepped Cliffs](docs/screenshots/hex/stepped_cliffs.png) | ![Island Biomes](docs/screenshots/hex/island_biomes.png) |

### `terrain_heightmap` — CPU Heightmaps (`Noise` & `Image` Sources)
| Streamed Noise LOD | Finite Image Heightmap + Water |
| :---: | :---: |
| ![Streamed Noise LOD](docs/screenshots/heightmap/noise_lod_overview.png) | ![Finite Image Heightmap](docs/screenshots/heightmap/image_heightmap.png) |

### `terrain_clipmap` — GPU Geometry Clipmaps
| Procedural GPU Flyover | Debug LOD Rings (`L` Toggle) |
| :---: | :---: |
| ![Clipmap Flyover](docs/screenshots/clipmap/clipmap_flyover.png) | ![Clipmap LOD Rings](docs/screenshots/clipmap/clipmap_lod_rings.png) |

### `terrain_wfc` — Chunked 3D Wave Function Collapse
| Terrain & Castle Overview | Close-Up Detail | Alternate Seed |
| :---: | :---: | :---: |
| ![WFC Overview](docs/screenshots/wfc/terrain_castle_overview.png) | ![WFC Close-Up](docs/screenshots/wfc/terrain_castle_closeup.png) | ![WFC Alternate Seed](docs/screenshots/wfc/alternate_seed.png) |

---

## Quickstart & Installation

### Option A: Use a Single Addon in Your Game
1. Copy the desired `addons/terrain_<name>/` folder into your project's `addons/` directory.
2. Open **Project -> Project Settings -> Plugins** and enable it.
3. Follow the examples in that addon's own `README.md` (every addon is 100% standalone with its own MIT `LICENSE` and zero cross-addon or demo dependencies).

### Option B: Run the Toolkit Demos
Open the repository in **Godot 4.7.2** and press **F5** (runs `res://demos/launcher/launcher.tscn`), or launch directly from the command line:

```powershell
.\godot.ps1 --path . res://demos/launcher/launcher.tscn
```

Common demo controls: **WASD / Q / E** to fly, **Shift** to boost speed, **Right-Click** (or **Tab**) for mouse look, **Esc** to return to the Launcher.

---

## Testing & Verification

Run the full headless test suite across all 5 addons:

```powershell
.\godot.ps1 --headless --path . --script res://tests/run.gd
```

Filter to a single suite or test:

```powershell
.\godot.ps1 --headless --path . --script res://tests/run.gd '--' --filter=wfc
```

Run the benchmark suite across all 5 addons:

```powershell
.\godot.ps1 --headless --path . --script res://tests/bench_run.gd
```

Run the windowed Vulkan GPU verification and compute benchmark scripts:

```powershell
.\godot.ps1 --path . --script res://tests/voxels/windowed/test_voxel_gpu_compute.gd
.\godot.ps1 --path . --script res://tests/voxels/windowed/bench_voxels_gpu.gd
.\godot.ps1 --path . --script res://tests/clipmap/windowed/test_clipmap_gpu.gd
```

Verify that any addon remains 100% isolated and drop-in ready:

```powershell
.\tests\check_addon_isolation.ps1 terrain_voxels
.\tests\check_addon_isolation.ps1 terrain_hex
.\tests\check_addon_isolation.ps1 terrain_heightmap
.\tests\check_addon_isolation.ps1 terrain_clipmap
.\tests\check_addon_isolation.ps1 terrain_wfc
```

---

## Documentation & License

- [`docs/architecture.md`](docs/architecture.md) — Toolkit architecture, addon isolation rules, and shared patterns.
- [`docs/BENCHMARKS.md`](docs/BENCHMARKS.md) — Verified Phase 2 (`R3`–`R5`) speedup measurements and `R6`/`R7` baselines.
- [`docs/REFACTOR_PLAN.md`](docs/REFACTOR_PLAN.md) — Post-M7 refactor plan (API/signal standardization, perf upgrades, and polish).
- [`docs/REVIEW_AND_FOLLOWUPS.md`](docs/REVIEW_AND_FOLLOWUPS.md) — Pre-M6 code review summary, consistency analysis, and follow-up design context.
- [`docs/PLAN.md`](docs/PLAN.md) — Initial M0–M7 milestone plan and completion tracker.
- [`docs/DISCOVERY.md`](docs/DISCOVERY.md) — Source repository inventory and provenance record.
- [`LICENSE`](LICENSE) — MIT License.
