@tool
class_name VoxelPlanetConfig
extends Resource
## Everything that describes one planet.
##
## A VoxelPlanet re-reads this resource when `VoxelPlanet.config` is assigned, or when
## `VoxelPlanet.auto_regenerate` is enabled and this resource emits `changed`.

## Deterministic seed shared across surface, detail, and LOD noise generators.
@export var seed: int = 0:
	set(value):
		if seed == value:
			return
		seed = value
		emit_changed()
## Base radius in meters: the distance from the center to the base surface where
## surface noise is 0. Tier distances are measured from this radius.
@export_range(10.0, 1000000.0, 1.0, "or_greater") var radius: float = 1000.0:
	set(value):
		if radius == value:
			return
		radius = value
		emit_changed()
@export_group("Surface noise")
## Frequency of the surface noise, sampled at `dir * radius` (so in 1/meters).
@export var surface_noise_frequency: float = 0.0003:
	set(value):
		if surface_noise_frequency == value:
			return
		surface_noise_frequency = value
		emit_changed()
## Fractal octave count for coarse surface continent noise.
@export_range(1, 10, 1) var surface_noise_octaves: int = 5:
	set(value):
		if surface_noise_octaves == value:
			return
		surface_noise_octaves = value
		emit_changed()
## Uses ridged multi-fractal surface noise when enabled.
@export var surface_ridged: bool = false:
	set(value):
		if surface_ridged == value:
			return
		surface_ridged = value
		emit_changed()
## Base-surface height change in meters per unit of surface noise.
@export var surface_amplitude: float = 0.0:
	set(value):
		if surface_amplitude == value:
			return
		surface_amplitude = value
		emit_changed()
## Frequency of the 3D detail noise (near terrain only), in 1/meters.
@export var detail_noise_frequency: float = 0.01:
	set(value):
		if detail_noise_frequency == value:
			return
		detail_noise_frequency = value
		emit_changed()
## Fractal octave count for near-surface 3D overhang/detail noise.
@export_range(1, 10, 1) var detail_noise_octaves: int = 5:
	set(value):
		if detail_noise_octaves == value:
			return
		detail_noise_octaves = value
		emit_changed()
## Density change per unit of detail noise.
@export var detail_amplitude: float = 10.0:
	set(value):
		if detail_amplitude == value:
			return
		detail_amplitude = value
		emit_changed()
## Meters over which the radial term changes density by 1. Must be > 0.
@export_range(0.1, 1000.0, 0.1, "or_greater") var falloff: float = 8.0:
	set(value):
		if falloff == value:
			return
		falloff = value
		emit_changed()
@export_group("Palette")
## Low-elevation terrain tint.
@export var color_low: Color = Color.WHITE:
	set(value):
		if color_low == value:
			return
		color_low = value
		emit_changed()
## Mid-elevation terrain tint.
@export var color_mid: Color = Color.WHITE:
	set(value):
		if color_mid == value:
			return
		color_mid = value
		emit_changed()
## High-elevation terrain tint.
@export var color_high: Color = Color.WHITE:
	set(value):
		if color_high == value:
			return
		color_high = value
		emit_changed()
## Steep cliff/slope terrain tint.
@export var color_steep: Color = Color.WHITE:
	set(value):
		if color_steep == value:
			return
		color_steep = value
		emit_changed()
## Highest peak terrain tint.
@export var color_peak: Color = Color.WHITE:
	set(value):
		if color_peak == value:
			return
		color_peak = value
		emit_changed()
@export_group("Atmosphere")
## Enables the additive/alpha atmosphere shell around the planet.
@export var has_atmosphere: bool = false:
	set(value):
		if has_atmosphere == value:
			return
		has_atmosphere = value
		emit_changed()
## Primary atmosphere scattering tint color.
@export var atmosphere_color: Color = Color.WHITE:
	set(value):
		if atmosphere_color == value:
			return
		atmosphere_color = value
		emit_changed()
## Atmosphere thickness above base radius in meters.
@export var atmosphere_height: float = 0.0:
	set(value):
		if atmosphere_height == value:
			return
		atmosphere_height = value
		emit_changed()
## Optical density multiplier for the atmosphere shell shader.
@export var atmosphere_density: float = 1.0:
	set(value):
		if atmosphere_density == value:
			return
		atmosphere_density = value
		emit_changed()
@export_group("LOD")
## Distance from the planet center inside which near terrain runs.
## 0 or less means the baseline `radius + max(10 km, 0.5 * radius)`.
## Use resolved_navigable_radius() to read the effective value.
@export var navigable_radius: float = 0.0:
	set(value):
		if navigable_radius == value:
			return
		navigable_radius = value
		emit_changed()
## Ordered tier list (farthest first). Empty means default_tiers(). Every &"near"
## tier's enter_distance is always derived from the navigable radius, so the
## two can never disagree; use resolved_tiers() to read the effective list.
@export var tiers: Array[VoxelPlanetLodTier] = []:
	set(value):
		tiers = value
		emit_changed()
## Quads per cube face edge of the mid mesh.
@export_range(1, 512, 1) var mid_grid: int = 128:
	set(value):
		if mid_grid == value:
			return
		mid_grid = value
		emit_changed()
## Near-terrain chunk, voxel and streaming settings. The planet fills in density and
## material and forces SPHERICAL streaming. Null means default_terrain_settings().
@export var terrain_settings: VoxelTerrainSettings = default_terrain_settings():
	set(value):
		if terrain_settings == value:
			return
		terrain_settings = value
		emit_changed()
@export_group("Near terrain")
## Max WorkerThreadPool jobs for near-planet chunks (0 = cores - 1).
@export var max_jobs: int = 8:
	set(value):
		if max_jobs == value:
			return
		max_jobs = value
		emit_changed()
## Maximum near-planet chunks submitted together to the GPU mesher.
@export_range(1, 16) var gpu_batch_size: int = 16:
	set(value):
		if gpu_batch_size == value:
			return
		gpu_batch_size = value
		emit_changed()
## GPU storage buffer budget (MiB) for near-planet voxel meshing.
@export_range(1, 8192, 1, "or_greater", "suffix:MiB") var gpu_buffer_budget_mib: int = 256:
	set(value):
		if gpu_buffer_budget_mib == value:
			return
		gpu_buffer_budget_mib = value
		emit_changed()
## Maximum completed near-planet GPU meshes uploaded to the scene per frame.
@export_range(1, 16) var gpu_mesh_uploads_per_frame: int = 8:
	set(value):
		if gpu_mesh_uploads_per_frame == value:
			return
		gpu_mesh_uploads_per_frame = value
		emit_changed()

## Baseline hysteresis: each tier's exit margin is this fraction of its enter distance.
const EXIT_MARGIN_FRACTION := 0.1
## Baseline mid-tier entry, in planet radii above the base surface.
const MID_ENTER_RADII := 20.0
## Minimum height of the navigable shell above the base radius.
const MIN_NAVIGABLE_HEIGHT := 10000.0

## Builds a new VoxelPlanetDensity from seed, radius and the noise parameters. Each call
## returns an independent object (fresh noise resources), safe to hand to a worker.
## The surface noise uses `seed`, the detail noise `seed + 1`, so the two fields are
## decorrelated while both derive from the one planet seed.
func make_density() -> VoxelPlanetDensity:
	var d := VoxelPlanetDensity.new()
	d.radius = radius
	d.falloff = falloff
	d.surface_noise = _make_noise(seed, surface_noise_frequency, surface_noise_octaves)
	if surface_ridged:
		(d.surface_noise as FastNoiseLite).fractal_type = FastNoiseLite.FRACTAL_RIDGED
	d.surface_amplitude = surface_amplitude
	d.detail_noise = _make_noise(seed + 1, detail_noise_frequency, detail_noise_octaves)
	d.detail_amplitude = detail_amplitude
	return d

## Center distance inside which near terrain runs (see `navigable_radius`).
func resolved_navigable_radius() -> float:
	if navigable_radius > 0.0:
		return navigable_radius
	return radius + maxf(MIN_NAVIGABLE_HEIGHT, 0.5 * radius)

## Baseline tiers: far (always), mid at 20 radii above the surface, near at the
## navigable radius; each with a 10% exit margin.
func default_tiers() -> Array[VoxelPlanetLodTier]:
	var near_enter := resolved_navigable_radius() - radius
	var mid_enter := maxf(MID_ENTER_RADII * radius, near_enter * 2.0)
	return [
		_tier(&"far", INF, 0.0),
		_tier(&"mid", mid_enter, EXIT_MARGIN_FRACTION * mid_enter),
		_tier(&"near", near_enter, EXIT_MARGIN_FRACTION * near_enter),
	]

## The effective tier list: copies of `tiers` (or default_tiers() when empty), with
## every near tier's enter_distance set to `resolved_navigable_radius() - radius`,
## sorted farthest first (descending enter_distance, stable).
func resolved_tiers() -> Array[VoxelPlanetLodTier]:
	var out: Array[VoxelPlanetLodTier] = []
	if tiers.is_empty():
		out = default_tiers()
	else:
		for t in tiers:
			if t != null:
				out.append(t.duplicate() as VoxelPlanetLodTier)
	var near_enter := resolved_navigable_radius() - radius
	for t in out:
		if t.kind == &"near":
			t.enter_distance = near_enter
	# Stable insertion sort; tier lists are a handful of entries.
	for i in range(1, out.size()):
		var t := out[i]
		var j := i - 1
		while j >= 0 and out[j].enter_distance < t.enter_distance:
			out[j + 1] = out[j]
			j -= 1
		out[j + 1] = t
	return out

## `terrain_settings`, or the baseline when unset.
func resolved_terrain_settings() -> VoxelTerrainSettings:
	return terrain_settings if terrain_settings != null else default_terrain_settings()

## Baseline for near terrain on planets.
static func default_terrain_settings() -> VoxelTerrainSettings:
	var s := VoxelTerrainSettings.new()
	s.density = null
	s.chunk_voxels = 32
	s.voxel_size = 8.0
	s.view_distance = 5
	s.collision_distance = 1
	s.streaming_shape = VoxelTerrainSettings.StreamingShape.SPHERICAL
	return s

static func _make_noise(noise_seed: int, frequency: float, octaves: int) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = maxi(1, octaves)
	n.frequency = frequency
	n.seed = noise_seed
	return n

static func _tier(kind: StringName, enter: float, margin: float) -> VoxelPlanetLodTier:
	var t := VoxelPlanetLodTier.new()
	t.kind = kind
	t.enter_distance = enter
	t.exit_margin = margin
	return t
