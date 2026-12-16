extends "planet_representation.gd"
## Near LOD representation: the mid mesh *and* a streamed spherical VoxelTerrain.
## The mid mesh is hidden inside the planet's hidden radius, which follows the
## terrain's covered radius every frame, and the near chunks are discarded outside
## it, so the mid mesh is never hidden over unfinished terrain.
##
## Ready only once the planet has its mid mesh, a valid viewer, no representation
## still releasing, and the near slot (acquired via host or standalone on planet).
##
## Release is sequenced over frames:
##   exit():   hidden radius -> 0 (pushed at once), then terrain.stop_streaming()
##   update(): each frame, poll terrain.is_idle(); once idle, free the terrain (its
##             _exit_tree has nothing to wait on), then release the near slot.
## is_released() stays false, and the planet keeps holds_near_slot() true, until the
## last step.

enum State { IDLE, ACTIVE, RELEASING, RELEASED }

const LAYER_NEAR := 2

var _planet: Node3D
var _terrain: VoxelTerrain
var _state := State.IDLE
var _overlap := 0.0

func is_ready(planet: Node3D) -> bool:
	if not planet.near_terrain_enabled or not VoxelTerrain.generation_enabled():
		return false
	if _state == State.ACTIVE:
		return _viewer_valid(planet.viewer)
	if _state == State.RELEASING or planet.has_releasing_representation():
		return false
	if not planet.has_mid_mesh() or not _viewer_valid(planet.viewer):
		return false
	return planet._acquire_near_slot()

func enter(planet: Node3D) -> void:
	_planet = planet
	planet._show_layers(false, true)
	var cfg: VoxelPlanetConfig = planet.config
	var s := cfg.resolved_terrain_settings().duplicate() as VoxelTerrainSettings
	s.density = planet.density()
	s.material = planet.surface_material(LAYER_NEAR)
	s.streaming_shape = VoxelTerrainSettings.StreamingShape.SPHERICAL
	# hidden radius = covered radius - one voxel; the near layer draws up to
	# hidden radius + overlap, so the two surfaces share a one-voxel band.
	_overlap = s.voxel_size
	planet._set_overlap(_overlap)
	_terrain = VoxelTerrain.new()
	# Run before standalone auto_update_lod (planet.process_priority - 1) so covered_radius
	# reads this frame's streaming progress; external hosts run at priority 10 while near uses 15.
	_terrain.process_priority = planet.process_priority - 1 if planet.auto_update_lod else 15
	_terrain.name = "NearTerrain"
	_terrain.settings = s
	_terrain.generate_collision = planet.generate_collision
	_terrain.collision_layer = planet.collision_layer
	_terrain.collision_mask = planet.collision_mask
	_terrain.max_jobs = cfg.max_jobs
	_terrain.gpu_batch_size = cfg.gpu_batch_size
	_terrain.gpu_buffer_budget_mib = cfg.gpu_buffer_budget_mib
	_terrain.gpu_mesh_uploads_per_frame = cfg.gpu_mesh_uploads_per_frame
	_terrain.viewer = planet.viewer
	planet.add_child(_terrain)
	_state = State.ACTIVE

func update(player_local_position: Vector3) -> void:
	match _state:
		State.ACTIVE:
			_sync_viewer()
			var covered := _terrain.covered_radius(player_local_position)
			_planet._set_hidden_radius(maxf(0.0, covered - _overlap))
		State.RELEASING:
			_poll_release()

func exit() -> void:
	if _state != State.ACTIVE:
		return
	# 1. The mid mesh takes back the whole surface before anything is stopped or freed.
	_planet._set_hidden_radius(0.0)
	_planet._push_hide_now()
	# 2. No new jobs; queued work dropped. In-flight work drains over the next frames.
	_terrain.stop_streaming()
	_state = State.RELEASING

func is_released() -> bool:
	return _state == State.IDLE or _state == State.RELEASED

func uses_mid_mesh() -> bool:
	return true

## The live terrain while active or releasing, else null.
func terrain() -> VoxelTerrain:
	return _terrain if _terrain != null and is_instance_valid(_terrain) else null

# 3./4. Poll until the terrain has nothing in flight, then free it and release the slot.
func _poll_release() -> void:
	if _terrain != null and is_instance_valid(_terrain):
		if not _terrain.is_idle():
			return
		var parent := _terrain.get_parent()
		if parent != null:
			parent.remove_child(_terrain)
		_terrain.free()
	_terrain = null
	_planet._release_near_slot()
	_state = State.RELEASED

# The planet's viewer is the terrain's only viewer; follow it if the host replaces it
# (an invalid viewer makes is_ready() false, which releases this tier).
func _sync_viewer() -> void:
	if _terrain == null or not is_instance_valid(_terrain):
		return
	var v: Variant = _planet.viewer
	if _viewer_valid(v) and _terrain.viewer != v:
		_terrain.viewer = v
	if _terrain.generate_collision != _planet.generate_collision:
		_terrain.generate_collision = _planet.generate_collision
	if _terrain.collision_layer != _planet.collision_layer:
		_terrain.collision_layer = _planet.collision_layer
	if _terrain.collision_mask != _planet.collision_mask:
		_terrain.collision_mask = _planet.collision_mask

static func _viewer_valid(v: Variant) -> bool:
	return is_instance_valid(v) and (v as Node3D) != null and (v as Node3D).is_inside_tree()
