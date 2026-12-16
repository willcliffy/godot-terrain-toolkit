@tool
class_name VoxelPlanetLodTier
extends Resource
## One entry in a planet's LOD tier list.

## Representation kind: &"far", &"mid" or &"near" (or any kind registered with
## VoxelPlanet.register_kind()).
@export var kind: StringName = &"far":
	set(value):
		if kind == value:
			return
		kind = value
		emit_changed()
## Distance above the planet's base radius (|offset| - radius) below which this
## tier activates. A near tier's value is always derived from the navigable radius
## (see VoxelPlanetConfig.resolved_tiers()).
@export var enter_distance: float = 0.0:
	set(value):
		if enter_distance == value:
			return
		enter_distance = value
		emit_changed()
## Hysteresis: the tier stays active until distance exceeds enter_distance + exit_margin.
@export var exit_margin: float = 0.0:
	set(value):
		if exit_margin == value:
			return
		exit_margin = value
		emit_changed()
