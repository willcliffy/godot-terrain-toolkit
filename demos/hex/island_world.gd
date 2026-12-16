@tool
class_name IslandWorld
extends HexTerrain

## Example consumer subclassing HexTerrain via its virtual extension seams
## (`base_noise` and `cell_color`) to create a bounded island with biome rings.

@export var island_plan: IslandPlan


func _ready() -> void:
	if island_plan == null:
		island_plan = IslandPlan.new()
	super._ready()


## Extension seam 1: radial island mask shaping smooth geometry, discrete levels,
## trimesh collision, and surface_height through HexTerrain's shared pipeline.
func base_noise(w: Vector2) -> float:
	var raw := super.base_noise(w)
	return island_plan.masked_noise(raw, w) if island_plan != null else raw


## Extension seam 2: Meadow/Forest biome hue replaces the elevation-only ramp.
func cell_color(coord: Vector2i) -> Color:
	if island_plan == null:
		return super.cell_color(coord)
	var world_xz := axial_to_world(coord.x, coord.y)
	return island_plan.ground_color(world_xz, level_fraction(level_at(coord)))


## Biome-modulated deterministic tree density per cell.
func tree_transforms_for_chunk(center: Vector2i) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	if tree_mesh == null or tree_noise == null or island_plan == null:
		return out
	var origin: Vector2 = axial_to_world(center.x, center.y)
	for coord in chunk_cells(center):
		var w := axial_to_world(coord.x, coord.y)
		var roll := clampf((tree_noise.get_noise_2d(w.x, w.y) + 1.0) * 0.5, 0.0, 1.0)
		if roll > island_plan.tree_density_at(w):
			continue
		if is_tree_skipped(w) or is_point_flattened(w):
			continue
		var h := _tree_hash(coord)
		var jitter := Vector2(h.x - 0.5, h.y - 0.5) * hex_size
		var pos := w + jitter
		var y := surface_height(pos.x, pos.y)
		if y <= island_plan.sea_level + 0.35:
			continue
		var basis_local := Basis(Vector3.UP, h.z * TAU)
		var s := lerpf(tree_scale_range.x, tree_scale_range.y, h.w)
		basis_local = basis_local.scaled(Vector3(s, s, s))
		var local := Vector3(pos.x - origin.x, y, pos.y - origin.y)
		out.append(Transform3D(basis_local, local))
	return out
