@tool
extends Resource
class_name VoxelTerrainSettings
## Everything that determines terrain shape. Two peers with equal settings
## (including noise seeds) generate identical collision.

## What the terrain looks like: VoxelHeightmapDensity, VoxelNoise3DDensity, VoxelPlanetDensity, or a custom source.
@export var density: VoxelDensitySource = VoxelHeightmapDensity.new():
	set(value):
		if density == value:
			return
		density = value
		emit_changed()
## Density value at which the surface sits.
@export var iso_level: float = 0.0:
	set(value):
		if iso_level == value:
			return
		iso_level = value
		emit_changed()
## Material applied to chunk meshes (ShaderMaterial or StandardMaterial3D).
@export var material: Material:
	set(value):
		if material == value:
			return
		material = value
		emit_changed()

@export_group("Chunks")
## Voxels per chunk axis.
@export_range(4, 64, 1) var chunk_voxels: int = 32:
	set(value):
		if chunk_voxels == value:
			return
		chunk_voxels = value
		emit_changed()
## Size of one voxel in meters.
@export_range(0.05, 64.0, 0.05, "or_greater") var voxel_size: float = 1.0:
	set(value):
		if voxel_size == value:
			return
		voxel_size = value
		emit_changed()
## Vertical range of chunk layers to generate (inclusive, in chunk units).
## Chunks with no surface are skipped cheaply, so a generous range costs little.
## Ignored in SPHERICAL streaming, which covers a 3D ball around each viewer.
@export var chunk_y_min: int = -1:
	set(value):
		if chunk_y_min == value:
			return
		chunk_y_min = value
		emit_changed()
## Inclusive upper chunk Y layer index in PLANAR mode.
@export var chunk_y_max: int = 1:
	set(value):
		if chunk_y_max == value:
			return
		chunk_y_max = value
		emit_changed()

@export_group("Streaming")
## Shape of the streamed region: PLANAR streams a horizontal disc around each viewer,
## SPHERICAL streams a 3D ball of chunks, skipping chunks the density source proves
## hold no surface (used by planets).
enum StreamingShape { PLANAR, SPHERICAL }
@export var streaming_shape: StreamingShape = StreamingShape.PLANAR:
	set(value):
		if streaming_shape == value:
			return
		streaming_shape = value
		emit_changed()
## Radius, in chunks, around each viewer that gets visible meshes (horizontal in
## PLANAR mode, 3D in SPHERICAL mode).
@export_range(0, 64, 1, "or_greater") var view_distance: int = 6:
	set(value):
		if view_distance == value:
			return
		view_distance = value
		emit_changed()
## Radius, in chunks, around each viewer that gets collision (horizontal in PLANAR
## mode, 3D in SPHERICAL mode).
@export_range(0, 32, 1, "or_greater") var collision_distance: int = 1:
	set(value):
		if collision_distance == value:
			return
		collision_distance = value
		emit_changed()
## Collision is marched every Nth voxel. Higher is faster to build but less accurate.
## Must divide chunk_voxels; otherwise 1 is used.
@export_range(1, 8, 1) var collision_stride: int = 2:
	set(value):
		if collision_stride == value:
			return
		collision_stride = value
		emit_changed()

func chunk_world_size() -> float:
	return chunk_voxels * voxel_size

func effective_collision_stride() -> int:
	return collision_stride if chunk_voxels % collision_stride == 0 else 1
