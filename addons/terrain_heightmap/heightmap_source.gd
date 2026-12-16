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
