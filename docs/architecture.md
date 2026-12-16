# Architecture & Contributor Guide

`godot-terrain-toolkit` packages five distinct procedural terrain systems as **self-contained, MIT-licensed, pure-GDScript** addons for **Godot 4.7.2** (Forward+).

---

## 1. Repository Layout

```text
godot-terrain-toolkit/
├── addons/
│   ├── terrain_voxels/      # GPU/CPU Marching Cubes + Spherical Planet LOD
│   ├── terrain_hex/         # GBT hex-lattice streamed terrain, zones, roads, trees
│   ├── terrain_heightmap/   # Threaded CPU heightmap terrain (Finite & Streamed LOD)
│   ├── terrain_clipmap/     # Nested-ring GPU geometry clipmap + rolling collision
│   └── terrain_wfc/         # Chunked 3D Wave Function Collapse + mesh adjacency builder
├── demos/
│   ├── launcher/            # Main scene UI launching all 9 playable demos
│   ├── shared/              # FlyCamera + DemoHUD helpers (demos only, never imported by addons)
│   ├── voxels/
│   ├── hex/
│   ├── heightmap/
│   ├── clipmap/
│   └── wfc/
├── tests/
│   ├── run.gd               # Unified headless test runner (--filter= supported)
│   ├── test_case.gd         # Base test fixture & assertion helpers
│   ├── bench_run.gd         # Unified headless benchmark runner (--filter= / --out= JSON)
│   ├── bench_case.gd        # Base benchmark timing & percentile summary helper
│   ├── iso_probe.gd         # Addon isolation resource-loading probe
│   ├── check_addon_isolation.ps1
│   ├── screenshot_capture.gd
│   └── <addon>/             # Per-addon unit suites, bench_*.gd, and windowed GPU tests
├── docs/
│   ├── DISCOVERY.md         # Source repository inventory & provenance log
│   ├── PLAN.md              # Initial M0–M7 milestone plan
│   ├── REVIEW_AND_FOLLOWUPS.md
│   ├── REFACTOR_PLAN.md     # Post-M7 R1–R7 refactor & benchmarking plan
│   ├── BENCHMARKS.md        # Verified Phase 2 speedup measurements & baselines
│   ├── architecture.md      # This file
│   └── screenshots/         # Curated visual verification gallery (.gdignore'd by Godot)
└── project.godot
```

---

## 2. Addon Isolation Contract

Every addon under `addons/terrain_<name>/` is designed to be dropped independently into any Godot 4.7.2 project:

1. **Zero cross-addon dependencies:** Addons never reference `res://demos/`, `res://tests/`, or sibling `res://addons/terrain_*/` paths.
2. **Relative `preload()` internally:** Scripts preload sibling modules with relative paths (`preload("wfc_cell.gd")`, `preload("clipmap_mesh_builder.gd")`) so moving or renaming folders doesn't break imports, and expose public entry points via `class_name`.
3. **Pure GDScript + `.gdshader` / `.glsl`:** No GDExtension binaries, Rust/Go build steps, or Blender plugins are required.
4. **Minimal footprint inside `addons/`:** Heavy textures, sky/environment presets, and sample demo scenes stay in `demos/`.
5. **Automated enforcement:** `.\tests\check_addon_isolation.ps1 <addon>` validates `plugin.cfg`, `plugin.gd`, `README.md`, bans forbidden `res://demos/` and `res://addons/` strings inside `.gd`/`.gdshader`/`.glsl`/`.tscn`/`.tres`, and runs `tests/iso_probe.gd` to load every resource in the addon cleanly inside Godot.

---

## 3. Subsystem Design Patterns

### Standardized Cross-Addon API Conventions (`R1`–`R6`)
All five terrain nodes (`VoxelTerrain`, `VoxelPlanet`, `HexTerrain`, `HeightmapTerrain`, `ClipmapTerrain`, `WfcTerrain`) share:
- **Viewer Tracking:** Single-player-first `@export var viewer: Node3D` with active `Camera3D` runtime fallback (`VoxelTerrain` and `HeightmapTerrain` retain `add_viewer()` / `remove_viewer()` for optional multi-viewer servers).
- **Canonical Signals & Rebuild Entry:** Every terrain emits `regenerated` and provides `regenerate()`, `@tool` `preview_in_editor`, `auto_regenerate`, `regenerate_trigger`, and `_get_configuration_warnings()`.
- **Unified Collision Exports:** `generate_collision`, `collision_layer`, and `collision_mask` apply consistently across all collision-generating addons.

### Thread-Safe Resource Snapshotting (`terrain_voxels`, `terrain_heightmap`, `terrain_hex`)
Background `WorkerThreadPool` tasks never read mutable main-thread `Resource` or `Node` instances directly:
- `VoxelDensitySource.snapshot()`, `HeightmapSource.snapshot()`, and `HexTerrain`'s immutable bake snapshot (`hex_bake_worker.gd` + `HexZone3D` / `HexRoadPath3D` `create_bake_snapshot()`) produce isolated copies safe for worker threads, with monotonic generation/sequence cancellation counters and two-generation bounded memoization in `HexGeometry`.
- Per-frame main-thread upload budgets (`cpu_uploads_per_frame`, `gpu_mesh_uploads_per_frame`, `uploads_per_frame`, `max_chunk_builds_per_frame`) prevent mesh and collider upload spikes during fast camera movement.

### Direct Buffer Meshing & GPU Compute (`terrain_hex`, `terrain_heightmap`, `terrain_clipmap`, `terrain_voxels`)
- **Direct `ArrayMesh` arrays:** Mesh generators construct `PackedVector3Array`, `PackedVector3Array` normals, `PackedColorArray` / `PackedVector2Array`, and `PackedInt32Array` buffers directly rather than allocating per-vertex `SurfaceTool` state machines in hot chunk loops.
- **GPU Compute + CPU Parity:**
  - `terrain_voxels` pairs a dual-bank pipelined GLSL `RenderingDevice` compute pipeline (`VoxelMarchingCubesGPU`, reusing persistent upload staging buffers) with `VoxelMarchingCubesCPU` fallback and strided `ConcavePolygonShape3D` collision builds.
  - `terrain_clipmap` replicates `clipmap.gdshader` UV wrapping and texel-center bilinear sampling verbatim in `ClipmapTerrain.surface_height()` to drive rolling `HeightMapShape3D` colliders without GPU readbacks.

### Self-Contained Clean-Room WFC (`terrain_wfc`)
- Replaces external Blender script dependencies with `WfcAdjacencyBuilder`: supports both socket/face-tag rotation expansion (`0°`/`90°`/`180°`/`270°` Y rotations plus symmetric and paired directional tags) and non-mutating mesh-boundary signature inference (`WfcTileset.adjacency_mode`), plus JSON schema compatibility.
- Uses a 1D flattened `_cells` grid, lazy min-entropy bucket selection, byte-popcount AC-3 propagation, and incremental `MultiMeshInstance3D` batching for `live_mode`.

### Extension Seams Without Forking (`terrain_hex`)
- `HexTerrain` delegates raw height shaping (`base_noise(w: Vector2)`) and vertex palette coloring (`cell_color(coord: Vector2i)`) through virtual hooks so custom worlds (such as `demos/hex/island_world.gd`) can wrap terrain generation cleanly.

---

## 4. Verification Harness

- **Headless Unit & Integration Tests (`tests/run.gd`):** Auto-discovers `tests/*/test_*.gd` subclasses of `ToolkitTestCase`, supports `-- --filter=<substring>`, and verifies determinism, chunk lifecycles, collision alignment, bounds culling, WFC adjacency, and leak-free cleanup.
- **Windowed GPU Tests (`tests/*/windowed/*.gd`):** Explicitly boot Vulkan Forward+ on real GPU hardware to verify `VoxelMarchingCubesGPU` compute dispatch/readback and `ClipmapTerrain` vertex-displacement ring rendering.
- **Provenance & Clean-Room Rule:** Only original author code and clean-room GDScript implementations are permitted. Third-party addons, external `.blend`/Blender Python scripts, and external `.glb` asset packs are excluded (see [`docs/DISCOVERY.md`](DISCOVERY.md)).
