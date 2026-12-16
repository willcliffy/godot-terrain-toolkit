@tool
@abstract
extends Resource
class_name VoxelDensitySource
## Base class for anything that defines terrain shape as a density field.
##
## Convention: density > iso_level is solid, density < iso_level is air.
## Subclasses override `fill()`. It is called from worker threads, so it must
## only read state (no mutating shared resources such as noise offsets).
##
## Future editable terrain can be a source that wraps another source and applies
## stored edits on top of the grid that source returns.

## Fills a grid with `dims` samples per axis. Sample (x, y, z) is taken at
## `origin + Vector3(x, y, z) * spacing` and stored at index `x + dims.x * (y + dims.y * z)`.
## May return an empty array when the region provably contains no surface
## (entirely solid or entirely air), which lets the chunk be skipped.
@abstract func fill(origin: Vector3, spacing: float, dims: Vector3i, iso_level: float) -> PackedFloat32Array

## Point-samples density at a single terrain-local coordinate `local_pos`.
func sample(local_pos: Vector3) -> float:
	var buf := fill(local_pos, 1.0, Vector3i.ONE, 0.0)
	return buf[0] if not buf.is_empty() else 0.0

## Captures the density field for a generation on the main thread. Custom sources
## that can change at runtime must override this to return an independent copy
## of all state read by fill(), including any nested mutable resources.
func snapshot() -> VoxelDensitySource:
	return self

## Whether the region `aabb` (in the same space as fill()) may contain the surface.
## Sources override this only with a *proven* bound; the default is "unknown", so
## the streamer always queues the chunk.
func may_contain_surface(aabb: AABB, iso_level: float) -> bool:
	return true

## Whether `noise` is proven to return values in [-1, 1]. Only a plain built-in
## FastNoiseLite (no script, not a subclass) with a non-cellular type and either no
## fractal or an FBM/ridged fractal with weighted strength in [0, 1] qualifies.
## Anything else (cellular, ping-pong, custom Noise resources) reports false, and
## callers must not use an amplitude as a bound for it.
static func has_unit_noise_bound(noise: Noise) -> bool:
	var fast_noise := noise as FastNoiseLite
	if fast_noise == null or fast_noise.get_class() != &"FastNoiseLite" or fast_noise.get_script() != null:
		return false
	if fast_noise.noise_type == FastNoiseLite.TYPE_CELLULAR:
		return false
	if fast_noise.fractal_type == FastNoiseLite.FRACTAL_NONE:
		return true
	# FastNoiseLite requires weights in [0, 1] to preserve its output bound.
	return ((fast_noise.fractal_type == FastNoiseLite.FRACTAL_FBM
		or fast_noise.fractal_type == FastNoiseLite.FRACTAL_RIDGED)
		and fast_noise.fractal_weighted_strength >= 0.0
		and fast_noise.fractal_weighted_strength <= 1.0)
