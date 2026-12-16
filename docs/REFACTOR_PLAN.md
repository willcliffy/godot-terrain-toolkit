# Godot Terrain Toolkit — Post-M7 Refactor & Consistency Plan

> **Status:** Ready for review (plan only — no refactor code edited yet).
> **Engine & Stack:** Godot `4.7.2` (Forward+), **pure GDScript** + `.gdshader` / `.glsl` compute shaders only.
> **Source Context:** Deferred items recorded in [`docs/REVIEW_AND_FOLLOWUPS.md`](REVIEW_AND_FOLLOWUPS.md), aligned with Cliff's pre-1.0 design decisions.

---

## Milestone Status Tracker

Update this table as each refactor milestone finishes verification:

| Milestone | Phase | Scope | Status | Primary Verification |
| :--- | :--- | :--- | :--- | :--- |
| **R1** | Phase 1 | Cross-addon API, signals, `viewer`, collision, `@tool` & resource reactivity | `done` | `.\godot.ps1 --headless --path . --script res://tests/run.gd` |
| **R2** | Phase 1 | `HexTerrain` public API, shared `HexZone3D` base, demo/test decoupling | `pending` | `.\godot.ps1 --headless --path . --script res://tests/run.gd '--' --filter=hex` |
| **R3** | Phase 2 | `terrain_voxels`: CPU throttling, GPU pipelining, `VoxelPlanet` polish | `pending` | `--filter=voxels` + `test_voxel_gpu_compute.gd` + `bench_run.gd` / `bench_voxels_gpu.gd` |
| **R4** | Phase 2 | `terrain_hex`: async `WorkerThreadPool` chunk baking & bounded height memo | `pending` | `--filter=hex` + `bench_run.gd '--' --filter=hex` |
| **R5** | Phase 2 | `terrain_wfc`: 1D grid + entropy buckets, non-mutating mesh inference, live MultiMesh | `pending` | `--filter=wfc` + `bench_run.gd '--' --filter=wfc` + WFC demo verification |
| **R6** | Phase 3 | `terrain_heightmap` & `terrain_clipmap` inspector/shader polish | `pending` | `--filter=heightmap` + `--filter=clipmap` + `test_clipmap_gpu.gd` |
| **R7** | Phase 3 | Full regression QA, screenshot refresh, `docs/BENCHMARKS.md` & docs sync | `pending` | Full test suite + `bench_run.gd` + GPU tests + all 5 isolation checks |

---

## Design Decisions & Consistency Contract

Locked design rules governing **R1–R7**:

1. **Pre-1.0 clean renames (no deprecated shims):**
   - Remove legacy names immediately (`terrain_regenerated`, `focus`, `collision_enabled`, `regenerate_in_editor`, old `VoxelTerrain` chunk signals, dead `world_offset` uniform) instead of carrying deprecated aliases alongside the canonical API.

2. **Unified Signal Vocabulary (shared concepts aligned, no shoehorning):**
   - **`regenerated()` (0 args):** Emitted by all 5 terrain nodes (+ `VoxelPlanet`) when `regenerate()` completes.
   - **Streamed chunk terrains share `chunk_loaded` & `chunk_unloaded`:**
     - `VoxelTerrain`: simplify its 4 signals (`chunk_meshed`, `chunk_mesh_completed`, `chunk_collision_ready`, `chunk_collision_completed`) down to:
       - `regenerated()`
       - `chunk_loaded(key: Vector3i, has_geometry: bool)`
       - `chunk_unloaded(key: Vector3i)`
       - `chunk_collision_ready(key: Vector3i, has_geometry: bool)`
     - `VoxelPlanet`: `regenerated()`, `tier_changed(tier: StringName)`.
     - `HeightmapTerrain`: `regenerated()` (replacing `terrain_regenerated`), `chunk_loaded(key: Vector2i)`, `chunk_unloaded(key: Vector2i)`, `chunk_lod_changed(key: Vector2i, subdivisions: int)`.
     - `HexTerrain`: `regenerated()`, `chunk_loaded(key: Vector3i)`, `chunk_unloaded(key: Vector3i)` (keyed by `Vector3i(q, r, lod)`).
     - `ClipmapTerrain`: `regenerated()`, `collision_updated(center: Vector2)`.
     - `WfcTerrain`: `regenerated()` alongside WFC-specific `generation_completed(success: bool)`, `chunk_completed(chunk_index: int)`, and `cells_changed(changes: Array)`.

3. **Single-Player-First Viewer Tracking (`viewer: Node3D`):**
   - Every streaming terrain node (`VoxelTerrain`, `VoxelPlanet`, `HexTerrain`, `HeightmapTerrain`, `ClipmapTerrain`) exposes a primary `@export var viewer: Node3D = null` that automatically tracks the viewport's active `Camera3D` when unset (`null`).
   - Rename `HexTerrain.focus` -> `viewer` and give it active `Camera3D` fallback matching the rest of the toolkit.
   - Keep multi-viewer / dedicated-server support as an advanced programmatic opt-in (`add_viewer(node)` / `remove_viewer(node)` backed by internal `_extra_viewers: Array[Node3D]`) on `VoxelTerrain` and `HeightmapTerrain`, rather than exposing `viewers: Array[Node3D]` as the primary single-player Inspector property.

4. **Universal `@tool`, `preview_in_editor`, `regenerate_trigger`, and `regenerate()`:**
   - All 5 terrain nodes (`VoxelTerrain`, `VoxelPlanet`, `HexTerrain`, `HeightmapTerrain`, `ClipmapTerrain`, `WfcTerrain`) are `@tool` with `_get_configuration_warnings()` and a public `regenerate() -> void`.
   - All 5 terrain nodes (+ `VoxelPlanet`) expose `@export var preview_in_editor: bool` (`true` by default on fast `ClipmapTerrain`, `HeightmapTerrain`, `HexTerrain`; `false` opt-in by default on heavier `VoxelTerrain`, `VoxelPlanet`, `WfcTerrain`) and `@export var regenerate_trigger: bool` (replacing `HexTerrain.regenerate_in_editor` and `WfcTerrain.regenerate_in_editor`).

5. **Standardized Collision Exports & Reactive Resources:**
   - All 5 terrain nodes expose `@export var generate_collision: bool`, `@export_flags_3d_physics var collision_layer: int = 1`, and `@export_flags_3d_physics var collision_mask: int = 1` with live setters (moving `ClipmapSettings.collision_enabled` -> `ClipmapTerrain.generate_collision`, adding collision exports to `HexTerrain`, adding physics layer/mask exports to `WfcTerrain`).
   - All Settings/Source resources (`VoxelTerrainSettings`, `VoxelPlanetConfig`, `VoxelDensitySource` subclasses, `HeightmapSource` subclasses, `ClipmapSettings`, `WfcTileset`) are `@tool` with `emit_changed()` setters.
   - All 5 terrain nodes (+ `VoxelPlanet`) connect to their primary resource's `changed` signal and expose `@export var auto_regenerate: bool` (`true` by default on fast `ClipmapTerrain`; `false` opt-in by default on `HeightmapTerrain`, `VoxelTerrain`, `VoxelPlanet`, `WfcTerrain`).

---

## Phase 1 — Cross-Addon API, Signal, Viewer, Collision & Editor Consistency

### R1: Cross-Addon API, Signal, Viewer, Collision & `@tool` Standardization

**Goals:**
- Unify signals, primary `viewer: Node3D`, `generate_collision` / `collision_layer` / `collision_mask`, `@tool` + `preview_in_editor` + `regenerate_trigger` + `regenerate()`, `@tool` resource reactivity (`emit_changed()` + `auto_regenerate`), and remove redundant `add_custom_type()` calls from `plugin.gd` where `class_name` already registers nodes.

**Files Touched:**
- `addons/terrain_voxels/`: `plugin.gd`, `terrain.gd`, `terrain_settings.gd`, `density/density_source.gd`, `density/heightmap_density.gd`, `density/noise3d_density.gd`, `density/planet_density.gd`, `planet/planet.gd`, `planet/planet_config.gd`, `planet/lod_tier.gd`, `planet/near_representation.gd`
- `addons/terrain_hex/`: `plugin.gd`, `hex_terrain.gd`, `hex_chunk.gd`
- `addons/terrain_heightmap/`: `plugin.gd`, `heightmap_terrain.gd`, `noise_heightmap_source.gd`, `image_heightmap_source.gd`
- `addons/terrain_clipmap/`: `plugin.gd`, `clipmap_terrain.gd`, `clipmap_settings.gd`
- `addons/terrain_wfc/`: `plugin.gd`, `wfc_terrain.gd`, `wfc_tileset.gd`, `wfc_module.gd`, `wfc_prototype.gd`
- `tests/` & `demos/`: update existing callers/tests/scenes to match the clean renames (`terrain_regenerated` -> `regenerated`, `focus` -> `viewer`, `collision_enabled` -> `generate_collision`, `regenerate_in_editor` -> `regenerate_trigger`, old `VoxelTerrain` signals -> `chunk_loaded` / `chunk_unloaded` / `chunk_collision_ready`).

**Implementation Details:**
1. **`VoxelTerrain` & `VoxelPlanet` (`addons/terrain_voxels/`):**
   - Replace `viewers` export with `@export var viewer: Node3D` (+ internal `_extra_viewers: Array[Node3D]` managed by `add_viewer()` / `remove_viewer()`, always falling back to active `Camera3D` when both `viewer` and `_extra_viewers` are empty).
   - Add `@tool`, `_get_configuration_warnings()`, `preview_in_editor: bool = false`, `regenerate_trigger: bool = false`, `auto_regenerate: bool = false`.
   - Connect `settings.changed` and add live setters on `enabled`, `collision_layer`, `collision_mask`, and `generate_collision`.
   - Replace the 4 chunk signals with `regenerated()`, `chunk_loaded(key: Vector3i, has_geometry: bool)`, `chunk_unloaded(key: Vector3i)`, `chunk_collision_ready(key: Vector3i, has_geometry: bool)` and expose `density` / `voxel_size` query helpers (`sample_density(local_pos)` on `VoxelTerrain`).
   - Add `@tool` + `emit_changed()` setters on `VoxelTerrainSettings`, `VoxelDensitySource` subclasses, `VoxelPlanetConfig`, and `VoxelPlanetLodTier`; add `@tool`, `_get_configuration_warnings()`, `regenerated()`, `preview_in_editor = false`, `regenerate_trigger`, and `auto_regenerate = false` to `VoxelPlanet`.
2. **`HeightmapTerrain` (`addons/terrain_heightmap/`):**
   - Rename `terrain_regenerated` -> `regenerated`.
   - Switch `@export var viewers` -> `@export var viewer: Node3D = null` (+ `_extra_viewers` via `add_viewer`/`remove_viewer`).
   - Add `@export var auto_regenerate: bool = false` hooking `source.changed`.
   - Add `emit_changed()` setters on remaining `NoiseHeightmapSource` and `ImageHeightmapSource` exports (`terrain_size`, `max_height`, `base_height`, `wrap_mode`, `noise`, `amplitude`).
   - Remove redundant `add_custom_type("HeightmapTerrain", ...)` in `plugin.gd` (node is already registered via `class_name HeightmapTerrain`).
3. **`ClipmapTerrain` (`addons/terrain_clipmap/`):**
   - Move `collision_enabled` off `ClipmapSettings` onto `ClipmapTerrain` as `@export var generate_collision: bool = true`.
   - Add `@export var preview_in_editor: bool = true`, `@export var regenerate_trigger: bool = false`, and `@export var auto_regenerate: bool = true`.
4. **`HexTerrain` (`addons/terrain_hex/`):**
   - Rename `focus` -> `viewer` (with active `Camera3D` fallback when `viewer == null`), rename `regenerate_in_editor` -> `regenerate_trigger`, add `@export var preview_in_editor: bool = true` and `@export var auto_regenerate: bool = false` (hooking `noise.changed` / `color_gradient.changed`).
   - Expose `regenerated()`, `chunk_loaded(key: Vector3i)`, `chunk_unloaded(key: Vector3i)`.
   - Add `@export var generate_collision: bool = true`, `@export_flags_3d_physics var collision_layer: int = 1`, `@export_flags_3d_physics var collision_mask: int = 1` passed into `HexTerrainChunk` collider setup.
5. **`WfcTerrain` (`addons/terrain_wfc/`):**
   - Add `regenerated()` (emitted alongside `generation_completed(success)`), rename `regenerate_in_editor` -> `regenerate_trigger`, add `preview_in_editor: bool = false`, `auto_regenerate: bool = false` (hooking `tileset.changed`), public `regenerate()`, and `@export_flags_3d_physics` `collision_layer` / `collision_mask`.
   - Remove redundant `add_custom_type("WfcTerrain", ...)` in `plugin.gd`.

**Acceptance Criteria:**
- Zero references to removed signal/property names (`terrain_regenerated`, `chunk_meshed`, `chunk_mesh_completed`, `chunk_collision_completed`, `collision_enabled`, `regenerate_in_editor`, `.focus`) anywhere in `addons/`, `demos/`, or `tests/`.
- Headless tests add assertions for: `regenerated` emission across all 5 addons, `VoxelTerrain` simplified signals, `HexTerrain` `chunk_loaded`/`chunk_unloaded`, `ClipmapTerrain.generate_collision`, `WfcTerrain` `collision_layer`/`collision_mask`, and `auto_regenerate` resource reactivity.
- `.\godot.ps1 --headless --path . --script res://tests/run.gd` passes with `0 failed`.

---

### R2: `HexTerrain` Public API, Zone Base Class & Demo/Test Decoupling

**Goals:**
- Stop `tests/hex/` and `demos/hex/` from reaching into private `_` internals on `HexTerrain`.
- Extract a shared base class (`HexZone3D`) for `HexFlattenZone3D` and `HexTreeSkipZone3D`.
- Move debug keyboard input (`KEY_T`) out of core `HexTerrain` into `demos/hex/`.

**Files Touched:**
- `addons/terrain_hex/`: new `hex_zone_3d.gd` (`class_name HexZone3D`), `hex_flatten_zone.gd`, `hex_tree_skip_zone.gd`, `hex_lattice.gd`, `hex_geometry.gd`, `hex_terrain.gd`
- `demos/hex/`: `infinite_hex_demo.gd`, `island_biomes_demo.gd`
- `tests/hex/`: `test_world.gd`, `test_orphan_repro.gd`, `test_road.gd`, `test_zone_edits.gd`, `test_partition.gd`, `bench_hex.gd`

**Implementation Details:**
1. **`HexTerrain` public API:**
   - Expose `regenerate() -> void` (public entry replacing callers of `_rebuild()`), `active_chunk_count() -> int`, `parked_chunk_count() -> int`, `is_stream_settled() -> bool`, `has_pending_rebuilds() -> bool`, `reconcile_now() -> void`, `sample_base_height(world_xz: Vector2) -> float`, `partition_ring() -> int`, and read-only chunk inspection helpers (`get_active_chunk_keys()`, `get_chunk_node(key: Vector3i)`).
   - Migrate all `demos/hex/*.gd` and `tests/hex/*.gd` usages from `_chunks`, `_cache`, `_reconcile()`, `_ensure_noise()`, `_rebuild()`, `_ring`, `_stream_settled`, `_rebuild_queued`, `_zone_flush_queued`, `_noise_height_at()`, `_level_t()` to the public API.
2. **Shared `HexZone3D` base (`hex_zone_3d.gd`):**
   - Unify `Shape { CIRCLE, RECT }`, `radius`, `extents`, ancestor terrain lookup, `_enter_tree`/`_exit_tree`/`NOTIFICATION_TRANSFORM_CHANGED`, `center_world()`, `influence_radius()`, and distance-to-shape math across `HexFlattenZone3D` and `HexTreeSkipZone3D`.
3. **Decouple `KEY_T` input:**
   - Remove `_unhandled_input()` `KEY_T` handling from `addons/terrain_hex/hex_terrain.gd`; wire `KEY_T` toggle explicitly in `demos/hex/infinite_hex_demo.gd` (and `island_biomes_demo.gd` if desired).
4. **Keep `HexTerrain` self-contained without mega-resource churn:**
   - Preserve direct exports on `HexTerrain` (consistent with `HeightmapTerrain` / `WfcTerrain`) unless tests motivate an optional config struct later.

**Acceptance Criteria:**
- `Select-String` across `tests/hex/` and `demos/hex/` shows zero references to `terrain._` private properties or methods.
- All `tests/hex/` suites and both `demos/hex/*.tscn` scenes pass and render identically (`infinite_hex_demo.gd` `T` toggle verified).

---

## Phase 2 Benchmarking & Measurement Protocol

Before implementing any Phase 2 optimization (**R3**, **R4**, **R5**), establish a reusable benchmarking harness and capture pre-refactor baselines so every optimization proves its speedup with real numbers.

### 1. Shared Benchmark Harness (`tests/bench_case.gd` & `tests/bench_run.gd`)
- **`ToolkitBenchCase` (`tests/bench_case.gd`):** Base class providing warmup passes, fixed-seed runs, `Time.get_ticks_usec()` sampling, summary statistics (`median_ms`, `p95_ms`, `max_ms`, `total_ms`, `ops_per_sec`), and optional memory/node-count tracking.
- **`tests/bench_run.gd`:** Auto-discovers `tests/*/bench_*.gd` (matching the pattern of `tests/run.gd`):
  - Supports `-- --filter=<substring>` to benchmark a single addon (`voxels`, `hex`, `wfc`, etc.).
  - Supports `-- --out=<path.json>` to write machine-readable baseline/after JSON snapshots for exact speedup comparisons.
  - Run headless via `.\godot.ps1 --headless --path . --script res://tests/bench_run.gd`.
- **Per-Addon Benchmarks:**
  - `tests/voxels/bench_voxels.gd`: Headless CPU fallback burst-upload test (queuing `5x1x5` chunks simultaneously and measuring per-frame main-thread `p95_ms`/`max_ms` and total settlement time) + collision cooking cost.
  - `tests/voxels/windowed/bench_voxels_gpu.gd`: Windowed Vulkan Forward+ benchmark dispatching multi-batch GPU marching cubes workloads (`16`–`32` chunks at `chunk_voxels = 32` and `chunk_voxels = 64`), recording total GPU meshing wall time, chunks/sec, inter-batch idle/stall ms, and VRAM bytes allocated per slot.
  - `tests/hex/bench_hex.gd`: Existing initial-build / rebake / query suite updated to R2 public APIs, extended with (a) a simulated flyover streaming path measuring main-thread `p95_ms`/`max_ms` per frame and total time-to-settle, and (b) a long-distance sweep pushing past `_HEIGHT_MEMO_CAP` (`65536`) to measure eviction spike `max_ms`.
  - `tests/wfc/bench_wfc.gd`: Deterministic `solve_all()` timing across fixed seeds on `12x5x12` and `20x6x20` terrain+castle grids (`median_ms`, `p95_ms`, retries, `0` violations) plus `live_mode` per-frame `p95_ms`/`max_ms` and visual child node count.
  - `tests/heightmap/bench_heightmap.gd` & `tests/clipmap/bench_clipmap.gd`: Baseline throughput/frame-time suites added in R6/R7 so all 5 toolkit addons participate cleanly in `tests/bench_run.gd`.

### 2. Before/After Measurement & Anti-Pessimization Rule
1. **Measure baseline first:** Write and run each milestone's benchmark **before** modifying production addon code, saving baseline JSON (`user://` or `scratch/`) using identical seeds, hardware, and build flags.
2. **Re-measure after refactoring:** Run the exact same benchmark command post-refactor.
3. **Record exact deltas in [`docs/BENCHMARKS.md`](BENCHMARKS.md):** Log `Before`, `After`, `Delta`, and `Speedup` (`x` / `% reduction`), plus hardware/Godot version metadata.
4. **No unverified complexity:** If an optimization fails to beat baseline (or regresses another metric), profile and fix it — or revert that complexity rather than keeping slower or brittle code.

---

## Phase 2 — Per-Addon Performance, Threading & GPU Upgrades

### R3 (`terrain_voxels`): CPU Upload/Collision Throttling, GPU Pipelining & Planet Polish

**Goals:**
- Eliminate main-thread CPU mesh/collision frame spikes when streaming dense voxel chunks, keep the GPU marching cubes worker pipelined across frames, reduce GPU memory overhead, and resolve remaining `VoxelPlanet` architecture/shader gaps.

**Files Touched:**
- `addons/terrain_voxels/`: `terrain.gd`, `marching_cubes/gpu_mesher.gd`, `marching_cubes/marching_cubes.glsl`, `planet/planet.gd`, `planet/planet_config.gd`, `planet/planet_representation.gd`, `planet/near_representation.gd`, `planet/dvec3.gd`, `planet/planet_surface.gdshader`
- `tests/voxels/`: `bench_voxels.gd`, `windowed/bench_voxels_gpu.gd`, plus unit + windowed GPU tests covering throttling and planet near collision/fog.

**Implementation Details:**
1. **CPU Upload & Collision Throttling (`terrain.gd`):**
   - Cap CPU mesh attachments and `ConcavePolygonShape3D.set_faces()` BVH cooks per frame in `_drain_results()` via `@export_range(1, 16) var cpu_uploads_per_frame: int = 2` (or unified `uploads_per_frame`), deferring remaining ready results cleanly without drops.
2. **GPU Double-Buffering & Buffer Sizing (`gpu_mesher.gd`):**
   - Allow overlapping slot groups (`free_slot_count()` checking free slots instead of returning `0` while one batch is `_busy` on the GPU) so chunk batches pipeline without single-frame GPU stalls.
   - Reuse persistent CPU staging `PackedByteArray` / `PackedFloat32Array` upload buffers per slot instead of reallocating every dispatch, and investigate compact readback / configurable max-tris-per-voxel density factor so `chunk_voxels = 64` fits comfortably within the default VRAM budget.
3. **`VoxelPlanet` Polish (`planet/*.gd`, `planet_surface.gdshader`):**
   - Support optional near-planet terrain collision in `NearRepresentation` driven by `VoxelPlanet.generate_collision` and `config.terrain_settings.collision_distance`.
   - Drive `fog_color`, `fog_density`, and `fog_depth_end` uniforms on `planet_surface.gdshader` from `VoxelPlanetConfig` atmosphere settings when `has_atmosphere` is true (defaulting to neutral `0.0` when disabled).
   - Fix `NearRepresentation` hardcoded `process_priority = 15` 1-frame lag when `VoxelPlanet.auto_update_lod = true` runs at priority `0`.
   - Convert `planet/planet_representation.gd` to `@abstract` methods matching `VoxelDensitySource`, and expose `DVec3` cleanly (`class_name VoxelDVec3` or documented alias on `VoxelPlanet.DVec3`).

**Acceptance Criteria:**
- `VoxelTerrain` CPU fallback respects per-frame upload caps when queuing many chunks simultaneously (verified by unit test).
- **Measured speedup (`bench_voxels.gd`):** Under default CPU throttling, burst chunk-upload main-thread peak frame time (`max_ms` and/or `p95_ms`) drops by **>= 50%** compared to pre-R3 baseline with zero dropped chunks.
- **Measured GPU speedup (`bench_voxels_gpu.gd`):** Multi-batch GPU compute throughput (chunks/sec or total batch wall time) improves by **>= 15%**, per-slot VRAM allocation shrinks (supporting `> 1` concurrent slot at `chunk_voxels = 64` under default budget or measured KiB/slot reduction), and `tests/voxels/windowed/test_voxel_gpu_compute.gd` passes (`>= 1806` verts on cube fixture + both planar GPU fixtures).
- `VoxelPlanet` standalone `auto_update_lod` transitions into `near` tier without a 1-frame covered-radius lag, and optional near collision produces valid `StaticBody3D` colliders when enabled.
- Before/after metrics recorded in [`docs/BENCHMARKS.md`](BENCHMARKS.md).

---

### R4 (`terrain_hex`): Async `WorkerThreadPool` Chunk Baking & Bounded Height Memo

**Goals:**
- Move expensive `HexTerrainChunk` level-caching, mesh array building, and collision triangle generation onto `WorkerThreadPool` (matching `HeightmapTerrain` and `VoxelTerrain`), with bounded `_height_memo` eviction.

**Files Touched:**
- `addons/terrain_hex/`: `hex_geometry.gd`, `hex_terrain.gd`, `hex_chunk.gd`, `hex_flatten_zone.gd`, `hex_road_path.gd`, `hex_tree_skip_zone.gd`
- `tests/hex/`: unit tests verifying async streaming settlement, cancellation on `regenerate()` / unload, and headless determinism + updated `bench_hex.gd`.

**Implementation Details:**
1. **Main-Thread Zone & Noise Snapshot (`hex_terrain.gd`, `hex_geometry.gd`):**
   - Snapshot immutable parameters (`noise` deep duplicate, flattened zone shapes/bounds/sampled road height profiles, tree-skip zones) once before dispatching background `WorkerThreadPool` tasks.
   - Maintain a monotonic `_generation_id` + per-chunk sequence token so unloaded chunks or `regenerate()` cleanly cancel/drop stale worker outputs.
2. **Thread-Safe Chunk Build & Frame-Budgeted Upload:**
   - Compute `levels_cache`, `ArrayMesh` vertex/normal/color arrays, collision face arrays, and tree transforms inside `_worker_build_chunk()`, posting finished payloads to a `Mutex`-protected queue drained under `max_chunk_builds_per_frame` (or `uploads_per_frame`).
   - Keep a synchronous `sync` path for immediate editor rebuilds (`regenerate()` / scoped zone drags) and headless unit tests that call `reconcile_now()` synchronously.
3. **Bounded `_height_memo` Eviction (`hex_geometry.gd`):**
   - Replace wholesale `_height_memo.clear()` at `_HEIGHT_MEMO_CAP` with bounded FIFO/chunk eviction so streaming across long distances does not cause sudden periodic cache-clear frame spikes.

**Acceptance Criteria:**
- Zero race conditions or leaked `WorkerThreadPool` tasks under rapid viewer teleports and `queue_free()` during streaming (tested in headless `tests/hex/`).
- **Measured speedup (`bench_hex.gd`):** Flyover streaming main-thread `p95_ms` / `max_ms` frame time drops by **>= 60%** compared to pre-R4 synchronous baking with equal-or-faster total settle time, and long-sweep `_height_memo` eviction eliminates full-clear frame spikes (`max_ms` measurably lower than baseline).
- Multi-LOD streaming keeps deterministic geometry and zero cracks; before/after metrics recorded in [`docs/BENCHMARKS.md`](BENCHMARKS.md).

---

### R5 (`terrain_wfc`): 1D Grid + Entropy Buckets, Non-Mutating Mesh Inference & Live MultiMesh

**Goals:**
- Speed up WFC solving on larger 3D grids, make mesh-boundary inference non-destructive with an Inspector mode selector, and eliminate per-cell node/MultiMesh churn in `live_mode`.

**Files Touched:**
- `addons/terrain_wfc/`: `wfc_map.gd`, `wfc_chunk.gd`, `wfc_adjacency_builder.gd`, `wfc_tileset.gd`, `wfc_terrain.gd`, `icon.svg`
- `tests/wfc/`: unit tests covering 1D grid equivalence, non-mutating mesh inference mode, `live_mode` completion + `bench_wfc.gd`.

**Implementation Details:**
1. **1D Flattened Cell Grid + Entropy Tracking (`wfc_map.gd`, `wfc_chunk.gd`):**
   - Flatten `WfcMap._cells` 3D nested Arrays into a single 1D `Array` (`x + size.x * (z + size.z * y)`) to remove 3-level pointer indirection in AC-3 propagation.
   - Optimize `select_lowest_entropy()` with min-entropy tracking / bucketed candidate lists while preserving deterministic seeded tie-breaking via `_rng`.
2. **Non-Mutating Mesh Inference & Inspector Mode (`wfc_adjacency_builder.gd`, `wfc_tileset.gd`):**
   - Add `@export_enum("Manual Socket Tags", "Infer From Meshes") var adjacency_mode: int = 0` and `@export var inference_tolerance: float = 0.01` on `WfcTileset`.
   - Have `infer_face_signatures_from_meshes()` return/compile face tags without overwriting authored socket strings on input `WfcModule` resources (unless explicitly requested via a helper like `bake_inferred_tags_to_modules()`).
3. **`live_mode` Incremental MultiMesh Batching & Polish (`wfc_terrain.gd`):**
   - Replace per-cell `MeshInstance3D` spawning in `_update_live_cell_visual()` with per-prototype dynamic `MultiMeshInstance3D` batches (or chunk batches), and update `LiveEntropyPreview` incrementally for dirty cells rather than rescanning the entire 3D grid every frame.
   - Expose `@export_range(0, 32, 1) var max_map_retries: int = 6` on `WfcTerrain`.

**Acceptance Criteria:**
- `WfcTileset.rebuild_from_modules(true)` compiles valid mesh-inferred prototypes without altering manual `pos_x..neg_z` fields stored on `WfcModule`.
- Deterministic seed test (`test_wfc_solver.gd`) passes with flattened 1D grid and `validate_adjacency() == 0`.
- **Measured speedup (`bench_wfc.gd`):** `solve_all()` median wall time on `12x5x12` and `20x6x20` grids improves by **>= 25%**; `live_mode` per-frame `p95_ms` drops by **>= 40%** with visual child count reduced from `O(collapsed_cells)` individual nodes to `O(unique_meshes)` `MultiMeshInstance3D` batches.
- Before/after metrics recorded in [`docs/BENCHMARKS.md`](BENCHMARKS.md).

---

## Phase 3 — Inspector Ergonomics, Shader Polish & Final QA

### R6 (`terrain_heightmap` & `terrain_clipmap` Polish)

**Goals:**
- Complete remaining Inspector UX, shader sampling quality, and config validation cleanups on `terrain_heightmap` and `terrain_clipmap`.

**Files Touched:**
- `addons/terrain_heightmap/`: `heightmap_terrain.gd`, `heightmap_source.gd`
- `addons/terrain_clipmap/`: `clipmap_terrain.gd`, `clipmap_settings.gd`, `clipmap.gdshader`
- `tests/clipmap/`: `test_clipmap_snapping.gd`, `test_clipmap_mesh.gd`
- `tests/heightmap/`: `test_heightmap_streaming.gd`, `test_heightmap_sources.gd`

**Implementation Details:**
1. **`HeightmapTerrain` (`heightmap_terrain.gd`):**
   - Implement `_validate_property(property: Dictionary)` to hide `Finite Mode` properties when `mode == Mode.STREAMED` and `Streamed LOD` properties when `mode == Mode.FINITE`.
   - Emit `chunk_lod_changed(key: Vector2i, subdivisions: int)` when an already-loaded chunk transitions LOD subdivision counts (instead of overloading `chunk_loaded`), and reattach collision without rebuilding visuals when only `collision_radius` / `generate_collision` toggles.
   - Honor non-zero `bounds.position` from `source.get_bounds_rect()` in `FINITE` mode.
   - Add an optional `use_default_slope_material: bool = false` (or assign `heightmap_slope.gdshader` preset helper cleanly without breaking unstyled test overrides).
2. **`ClipmapTerrain` & `clipmap.gdshader` (`terrain_clipmap/`):**
   - Remove the unused `world_offset` shader uniform from `clipmap.gdshader` and `clipmap_terrain.gd` (`MODEL_MATRIX` already accounts for snapped mesh translation + parent offset), updating `tests/clipmap/test_clipmap_snapping.gd` accordingly.
   - Snap `ClipmapSettings.grid_resolution` in its setter (`maxi(8, ((value + 3) / 4) * 4)`) so the serialized property matches `effective_grid_resolution()`.
   - Switch `uniform sampler2D heightmap` in `clipmap.gdshader` to `filter_linear_mipmap` to reduce distant ring shimmer.
   - Append a configuration warning in `ClipmapTerrain._get_configuration_warnings()` if the node has non-identity rotation or non-uniform scale (which shifts GPU clipmap world positions relative to `surface_height(x, z)`).

**Acceptance Criteria:**
- `tests/clipmap/` passes with updated `mesh_instance.position` snapping assertions (`world_offset` uniform removed) and `grid_resolution` setter snapping test.
- `tests/heightmap/` verifies `chunk_lod_changed` vs `chunk_loaded` and non-centered finite source bounds.
- Both `clipmap.gdshader` and `heightmap_slope.gdshader` compile cleanly in Forward+ windowed tests.

---

### R7: Full Regression QA, Screenshot Refresh & Documentation Sync

**Goals:**
- Verify the entire post-refactor toolkit end-to-end, refresh affected visual screenshots, sync all documentation to the standardized APIs, and leave zero broken links or isolation violations.

**Files Touched:**
- `addons/terrain_*/README.md` (all 5)
- `README.md`, `docs/architecture.md`, `docs/REVIEW_AND_FOLLOWUPS.md`, `docs/REFACTOR_PLAN.md`, `docs/BENCHMARKS.md`
- `tests/bench_case.gd`, `tests/bench_run.gd`, `tests/*/bench_*.gd` (adding `bench_heightmap.gd` and `bench_clipmap.gd` for complete toolkit coverage)
- `docs/screenshots/<addon>/*.png` (refreshed where shaders/demos changed)

**Acceptance Criteria:**
1. `.\godot.ps1 --headless --path . --import` exits `0` with `0` `.png.import` files created under `docs/screenshots/`.
2. `.\godot.ps1 --headless --path . --script res://tests/run.gd` passes **100%** of tests (`0 failed`).
3. `.\godot.ps1 --headless --path . --script res://tests/bench_run.gd` runs all 5 addon benchmark suites cleanly (exit code `0`) and [`docs/BENCHMARKS.md`](BENCHMARKS.md) summarizes verified before/after speedups (plus `terrain_heightmap` and `terrain_clipmap` baselines), linked from `README.md`.
4. Windowed Vulkan GPU tests (`test_voxel_gpu_compute.gd` and `test_clipmap_gpu.gd`) and `bench_voxels_gpu.gd` exit `0`.
5. `.\tests\check_addon_isolation.ps1 <addon>` passes (`failed=0`) for all 5 addons (`terrain_voxels`, `terrain_hex`, `terrain_heightmap`, `terrain_clipmap`, `terrain_wfc`).
6. Launcher (`demos/launcher/launcher.tscn`) and all 9 demo scenes load and run cleanly; refreshed screenshots are inspected via `read_file`.
7. All 5 `addons/terrain_*/README.md`, `README.md`, `docs/architecture.md`, and `docs/REVIEW_AND_FOLLOWUPS.md` reflect the finalized R1–R6 APIs with all tracker rows in `docs/REFACTOR_PLAN.md` marked `done`.
