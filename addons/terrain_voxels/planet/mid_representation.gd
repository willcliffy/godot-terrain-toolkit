extends "planet_representation.gd"
## Mid LOD representation: the planet's cached cube-sphere mesh with the `mid` material
## instance; hides the far proxy. Ready once the planet has applied a mid mesh (the
## build itself is driven by the planet so it can start in the pre-build range).

func enter(planet: Node3D) -> void:
	planet._show_layers(false, true)

func exit() -> void:
	pass

func update(_player_local_position: Vector3) -> void:
	pass

func is_ready(planet: Node3D) -> bool:
	return planet.has_mid_mesh()

func is_released() -> bool:
	return true

func uses_mid_mesh() -> bool:
	return true
