@tool
@abstract
class_name HeightmapSource
extends Resource
## Abstract base resource for CPU heightfield data sources.
##
## Coordinates `(x, z)` are in terrain-local horizontal space. Subclasses must
## implement `sample_height(x, z)` and ensure `snapshot()` returns an
## independent, read-only-safe copy for background WorkerThreadPool tasks.


## Returns terrain height Y at terrain-local coordinates `(x, z)`.
@abstract func sample_height(x: float, z: float) -> float


## Batch-samples a regular `gw x gh` XZ grid starting at `(origin_x, origin_z)` with
## spacing `(step_x, step_z)` in row-major order. Subclasses can override for fast paths.
func sample_grid(
	origin_x: float,
	origin_z: float,
	step_x: float,
	step_z: float,
	gw: int,
	gh: int
) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(gw * gh)
	for zi in gh:
		var wz := origin_z + float(zi) * step_z
		var row := zi * gw
		for xi in gw:
			out[row + xi] = sample_height(origin_x + float(xi) * step_x, wz)
	return out


## Estimates the terrain surface normal at `(x, z)` via central differences.
func sample_normal(x: float, z: float, step: float = 0.5) -> Vector3:
	var h_step := maxf(step, 0.001)
	var dx := (sample_height(x + h_step, z) - sample_height(x - h_step, z)) / (2.0 * h_step)
	var dz := (sample_height(x, z + h_step) - sample_height(x, z - h_step)) / (2.0 * h_step)
	return Vector3(-dx, 1.0, -dz).normalized()


## Returns an isolated copy of all state read by `sample_height()` so worker
## threads can sample safely even if main-thread properties change later.
func snapshot() -> HeightmapSource:
	return self


## Returns true if this source has a finite bounded domain (e.g. a clamped image).
func has_finite_bounds() -> bool:
	return false


## Returns the bounded XZ rectangle in terrain-local space, or an empty Rect2()
## if the source is unbounded/infinite.
func get_bounds_rect() -> Rect2:
	return Rect2()
