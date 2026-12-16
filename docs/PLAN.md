# Godot Terrain Toolkit — Autonomous Implementation Plan

> **Status:** Ready for review (no code scaffolded yet).
> **Engine & Stack:** Godot `4.7.2` (standard, non-.NET), **pure GDScript** + `.gdshader` / `.glsl` compute shaders only (no Rust/C#/GDExtension runtime dependencies).
> **Source Inventory:** See [`docs/DISCOVERY.md`](DISCOVERY.md) for all verified source paths, branch names, line counts, and licensing red lines.

---

## Milestone Status Tracker

Update this table as each milestone finishes verification:

| Milestone | Scope | Status | Verification Command |
| :--- | :--- | :--- | :--- |
| **M0** | Repo skeleton, `./godot.sh`, unified test runner, launcher | `done` | `./godot.sh --headless --path . --script res://tests/run.gd -- --self-check` |
| **M1** | `addons/terrain_voxels` (GPU/CPU Marching Cubes + Planet LOD) | `pending` | `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=voxels` + GPU windowed check + screenshots |
| **M2** | `addons/terrain_hex` (GBT Hex Terrain, LOD, LRU, Roads, Zones) | `pending` | `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=hex` + screenshots |
| **M3** | `addons/terrain_heightmap` (CPU Noise/Image Heightfields + LOD) | `pending` | `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=heightmap` + screenshots |
| **M4** | `addons/terrain_clipmap` (Procedural GPU Clipmap + Collision) | `pending` | `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=clipmap` + GPU windowed check + screenshots |
| **M5** | `addons/terrain_wfc` (Pure-GDScript Chunked 3D WFC) | `pending` | `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=wfc` + screenshots |
| **M6** | Code review, simplification & cross-addon consistency pass | `pending` | Full test suite + isolation checks + `docs/REVIEW_AND_FOLLOWUPS.md` |
| **M7** | Final integration, isolation QA across all 5 addons, docs | `pending` | Full test suite + isolation check + launcher load |

---

## 1. Repository Layout & Naming Conventions

### 1.1 Directory Structure

```text
godot-terrain-toolkit/
├── project.godot                     # Godot 4.7.2 host project (demos + test runner)
├── godot.sh                          # Managed Godot 4.7.2 runner (from dph/godot.sh)
├── README.md                         # Toolkit overview, comparison table, install & testing guide
├── LICENSE                           # MIT License
├── .gitignore
├── .gitattributes
├── addons/                           # Self-contained drop-in Godot plugins
│   ├── terrain_voxels/               # GPU + CPU marching cubes, density sources, planet LOD
│   ├── terrain_hex/                  # GBT hex-grid streaming, multi-LOD, LRU cache, roads, zones
│   ├── terrain_heightmap/            # CPU noise & image heightfields, chunked LOD, HeightMapShape3D
│   ├── terrain_clipmap/              # Procedural nested-ring GPU clipmap + rolling collision
│   └── terrain_wfc/                  # Pure-GDScript chunked 3D WFC + Godot-native adjacency builder
├── demos/                            # Showcase scenes + sample assets (never inside addons/)
│   ├── launcher/                     # Menu scene linking all addon demos
│   ├── voxels/                       # Planar heightmap, 3D caves/overhangs, spherical planet flight
│   ├── hex/                          # Infinite hex w/ roads & zones; bounded island/biomes demo
│   ├── heightmap/                    # Streamed noise LOD, image heightmap, mesh-build visualizer
│   ├── clipmap/                      # Infinite GPU clipmap flyover
│   └── wfc/                          # Live chunked 3D WFC viewer + Godot-built terrain/castle tileset
├── tests/                            # Unified headless + windowed verification suite
│   ├── run.gd                        # SceneTree runner (`--filter=`, `--self-check`, timeout)
│   ├── test_case.gd                  # Base assertion/async helper class
│   ├── check_addon_isolation.gd      # Verifies an isolated addon loads cleanly with 0 missing deps
│   ├── screenshot_capture.gd         # Reusable windowed viewport PNG capture helper for M1–M5 demos
│   ├── voxels/
│   ├── hex/
│   ├── heightmap/
│   ├── clipmap/
│   └── wfc/
└── docs/
    ├── DISCOVERY.md
    ├── PLAN.md
    ├── REVIEW_AND_FOLLOWUPS.md       # Per-addon review findings, applied fixes & major refactor proposals (added in M6)
    ├── architecture.md               # Cross-addon conventions & performance notes (added in M7)
    └── screenshots/                  # Curated demo screenshots per terrain addon (voxels/, hex/, heightmap/, clipmap/, wfc/)
```

### 1.2 Consolidated Public `class_name` Mapping

Generic names from the prototype repos (`World`, `Chunk`, `Planet`, `Map`, `Cell`) are renamed to collision-safe public `class_name`s. Internal helper scripts remain **anonymous** (loaded via relative `const Helper := preload("...")`) so they do not pollute users' global class namespace.

| Addon Folder | Source Origin | Public `class_name`s |
| :--- | :--- | :--- |
| `addons/terrain_voxels/` | `dph/godot/addons/Tessellate/Terrain` | `VoxelTerrain`, `VoxelTerrainSettings`, `VoxelDensitySource`, `VoxelHeightmapDensity`, `VoxelNoise3DDensity`, `VoxelPlanetDensity`, `VoxelMarchingCubesCPU`, `VoxelMarchingCubesGPU`, `VoxelMarchingCubesTables`, `VoxelPlanet`, `VoxelPlanetConfig`, `VoxelPlanetLodTier` |
| `addons/terrain_hex/` | `mobile-survival-craft/addons/ColdBeacon` | `HexTerrain`, `HexTerrainChunk`, `HexFlattenZone3D`, `HexRoadPath3D`, `HexTreeSkipZone3D` |
| `addons/terrain_heightmap/` | `Kilnwood*`, `biomessandbox`, `godot-demos` `HeightmapTerrain` | `HeightmapTerrain`, `HeightmapSource`, `NoiseHeightmapSource`, `ImageHeightmapSource` |
| `addons/terrain_clipmap/` | `godot-clipmap-terrain` | `ClipmapTerrain`, `ClipmapSettings` |
| `addons/terrain_wfc/` | `live-wave-function-collapse` + `wave-function-collapse-go` (clean-room Godot builder) | `WfcTerrain`, `WfcTileset`, `WfcModule`, `WfcPrototype`, `WfcAdjacencyBuilder` |

### 1.3 Cross-Addon Conventions (Consistency Without Coupling)

Each addon must be **100% independent** (users copy any single `addons/terrain_*/` folder and enable it). Consistency comes from shared design conventions, not a mandatory base plugin:
- **Relative `preload()` only** inside `addons/terrain_*/` (never hardcode `res://addons/...` or `res://demos/...` inside an addon script).
- **Zero heavy assets inside `addons/`**: sample `.glb` tilesets, heightmap `.png`s, tree models, and demo skyboxes live in `demos/`.
- **Deterministic seeding**: equal settings/seed must produce identical geometry and collision across runs and peers.
- **Headless-safe**: collision generation and density/height sampling work under `godot --headless` without requiring a GPU or `RenderingDevice`.
- **Editor friendly**: `@tool` preview + `regenerate` / rebuild triggers where helpful, without leaking editor-only debug nodes into runtime builds.
- **Code provenance & clean-room rule:** Only Cliff's own code identified in `docs/DISCOVERY.md` or clean-room implementations written specifically for this repository may be included. Strictly **no** third-party scripts, shaders, or assets (including Martin Donald's Blender adjacency script, Yugen's `MarchingSquaresTerrain`, and `dreadpon.spatial_gardener`).

---

## 2. Universal Definition of Done (Applies to M1–M5)

An addon milestone is **only** complete when all 7 checks pass:
1. **Self-contained plugin:** `addons/terrain_<name>/` contains `plugin.cfg`, `plugin.gd`, and `README.md` (with quickstart, exported properties, and public API), uses only relative `preload()` paths, and has zero cross-addon or `demos/` references.
2. **Clean Godot load:** Running Godot `4.7.2` headless reports zero `SCRIPT ERROR:` or `ERROR:` lines.
3. **Headless tests pass:** `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=<name>` exits `0` with all tests passing.
4. **Windowed GPU check passes (where applicable):** Shader/compute addons (`terrain_voxels`, `terrain_clipmap`) compile pipelines and render non-empty geometry in a windowed Godot check without Vulkan/shader errors.
5. **Drop-in isolation check passes:** Copying only `addons/terrain_<name>/` into a temporary clean Godot `4.7.2` project (with no other repo files) loads the plugin and instantiates its public classes cleanly in headless Godot with exit code `0`.
6. **Showcase demo works:** At least one playable scene under `demos/<name>/` loads cleanly (0 errors) and is registered in `demos/launcher/`.
7. **Curated screenshots & visual inspection:**
   - Capture 2–3 distinct, well-framed screenshots of the addon's demo scene(s) into `docs/screenshots/<name>/` (e.g., wide overview, close-up, and/or alternate mode such as stepped vs. smooth, caves vs. planet, or LOD ring debug) and link them in `addons/terrain_<name>/README.md`.
   - **Visual inspection loop:** Inspect every captured PNG directly (read the image) and fix any obvious visual or framing issues. **Start by tuning exported parameters, lighting/materials, or moving the camera rather than assuming a code bug**; only change terrain generation/shader code if inspection reveals an actual defect. Re-capture after fixes so saved screenshots reflect the final state.

---

## 3. Milestones, Tasks & Acceptance Criteria

### Milestone 0 — Repo Skeleton, Godot Wrapper & Unified Test Runner

**Tasks:**
- Copy [`dph/godot.sh`](file:///C:/Users/Cliff/code/active_projects/dph/godot.sh) to `./godot.sh` (ensure LF line endings via `.gitattributes`) and verify Godot `4.7.2` resolves.
- Create `project.godot` (Godot `4.7` Forward Plus, `demos/launcher/launcher.tscn` main scene), `.gitignore`, `.gitattributes`, `LICENSE` (MIT), and initial `README.md`.
- Build `tests/test_case.gd` (based on `dph/godot/tests/test_case.gd`) and `tests/run.gd` supporting recursive `res://tests/<suite>/test_*.gd` discovery, `--filter=<substr>`, `--self-check` (and `--self-check-fail`), per-test timeout, and strict `0`/`1` exit codes.
- Build `tests/check_addon_isolation` helper script (copies a target `addons/<name>/` into a clean temp Godot `4.7.2` project, enables the plugin, loads all `.gd`/`.gdshader`/`.glsl` files and instantiates registered types under `--headless`, fails on any error/warning).
- Build `tests/screenshot_capture.gd` — a reusable windowed Godot viewport capture helper (waits for scene/streaming readiness or frame budget, positions camera(s) at requested viewpoints, saves PNGs under `docs/screenshots/<addon>/`, exits `0` with zero errors).
- Build minimal `demos/launcher/launcher.tscn` + `launcher.gd` scene hub.

**Acceptance Criteria:**
- `./godot.sh --version` reports `4.7.2`.
- `./godot.sh --headless --path . --script res://tests/run.gd -- --self-check` exits `0`.
- `./godot.sh --headless --path . --quit` loads `project.godot` and `demos/launcher/launcher.tscn` with `0` script/engine errors.
- `tests/screenshot_capture.gd` smoke-captures a windowed PNG of `demos/launcher/launcher.tscn` cleanly with exit code `0` (verified and cleaned up or retained in `tests/`).

---

### Milestone 1 — `addons/terrain_voxels` (GPU/CPU Marching Cubes + Planet LOD)
*Can run in parallel with M2 once M0 is done.*

**Primary Source:** `C:/Users/Cliff/code/active_projects/dph/godot/addons/Tessellate/Terrain/`

**Tasks:**
- Migrate all marching cubes, density, and planet LOD files into `addons/terrain_voxels/` with refactored `Voxel*` `class_name`s (Section 1.2) and relative `preload()` paths.
- Decouple from `dph`-specific project settings (`ProjectSettings.get_setting("terrain/marching_cubes_enabled", true)` can stay optional or become an exported `enabled` flag on `VoxelTerrain`).
- Ensure `VoxelPlanet` works standalone out of the box (if no external `host` is passed for multi-planet near-slot arbitration, default to allowing near tier on the planet itself, while keeping the optional `host` hook for multi-planet systems).
- Create `addons/terrain_voxels/plugin.cfg`, `plugin.gd` (registering `VoxelTerrain` and `VoxelPlanet` custom types or documented `@tool` nodes), and `README.md`.
- Port `dph` terrain tests into `tests/voxels/`:
  - `test_planar_fixtures.gd` (heightmap & 3D noise density + collision + surface continuity)
  - `test_planet_density.gd` (bounds, falloff, unit-noise bound proof)
  - `test_spherical_streaming.gd` (3D ball streaming, viewer add/remove, headless collision-only mode)
  - `test_planet_lod.gd` (far/mid/near tier transitions, hysteresis, async mid-build token invalidation)
  - `test_planet_look.gd` (surface/atmosphere shader parameters & uniforms)
  - `windowed/test_voxel_gpu_compute.gd` (verifies `VoxelMarchingCubesGPU` initializes `RenderingDevice`, runs `marching_cubes.glsl`, and produces non-empty meshes with unit normals).
- Create 3 demo scenes under `demos/voxels/`:
  1. `planar_heightmap_demo.tscn` (`VoxelHeightmapDensity`)
  2. `planar_caves_demo.tscn` (`VoxelNoise3DDensity` with overhangs/caves + fly camera)
  3. `planet_flight_demo.tscn` (`VoxelPlanet` far-to-near approach + atmosphere)
- Capture & visually inspect 3 distinct screenshots in `docs/screenshots/voxels/` (`planar_heightmap.png`, `planar_caves.png`, `planet_approach.png`), tuning camera/lighting/settings first if anything looks off.

**Acceptance Criteria:**
- Universal DoD (1–7) satisfied.
- `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=voxels` passes 100% of test cases.
- Windowed GPU check confirms `VoxelMarchingCubesGPU` builds valid vertex/normal buffers without Vulkan validation or shader compile errors.
- 3 curated screenshots saved in `docs/screenshots/voxels/` and visually verified.
- Isolation check passes for `addons/terrain_voxels`.

---

### Milestone 2 — `addons/terrain_hex` (Hex-Grid Streamed Terrain)
*Can run in parallel with M1 once M0 is done.*

**Primary Source:** `C:/Users/Cliff/code/active_projects/mobile-survival-craft/addons/ColdBeacon/`

**Tasks:**
- Migrate `world_lattice.gd`, `world_geometry.gd`, `world.gd`, `chunk.gd`, `flatten_zone.gd`, `road_path.gd`, `tree_skip_zone.gd`, and `WORLD_PLAN.md` (updated for new names) into `addons/terrain_hex/`.
- Rename files cleanly (`hex_lattice.gd`, `hex_geometry.gd`, `hex_terrain.gd`, `hex_chunk.gd`, `hex_flatten_zone.gd`, `hex_road_path.gd`, `hex_tree_skip_zone.gd`) and update public `class_name`s (`HexTerrain`, `HexTerrainChunk`, `HexFlattenZone3D`, `HexRoadPath3D`, `HexTreeSkipZone3D`).
- Keep internal `hex_lattice.gd` / `hex_geometry.gd` anonymous in the inheritance chain (loaded via relative `extends "hex_geometry.gd"` / `preload("hex_chunk.gd")`), preserving `base_noise(w)` and `cell_color(coord)` virtual extension seams.
- Create `plugin.cfg`, `plugin.gd`, and `addons/terrain_hex/README.md`.
- Port all 5 ColdBeacon tests + benchmark into `tests/hex/` conforming to `TestCase` (`test_partition.gd`, `test_world.gd`, `test_zone_edits.gd`, `test_road.gd`, `test_orphan_repro.gd`) plus a runnable `bench_hex.gd`.
- Build 2 demo scenes under `demos/hex/`:
  1. `infinite_hex_demo.tscn` — infinite GBT hex streaming with smooth/stepped runtime toggle, `HexRoadPath3D`, `HexFlattenZone3D`, `HexTreeSkipZone3D`, and simple MultiMesh trees.
  2. `island_biomes_demo.tscn` — ported from `mobile-survival-craft`'s `IslandPlan` + `IslandWorld` showing how to subclass `HexTerrain` via `base_noise()` and `cell_color()` for bounded islands and biome bands.
- Capture & visually inspect 3 distinct screenshots in `docs/screenshots/hex/` (`infinite_smooth_road.png`, `stepped_cliffs.png`, `island_biomes.png`), tuning camera/lighting/params first if anything looks off.

**Acceptance Criteria:**
- Universal DoD (1–7) satisfied.
- `./godot.sh --headless --path . --script res://tests/run.gd -- --filter=hex` passes all partition, world streaming/collision, smooth/stepped rebake, zone edit, road grading, and zero-orphan tests.
- 3 curated screenshots saved in `docs/screenshots/hex/` and visually verified.
- Isolation check passes for `addons/terrain_hex`.

---

### Milestone 3 — `addons/terrain_heightmap` (CPU Heightmap Terrain)
*Can run in parallel with M4 and M5.*

**Sources:** `KilnwoodCPUTerrain`, `biomessandbox/addons/KilnwoodTerrain`, `KilnwoodCPUTerrainSimple`, `godot-demos:experiment/procedural-terrain` (`HeightmapTerrain`), `godotterraindemo` (reference for visualizer demo).

**Tasks:**
- Design clean pure-GDScript CPU heightmap architecture:
  - `HeightmapSource` (`Resource` base) + `NoiseHeightmapSource` (`FastNoiseLite` + amplitude/base height) + `ImageHeightmapSource` (`Texture2D` with bilinear interpolation, UV scaling, clamp/repeat wrapping).
  - `HeightmapTerrain` (`@tool Node3D`):
    - Supports both **finite single-mesh/grid mode** (with optional `HeightMapShape3D` collider, matching `godot-demos` `HeightmapTerrain`) and **infinite/streamed chunked LOD mode** around `viewers`/active camera using Godot's `WorkerThreadPool`.
    - Fixes Kilnwood's gaps: **unloads distant chunks** outside `unload_radius` (with hysteresis), prevents LOD border cracks via **chunk skirts** or neighbor-matched edge steps, and exposes `surface_height(x, z) -> float` + `surface_normal(x, z) -> Vector3`.
  - Write a clean code shader `heightmap_slope.gdshader` (slope/height tinting replacing Kilnwood's `VisualShader` `.tres`, with optional biome/noise weighting).
- Create `plugin.cfg`, `plugin.gd`, and `addons/terrain_heightmap/README.md`.
- Write tests in `tests/heightmap/`:
  - `test_heightmap_sources.gd` (bilinear image interpolation, wrap vs. clamp, noise determinism)
  - `test_heightmap_streaming.gd` (chunk load/unload hysteresis, zero leaked nodes, `surface_height` vs. mesh/collider accuracy, `HeightMapShape3D` & trimesh collision, LOD skirt continuity).
- Create demos under `demos/heightmap/` (copying sample `wgen_1.png`/`wgen_2.png` into `demos/heightmap/assets/`):
  1. `noise_lod_demo.tscn` (streamed infinite CPU heightmap with slope shader)
  2. `image_heightmap_demo.tscn` (finite `ImageHeightmapSource` + `HeightMapShape3D`)
- Capture & visually inspect 2–3 distinct screenshots in `docs/screenshots/heightmap/` (`noise_lod_overview.png`, `image_heightmap.png`, and optionally `lod_closeup.png`), tuning camera/lighting/params first if anything looks off.

**Acceptance Criteria:**
- Universal DoD (1–7) satisfied.
- Streaming test confirms chunks unload cleanly beyond `unload_radius` (fixing Kilnwood's leak) and `surface_height(x, z)` matches generated vertex heights within float tolerance.
- Curated screenshots saved in `docs/screenshots/heightmap/` and visually verified.
- Isolation check passes for `addons/terrain_heightmap`.

---

### Milestone 4 — `addons/terrain_clipmap` (Procedural GPU Clipmap Terrain)
*Can run in parallel with M3 and M5.*

**Primary Source:** `C:/Users/Cliff/code/archived_projects/godot-clipmap-terrain/`

**Tasks:**
- Replace the 9.5 MB static `clipmap.obj` with a procedural `ClipmapMeshBuilder` that constructs nested LOD rings (central dense grid + concentric `2x`-stride rings + degenerate/skirt seam stitching between ring levels) parameterized by `grid_resolution` and `ring_count`.
- Implement `ClipmapTerrain` (`@tool Node3D`) + `ClipmapSettings` (`Resource`):
  - World-locked **quantized grid snapping** around the active viewer/camera (`snapped` to the coarsest active vertex step so height samples never "swim" on movement—fixing `map.gd`'s zero `snap_step_vector`).
  - `clipmap.gdshader` in Godot `4.7.2` syntax: world-space heightmap texture/noise sampling in `vertex()`, analytic/central-difference normals (no baked normal map required, optional detail normal map), slope/altitude shading, and optional debug LOD-ring coloring.
  - Rolling local `HeightMapShape3D` collision centered near the viewer + CPU `surface_height(x, z)` matching GPU displacement within tolerance.
- Create `plugin.cfg`, `plugin.gd`, and `addons/terrain_clipmap/README.md`.
- Write tests in `tests/clipmap/`:
  - `test_clipmap_mesh.gd` (ring count, vertex counts, power-of-2 ring scaling, zero degenerate/NaN vertices, seam alignment)
  - `test_clipmap_snapping.gd` (quantized snapping invariance + CPU `surface_height` + local `HeightMapShape3D` alignment)
  - `windowed/test_clipmap_gpu.gd` (shader compiles cleanly and renders without errors).
- Create demo `demos/clipmap/clipmap_demo.tscn` (flyover camera + toggleable wireframe/LOD-ring debug view).
- Capture & visually inspect 2–3 distinct screenshots in `docs/screenshots/clipmap/` (`clipmap_flyover.png`, `clipmap_lod_rings.png`), tuning camera/shader params/lighting first if anything looks off.

**Acceptance Criteria:**
- Universal DoD (1–7) satisfied.
- Zero `.obj` binary mesh dependency; clipmap rings build procedurally in < 50 ms.
- Windowed GPU check compiles `clipmap.gdshader` cleanly with 0 shader errors.
- Curated screenshots saved in `docs/screenshots/clipmap/` and visually verified.
- Isolation check passes for `addons/terrain_clipmap`.

---

### Milestone 5 — `addons/terrain_wfc` (Pure-GDScript Chunked 3D WFC)
*Can run in parallel with M3 and M4.*

**Sources:** `C:/Users/Cliff/code/archived_projects/live-wave-function-collapse/` (Rust `driver.rs`, `collapser.rs`, `map.rs`, `chunk.rs`, `cell.rs`, `prototype.rs`, `chunk_test.rs`) + `C:/Users/Cliff/code/archived_projects/wave-function-collapse-go/` (JSON schema & top/bottom boundary constraint model). **Do not** copy `Blender/generate_adjacency_rules.py` (third-party attribution) or external `.glb` assets.

**Tasks:**
- Port the Rust WFC solver core to **pure GDScript**:
  - `WfcPrototype`, `WfcModule`, & `WfcTileset` (`Resource`s) plus optional `prototype_data.json` loader supporting 6-direction adjacency (`posX`, `negX`, `posY`, `negY`, `posZ`, `negZ`, `valid_neighbours`), `weight`, `mesh_name`, `mesh_rotation`, `constrain_to`, `constrain_from`, and empty sentinel (`-1` / `p-1`).
  - Pure solver (`WfcCell`, `WfcChunk`, `WfcMap`): bitmask/integer-indexed possibilities for fast propagation (avoiding slow dictionary/string-array cloning), lowest-entropy selection with seeded `RandomNumberGenerator`, weighted prototype selection, top/bottom/side boundary constraints, and **contradiction handling** (bounded per-chunk retry/reset instead of leaving broken empty cells).
  - `WfcTerrain` (`Node3D`): runs solver asynchronously on `WorkerThreadPool` (or synchronously in headless deterministic mode), emits `chunk_completed` / `cells_changed` / `generation_completed` signals, supports both **instant batched mesh placement** (multi-mesh or scene instances per chunk) and **live step-by-step collapse visualization** (`step_budget_per_frame`), plus optional collision generation.
- Build a **clean-room Godot-native Tileset & Adjacency Calculator (`WfcAdjacencyBuilder`)** inside `addons/terrain_wfc/` (zero Blender dependency):
  1. **Socket / Face-Tag Mode:** Authors configure `WfcModule` resources (mesh/scene, `weight`, `allow_rotations`, vertical/boundary `constrain_to`/`constrain_from`, and 6-face socket tags with symmetric vs. mirrored/paired socket matching); `WfcAdjacencyBuilder` expands Y-rotations (`0°`/`90°`/`180°`/`270°`) and computes all 6-direction `valid_neighbours` into a `WfcTileset`.
  2. **Automatic Mesh-Boundary Matching Mode:** Clean-room pure-GDScript analyzer inspecting boundary vertices on each of the 6 unit-cube faces of modular `ArrayMesh`es (via surface vertex arrays / `MeshDataTool`, quantized to configurable tolerance) to auto-infer compatible face signatures and adjacency rules directly inside Godot.
  - Provide an inspector `@tool` rebuild button (or editor utility) on `WfcTileset` so users can author and preview adjacency rules directly in the Godot editor.
- Build a **custom Godot-authored/procedural demo tileset** in `demos/wfc/` (zero third-party `.glb`s), mixing:
  - **Terrain building blocks:** flat grass ground, cliff face, cliff outer/inner corners, sloped ramp, solid earth fill, and empty air.
  - **Castle-like structures:** stone wall, tower/wall corner, battlement/crenellation, archway/gate, courtyard floor, and keep/tower cap — connected to terrain sockets so structures sit naturally on plateaus and cliffs.
- Create `plugin.cfg`, `plugin.gd`, and `addons/terrain_wfc/README.md`.
- Write tests in `tests/wfc/`:
  - `test_wfc_adjacency.gd` (rotation socket permutation, symmetric vs. paired socket rules, clean-room mesh-boundary signature matching)
  - `test_wfc_chunks.gd` (ported from `chunk_test.rs`: chunk bounds, overlaps, neighbor queries)
  - `test_wfc_solver.gd` (deterministic seed reproducibility, 100% adjacency validity on every collapsed 6-neighbor pair on the terrain+castle tileset, top/bottom boundary constraints, contradiction recovery/retry, overlapping multi-chunk consistency).
- Create demo `demos/wfc/wfc_demo.tscn` (interactive seed/size controls + toggle between live collapse animation and fast chunked build using the Godot-built terrain+castle tileset).
- Capture & visually inspect 2–3 distinct screenshots in `docs/screenshots/wfc/` (`terrain_castle_overview.png`, `terrain_castle_closeup.png`, and/or `alternate_seed.png`), tuning camera/lighting/module weights first if anything looks off.

**Acceptance Criteria:**
- Universal DoD (1–7) satisfied.
- Zero Rust/GDExtension binaries, zero Blender scripts, and zero third-party meshes/code required.
- `WfcAdjacencyBuilder` derives valid adjacency rules for the custom Godot terrain+castle tileset (both socket-based and mesh-boundary checks tested).
- All `tests/wfc/` tests pass headless, asserting every adjacent cell pair in generated maps satisfies `valid_neighbours`.
- Curated screenshots saved in `docs/screenshots/wfc/` and visually verified.
- Isolation check passes for `addons/terrain_wfc`.

---

### Milestone 6 — Code Review, Simplification & Cross-Addon Consistency Pass
*Runs after M1–M5 are all verified, before M7 final packaging.*

**Tasks:**
- **Per-addon review passes** (one focused review pass per addon: `terrain_voxels`, `terrain_hex`, `terrain_heightmap`, `terrain_clipmap`, `terrain_wfc`) auditing:
  - **Structure & simplification:** dead code, redundant abstractions, overly complex threading/state lifecycles, script clarity.
  - **Performance:** hot-path allocations, mesh/collision build cost, redundant chunk rebuilds, shader cost.
  - **Ergonomics:** Inspector `@export_group` organization, sensible defaults, `##` doc comments, `_get_configuration_warnings()`, signal clarity, and error messages.
- **Cross-addon consistency audit** across all 5 addons:
  - Explicitly evaluate *what is consistent today, what could be consistent, and what should (or should not) be unified* — covering viewer/focus tracking, `Settings` `Resource` vs. direct exports, `surface_height(x, z)` / query contracts, `@tool` preview & `regenerate()`, collision layers/toggles, determinism/seed conventions, and signal naming.
- **Apply vs. record split:**
  - **Automatically apply** obvious, safe, low-risk simplification, ergonomics, and performance fixes directly across the addons. Re-run all affected tests, isolation checks, and refresh any affected screenshots to verify zero regressions.
  - **Record** any major/breaking refactors, optional shared-interface ideas, or open design decisions in `docs/REVIEW_AND_FOLLOWUPS.md` (with pros/cons and concrete recommendations) for Cliff's review and follow-up after the autonomous run.

**Acceptance Criteria:**
- All 5 addons have been individually reviewed and cross-compared.
- `docs/REVIEW_AND_FOLLOWUPS.md` documents per-addon findings, auto-applied improvements, cross-addon consistency analysis ("is / could / should"), and deferred major refactor proposals.
- Full headless test suite, windowed GPU checks, and all 5 drop-in isolation checks pass after all applied fixes; any visually affected screenshots are refreshed and re-inspected.

---

### Milestone 7 — Final Integration, Cross-Addon QA & Docs Polish

**Tasks:**
- Wire all 5 addon demos into `demos/launcher/launcher.tscn` with descriptions and clean scene switching.
- Finalize root [`README.md`](../README.md) with:
  - Feature/use-case comparison table across all 5 addons (`terrain_voxels`, `terrain_hex`, `terrain_heightmap`, `terrain_clipmap`, `terrain_wfc`)
  - Curated screenshot showcase linking `docs/screenshots/<addon>/*.png` (and ensure each addon `README.md` embeds/links its own screenshots)
  - Single-addon installation instructions ("copy `addons/terrain_*/` into your project")
  - Running demos and headless/windowed test commands.
- Add `docs/architecture.md` summarizing shared patterns, coordinate conventions, and collision strategies.
- Verify `docs/REVIEW_AND_FOLLOWUPS.md` is complete and accurate.
- Run full verification pass:
  - Full headless test suite (`./godot.sh --headless --path . --script res://tests/run.gd`)
  - Windowed GPU checks (`terrain_voxels`, `terrain_clipmap`)
  - Automated drop-in isolation test on all 5 `addons/terrain_*/` directories
  - Verify zero third-party code or asset leakage (`MarchingSquaresTerrain`, `spatial_gardener`, Martin Donald's Blender script, or external `.glb`s).

**Acceptance Criteria:**
- Every test in `tests/` passes with exit code `0` and zero Godot `ERROR:`/`SCRIPT ERROR:` lines.
- All 5 isolation checks pass.
- All launcher & addon demo scenes load cleanly and all curated screenshots are present under `docs/screenshots/`.

---

## 4. Autonomous Execution & Subagent Delegation Guide

### 4.1 Execution Order (DAG)

```text
M0 (Repo skeleton + test runner + screenshot helper)
 ├──▶ M1 (terrain_voxels)  ──┐
 └──▶ M2 (terrain_hex)     ──┼──▶ M3 (terrain_heightmap) ──┐
                             ├──▶ M4 (terrain_clipmap)   ──┼──▶ M6 (Review & Simplification) ──▶ M7 (Final QA + Docs)
                             └──▶ M5 (terrain_wfc)       ──┘
```

- **Parallelization:** After M0 is verified, `M1` and `M2` touch completely disjoint directories (`addons/terrain_voxels/`, `demos/voxels/`, `tests/voxels/`, `docs/screenshots/voxels/`) and can be delegated to parallel subagents using `workspace: "inherit"` (or `"share"` if concurrent `godot` runs contend on `.godot/` cache). Likewise, `M3`, `M4`, and `M5` are mutually disjoint and can run in parallel.
- **Project registration rule:** Parallel subagents must **not** concurrently edit `project.godot` (e.g., enabling plugins) or `demos/launcher/`. Keep `project.godot` minimal (no `autoload` dependencies needed by addons) and wire `demos/launcher/` entries sequentially or during M7.

### 4.2 Subagent Operating Rules

1. **Read first:** Always read `docs/DISCOVERY.md`, this `docs/PLAN.md`, and the exact canonical source files before writing code.
2. **Never mutate source repos:** Treat `C:/Users/Cliff/code/active_projects/*` (other than `godot-terrain-toolkit`) and `C:/Users/Cliff/code/archived_projects/*` as strictly read-only.
3. **Verify before declaring done:** Every milestone subagent must run its addon's headless tests and drop-in isolation check against Godot `4.7.2` and include the exact command output in its completion report. For `M1`–`M5`, subagents must also capture and visually inspect their demo screenshots (`docs/screenshots/<addon>/`), tuning exported settings/lighting/camera first before assuming a code bug.
4. **Update tracker:** Mark the milestone `done` in the Milestone Status Tracker at the top of `docs/PLAN.md` upon verification.
5. **Escalate blockers:** Stop and report if Godot `4.7.2` binary/export setup fails, a windowed GPU check fails due to environment/driver limits, or any potential third-party code provenance question arises.

---

## 5. Deferred Backlog (Post-M7)

- **`addons/terrain_scatter`:** Cross-terrain grass LOD & prop/tree streaming (synthesizing `kitefall/alpha_1/v0.0.1` grass/trees, `GrassDemo2` shader, and `mobile-survival-craft`'s `WorldContentStreamer`) via a generic height/raycast sampler interface.
- **Outdoor Arena / Semantic Generators:** Extracting reusable Voronoi/Mesa/Terraced polygon-to-SDF terrain utilities from `gauntlet` and semantic-map blockout from `open-gauntlet-terrain-demo`.
- **Runtime Voxel Editing Overlay:** `VoxelDensitySource` wrapper for runtime CSG/brush terrain sculpting on `terrain_voxels`.
