extends "planet_representation.gd"
## Far LOD representation: the planet's low-poly proxy sphere at the base radius, with
## the `far` (flat-mode) material instance. Always ready; holds no resources of its own
## (the proxy node is owned and cached by the planet).

func enter(planet: Node3D) -> void:
	planet._show_layers(true, false)

func exit() -> void:
	pass

func update(_player_local_position: Vector3) -> void:
	pass

func is_ready(_planet: Node3D) -> bool:
	return true

func is_released() -> bool:
	return true
