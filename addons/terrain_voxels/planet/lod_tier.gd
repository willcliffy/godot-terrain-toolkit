class_name VoxelPlanetLodTier
extends Resource
## One entry in a planet's LOD tier list.

## Representation kind: &"far", &"mid" or &"near" (or any kind registered with
## VoxelPlanet.register_kind()).
@export var kind: StringName = &"far"
## Distance above the planet's base radius (|offset| - radius) below which this
## tier activates. A near tier's value is always derived from the navigable radius
## (see VoxelPlanetConfig.resolved_tiers()).
@export var enter_distance: float = 0.0
## Hysteresis: the tier stays active until distance exceeds enter_distance + exit_margin.
@export var exit_margin: float = 0.0
