extends RefCounted
## Contract for a planet LOD representation kind. A new kind is a subclass plus an
## entry in the planet's tier list (and VoxelPlanet.register_kind() for kinds outside the
## built-in far/mid/near).
##
## Lifecycle, driven by VoxelPlanet.update_lod():
## - is_ready(planet) is asked only while the tier's distance condition holds. The
##   nearest satisfied tier whose representation is ready is selected.
## - enter(planet) when the tier becomes current; update() every frame while current.
## - exit() when it stops being current. If is_released() is false afterwards, the
##   planet keeps calling update() each frame until it reports true (sequenced release).

func enter(_planet: Node3D) -> void:
	push_error("PlanetRepresentation.enter not implemented")

func exit() -> void:
	push_error("PlanetRepresentation.exit not implemented")

## `player_local_position` is the player's position in planet-local space.
func update(_player_local_position: Vector3) -> void:
	push_error("PlanetRepresentation.update not implemented")

## True when this representation has content ready to show.
func is_ready(_planet: Node3D) -> bool:
	push_error("PlanetRepresentation.is_ready not implemented")
	return false

## True once exit() has finished releasing all resources (and before first enter()).
func is_released() -> bool:
	push_error("PlanetRepresentation.is_released not implemented")
	return true

## True if this kind shows the planet's cached mid mesh. The planet pre-builds the mid
## mesh within the largest `enter_distance + exit_margin` of such tiers.
func uses_mid_mesh() -> bool:
	return false
