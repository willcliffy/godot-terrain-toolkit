@tool
class_name VoxelPlanet
extends Node3D
## A procedural planet with Far / Mid / Near LOD tiers.
##
## `host` (passed to update_lod) is optional and duck-typed: when provided, it must
## implement `try_acquire_near_slot(planet) -> bool` and `release_near_slot(planet)`
## so multiple planets can arbitrate exclusive near-terrain GPU slots. When `host` is
## null, the planet operates standalone and grants itself the near slot.
##
## Each frame the owner (or auto_update_lod when enabled) calls update_lod() with the
## viewer's offset from the planet center (DVec3 or Vector3):
## 1. polls and starts the mid-mesh build (pre-build range, tokens),
## 2. selects a tier from the data-driven tier list (with hysteresis),
## 3. switches representations on a tier change and updates the current one,
## 4. keeps ticking representations that are still releasing (near terrain),
## 5. pushes hide_center / hide_radius to the mid and near material instances.

signal regenerated
signal tier_changed(tier: StringName)

const DVec3 := preload("dvec3.gd")
const PlanetRepresentation := preload("planet_representation.gd")
const FarRepresentation := preload("far_representation.gd")
const MidRepresentation := preload("mid_representation.gd")
const NearRepresentation := preload("near_representation.gd")
const MidMeshBuilder := preload("mid_mesh_builder.gd")
const SURFACE_SHADER := preload("planet_surface.gdshader")
const ATMOSPHERE_SHADER := preload("atmosphere.gdshader")

## `layer` uniform values / indices for surface_material().
const LAYER_FAR := 0
const LAYER_MID := 1
const LAYER_NEAR := 2
const FAR_PROXY_RADIAL_SEGMENTS := 48
const FAR_PROXY_RINGS := 24

@export_group("Configuration")
## Assigning a config invalidates any in-flight mid build, drops the cached mid mesh,
## and re-enters the tiers on the next update_lod().
@export var config: VoxelPlanetConfig:
	set = _set_config
## The near terrain's viewer. When null, the near tier is not ready unless a viewer is assigned.
@export var viewer: Node3D
## Enables or disables the near voxel terrain tier on this planet.
@export var near_terrain_enabled: bool = true
## When true, _process automatically calls update_lod() using `viewer` (or active camera).
@export var auto_update_lod: bool = false:
	set(value):
		auto_update_lod = value
		if is_inside_tree():
			set_process(auto_update_lod and (not Engine.is_editor_hint() or preview_in_editor))

@export_group("Collision")
## Enables near-terrain ConcavePolygonShape3D collision on active near chunks.
@export var generate_collision: bool = false:
	set(value):
		if generate_collision == value:
			return
		generate_collision = value
		if near_terrain() != null:
			near_terrain().generate_collision = value
## Physics layers assigned to near-terrain collision bodies.
@export_flags_3d_physics var collision_layer: int = 1:
	set(value):
		collision_layer = value
		if near_terrain() != null:
			near_terrain().collision_layer = value
## Physics layers scanned by near-terrain collision bodies.
@export_flags_3d_physics var collision_mask: int = 1:
	set(value):
		collision_mask = value
		if near_terrain() != null:
			near_terrain().collision_mask = value

@export_group("Editor")
## Updates planet LOD preview automatically inside the Godot editor when enabled (opt-in).
@export var preview_in_editor: bool = false:
	set(value):
		preview_in_editor = value
		if Engine.is_editor_hint() and is_inside_tree():
			set_process(auto_update_lod and preview_in_editor)
			if preview_in_editor and config != null:
				regenerate()
## Automatically rebuilds when `config` emits `changed` (heavy; opt-in).
@export var auto_regenerate: bool = false
## Click in the Inspector to rebuild planet tiers and geometry.
@export var regenerate_trigger: bool = false:
	set(value):
		regenerate_trigger = false
		if value and is_inside_tree():
			regenerate()

## Diagnostics (read-only for callers; used by tests): mid builds started, applied, and
## discarded because their token was stale.
var mid_builds_started := 0
var mid_builds_applied := 0
var mid_builds_discarded := 0
## Wall time of the last applied build on its worker, and of applying it to an
## ArrayMesh on the main thread, in milliseconds.
var last_mid_build_msec := 0.0
var last_mid_apply_msec := 0.0

## One mid-mesh build on the WorkerThreadPool. The worker touches only this object
## (never the planet), so a build that outlives its planet is harmless.
class MidBuildJob extends RefCounted:
	var token: int
	var density: VoxelPlanetDensity
	var grid: int
	var task_id := -1
	var arrays: Array = []
	var build_usec := 0

	func run() -> void:
		var t0 := Time.get_ticks_usec()
		arrays = MidMeshBuilder.build(density, grid)
		build_usec = Time.get_ticks_usec() - t0

var _tiers: Array[VoxelPlanetLodTier] = []
var _reps: Array[PlanetRepresentation] = []
var _current := -1
## Representations that exited but have not finished releasing.
var _releasing: Array[PlanetRepresentation] = []
var _config_dirty := true
var _prebuild_distance := -INF
var _density: VoxelPlanetDensity

var _build_token := 0
## Every build still in flight, current or stale. At most one is started at a time.
var _jobs: Array[MidBuildJob] = []
var _mid_mesh: ArrayMesh

var _far_instance: MeshInstance3D
var _mid_instance: MeshInstance3D
var _atmosphere_shell: MeshInstance3D
var _atmosphere_radius := 0.0
var _materials: Array[ShaderMaterial] = []

var _hidden_radius := 0.0
var _hide_center := Vector3.ZERO
var _host: Object
var _slot_host: Object
var _holds_slot := false

## Kind -> representation script. Built lazily (see _kind_script()).
static var _kind_registry: Dictionary = {}
## Builds whose planet was freed mid-flight; waited for once complete (see _reap_orphans()).
static var _orphan_jobs: Array = []

func _init() -> void:
	set_notify_transform(true)
	for layer in 3:
		var m := ShaderMaterial.new()
		m.shader = SURFACE_SHADER
		m.set_shader_parameter("layer", layer)
		m.set_shader_parameter("flat_mode", layer == LAYER_FAR)
		_materials.append(m)

func _ready() -> void:
	_ensure_nodes()
	_push_world_to_planet()
	if Engine.is_editor_hint() and not preview_in_editor:
		set_process(false)
		return
	set_process(auto_update_lod)


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if config == null:
		warnings.append("Assign a VoxelPlanetConfig resource.")
	elif config.falloff <= 0.0:
		warnings.append("VoxelPlanetConfig.falloff must be > 0.")
	return warnings

func _process(_delta: float) -> void:
	if not auto_update_lod or config == null:
		return
	var target: Node3D = viewer
	if not is_instance_valid(target) or not target.is_inside_tree():
		target = get_viewport().get_camera_3d()
	if target != null:
		update_lod(target.global_position - global_position)

func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_push_world_to_planet()
	elif what == NOTIFICATION_PREDELETE:
		# Invalidate in-flight builds; whoever finishes later waits for them.
		_build_token += 1
		if not _jobs.is_empty():
			VoxelPlanet._adopt_orphans(_jobs)
			_jobs = []
		if _holds_slot and _slot_host != null and is_instance_valid(_slot_host):
			_slot_host.release_near_slot(self)
		_holds_slot = false
		_slot_host = null

# --- Public API ----------------------------------------------------------------

## Convenience factory to build a double-precision vector from a Vector3.
static func dvec3_from(v: Vector3) -> DVec3:
	return DVec3.new(v.x, v.y, v.z)

## Center distance inside which near terrain runs (VoxelPlanetConfig.navigable_radius,
## derived from the baseline when unset). 0 without a config.
func navigable_radius() -> float:
	return config.resolved_navigable_radius() if config != null else 0.0

## Kind of the current tier (&"far", &"mid", &"near"), or &"" before the first update.
func current_tier() -> StringName:
	return _tiers[_current].kind if _current >= 0 and _current < _tiers.size() else &""

## Radius around the player (planet-local) inside which the mid mesh is hidden:
## max(0, near covered radius - overlap) while near is active, else 0.
func hidden_radius() -> float:
	return _hidden_radius

## True from acquiring the near slot until the near terrain has been freed and
## the slot released (the last release step).
func holds_near_slot() -> bool:
	return _holds_slot

## Maps world space to planet-local space.
func world_to_planet() -> Transform3D:
	return (global_transform if is_inside_tree() else transform).affine_inverse()

## Outer radius of the atmosphere in meters from the planet center, or zero if airless.
func atmosphere_radius() -> float:
	return _atmosphere_radius

## `player_offset` is viewer_world - planet_world (DVec3 or Vector3).
## `host` is optional; pass null for standalone single-planet operation.
func update_lod(player_offset: Variant, host: Object = null) -> void:
	if config == null:
		push_error("VoxelPlanet.update_lod: planet has no config")
		return
	var offset: DVec3
	if player_offset is Vector3:
		var v := player_offset as Vector3
		offset = DVec3.new(v.x, v.y, v.z)
	else:
		offset = player_offset as DVec3
	if offset == null:
		push_error("VoxelPlanet.update_lod: invalid player_offset")
		return

	_host = host
	_ensure_nodes()
	var just_exited: PlanetRepresentation = null
	if _config_dirty:
		just_exited = _reset_for_config()

	var surface_distance := offset.length() - config.radius
	var player_local := world_to_planet().basis * offset.to_vector3()

	_update_mid_build(surface_distance)

	var next := _select_tier(surface_distance)
	if next != _current:
		if _current >= 0:
			var old := _reps[_current]
			old.exit()
			if not old.is_released():
				_releasing.append(old)
				just_exited = old
		_current = next
		if _current >= 0:
			_reps[_current].enter(self)
		tier_changed.emit(current_tier())
	if _current >= 0:
		_reps[_current].update(player_local)

	# Releasing representations start polling the frame after exit().
	if not _releasing.is_empty():
		for rep in _releasing.duplicate():
			if rep == just_exited:
				continue
			rep.update(player_local)
			if rep.is_released():
				_releasing.erase(rep)

	_hide_center = player_local
	_push_hide_now()

## Whether the cached mid mesh exists (built and applied for the current config).
func has_mid_mesh() -> bool:
	return _mid_mesh != null

## The cached mid mesh, or null.
func mid_mesh() -> ArrayMesh:
	return _mid_mesh

## True while any mid build (current or stale) is running on a worker.
func is_mid_build_in_flight() -> bool:
	return not _jobs.is_empty()

## True while an exited representation (near terrain) is still releasing.
func has_releasing_representation() -> bool:
	return not _releasing.is_empty()

## The planet's density (the near terrain's source; it snapshots it).
func density() -> VoxelPlanetDensity:
	return _density

## Shader material instance for LAYER_FAR, LAYER_MID or LAYER_NEAR.
func surface_material(layer: int) -> ShaderMaterial:
	return _materials[layer]

## The far proxy node (child of this root).
func far_proxy() -> MeshInstance3D:
	_ensure_nodes()
	return _far_instance

## The mid mesh node (child of this root); its mesh is the cached mid mesh.
func mid_mesh_instance() -> MeshInstance3D:
	_ensure_nodes()
	return _mid_instance

## The live near terrain (active or still releasing), or null.
func near_terrain() -> VoxelTerrain:
	if _current >= 0 and _reps[_current] is NearRepresentation:
		var t := (_reps[_current] as NearRepresentation).terrain()
		if t != null:
			return t
	for rep in _releasing:
		if rep is NearRepresentation and (rep as NearRepresentation).terrain() != null:
			return (rep as NearRepresentation).terrain()
	return null

## The resolved tier list in use (farthest first).
func tiers() -> Array[VoxelPlanetLodTier]:
	return _tiers

## Registers a representation script for a tier kind. A new kind is a
## PlanetRepresentation subclass plus this call plus an entry in the tier list.
static func register_kind(kind: StringName, script: Script) -> void:
	_kind_script(kind)  # make sure the built-ins are present
	_kind_registry[kind] = script

# --- Tier selection ------------------------------------------------------------

## Walks the tiers from nearest to farthest and returns the index of the first whose
## distance condition holds and whose representation is ready. A tier at or
## farther than the current one keeps its exit margin (hysteresis), so hovering at a
## boundary does not thrash. Returns -1 if none qualifies.
func _select_tier(surface_distance: float) -> int:
	for i in range(_tiers.size() - 1, -1, -1):
		var tier := _tiers[i]
		var limit := tier.enter_distance
		if _current >= i:
			limit += tier.exit_margin
		if surface_distance < limit and _reps[i].is_ready(self):
			return i
	return -1

# --- Mid mesh build ------------------------------------------------------------

func _update_mid_build(surface_distance: float) -> void:
	_poll_mid_builds()
	if _mid_mesh != null:
		return  # cached; leaving range never discards an applied mesh
	var in_range := surface_distance < _prebuild_distance
	if in_range:
		if _jobs.is_empty():
			_start_mid_build()
	elif _has_current_build():
		# Left the pre-build range before completion.
		_build_token += 1

func _start_mid_build() -> void:
	var job := MidBuildJob.new()
	job.token = _build_token
	job.density = config.make_density()
	job.grid = config.mid_grid
	job.task_id = WorkerThreadPool.add_task(job.run, false, "Planet mid mesh")
	_jobs.append(job)
	mid_builds_started += 1

func _poll_mid_builds() -> void:
	for i in range(_jobs.size() - 1, -1, -1):
		var job := _jobs[i]
		if not WorkerThreadPool.is_task_completed(job.task_id):
			continue
		WorkerThreadPool.wait_for_task_completion(job.task_id)
		_jobs.remove_at(i)
		if job.token == _build_token and _mid_mesh == null and not job.arrays.is_empty():
			_apply_mid_mesh(job)
		else:
			mid_builds_discarded += 1

func _has_current_build() -> bool:
	for job in _jobs:
		if job.token == _build_token:
			return true
	return false

func _apply_mid_mesh(job: MidBuildJob) -> void:
	var t0 := Time.get_ticks_usec()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.arrays)
	_mid_mesh = mesh
	_mid_instance.mesh = mesh
	last_mid_build_msec = job.build_usec / 1000.0
	last_mid_apply_msec = (Time.get_ticks_usec() - t0) / 1000.0
	mid_builds_applied += 1

# --- Config --------------------------------------------------------------------

func _set_config(value: VoxelPlanetConfig) -> void:
	if value == config:
		return
	if config != null and config.changed.is_connected(_on_config_resource_changed):
		config.changed.disconnect(_on_config_resource_changed)
	config = value
	if config != null:
		config.changed.connect(_on_config_resource_changed)
	update_configuration_warnings()
	_on_config_changed()


func _on_config_resource_changed() -> void:
	update_configuration_warnings()
	if auto_regenerate:
		_on_config_changed()


## Rebuilds planet density/tier configuration and emits `regenerated`.
func regenerate() -> void:
	_on_config_changed()
	if config != null and is_inside_tree():
		_ensure_nodes()
		_reset_for_config()
	regenerated.emit()

func _on_config_changed() -> void:
	_build_token += 1  # any in-flight build is now stale
	_config_dirty = true
	_density = config.make_density() if config != null else null
	_atmosphere_radius = 0.0
	if config != null and config.has_atmosphere:
		var top := config.radius + absf(config.surface_amplitude)
		if _density.has_proven_bounds():
			top = _density.surface_radius_bounds(config.resolved_terrain_settings().iso_level).y
		_atmosphere_radius = maxf(config.radius + config.atmosphere_height, top + 0.01 * config.radius)
	_update_atmosphere()

## Applies a new or changed config: the current representation exits (a near tier
## begins its sequenced release), the tier list and representations are rebuilt, the
## cached mid mesh is dropped and the far proxy resized. Selection follows at once.
## Returns the exited representation if it is still releasing, else null.
func _reset_for_config() -> PlanetRepresentation:
	_config_dirty = false
	var exited: PlanetRepresentation = null
	if _current >= 0:
		var old := _reps[_current]
		old.exit()
		if not old.is_released():
			_releasing.append(old)
			exited = old
		_current = -1
	_tiers = config.resolved_tiers()
	_reps.clear()
	_prebuild_distance = -INF
	for tier in _tiers:
		var script := _kind_script(tier.kind)
		var rep: PlanetRepresentation = script.new() if script != null else null
		if rep == null:
			push_error("VoxelPlanet: unknown LOD tier kind '%s'" % tier.kind)
			rep = _NullRepresentation.new()
		_reps.append(rep)
		if rep.uses_mid_mesh():
			_prebuild_distance = maxf(_prebuild_distance, tier.enter_distance + tier.exit_margin)
	_apply_surface_palette()
	_mid_mesh = null
	_mid_instance.mesh = null
	var sphere := SphereMesh.new()
	sphere.radius = config.radius
	sphere.height = 2.0 * config.radius
	sphere.radial_segments = FAR_PROXY_RADIAL_SEGMENTS
	sphere.rings = FAR_PROXY_RINGS
	_far_instance.mesh = sphere
	_far_instance.visible = false
	_mid_instance.visible = false
	return exited

## Stand-in for an unknown kind: never ready, so selection skips it.
class _NullRepresentation extends PlanetRepresentation:
	func enter(_planet: Node3D) -> void: pass
	func exit() -> void: pass
	func update(_p: Vector3) -> void: pass
	func is_ready(_planet: Node3D) -> bool: return false
	func is_released() -> bool: return true

static func _kind_script(kind: StringName) -> Script:
	if _kind_registry.is_empty():
		_kind_registry = {
			&"far": FarRepresentation,
			&"mid": MidRepresentation,
			&"near": NearRepresentation,
		}
	return _kind_registry.get(kind)

# --- Helpers for representations -----------------------------------------------

func _ensure_nodes() -> void:
	if _far_instance != null:
		return
	_far_instance = MeshInstance3D.new()
	_far_instance.name = "FarProxy"
	_far_instance.material_override = _materials[LAYER_FAR]
	_far_instance.visible = false
	add_child(_far_instance)
	_mid_instance = MeshInstance3D.new()
	_mid_instance.name = "MidMesh"
	_mid_instance.material_override = _materials[LAYER_MID]
	_mid_instance.visible = false
	add_child(_mid_instance)

func _show_layers(far: bool, mid: bool) -> void:
	_far_instance.visible = far
	_mid_instance.visible = mid

func _set_hidden_radius(r: float) -> void:
	_hidden_radius = r

func _set_overlap(overlap: float) -> void:
	_materials[LAYER_MID].set_shader_parameter("overlap", overlap)
	_materials[LAYER_NEAR].set_shader_parameter("overlap", overlap)

func _push_world_to_planet() -> void:
	var w2p := Projection(world_to_planet())
	for m in _materials:
		m.set_shader_parameter("world_to_planet", w2p)

func _apply_surface_palette() -> void:
	# Heights are in meters; scale the bands to the relief of this particular planet.
	var relief := maxf(absf(config.surface_amplitude), 1.0)
	for m in _materials:
		m.set_shader_parameter("planet_radius", config.radius)
		m.set_shader_parameter("altitude_bands", Vector4(-0.4, -0.04, 0.24, 0.48) * relief)
		m.set_shader_parameter("color_low", config.color_low)
		m.set_shader_parameter("color_mid", config.color_mid)
		m.set_shader_parameter("color_high", config.color_high)
		m.set_shader_parameter("color_peak", config.color_peak)
		m.set_shader_parameter("color_steep", config.color_steep)

func _update_atmosphere() -> void:
	_sync_surface_fog()
	if _atmosphere_radius == 0.0:
		if _atmosphere_shell != null:
			_atmosphere_shell.free()
			_atmosphere_shell = null
		return
	if _atmosphere_shell == null:
		_atmosphere_shell = MeshInstance3D.new()
		_atmosphere_shell.name = "Atmosphere"
		_atmosphere_shell.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_atmosphere_shell.mesh = SphereMesh.new()
		var shell_material := ShaderMaterial.new()
		shell_material.shader = ATMOSPHERE_SHADER
		_atmosphere_shell.material_override = shell_material
		add_child(_atmosphere_shell)
	var sphere := _atmosphere_shell.mesh as SphereMesh
	sphere.radius = _atmosphere_radius
	sphere.height = 2.0 * _atmosphere_radius
	var material := _atmosphere_shell.material_override as ShaderMaterial
	material.set_shader_parameter("atmosphere_color", config.atmosphere_color)
	material.set_shader_parameter("atmosphere_density", config.atmosphere_density)
	_sync_surface_fog()


func _sync_surface_fog() -> void:
	if _materials.size() <= LAYER_NEAR:
		return
	var mat := _materials[LAYER_NEAR]
	if config != null and config.has_atmosphere:
		mat.set_shader_parameter("fog_color", config.atmosphere_color)
		mat.set_shader_parameter("fog_density", clampf(config.atmosphere_density * 0.45, 0.0, 1.0))
		mat.set_shader_parameter("fog_depth_end", maxf(config.atmosphere_height * 4.0, 1000.0))
	else:
		mat.set_shader_parameter("fog_density", 0.0)

func _push_hide_now() -> void:
	for layer in [LAYER_MID, LAYER_NEAR]:
		_materials[layer].set_shader_parameter("hide_center", _hide_center)
		_materials[layer].set_shader_parameter("hide_radius", _hidden_radius)

func _acquire_near_slot() -> bool:
	if _holds_slot:
		return _slot_host == _host
	if _host == null:
		# Standalone mode: no external host arbitrates near slots across multiple planets.
		_holds_slot = true
		_slot_host = null
		return true
	if not is_instance_valid(_host):
		return false
	var ok: bool = _host.try_acquire_near_slot(self)
	if ok:
		_holds_slot = true
		_slot_host = _host
	return ok

func _release_near_slot() -> void:
	if not _holds_slot:
		return
	if _slot_host != null and is_instance_valid(_slot_host):
		_slot_host.release_near_slot(self)
	_holds_slot = false
	_slot_host = null

static func _adopt_orphans(jobs: Array) -> void:
	_orphan_jobs.append_array(jobs)
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and not tree.process_frame.is_connected(_reap_orphans):
		tree.process_frame.connect(_reap_orphans)

static func _reap_orphans() -> void:
	for i in range(_orphan_jobs.size() - 1, -1, -1):
		var job: MidBuildJob = _orphan_jobs[i]
		if WorkerThreadPool.is_task_completed(job.task_id):
			WorkerThreadPool.wait_for_task_completion(job.task_id)
			_orphan_jobs.remove_at(i)
	if _orphan_jobs.is_empty():
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null and tree.process_frame.is_connected(_reap_orphans):
			tree.process_frame.disconnect(_reap_orphans)
