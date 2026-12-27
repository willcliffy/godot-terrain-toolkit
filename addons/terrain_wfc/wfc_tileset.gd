@tool
class_name WfcTileset
extends Resource
## Holds authored WfcModule definitions and compiled WfcPrototype adjacency tables
## for chunked 3D Wave Function Collapse.

const WfcPrototypeScript := preload("wfc_prototype.gd")
const WfcAdjacencyBuilderScript := preload("wfc_adjacency_builder.gd")

## World-space dimensions of one WFC grid cell (width X, height Y, depth Z).
@export var cell_size: Vector3 = Vector3(2.0, 2.0, 2.0):
	set(value):
		if cell_size == value:
			return
		cell_size = value
		emit_changed()
## Authored WfcModule resources compiled into `prototypes` via `rebuild_from_modules()`.
@export var modules: Array[WfcModule] = []:
	set(value):
		modules = value
		emit_changed()
## Compiled oriented WfcPrototype entries consumed by WfcTerrain at runtime.
@export var prototypes: Array[WfcPrototype] = []:
	set(value):
		prototypes = value
		emit_changed()

@export_group("Boundary Capping")
## When true, cells on the top layer (y == map_size.y - 1) must allow an empty prototype above.
@export var cap_top_with_empty: bool = false:
	set(value):
		if cap_top_with_empty == value:
			return
		cap_top_with_empty = value
		emit_changed()
## When true, cells on the bottom layer (y == 0) must allow an empty prototype below.
@export var cap_bottom_with_empty: bool = false:
	set(value):
		if cap_bottom_with_empty == value:
			return
		cap_bottom_with_empty = value
		emit_changed()
## When true, cells on the four horizontal perimeter edges (±X, ±Z) must allow an empty neighbor outward.
@export var cap_sides_with_empty: bool = false:
	set(value):
		if cap_sides_with_empty == value:
			return
		cap_sides_with_empty = value
		emit_changed()

@export_group("Adjacency")
## Controls how `rebuild_from_modules()` builds face socket tags when called with default arguments.
@export_enum("Manual Socket Tags", "Infer From Meshes") var adjacency_mode: int = 0:
	set(value):
		if adjacency_mode == value:
			return
		adjacency_mode = value
		emit_changed()
## Spatial boundary vertex-snapping tolerance when inferring sockets from module meshes.
@export_range(0.001, 0.25, 0.001) var inference_tolerance: float = 0.01:
	set(value):
		value = maxf(value, 0.001)
		if is_equal_approx(inference_tolerance, value):
			return
		inference_tolerance = value
		emit_changed()

@export_group("Editor Tools")
## Click in the Inspector to rebuild `prototypes` and adjacency rules from `modules`.
@export var rebuild_adjacency: bool = false:
	set(value):
		if value:
			rebuild_from_modules()
			rebuild_adjacency = false

var _id_to_index: Dictionary = {}


## Compiles `modules` into `prototypes` using WfcAdjacencyBuilder.
## When `infer_from_meshes` is omitted/null, follows `adjacency_mode`; compiles without mutating input `WfcModule` tags.
func rebuild_from_modules(infer_from_meshes: Variant = null, tolerance: float = -1.0) -> void:
	var infer := (adjacency_mode == 1) if infer_from_meshes == null else bool(infer_from_meshes)
	var tol := inference_tolerance if tolerance < 0.0 else maxf(tolerance, 0.001)
	var inferred := {}
	if infer:
		inferred = WfcAdjacencyBuilderScript.infer_face_signatures_from_meshes(modules, cell_size, tol)
	prototypes = WfcAdjacencyBuilderScript.build_from_modules(modules, inferred)
	ensure_indexed()
	emit_changed()


## Populates `valid_neighbor_indices` and ID lookup cache on all `prototypes`.
func ensure_indexed() -> void:
	_id_to_index.clear()
	for i in prototypes.size():
		var p := prototypes[i]
		if p != null:
			_id_to_index[p.id] = i
			p.ensure_neighbor_slots()

	for p in prototypes:
		if p == null:
			continue
		for d in 6:
			var id_list: PackedStringArray = p.valid_neighbors[d]
			var idx_list := PackedInt32Array()
			for nid in id_list:
				if _id_to_index.has(nid):
					idx_list.append(int(_id_to_index[nid]))
			p.valid_neighbor_indices[d] = idx_list


func get_prototype_index(proto_id: String) -> int:
	if _id_to_index.is_empty() and not prototypes.is_empty():
		ensure_indexed()
	return int(_id_to_index.get(proto_id, -1))


func get_empty_indices() -> PackedInt32Array:
	var result := PackedInt32Array()
	for i in prototypes.size():
		var p := prototypes[i]
		if p != null and p.is_empty:
			result.append(i)
	return result


## Parses a `prototype_data.json` dictionary (matching the wave-function-collapse-go /
## live-wave-function-collapse schema) into `prototypes`.
func load_from_json(json_text: String) -> Error:
	var parsed: Variant = JSON.parse_string(json_text)
	if not (parsed is Dictionary):
		push_error("WfcTileset.load_from_json: root JSON value must be an Object/Dictionary")
		return ERR_PARSE_ERROR

	var root := parsed as Dictionary
	var keys := root.keys()
	keys.sort()

	var loaded: Array[WfcPrototype] = []
	var has_empty := false

	for key in keys:
		var proto_id := str(key)
		var entry_var: Variant = root[key]
		if not (entry_var is Dictionary):
			continue
		var entry := entry_var as Dictionary

		var proto := WfcPrototypeScript.new()
		proto.id = proto_id
		proto.mesh_name = str(entry.get("mesh_name", ""))
		proto.module_id = proto.mesh_name
		proto.mesh_rotation = posmod(int(entry.get("mesh_rotation", 0)), 4)
		proto.weight = maxf(float(entry.get("weight", 1.0)), 0.0001)
		proto.is_empty = proto_id == "p-1" or proto_id == "-1" or proto.mesh_name.is_empty()
		proto.cast_shadow = bool(entry.get("cast_shadow", true))
		if proto.is_empty:
			has_empty = true

		# Map Blender Z-up schema faces (posX, posY, negX, negY, posZ, negZ) -> Godot Y-up:
		#   +X -> pos_x, +Y(blender) -> neg_z, -X -> neg_x, -Y(blender) -> pos_z, +Z(blender) -> pos_y, -Z(blender) -> neg_y
		proto.pos_x = str(entry.get("posX", ""))
		proto.neg_z = str(entry.get("posY", ""))
		proto.neg_x = str(entry.get("negX", ""))
		proto.pos_z = str(entry.get("negY", ""))
		proto.pos_y = str(entry.get("posZ", ""))
		proto.neg_y = str(entry.get("negZ", ""))

		proto.constrain_to = WfcAdjacencyBuilderScript.normalize_constraint(str(entry.get("constrain_to", "")))
		proto.constrain_from = WfcAdjacencyBuilderScript.normalize_constraint(str(entry.get("constrain_from", "")))

		proto.ensure_neighbor_slots()
		var vn: Variant = entry.get("valid_neighbours", [])
		if vn is Array:
			var vn_arr := vn as Array
			for d in mini(6, vn_arr.size()):
				var row_var: Variant = vn_arr[d]
				var row := PackedStringArray()
				if row_var is Array:
					for item in (row_var as Array):
						row.append(str(item))
				proto.valid_neighbors[d] = row

		loaded.append(proto)

	prototypes = loaded
	if has_empty:
		cap_top_with_empty = true
	ensure_indexed()
	emit_changed()
	return OK
