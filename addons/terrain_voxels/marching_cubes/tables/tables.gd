extends RefCounted
class_name VoxelMarchingCubesTables
## Marching cubes lookup tables, loaded once from tables.json.
## Cube corner order: (0,0,0) (1,0,0) (1,0,1) (0,0,1) (0,1,0) (1,1,0) (1,1,1) (0,1,1).
## A corner's bit in the cube index is set when its density is below the iso level (air).

## Start of each cube configuration's edge list in `lookup`.
static var offsets: PackedInt32Array
## Number of edge indices (3 per triangle) for each cube configuration.
static var lengths: PackedInt32Array
## Edge -> its two corner indices.
static var corner_a: PackedInt32Array
static var corner_b: PackedInt32Array
## Flattened triangle table of edge indices.
static var lookup: PackedInt32Array

static func _static_init() -> void:
	var data: Dictionary = preload("tables.json").data
	offsets = PackedInt32Array(data["offsets"])
	lengths = PackedInt32Array(data["lengths"])
	corner_a = PackedInt32Array(data["cornerA"])
	corner_b = PackedInt32Array(data["cornerB"])
	lookup = PackedInt32Array(data["lookup"])
