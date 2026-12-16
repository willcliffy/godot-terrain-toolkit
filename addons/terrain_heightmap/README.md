# Terrain Heightmap (`addons/terrain_heightmap`)

Pure-GDScript CPU heightmap terrain plugin for **Godot 4.7.2**, supporting both **finite single-mesh heightmaps** (with `HeightMapShape3D` or trimesh collision) and **streamed chunked LOD terrain** via `WorkerThreadPool`.

## Showcase

- ![Streamed Noise LOD Overview](../../docs/screenshots/heightmap/noise_lod_overview.png)
- ![Finite Image Heightmap](../../docs/screenshots/heightmap/image_heightmap.png)

## Features

- **Pluggable Height Sources (`HeightmapSource`):**
  - `NoiseHeightmapSource`: `FastNoiseLite` / `Noise` heightfields with `amplitude`, `base_height`, and deep-copied thread-safe `snapshot()`.
  - `ImageHeightmapSource`: `Texture2D` / `Image` heightfields with bilinear interpolation, `CLAMP` vs `REPEAT` wrapping, `terrain_size`, `max_height`, `base_height`, and main-thread `FORMAT_RF` `Image` snapshots safe for worker threads.
- **Dual Modes (`HeightmapTerrain`):**
  - `FINITE`: Single configurable-resolution `ArrayMesh` honoring non-zero `source.get_bounds_rect()` offsets + `HeightMapShape3D` or `ConcavePolygonShape3D` trimesh collision.
  - `STREAMED`: `WorkerThreadPool` chunked LOD around `viewer` (+ extra viewers via `add_viewer()`, or active `Camera3D`) with `load_radius` / `unload_radius` hysteresis, live collision-only toggling without rebuilding visuals, and downward border **edge skirts**.
- **World-Space Slope Shader (`heightmap_slope.gdshader`):** Optional built-in `use_default_slope_material` toggle blending valley meadow, upland grass, steep rock cliffs, and snow caps by world-space normal and elevation.
- **Headless-Safe:** Mesh arrays, `HeightMapShape3D`, and `ConcavePolygonShape3D` collision build cleanly in `--headless` Godot.

## Quickstart

### 1. Drop-In Installation

Copy `addons/terrain_heightmap/` into your project's `addons/` folder and enable **Terrain Heightmap** in **Project -> Project Settings -> Plugins**. No external dependencies or autoloads are required.

### 2. Streamed Infinite Noise Terrain

```gdscript
var src := NoiseHeightmapSource.new()
src.amplitude = 34.0
src.base_height = 2.0

var terrain := HeightmapTerrain.new()
terrain.mode = HeightmapTerrain.Mode.STREAMED
terrain.source = src
terrain.chunk_size = 48.0
terrain.load_radius = 192.0
terrain.unload_radius = 256.0
terrain.skirt_depth = 4.0
terrain.viewer = player_node
add_child(terrain)
```

### 3. Finite Image Heightmap + `HeightMapShape3D`

```gdscript
var src := ImageHeightmapSource.new()
src.texture = preload("res://my_heightmap.png")
src.terrain_size = Vector2(200.0, 200.0)
src.max_height = 40.0
src.wrap_mode = ImageHeightmapSource.WrapMode.CLAMP

var terrain := HeightmapTerrain.new()
terrain.mode = HeightmapTerrain.Mode.FINITE
terrain.source = src
terrain.mesh_resolution = Vector2i(160, 160)
terrain.finite_collision_type = HeightmapTerrain.FiniteCollisionType.HEIGHTMAP_SHAPE
add_child(terrain)
```

## Exported Properties Reference (`HeightmapTerrain`)

| Property | Default | Description |
| :--- | :--- | :--- |
| `source` | `null` | `HeightmapSource` (`NoiseHeightmapSource` or `ImageHeightmapSource`). |
| `mode` | `STREAMED` | `FINITE` (single mesh) or `STREAMED` (chunked LOD); Inspector hides irrelevant mode group via `_validate_property()`. |
| `material` / `use_default_slope_material` | `null` / `false` | Custom `Material` override, or built-in `heightmap_slope.gdshader` preset when `material` is `null`. |
| `uv_scale` | `Vector2(1, 1)` | UV multiplier across `terrain_size` (`FINITE`) or per chunk (`STREAMED`). |
| `terrain_size` | `Vector2(100, 100)` | World XZ footprint in `FINITE` mode when `use_source_bounds` is false/unbounded. |
| `use_source_bounds` | `true` | Adopt `source.get_bounds_rect()` (both size and non-zero position) in `FINITE` mode when available. |
| `mesh_resolution` | `Vector2i(65, 65)` | Vertex grid dimensions `(W, H)` in `FINITE` mode. |
| `finite_collision_type` | `HEIGHTMAP_SHAPE` | `HEIGHTMAP_SHAPE` or `TRIMESH` (`ConcavePolygonShape3D`) in `FINITE` mode. |
| `viewer` | `null` | Primary `Node3D` for `STREAMED` mode (falls back to active `Camera3D`; extra viewers via `add_viewer()`). |
| `chunk_size` | `48.0` | Square world size per streamed chunk. |
| `load_radius` / `unload_radius` | `192.0` / `256.0` | Streaming load and hysteresis unload radii around viewers. |
| `max_subdivisions` / `min_subdivisions` | `32` / `4` | Edge subdivisions between `lod_start_radius` and `lod_end_radius`. |
| `skirt_depth` | `4.0` | Downward chunk border skirt depth in world units (`0` disables skirts). |
| `generate_collision` | `true` | Enables `StaticBody3D` collision generation (toggles without rebuilding visual meshes). |
| `collision_radius` | `160.0` | Max distance from viewers for streamed trimesh collision (`< 0` = all chunks). |
| `collision_layer` / `collision_mask` | `1` / `1` | Physics layers applied to generated `StaticBody3D` terrain colliders. |
| `preview_in_editor` / `auto_regenerate` / `regenerate_trigger` | `true` / `false` / `false` | `@tool` editor preview and resource-change rebuild controls. |

## Public API Overview

- **Signals:** `regenerated()`, `chunk_loaded(key: Vector2i)`, `chunk_lod_changed(key: Vector2i, subdivisions: int)`, `chunk_unloaded(key: Vector2i)`.
- **Methods (`HeightmapTerrain`):**
  - `surface_height(x: float, z: float) -> float`
  - `surface_normal(x: float, z: float, step: float = 0.5) -> Vector3`
  - `regenerate() -> void`
  - `add_viewer(node: Node3D) -> void` / `remove_viewer(node: Node3D) -> void`
  - `active_chunk_count() -> int` / `is_idle() -> bool`
- **Methods (`HeightmapSource`):**
  - `sample_height(x: float, z: float) -> float`
  - `sample_normal(x: float, z: float, step: float = 0.5) -> Vector3`
  - `snapshot() -> HeightmapSource`
  - `has_finite_bounds() -> bool` / `get_bounds_rect() -> Rect2`
