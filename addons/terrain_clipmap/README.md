# Terrain Clipmap (`addons/terrain_clipmap`)

Procedural nested-ring GPU geometry clipmap terrain for **Godot 4.7.2**, with world-locked quantized snapping, per-pixel central-difference shader normals, matching CPU `surface_height(x, z)` queries, and rolling `HeightMapShape3D` collision.

## Showcase

- ![Clipmap Flyover](../../docs/screenshots/clipmap/clipmap_flyover.png)
- ![Clipmap LOD Rings](../../docs/screenshots/clipmap/clipmap_lod_rings.png)

## Features

- **100% Procedural Geometry Clipmap:** Generates nested LOD rings (`ArrayMesh`, one surface per ring) with conformal 3-triangle inner-border stitching — zero `.obj` binary dependencies and zero T-junction cracks.
- **World-Locked Snapping:** Quantizes the clipmap origin to integer multiples of the coarsest ring step (`base_cell_size * 2^(ring_count - 1)`), eliminating vertex swimming across every LOD ring when the camera moves.
- **Godot 4.7.2 Spatial Shader (`clipmap.gdshader`):** Displaces `VERTEX.y` from `MODEL_MATRIX` world coordinates using `filter_linear_mipmap` heightmap sampling, computes crisp central-difference normals in `fragment()`, blends valley grass, alpine scree, stratified rock cliffs, and snow caps by elevation and slope, and includes a toggleable `debug_lod_rings` overlay with `fwidth`-antialiased grid lines.
- **CPU / GPU Parity & Headless Collision:** `surface_height(x, z)` reproduces the shader's exact UV wrapping and texel-center bilinear filtering on the CPU, driving a rolling local `HeightMapShape3D` `StaticBody3D` around the active viewer even in `--headless` mode. Non-identity rotation or non-uniform scale triggers an Inspector configuration warning.

## Quickstart

### 1. Drop-In Installation

Copy `addons/terrain_clipmap/` into your project's `addons/` folder and enable **Terrain Clipmap** in **Project -> Project Settings -> Plugins**. No external project settings or autoloads are required.

### 2. Procedural Clipmap Scene

```gdscript
var noise := FastNoiseLite.new()
noise.seed = 1042
noise.frequency = 0.008
noise.fractal_octaves = 5

var heightmap := NoiseTexture2D.new()
heightmap.width = 512
heightmap.height = 512
heightmap.seamless = true
heightmap.noise = noise

var settings := ClipmapSettings.new()
settings.grid_resolution = 64
settings.ring_count = 6
settings.base_cell_size = 1.0
settings.height_scale = 48.0
settings.world_uv_scale = 0.0022
settings.heightmap = heightmap

var terrain := ClipmapTerrain.new()
terrain.settings = settings
terrain.viewer = camera
add_child(terrain)
```

## Exported Settings Reference

### `ClipmapTerrain` (`Node3D`)
| Property | Default | Description |
| :--- | :--- | :--- |
| `settings` | `null` | `ClipmapSettings` resource controlling rings, heightmap, shading, and collision. |
| `viewer` | `null` | `Node3D` to track (falls back to the active `Camera3D` at runtime when `null`). |
| `material_override` | `null` | Optional custom `ShaderMaterial` (uses built-in `clipmap.gdshader` when `null`). |
| `generate_collision` | `true` | Enables rolling `HeightMapShape3D` physics collision around the viewer. |
| `collision_layer` / `collision_mask` | `1` / `1` | Physics layers applied to the rolling `StaticBody3D`. |
| `auto_update` | `true` | Automatically snaps clipmap position and updates rolling collision each frame. |
| `preview_in_editor` / `auto_regenerate` / `regenerate_trigger` | `true` / `true` / `false` | `@tool` editor preview and `ClipmapSettings` reactivity controls. |

### `ClipmapSettings` (`Resource`)
| Property | Default | Description |
| :--- | :--- | :--- |
| `grid_resolution` | `64` | Quads per ring side (snapped in its setter to a multiple of 4, minimum `8`). |
| `ring_count` | `5` | Number of nested LOD rings (`1` = inner dense grid only). |
| `base_cell_size` | `1.0` | Vertex spacing in meters for the innermost ring. |
| `heightmap` | `null` | Seamless `NoiseTexture2D` or `ImageTexture` (built-in fallback created if `null`). |
| `height_scale` | `28.0` | Vertical displacement amplitude in meters. |
| `height_offset` | `0.0` | Vertical baseline offset in meters. |
| `world_uv_scale` | `0.0025` | World-meters-to-UV multiplier (`world_xz * world_uv_scale`). |
| `debug_lod_rings` | `false` | Tints each LOD ring and draws cell-spacing grid lines. |
| `collision_radius_cells` | `32` | Half-extent of the local collision grid in cells (`2 * r + 1` samples wide). |
| `collision_cell_size` | `1.0` | World spacing in meters between collision height samples. |

## Public API Overview

- **Signals (`ClipmapTerrain`):** `regenerated()`, `collision_updated(center: Vector2)`.
- **Methods (`ClipmapTerrain`):**
  - `regenerate() -> void`
  - `update_clipmap(force_collision: bool = false) -> void`
  - `snap_position(world_pos: Vector3) -> Vector2`
  - `get_snap_step() -> float`
  - `surface_height(x: float, z: float) -> float`
  - `set_debug_lod_rings(enabled: bool) -> void`
  - `get_mesh() -> ArrayMesh`, `get_mesh_instance() -> MeshInstance3D`, `get_collision_body() -> StaticBody3D`, `get_collision_center() -> Vector2`, `get_shader_material() -> ShaderMaterial`
- **Methods (`ClipmapSettings`):**
  - `effective_grid_resolution() -> int`, `effective_ring_count() -> int`, `coarsest_step() -> float`
