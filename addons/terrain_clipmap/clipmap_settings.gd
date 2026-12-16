@tool
class_name ClipmapSettings
extends Resource
## Configuration resource for ClipmapTerrain.
## Controls nested LOD ring geometry, GPU displacement, heightmap source, and rolling collision.

@export_group("Clipmap Geometry")
## Quads along one side of each ring (sanitized to a multiple of 4, minimum 8).
@export_range(8, 256, 4) var grid_resolution: int = 64:
	set(value):
		grid_resolution = maxi(8, value)
		emit_changed()

## Number of nested LOD rings (1 = inner grid only; each outer ring doubles cell spacing).
@export_range(1, 10, 1) var ring_count: int = 5:
	set(value):
		ring_count = maxi(1, value)
		emit_changed()

## Vertex spacing in meters for the innermost (finest) clipmap ring.
@export_range(0.1, 32.0, 0.05) var base_cell_size: float = 1.0:
	set(value):
		base_cell_size = maxf(0.01, value)
		emit_changed()

@export_group("Heightmap & Shading")
## Seamless heightmap texture sampled by both the GPU vertex shader and CPU surface_height().
@export var heightmap: Texture2D:
	set(value):
		heightmap = value
		emit_changed()

## Vertical displacement amplitude in meters (applied to normalized [0, 1] height samples).
@export_range(0.0, 512.0, 0.5) var height_scale: float = 28.0:
	set(value):
		height_scale = value
		emit_changed()

## Vertical baseline offset in meters added after height_scale.
@export_range(-256.0, 256.0, 0.5) var height_offset: float = 0.0:
	set(value):
		height_offset = value
		emit_changed()

## World-to-UV multiplier (world meters * world_uv_scale -> [0, 1) heightmap UVs).
@export_range(0.0001, 0.25, 0.0001) var world_uv_scale: float = 0.0025:
	set(value):
		world_uv_scale = maxf(0.00001, value)
		emit_changed()

## Tints each LOD ring and draws cell-spacing grid lines to visualize clipmap transitions.
@export var debug_lod_rings: bool = false:
	set(value):
		debug_lod_rings = value
		emit_changed()

@export_group("Rolling Collision")
## Enables a local HeightMapShape3D StaticBody3D centered near the active viewer.
@export var collision_enabled: bool = true:
	set(value):
		collision_enabled = value
		emit_changed()

## Half-extent in collision cells around the viewer (grid is 2 * radius + 1 samples per axis).
@export_range(4, 128, 1) var collision_radius_cells: int = 32:
	set(value):
		collision_radius_cells = maxi(4, value)
		emit_changed()

## World spacing in meters between adjacent HeightMapShape3D collision samples.
@export_range(0.25, 16.0, 0.25) var collision_cell_size: float = 1.0:
	set(value):
		collision_cell_size = maxf(0.1, value)
		emit_changed()


## Returns grid_resolution rounded up to a multiple of 4 (minimum 8) so inner holes align cleanly.
func effective_grid_resolution() -> int:
	return maxi(8, ((grid_resolution + 3) / 4) * 4)


## Returns sanitized ring count (>= 1).
func effective_ring_count() -> int:
	return maxi(1, ring_count)


## Returns vertex spacing of the coarsest clipmap ring.
## Snapping the clipmap origin to multiples of this step keeps every LOD level world-locked.
func coarsest_step() -> float:
	return maxf(0.01, base_cell_size) * float(1 << (effective_ring_count() - 1))
