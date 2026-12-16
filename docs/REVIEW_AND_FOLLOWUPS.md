# Milestone 6 Code Review, Consistency Audit & Follow-Up Decisions

> [!NOTE]
> **Status (Resolved in `R1`–`R7`):** All cross-addon API standardizations, Phase 2 performance/threading/GPU upgrades, and Phase 3 polish items tracked from this review have been implemented and verified in [`REFACTOR_PLAN.md`](REFACTOR_PLAN.md), with before/after benchmark speedups recorded in [`BENCHMARKS.md`](BENCHMARKS.md). The historical pre-refactor M6 audit matrix below is kept for reference.

This document captures the per-addon code review and cross-addon consistency pass across all five addons in `addons/terrain_*/`, lists every safe improvement already applied during M6, and records larger refactors and API design decisions for Cliff's review.

---

## 1. Per-Addon Review & Applied M6 Fixes

### `addons/terrain_voxels/`
**Review summary:** Strongest production architecture in the toolkit — thread-safe snapshot isolation on `VoxelDensitySource`, GPU compute marching cubes via `RenderingDevice` with automatic CPU fallback, 3-tier planet LOD (`far`/`mid`/`near`), and clear math invariants. Key issues found were an unguarded unit-noise bound assumption in `VoxelNoise3DDensity.fill()`, missing `noise == null` guards in planar densities, redundant surface-noise work when `surface_amplitude == 0.0`, per-frame closure/array allocations in `_viewer_cells()` and `VoxelPlanet.update_lod()`, uncached per-corner gradients in `marching_cubes.glsl`, and missing inspector grouping/doc comments.

**Safe fixes automatically applied (M6):**
- `density/noise3d_density.gd`: Guarded vertical amplitude chunk culling with `VoxelDensitySource.has_unit_noise_bound(noise)` so unbounded noise types (cellular, ping-pong, custom `Noise`) cannot falsely cull valid chunks; guarded `noise == null`; added `##` doc comments.
- `density/heightmap_density.gd`: Guarded `noise == null` in `height_at()` to return `base_height` instead of crashing worker threads; added `##` doc comment.
- `density/planet_density.gd`: Skipped `dir * radius` and `surface_noise.get_noise_3dv()` when `surface_amplitude == 0.0`.
- `terrain.gd`: Added `@export_group`s and `##` docs on collision exports; guarded `node != null` in `add_viewer()`; guarded null `settings` / non-positive `chunk_world_size()` in `world_to_chunk()` and `chunk_origin()`; replaced per-frame `viewers.filter(func(...))` closure allocation in `_viewer_cells()` with a plain loop; corrected stale comment in `_discard_in_flight()`.
- `terrain_settings.gd` & `planet/planet_config.gd`: Added missing `##` doc comments and `@export_range` bounds (`voxel_size`, `view_distance`, `collision_distance`, `radius`, `falloff`, `mid_grid`, `gpu_buffer_budget_mib`).
- `planet/planet.gd`: Guarded `_releasing.duplicate()` with `if not _releasing.is_empty():` inside `update_lod()`.
- `marching_cubes/cpu_mesher.gd`: Pre-grew `faces` in geometric chunks inside `march()` and added degenerate-triangle zero-normal fallback (`Vector3.UP`) in `flat_normals()`.
- `marching_cubes/marching_cubes.glsl`: Cached per-corner `gradient(g[k])` lazily per voxel via bitmask `grad_ready` so multi-triangle voxels compute each corner's 6-tap gradient at most once.

---

### `addons/terrain_hex/`
**Review summary:** Clean 3-layer inheritance (`hex_lattice.gd` -> `hex_geometry.gd` -> `hex_terrain.gd`) with GBT sublattice partitioning, multi-LOD rings with skirts, LRU chunk parking, and scoped flatten/road/tree-skip zones. Main bottlenecks and cleanup items were `SurfaceTool` overhead in chunk/road meshing, per-cell `cp` array allocations in `_emit_top_fan()`, uncached `auto_height` target evaluation, repeated skirt corner queries, `_dirty` clearing before `is_inside_tree()` checks in `HexRoadPath3D`, trailing `##` comments (ignored by Godot docgen), and missing configuration warnings.

**Safe fixes automatically applied (M6):**
- `hex_geometry.gd` & `hex_road_path.gd`: Replaced `SurfaceTool` with direct `PackedVector3Array` / `PackedColorArray` / `PackedVector2Array` `ArrayMesh` submission while keeping identical clockwise flat-shaded output and vertex winding.
- `hex_geometry.gd`: Replaced per-cell `cp: Array[Vector3]` allocation in `_emit_top_fan()` with reusable `_cp_scratch`; cached `auto_height` zone target heights in `_zone_target_cache` (cleared in `_invalidate_heights()`); batched skirt border corner heights using `_cell_corner_heights` / `_macro_corner_heights`; grouped exports and moved `##` doc comments above properties; added clamping + rebuild setters on `levels`, `step_height`, `noise`.
- `hex_lattice.gd`: Added positive clamp + `_corner_offsets_cache.clear()` + `_rebuild()` setter on `hex_size`.
- `hex_terrain.gd`: Guarded `set_owner` deferred call in `build_chunk()` with `Engine.is_editor_hint() and is_inside_tree()`; guarded `candidates.sort_custom` with `candidates.size() > 1 and budget < candidates.size()`; avoided `_cache.keys()[0]` copy in `_enforce_cache_budget()`; iterated `_chunks` directly in `_apply_zone_edits()`; added `@export_group("Streaming")`, clamp setter on `cache_budget_mb`, `_get_configuration_warnings()`, and corrected section comment reference (`§1.4`).
- `hex_road_path.gd`, `hex_flatten_zone.gd`, `hex_tree_skip_zone.gd`: Added `_get_configuration_warnings()`; fixed `_refresh_cache()` in `hex_road_path.gd` to keep `_dirty = true` until `is_inside_tree()`.

---

### `addons/terrain_heightmap/`
**Review summary:** Clean dual-mode (`FINITE` / `STREAMED`) CPU terrain with background `WorkerThreadPool` generation, generation/sequence cancellation, and skirts. Primary performance and correctness issues found were `5x` redundant `sample_height()` calls per vertex (`sample_height` + 4-tap `sample_normal`), per-pixel `Image.get_pixel()` inside `ImageHeightmapSource`, `_clear_terrain()` deleting arbitrary user child nodes, unpruned `_key_seq`, unconditional per-frame `_reconcile_streamed()` grid scans when stationary, missing shader `MODEL_NORMAL_MATRIX` usage, and duplicated 4-edge skirt generation loops.

**Safe fixes automatically applied (M6):**
- `heightmap_source.gd`: Added `@tool` so inherited `sample_normal()` works identically in editor previews.
- `image_heightmap_source.gd`: Cached decompressed `FORMAT_RF` `PackedFloat32Array` heights in `_ensure_cached_image()` and populated snapshot caches directly in `snapshot()` without triggering extra `emit_changed()`.
- `noise_heightmap_source.gd`: Added `##` doc comment on `noise`.
- `heightmap_slope.gdshader`: Switched `world_normal` transform from `MODEL_MATRIX` to `MODEL_NORMAL_MATRIX`.
- `heightmap_terrain.gd`:
  - Replaced per-vertex `sample_height` + `sample_normal` calls in `_build_grid_arrays()` with a 1-ring halo height sample pass + central finite differences (`(w+2)*(h+2)` samples instead of `5*w*h`).
  - Unified the 4 skirt edge loops into a single table-driven loop over `edge_specs`.
  - Fixed `_clear_terrain()` to free only owned `_chunks`, `_finite_mesh_node`, and `_finite_body_node` rather than all `get_children()`.
  - Snapshotted `chunk_size`, `skirt_depth`, and `uv_scale` during `regenerate()`; passed `viewer_xzs` once per frame from `_process()`; skipped redundant `_reconcile_streamed()` scans when stationary (dirty-tracked via parameter setters, `add_viewer`/`remove_viewer`, and `regenerate()`); sorted `_job_queue` only when dirty; pruned `_key_seq` inside `_unload_chunk()`.
  - Added live `material`, `collision_layer`, and `collision_mask` setters; suppressed runtime warning when `source == null` in editor; expanded `_get_configuration_warnings()`.

---

### `addons/terrain_clipmap/`
**Review summary:** Concise GPU nested-ring clipmap with T-junction stitching, exact CPU `surface_height()` matching `clipmap.gdshader`, and rolling `HeightMapShape3D` collision. Findings centered on redundant vertex-shader normal calculations (overwritten in `fragment()`), slow `Image.get_pixel()` cache extraction, stale height cache on failed/unreadable image swaps, unconditional per-frame `world_offset` uniform updates, unnecessary `_collision_dirty` invalidation on debug-only `debug_lod_rings` toggles, and full mesh-buffer checks when only `y_margin` grows.

**Safe fixes automatically applied (M6):**
- `clipmap.gdshader`: Removed 4 redundant `textureLod` normal taps in `vertex()` that were unconditionally overwritten in `fragment()`.
- `clipmap_terrain.gd`:
  - Switched `_ensure_heightmap_cache()` to `FORMAT_RF` `img.get_data().to_float32_array()`, cleared cached heights/dimensions when `img` is null/empty, and warned on non-`NoiseTexture2D` unreadable textures.
  - Removed duplicate `_mesh_dirty`/`_cache_dirty` checks in `_process()`, extracted `_origin_xz()` and `_required_height_margin()`, and guarded `_mesh_instance.position` / `world_offset` uniform updates on actual change.
  - Updated `_mesh.custom_aabb` and `_mesh_instance.custom_aabb` in place when only `y_margin` grows instead of regenerating vertex buffers.
  - Inlined cached height lookup helper `_sample_cached_height()` inside `_rebuild_collision()`, reused `_collision_data`, and avoided resetting unchanged `HeightMapShape3D` dimensions.
  - Stopped setting `_collision_dirty = true` when only `debug_lod_rings` changes in `ClipmapSettings`.
  - Added `@export_group`s, `##` doc comments, and `_get_configuration_warnings()`.

---

### `addons/terrain_wfc/`
**Review summary:** Clean-room pure-GDScript 3D chunked WFC solver + mesh-boundary socket analyzer (`WfcAdjacencyBuilder`), bitmask AC-3 propagation, overlapping chunk solve, `MultiMeshInstance3D` batching, and JSON compatibility. Main hotspots were building unused `changed_out` arrays during `solve_all()`, repeating deterministic pre-collapse chunk preparation on retries, `O(C^2 * cells)` ownership scans + redundant `mesh.get_faces()` queries in `_build_collision_bodies()`, linear string searches inside `validate_adjacency()`, a dead `cap_edges_raw` loop, and missing configuration warnings.

**Safe fixes automatically applied (M6):**
- `wfc_adjacency_builder.gd` & `wfc_tileset.gd`: Removed dead `cap_edges_raw` array; exposed `WfcAdjacencyBuilder.normalize_constraint()` and reused it from `WfcTileset.load_from_json()`; added missing `##` doc comments on `WfcTileset`.
- `wfc_cell.gd`: Added fast-path in `collapse_weighted()` when `entropy == 1`.
- `wfc_chunk.gd` & `wfc_map.gd`: Added `track_changes: bool = true` so `solve_all()` avoids allocating/populating per-step change arrays; saved post-prepared chunk snapshots so `_handle_contradiction()` restores directly into `_chunk_prepared = true` and skips re-running identical deterministic AC-3 prep on retries.
- `wfc_terrain.gd`:
  - Replaced `_owned_by_earlier_chunk()` in `_build_collision_bodies()` with an `O(1)` `visited` Dictionary and per-`Mesh` `mesh_faces_cache`.
  - Switched `validate_adjacency()` to `O(1)` bitmask tests against `_map.neighbor_masks`.
  - Added `##` doc comments, `update_configuration_warnings()`, `_get_configuration_warnings()`, and warnings on null `tileset` in `regenerate_in_editor` or incomplete solves (`failed_cells > 0`).

---

## 2. Cross-Addon Consistency Matrix (Current Post-M6 State)

| Concern | `terrain_voxels` | `terrain_hex` | `terrain_heightmap` | `terrain_clipmap` | `terrain_wfc` |
|---|---|---|---|---|---|
| **Main Node Class** | `VoxelTerrain` (`VoxelPlanet`) | `HexTerrain` | `HeightmapTerrain` | `ClipmapTerrain` | `WfcTerrain` |
| **Viewer Tracking** | `viewers: Array[Node3D]` + `add_viewer`/`remove_viewer` + `Camera3D` fallback (`VoxelPlanet`: `player_offset` / `update_lod`) | `focus: Node3D` (falls back to origin unless `debug_focus_wasd` grabs camera) | `viewers: Array[Node3D]` + `add_viewer`/`remove_viewer` + `Camera3D` fallback | `viewer: Node3D` + `Camera3D` fallback | Static bounded grid (no viewer streaming) |
| **Settings Pattern** | `VoxelTerrainSettings` + `VoxelDensitySource` (`VoxelPlanetConfig`) | Exports directly on `HexTerrain` | Exports on `HeightmapTerrain` + `HeightmapSource` resource | `ClipmapSettings` (`@tool`, auto `emit_changed()`) | Exports on `WfcTerrain` + `WfcTileset` resource |
| **`@tool` & Editor Preview** | Runtime-only (no `@tool` on `VoxelTerrain`/`VoxelPlanet`) | `@tool`, auto-builds in editor + `regenerate_in_editor` + `debug_stream_in_editor` | `@tool`, `preview_in_editor` + `regenerate_trigger` + `debug_stream_in_editor` | `@tool`, live updates via `settings.changed` + `auto_update` | `@tool`, `regenerate_in_editor` button |
| **Rebuild Method** | `regenerate()` | `_rebuild()` (private only) | `regenerate()` | `regenerate()` | `generate()` / `generate_sync()` |
| **Signals** | `chunk_meshed`, `chunk_collision_ready`, `chunk_mesh_completed`, `chunk_collision_completed` (`VoxelPlanet`: `tier_changed`, `mid_mesh_ready`) | `chunk_settled`, etc.? (chunk children only; no terrain-level signals) | `chunk_loaded`, `chunk_unloaded`, `terrain_regenerated` | `regenerated`, `collision_updated` | `chunk_completed`, `cells_changed`, `generation_completed` |
| **Collision Toggle & Layers** | `generate_collision`, `collision_layer`, `collision_mask` | Always trimesh on LOD 0; default physics layers (no exports) | `generate_collision`, `collision_radius`, `collision_layer`, `collision_mask` | `settings.collision_enabled`, `collision_layer`, `collision_mask` on node | `generate_collision` (default layer/mask; no exports) |
| **Height / Spatial Query** | `world_to_chunk()`, `chunk_origin()`, `covered_radius()` (no `surface_height`) | `surface_height(x, z)`, `level_at(coord)`, `cell_height(coord)`, `world_to_axial()`, `axial_to_world()` | `surface_height(x, z)`, `surface_normal(x, z)` | `surface_height(x, z)`, `snap_position()`, `get_snap_step()` | `get_cell_prototype(pos)`, `get_stats()`, `validate_adjacency()` |
| **Determinism / Seed** | Seed on inner `Noise` resources (`VoxelPlanetConfig.seed` on planet) | Seed on `noise: FastNoiseLite` and `tree_noise` | Seed on inner `Noise` resource (`NoiseHeightmapSource.noise`) | Seed on `NoiseTexture2D.noise` inside `ClipmapSettings` | `WfcTerrain.seed` |
| **Configuration Warnings** | Not yet (`VoxelTerrain`/`VoxelPlanet` not `@tool`) | Yes (`HexTerrain`, zones, `HexRoadPath3D`) | Yes (`HeightmapTerrain`) | Yes (`ClipmapTerrain`) | Yes (`WfcTerrain`) |

---

## 3. Consistency Analysis: What Is, Could Be, and Should vs. Shouldn't Be Unified

### What is consistent today
1. **Self-contained addon boundaries:** Every addon lives exclusively under `addons/terrain_<name>/`, uses relative `preload()` internally, declares globally registered `class_name`s, and passes `check_addon_isolation.ps1`. Users can copy any single `addons/terrain_*/` folder into their project.
2. **Thread-safety via main-thread snapshotting:** All multi-threaded terrain generators (`terrain_voxels`, `terrain_heightmap`, plus `terrain_wfc` async solve) snapshot mutable resources before handing work to `WorkerThreadPool`.
3. **Physics layer/mask naming:** `terrain_voxels`, `terrain_heightmap`, and `terrain_clipmap` share `collision_layer` and `collision_mask` `@export_flags_3d_physics` property names.
4. **Height query naming across surface terrains:** `terrain_hex`, `terrain_heightmap`, and `terrain_clipmap` all expose `surface_height(x: float, z: float) -> float` with the exact same signature.

### What *could* be aligned further (with minor breaking/API changes)
1. **Viewer property convention (`viewers` vs `viewer` vs `focus`):**
   - `HeightmapTerrain` and `VoxelTerrain` support `viewers: Array[Node3D]` + `add_viewer`/`remove_viewer` + `Camera3D` fallback.
   - `ClipmapTerrain` uses single `viewer: Node3D` + `Camera3D` fallback (single clipmap mesh physically centers on one origin, though a `viewers` primary fallback or keeping `viewer` is possible).
   - `HexTerrain` uses `focus: Node3D` without active `Camera3D` fallback unless `debug_focus_wasd` is toggled, and exposes private `_rebuild()` instead of public `regenerate()`.
2. **Collision boolean & layer exports:**
   - `generate_collision` is used by `terrain_voxels`, `terrain_heightmap`, and `terrain_wfc`, whereas `terrain_clipmap` puts `collision_enabled` on `ClipmapSettings`, and `terrain_hex` has no collision toggle or layer/mask exports.
3. **Lifecycle signals & `regenerate()` naming:**
   - `ClipmapTerrain.regenerated` vs `HeightmapTerrain.terrain_regenerated` vs `WfcTerrain.generation_completed(success)` vs none on `VoxelTerrain` / `HexTerrain`.
   - Making `HexTerrain.regenerate()` public (aliasing `_rebuild()`), and having `WfcTerrain.regenerate()` wrap `generate(false)` would allow a common inspector/scripting mental model.
4. **Uniform `@tool` / editor-preview / warning behavior:**
   - Adding `@tool` + `_get_configuration_warnings()` + opt-in `preview_in_editor` / `regenerate_trigger` to `VoxelTerrain` and `VoxelPlanet` would bring all 5 addons to parity in the Godot Scene Inspector.

### What *should NOT* be unified (and why)
1. **No shared `addons/terrain_core/` base library dependency:** Copying any single `addons/terrain_*/` directory into another game must continue to work standalone without forcing users to install multiple addons.
2. **Do not force a single `Settings` schema across algorithms:** WFC (`WfcTileset` + discrete 3D sockets), Clipmap (`ClipmapSettings` power-of-two ring parameters), Voxels (`VoxelTerrainSettings` + 3D `VoxelDensitySource`), and Hex (`HexLattice` + zones + roads) have fundamentally different tuning axes. A forced mega-resource would hurt clarity and inspector ergonomics.
3. **Do not force `surface_height(x, z)` onto `WfcTerrain` or arbitrary 3D `VoxelNoise3DDensity`:** Volumetric 3D caves/overhangs and multi-story modular 3D tiles do not have a single well-defined `y = f(x, z)` surface height function. (Instead, exposing `VoxelHeightmapDensity.height_at()` or an optional `VoxelTerrain.sample_density(pos)` helper makes more sense for voxels.)
4. **Do not break `ClipmapTerrain` single-viewer ownership by pretending one clipmap ring can center on N multiplayer clients:** Clipmap vertex rings are geometry centered around one local camera/player; documenting `viewer: Node3D` as intentionally single-target (and adding multi-viewer only if creating per-viewport clipmaps) avoids misleading users.

---

## 4. Deferred Refactors & Open Design Decisions (For User Review)

Grouped by recommended priority:

### High Value / Next API Cleanup Pass
1. **Standardize Terrain Lifecycle Naming (Small breaking rename across 3 addons):**
   - Align `regenerated` signal (`ClipmapTerrain.regenerated`, `HeightmapTerrain.terrain_regenerated` -> `regenerated`, add `regenerated` to `VoxelTerrain`, `HexTerrain`, `WfcTerrain` or alias).
   - Expose public `HexTerrain.regenerate()` and `WfcTerrain.regenerate()` while keeping existing methods or deprecating old signal names cleanly.
   - Standardize `generate_collision` / `collision_layer` / `collision_mask` across all 5 terrain nodes (specifically exposing them on `HexTerrain` and `WfcTerrain`, and deciding whether `ClipmapSettings.collision_enabled` mirrors or moves to `ClipmapTerrain`).
2. **`HexTerrain` Test-Friendly Public Accessors & Multi-Viewer Focus + `WorkerThreadPool` Baking:**
   - Currently `tests/hex/` and `demos/hex/` read/call `_chunks`, `_cache`, `_reconcile()`, `_ensure_noise()`, `_rebuild()`, `_ring`, `_stream_settled`, `_rebuild_queued`, `_zone_flush_queued`, `_noise_height_at()`, `_level_t()`. Exposing supported public methods (`get_active_chunk_count()`, `get_parked_chunk_count()`, `regenerate()`, `reconcile_step()`) lets users inspect streaming without touching `_` internals, and lets M6+ refactors safely extract `HexTerrainSettings` or port `HexTerrain` chunk baking onto `WorkerThreadPool` (like `HeightmapTerrain` and `VoxelTerrain`).
   - Optionally extract shared `HexZone3D` base class for `HexFlattenZone3D` and `HexTreeSkipZone3D`, move `KEY_T` input debug handling out of core `HexTerrain._unhandled_input()`, and add active `Camera3D` fallback for `HexTerrain.focus`.
3. **`terrain_voxels` CPU Upload & Collision Throttling + GPU Double-Buffering:**
   - `VoxelTerrain._drain_results()` currently applies *all* finished CPU meshes and cooks *all* `ConcavePolygonShape3D.set_faces()` BVHs on the main thread in one frame, while `_upload_gpu_meshes()` throttles GPU uploads. Adding a shared per-frame budget for CPU uploads/collision cooking eliminates frame spikes when streaming dense terrain.
   - In `VoxelMarchingCubesGPU`, double-buffering GPU slots (`free_slot_count()` per-slot tracking rather than blocking all slots when `_busy == true`) keeps the GPU worker busy every frame, and indirect compaction or dynamic count-sized readbacks can shrink the 5-tris/voxel buffer allocation (~94.4 MiB/slot at `chunk_voxels = 64`).
   - Also decide whether `VoxelTerrain` and `VoxelPlanet` should adopt `@tool` + `_get_configuration_warnings()` + reactive `enabled`/`collision_layer`/`settings.changed` setters, and whether `VoxelPlanet`'s `NearRepresentation` should support near-surface collision (`terrain.generate_collision`) and wire `VoxelPlanetConfig` atmosphere fog uniforms (`fog_color`/`fog_density`/`fog_depth_end` in `planet_surface.gdshader`).

### Medium Priority / Quality-of-Life
4. **`terrain_wfc` Grid Optimization, Mutable Resource Safety & Inspector Authoring:**
   - Flatten 3D `WfcMap._cells[x][y][z]` into a 1D `Array` indexed by `x + size.x * (z + size.z * y)` and maintain an entropy bucket structure to speed up `select_lowest_entropy()` for large grids.
   - Avoid mutating `modules[i]` face socket tags in place inside `WfcAdjacencyBuilder.infer_face_signatures_from_meshes()`, and expose an Inspector `inference_mode` enum on `WfcTileset` (`MANUAL_TAGS` vs `INFER_FROM_MESHES`) so clicking `rebuild_adjacency` can run automatic mesh matching from the Inspector.
   - Consolidate `WfcTerrain.live_mode` per-cell `MeshInstance3D` nodes into chunk/prototype `MultiMeshInstance3D` batches updated incrementally instead of rebuilding the full `LiveEntropyPreview` every frame; expose `collision_layer`/`collision_mask` and `max_map_retries`.
5. **`terrain_heightmap` Inspector & Usability Enhancements:**
   - Implement `_validate_property()` to hide `Finite Mode` exports when `mode == Mode.STREAMED` (and `Streamed LOD` exports when `mode == Mode.FINITE`).
   - Add an optional `auto_regenerate_on_source_change` toggle hooking `source.changed`, emit distinct `chunk_lod_changed` vs `chunk_loaded` signals when an existing chunk changes resolution/collision, attach a default procedural shader/material when `material == null` (or keep unshaded grey neutral and document `heightmap_slope.gdshader`), and remove redundant `add_custom_type()` calls from `plugin.gd` (since classes already register via `class_name`).
6. **`terrain_clipmap` Shader & Settings Polish:**
   - Either remove or re-purpose the unused `world_offset` uniform in `clipmap.gdshader` (`MODEL_MATRIX` already includes snapped `MeshInstance3D.position` + parent node offset; kept untouched in M6 because existing snapping tests assert `shader_param("world_offset")`).
   - Add an automatic power-of-2 snapping setter on `ClipmapSettings.grid_resolution`, use `filter_linear_mipmap` on `heightmap` in `clipmap.gdshader` to reduce far-ring detail shimmer, and warn in `_get_configuration_warnings()` if `ClipmapTerrain` has non-identity rotation or non-uniform scale (which shifts clipmap snapping vs `surface_height()`).
