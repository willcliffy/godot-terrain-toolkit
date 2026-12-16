extends Node3D
## Minimal floating-origin multi-planet host for voxel planet LOD tests.
## Implements the duck-typed near-slot arbitration contract:
##   try_acquire_near_slot(planet) -> bool
##   release_near_slot(planet) -> void

const DVec3 := VoxelPlanet.DVec3

var origin: DVec3 = DVec3.new()
var drive_lod: bool = true
@export var rebase_threshold: float = 2000.0

var _viewer: Node3D = null
var _planets: Dictionary = {}
var _near_holder: VoxelPlanet = null


func _init() -> void:
	process_priority = 10


func _ready() -> void:
	_reposition_planets()


func _process(_delta: float) -> void:
	if _viewer == null:
		return
	if viewer_world().sub(origin).length() > rebase_threshold:
		rebase()
	if not drive_lod:
		return
	for planet in planets():
		if planet.config != null:
			planet.update_lod(player_offset(planet), self)


func set_viewer(node: Node3D) -> void:
	_viewer = node
	for planet in _planets:
		if is_instance_valid(planet):
			planet.viewer = _viewer


func register_planet(planet: VoxelPlanet, world: DVec3) -> void:
	_planets[planet] = DVec3.new(world.x, world.y, world.z)
	planet.viewer = _viewer
	planet.position = (_planets[planet] as DVec3).sub(origin).to_vector3()


func planets() -> Array:
	var out: Array = []
	for planet in _planets:
		if is_instance_valid(planet):
			out.append(planet)
	return out


func planet_world(planet: VoxelPlanet) -> DVec3:
	var w: DVec3 = _planets.get(planet)
	if w == null:
		push_error("PlanetTestHost.planet_world: planet not registered")
		return DVec3.new()
	return DVec3.new(w.x, w.y, w.z)


func viewer_world() -> DVec3:
	if _viewer == null:
		return DVec3.new(origin.x, origin.y, origin.z)
	return origin.add(VoxelPlanet.dvec3_from(_viewer.position))


func player_offset(planet: VoxelPlanet) -> DVec3:
	return viewer_world().sub(planet_world(planet))


func teleport_viewer(world: DVec3) -> void:
	origin = DVec3.new(world.x, world.y, world.z)
	if _viewer != null:
		_viewer.position = Vector3.ZERO
	_reposition_planets()


func rebase() -> void:
	if _viewer == null:
		return
	origin = viewer_world()
	_viewer.position = Vector3.ZERO
	_reposition_planets()


func try_acquire_near_slot(planet: VoxelPlanet) -> bool:
	if _near_holder != null and not is_instance_valid(_near_holder):
		_near_holder = null
	if _near_holder == null:
		_near_holder = planet
		return true
	return _near_holder == planet


func release_near_slot(planet: VoxelPlanet) -> void:
	if _near_holder != planet:
		push_warning("PlanetTestHost.release_near_slot: planet does not hold the near slot")
		return
	_near_holder = null


func near_slot_holder() -> VoxelPlanet:
	if _near_holder != null and not is_instance_valid(_near_holder):
		_near_holder = null
	return _near_holder


func _reposition_planets() -> void:
	for planet in _planets.keys():
		if not is_instance_valid(planet):
			_planets.erase(planet)
			continue
		planet.position = (_planets[planet] as DVec3).sub(origin).to_vector3()
