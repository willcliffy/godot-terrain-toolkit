# Terrain Voxels (`addons/terrain_voxels`)

GPU-accelerated and CPU-fallback Marching Cubes voxel terrain streaming for **Godot 4.7.2**, with pluggable density sources and a multi-tier spherical Planet LOD system.

## Showcase

- ![Planar Heightmap](../../docs/screenshots/voxels/planar_heightmap.png)
- ![Planar 3D Caves & Overhangs](../../docs/screenshots/voxels/planar_caves.png)
- ![Spherical Planet LOD & Atmosphere](../../docs/screenshots/voxels/planet_approach.png)

## Features

- **Dual Meshing Backends:** Batched `RenderingDevice` GLSL compute shader (`VoxelMarchingCubesGPU`) on Forward+ / Mobile renderers with automatic CPU fallback (`VoxelMarchingCubesCPU`) and headless support.
- **Deterministic Streaming (`VoxelTerrain`):** Streams chunks in either `PLANAR` (horizontal disc + `chunk_y_min..chunk_y_max`) or `SPHERICAL` (3D ball with proven-bounds culling) around `viewer` (plus optional extra viewers via `add_viewer()` / `remove_viewer()`, or active `Camera3D` fallback).
- **Dual-Bank GPU Pipelining & Throttled CPU Fallback:** Overlapping dual-bank `RenderingDevice` GPU compute batches (`gpu_batch_size`, `gpu_buffer_budget_mib`) plus frame-budgeted CPU uploads (`cpu_uploads_per_frame`) keep frame times smooth without drops.
- **Density Sampling & Editor Workflow:** `@tool` preview (`preview_in_editor`, `auto_regenerate`, `regenerate_trigger`, `regenerate()`), `VoxelTerrain.sample_density(world_pos)` / `VoxelDensitySource.sample(pos)`.
- **Planet LOD & Near Collision / Fog (`VoxelPlanet`):** `@abstract` `PlanetRepresentation` base with seamless `far` -> `mid` -> `near` transitions, optional near-planet collision forwarding (`generate_collision`, `collision_layer`, `collision_mask`), and atmosphere-synced surface fog (`fog_color`, `fog_density`, `fog_depth_end`).
- **Pluggable Density Sources (`VoxelDensitySource`):**
  - `VoxelHeightmapDensity`: 2D noise heightfield (`h - y`) with vertical bounds culling.
  - `VoxelNoise3DDensity`: Full 3D noise with `ground_falloff` for caves, arches, and overhangs.
  - `VoxelPlanetDensity`: Closed spherical planet density with base surface displacement, optional 3D detail noise, and proven radial bounds culling.
- **Collision-Only Dedicated Server Mode:** Set `render_meshes = false` and `generate_collision = true` to stream strided `ConcavePolygonShape3D` colliders without a GPU.
- **Planet LOD System (`VoxelPlanet`):** Seamless Far (proxy sphere) -> Mid (async cube-sphere mesh) -> Near (spherical `VoxelTerrain` with shader-based overlap hiding) transitions, optional atmosphere rim shader, and both standalone (`host == null`) and multi-planet host slot arbitration.

## Quickstart

### 1. Drop-In Installation

Copy `addons/terrain_voxels/` into your project's `addons/` folder and enable **Terrain Voxels** in **Project -> Project Settings -> Plugins**. No external project settings or autoloads are required.

### 2. Planar Voxel Terrain

```gdscript
var density := VoxelNoise3DDensity.new()
density.amplitude = 2.5
density.ground_falloff = 14.0

var settings := VoxelTerrainSettings.new()
settings.density = density
settings.chunk_voxels = 32
settings.voxel_size = 1.0
settings.view_distance = 4
settings.streaming_shape = VoxelTerrainSettings.StreamingShape.PLANAR

var terrain := VoxelTerrain.new()
terrain.settings = settings
add_child(terrain)
```

### 3. Standalone Planet LOD

```gdscript
var cfg := VoxelPlanetConfig.new()
cfg.radius = 4000.0
cfg.surface_amplitude = 260.0
cfg.detail_amplitude = 5.0
cfg.has_atmosphere = true
cfg.atmosphere_color = Color(0.42, 0.72, 1.0)
cfg.atmosphere_height = 450.0

var planet := VoxelPlanet.new()
planet.config = cfg
planet.viewer = camera
planet.auto_update_lod = true
add_child(planet)
```

For multi-planet systems with floating origin (`DVec3`), disable `auto_update_lod` and call `planet.update_lod(offset, host)` each frame where `host` implements `try_acquire_near_slot(planet) -> bool` and `release_near_slot(planet)`.

## Exported Settings Reference

### `VoxelTerrain` (`Node3D`)
| Property | Default | Description |
| :--- | :--- | :--- |
| `enabled` | `true` | Enables or disables streaming/generation on this node. |
| `settings` | `null` | `VoxelTerrainSettings` resource defining density, chunk size, and streaming shape. |
| `viewer` | `null` | Primary `Node3D` to stream around (falls back to active `Camera3D`; extra viewers via `add_viewer()`). |
| `render_meshes` | `true` | Build visible meshes (GPU compute when available, else CPU fallback). |
| `generate_collision` | `true` | Build `StaticBody3D` / `ConcavePolygonShape3D` colliders around viewers. |
| `collision_layer` / `collision_mask` | `1` / `1` | Physics layers applied to generated chunk bodies. |
| `max_jobs` | `0` | Concurrent `WorkerThreadPool` jobs (`0` = CPU cores - 1). |
| `gpu_batch_size` | `4` | Max chunks dispatched per GPU compute batch (`1..16`). |
| `gpu_buffer_budget_mib` | `128` | VRAM storage buffer budget per terrain GPU mesher (dual-bank pipelined). |
| `gpu_mesh_uploads_per_frame` | `2` | Max GPU-meshed chunks uploaded to scene nodes per frame. |
| `cpu_uploads_per_frame` | `2` | Max CPU-meshed chunks and `ConcavePolygonShape3D` cooks uploaded per frame (`1..32`). |
| `preview_in_editor` / `auto_regenerate` / `regenerate_trigger` | `true` / `false` / `false` | `@tool` editor preview and resource-reactivity controls. |

- **Signals (`VoxelTerrain`):** `regenerated()`, `chunk_loaded(key: Vector3i, has_geometry: bool)`, `chunk_unloaded(key: Vector3i)`, `chunk_collision_ready(key: Vector3i, has_geometry: bool)`.
- **Key Methods (`VoxelTerrain`):** `regenerate()`, `add_viewer(node)`, `remove_viewer(node)`, `sample_density(world_pos: Vector3) -> float`, `stop_streaming()`, `is_idle()`, `covered_radius(local_position)`.

### `VoxelTerrainSettings` (`Resource`)
| Property | Default | Description |
| :--- | :--- | :--- |
| `density` | `VoxelHeightmapDensity` | `VoxelDensitySource` resource. |
| `iso_level` | `0.0` | Density threshold for the isosurface. |
| `material` | `null` | Material override applied to chunk `MeshInstance3D` nodes. |
| `chunk_voxels` | `32` | Voxels per chunk edge (`4..64`). |
| `voxel_size` | `1.0` | World meters per voxel. |
| `chunk_y_min` / `chunk_y_max` | `-1` / `1` | Inclusive Y chunk layer range (`PLANAR` mode only). |
| `streaming_shape` | `PLANAR` | `PLANAR` (horizontal disc) or `SPHERICAL` (3D ball with bounds culling). |
| `view_distance` | `6` | Mesh streaming radius in chunks. |
| `collision_distance` | `1` | Collision streaming radius in chunks. |
| `collision_stride` | `2` | Collision march stride (`1..8`, must divide `chunk_voxels`). |

### `VoxelPlanet` (`Node3D`) & `VoxelPlanetConfig` (`Resource`)
- `VoxelPlanet`: `@tool` node with `config`, `viewer`, `near_terrain_enabled`, `auto_update_lod`, `generate_collision`, `collision_layer`, `collision_mask`, `preview_in_editor`, `auto_regenerate`, `regenerate_trigger`; signals `regenerated()`, `tier_changed(tier)`, `mid_mesh_ready()`.
- `VoxelPlanetConfig`: `seed`, `radius`, `surface_noise_frequency`, `surface_noise_octaves`, `surface_ridged`, `surface_amplitude`, `detail_noise_frequency`, `detail_noise_octaves`, `detail_amplitude`, `falloff`, palette colors (`color_low`, `color_mid`, `color_high`, `color_steep`, `color_peak`), atmosphere (`has_atmosphere`, `atmosphere_color`, `atmosphere_height`, `atmosphere_density` — synced to surface fog shaders), `navigable_radius`, `tiers` (`Array[VoxelPlanetLodTier]`), `mid_grid`, `terrain_settings`, and GPU batching parameters.

## Public API Overview

- **Signals (`VoxelTerrain`):** `chunk_meshed(key)`, `chunk_collision_ready(key)`, `chunk_mesh_completed(key, has_geometry)`, `chunk_collision_completed(key, has_geometry)`.
- **Methods (`VoxelTerrain`):** `add_viewer(node)`, `remove_viewer(node)`, `regenerate()`, `stop_streaming()`, `is_idle()`, `covered_radius(local_position)`, `meshing_backend()`, `world_to_chunk(position)`, `chunk_origin(key)`.
- **Signals (`VoxelPlanet`):** `tier_changed(tier)`.
- **Methods (`VoxelPlanet`):** `update_lod(player_offset, host = null)`, `current_tier()`, `navigable_radius()`, `hidden_radius()`, `holds_near_slot()`, `near_terrain()`, `has_mid_mesh()`, `mid_mesh()`, `atmosphere_radius()`, `surface_material(layer)`, `register_kind(kind, script)`.
