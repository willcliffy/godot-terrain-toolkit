class_name WfcAdjacencyBuilder
extends RefCounted
## Clean-room Godot-native WFC adjacency calculator.
## Supports two authoring workflows:
##   1. Socket / Face-Tag Mode (`build_from_modules`): expands Y-rotations and builds
##      6-direction compatibility tables using symmetric and paired/directional tags.
##   2. Automatic Mesh-Boundary Matching Mode (`infer_face_signatures_from_meshes`):
##      inspects boundary geometry on the 6 unit-cell faces of modular meshes and assigns
##      mirror-compatible horizontal and rotation-aware vertical socket tags.

const DIR_POS_X := 0
const DIR_NEG_Z := 1
const DIR_NEG_X := 2
const DIR_POS_Z := 3
const DIR_POS_Y := 4
const DIR_NEG_Y := 5

const DIR_VECTORS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(0, 0, -1),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
]

const OPPOSITE_DIR: Array[int] = [2, 3, 0, 1, 5, 4]

const WfcModuleScript := preload("wfc_module.gd")
const WfcPrototypeScript := preload("wfc_prototype.gd")
const SceneMeshExtractorScript := preload("wfc_scene_mesh_extractor.gd")


## Expands `modules` across allowed Y-rotations (0/90/180/270 deg) and computes
## 6-direction `valid_neighbors` and `valid_neighbor_indices` for every prototype.
## When `inferred_tags` is provided (from `infer_face_signatures_from_meshes`), reads face
## tags from it without altering the socket strings stored on `modules`.
static func build_from_modules(modules: Array, inferred_tags: Dictionary = {}) -> Array[WfcPrototype]:
	var protos: Array[WfcPrototype] = []
	var seen_ids := {}

	for item in modules:
		if item == null or not (item is WfcModuleScript):
			continue
		var mod := item as WfcModule
		var base_id := mod.id.strip_edges()
		if base_id.is_empty():
			base_id = "module_%d" % protos.size()

		var has_inferred := inferred_tags.has(mod)
		var mod_tags: PackedStringArray = inferred_tags[mod] if has_inferred else PackedStringArray()

		var resolved_mesh: Mesh = mod.mesh
		var resolved_scene: PackedScene = mod.scene
		if resolved_mesh == null and resolved_scene != null and mod.extract_mesh_from_scene:
			var extracted := SceneMeshExtractorScript.extract_array_mesh(resolved_scene)
			if extracted != null:
				resolved_mesh = extracted
				resolved_scene = null

		var rotations: Array[int] = [0]
		if mod.allow_rotations:
			rotations = [0, 1, 2, 3]
		for rot in rotations:
			var proto := WfcPrototypeScript.new()
			proto.id = ("%s_r%d" % [base_id, rot * 90]) if mod.allow_rotations else base_id
			if seen_ids.has(proto.id):
				var suffix := 1
				while seen_ids.has("%s_%d" % [proto.id, suffix]):
					suffix += 1
				proto.id = "%s_%d" % [proto.id, suffix]
			seen_ids[proto.id] = true

			proto.module_id = base_id
			proto.mesh_name = base_id
			proto.mesh = resolved_mesh
			proto.scene = resolved_scene
			proto.mesh_rotation = rot
			proto.weight = maxf(mod.weight, 0.0001)
			proto.is_empty = mod.is_empty
			proto.cast_shadow = mod.cast_shadow
			proto.constrain_to = normalize_constraint(mod.constrain_to)
			proto.constrain_from = normalize_constraint(mod.constrain_from)

			# Positive Y rotation (+90 deg * rot) maps horizontal directions:
			#   +X(0) -> -Z(1) -> -X(2) -> +Z(3) -> +X(0).
			# Therefore world direction `d` receives local face `(d - rot + 4) % 4`.
			for d in 4:
				var local_d := (d - rot + 4) % 4
				var tag := mod_tags[local_d] if has_inferred else mod.get_face_tag(local_d)
				proto.set_face_tag(d, tag)

			var pos_y_tag := mod_tags[DIR_POS_Y] if has_inferred else mod.pos_y
			var neg_y_tag := mod_tags[DIR_NEG_Y] if has_inferred else mod.neg_y
			proto.pos_y = _rotate_vertical_tag(pos_y_tag, rot)
			proto.neg_y = _rotate_vertical_tag(neg_y_tag, rot)
			proto.ensure_neighbor_slots()
			protos.append(proto)

	compute_valid_neighbors(protos)
	return protos


## Recomputes `valid_neighbors` and `valid_neighbor_indices` on an existing prototype list
## from each prototype's 6 face socket tags.
static func compute_valid_neighbors(protos: Array[WfcPrototype]) -> void:
	var count := protos.size()
	for i in count:
		var pa := protos[i]
		pa.ensure_neighbor_slots()
		for d in 6:
			pa.valid_neighbors[d] = PackedStringArray()
			pa.valid_neighbor_indices[d] = PackedInt32Array()

	var match_cache := {}
	for i in count:
		var pa := protos[i]
		for d in 6:
			var opp: int = OPPOSITE_DIR[d]
			var tag_a := pa.get_face_tag(d)
			var row_cache: Dictionary
			if match_cache.has(tag_a):
				row_cache = match_cache[tag_a]
			else:
				row_cache = {}
				match_cache[tag_a] = row_cache
			var names := PackedStringArray()
			var indices := PackedInt32Array()
			for j in count:
				var pb := protos[j]
				var tag_b := pb.get_face_tag(opp)
				var ok: bool
				if row_cache.has(tag_b):
					ok = row_cache[tag_b]
				else:
					ok = sockets_match(tag_a, tag_b)
					row_cache[tag_b] = ok
				if ok:
					names.append(pb.id)
					indices.append(j)
			pa.valid_neighbors[d] = names
			pa.valid_neighbor_indices[d] = indices


## Returns true if two touching opposite face socket tags are compatible.
## Supports:
##   - Symmetric tags: `"grass"` <-> `"grass"`
##   - Paired / directional tags:
##       `"<base>_L"` <-> `"<base>_R"`
##       `"<base>_left"` <-> `"<base>_right"`
##       `"<base>:a"` <-> `"<base>:b"`
##       `"<base>+"` <-> `"<base>-"`
##   - Optional vertical rotation suffix `@k` (must match identically when present).
static func sockets_match(tag_a: String, tag_b: String) -> bool:
	var split_a := _split_rot_suffix(tag_a)
	var split_b := _split_rot_suffix(tag_b)
	if split_a[1] != split_b[1]:
		return false

	var base_a: String = split_a[0]
	var base_b: String = split_b[0]

	var pair_a := _parse_directional_tag(base_a)
	var pair_b := _parse_directional_tag(base_b)
	if pair_a[1] != "" or pair_b[1] != "":
		return pair_a[0] == pair_b[0] and pair_a[1] == _opposite_polarity(pair_b[1]) and pair_a[2] == pair_b[2]

	return base_a == base_b


## Analyzes modular meshes directly inside Godot (using Mesh surface arrays) and returns
## inferred 6-face socket signatures (`{WfcModule -> PackedStringArray(6)}`) without
## mutating authored socket fields on the input `WfcModule` resources.
static func infer_face_signatures_from_meshes(
	modules: Array,
	cell_size: Vector3,
	tolerance: float = 0.01
) -> Dictionary:
	var half := cell_size * 0.5
	var step := maxf(tolerance, 0.002)
	var inv_step := 1.0 / step
	var result := {}

	for item in modules:
		if item == null or not (item is WfcModuleScript):
			continue
		var mod := item as WfcModule
		var tags := PackedStringArray(["", "", "", "", "", ""])
		if mod.is_empty:
			for d in 6:
				tags[d] = "mesh_empty"
			result[mod] = tags
			continue

		var tri_verts := _extract_module_triangles_flat(mod)
		if tri_verts.is_empty():
			for d in 6:
				tags[d] = "mesh_empty"
			result[mod] = tags
			continue

		# Single pass over all triangles classifying boundary edges for all 6 faces at once.
		var face_has_cap: Array[bool] = [false, false, false, false, false, false]
		var face_cap_edges: Array = [{}, {}, {}, {}, {}, {}]
		var face_wall_edges: Array = [{}, {}, {}, {}, {}, {}]
		var hx := half.x
		var hy := half.y
		var hz := half.z
		var v_total := tri_verts.size()
		for bi in range(0, v_total, 3):
			var v0 := tri_verts[bi]
			var v1 := tri_verts[bi + 1]
			var v2 := tri_verts[bi + 2]

			# +X (dir 0): u = -z, v = y
			var on0 := absf(v0.x - hx) <= tolerance
			var on1 := absf(v1.x - hx) <= tolerance
			var on2 := absf(v2.x - hx) <= tolerance
			if (on0 and on1) or (on1 and on2) or (on2 and on0):
				_accumulate_face_tri(0, on0, on1, on2, -v0.z, v0.y, -v1.z, v1.y, -v2.z, v2.y, inv_step, face_has_cap, face_cap_edges, face_wall_edges)

			# -Z (dir 1): u = -x, v = y
			on0 = absf(v0.z + hz) <= tolerance
			on1 = absf(v1.z + hz) <= tolerance
			on2 = absf(v2.z + hz) <= tolerance
			if (on0 and on1) or (on1 and on2) or (on2 and on0):
				_accumulate_face_tri(1, on0, on1, on2, -v0.x, v0.y, -v1.x, v1.y, -v2.x, v2.y, inv_step, face_has_cap, face_cap_edges, face_wall_edges)

			# -X (dir 2): u = z, v = y
			on0 = absf(v0.x + hx) <= tolerance
			on1 = absf(v1.x + hx) <= tolerance
			on2 = absf(v2.x + hx) <= tolerance
			if (on0 and on1) or (on1 and on2) or (on2 and on0):
				_accumulate_face_tri(2, on0, on1, on2, v0.z, v0.y, v1.z, v1.y, v2.z, v2.y, inv_step, face_has_cap, face_cap_edges, face_wall_edges)

			# +Z (dir 3): u = x, v = y
			on0 = absf(v0.z - hz) <= tolerance
			on1 = absf(v1.z - hz) <= tolerance
			on2 = absf(v2.z - hz) <= tolerance
			if (on0 and on1) or (on1 and on2) or (on2 and on0):
				_accumulate_face_tri(3, on0, on1, on2, v0.x, v0.y, v1.x, v1.y, v2.x, v2.y, inv_step, face_has_cap, face_cap_edges, face_wall_edges)

			# +Y (dir 4): u = x, v = z
			on0 = absf(v0.y - hy) <= tolerance
			on1 = absf(v1.y - hy) <= tolerance
			on2 = absf(v2.y - hy) <= tolerance
			if (on0 and on1) or (on1 and on2) or (on2 and on0):
				_accumulate_face_tri(4, on0, on1, on2, v0.x, v0.z, v1.x, v1.z, v2.x, v2.z, inv_step, face_has_cap, face_cap_edges, face_wall_edges)

			# -Y (dir 5): u = x, v = z
			on0 = absf(v0.y + hy) <= tolerance
			on1 = absf(v1.y + hy) <= tolerance
			on2 = absf(v2.y + hy) <= tolerance
			if (on0 and on1) or (on1 and on2) or (on2 and on0):
				_accumulate_face_tri(5, on0, on1, on2, v0.x, v0.z, v1.x, v1.z, v2.x, v2.z, inv_step, face_has_cap, face_cap_edges, face_wall_edges)

		for d in 4:
			var has_cap: bool = face_has_cap[d]
			var cap_edges := _canonical_boundary_edges_v4(face_cap_edges[d])
			var wall_edges: Array = (face_wall_edges[d] as Dictionary).keys()
			if not has_cap and wall_edges.is_empty():
				tags[d] = "mesh_empty"
			else:
				var sig := _format_face_sig(has_cap, cap_edges, wall_edges, false, 0)
				var sig_mirror := _format_face_sig(has_cap, cap_edges, wall_edges, true, 0)
				if sig == sig_mirror:
					tags[d] = "mesh_%s" % _short_hash(sig)
				else:
					var lo := sig if sig < sig_mirror else sig_mirror
					var hi := sig_mirror if sig < sig_mirror else sig
					var pair_id := _short_hash("%s|%s" % [lo, hi])
					var suffix := ":a" if sig < sig_mirror else ":b"
					tags[d] = "mesh_%s%s" % [pair_id, suffix]

		for d in [DIR_POS_Y, DIR_NEG_Y]:
			var has_cap: bool = face_has_cap[d]
			var cap_edges := _canonical_boundary_edges_v4(face_cap_edges[d])
			var wall_edges: Array = (face_wall_edges[d] as Dictionary).keys()
			if not has_cap and wall_edges.is_empty():
				tags[d] = "mesh_empty"
			else:
				var rots: Array[String] = [
					_format_face_sig(has_cap, cap_edges, wall_edges, false, 0),
					_format_face_sig(has_cap, cap_edges, wall_edges, false, 1),
					_format_face_sig(has_cap, cap_edges, wall_edges, false, 2),
					_format_face_sig(has_cap, cap_edges, wall_edges, false, 3),
				]
				if rots[0] == rots[1] and rots[0] == rots[2] and rots[0] == rots[3]:
					tags[d] = "mesh_y_%s" % _short_hash(rots[0])
				else:
					var best_r := 0
					for r in range(1, 4):
						if rots[r] < rots[best_r]:
							best_r = r
					var canon := rots[best_r]
					var k := (4 - best_r) % 4
					if rots[0] == rots[2]:
						tags[d] = "mesh_y2_%s@%d" % [_short_hash(canon), k % 2]
					else:
						tags[d] = "mesh_y4_%s@%d" % [_short_hash(canon), k]

		result[mod] = tags

	return result


## Infers mesh boundary signatures and explicitly writes them back onto each input `WfcModule`.
static func bake_inferred_tags_to_modules(
	modules: Array,
	cell_size: Vector3,
	tolerance: float = 0.01
) -> Dictionary:
	var tags_by_mod := infer_face_signatures_from_meshes(modules, cell_size, tolerance)
	for mod in tags_by_mod:
		var tags: PackedStringArray = tags_by_mod[mod]
		for d in 6:
			(mod as WfcModule).set_face_tag(d, tags[d])
	return tags_by_mod


## Normalizes boundary constraint strings (`"bot"` / `"ground"` -> `"bottom"`).
static func normalize_constraint(c: String) -> String:
	var lowered := c.strip_edges().to_lower()
	if lowered == "bot" or lowered == "ground":
		return "bottom"
	return lowered


static func _split_rot_suffix(tag: String) -> Array[String]:
	var idx := tag.rfind("@")
	if idx == -1:
		return [tag, ""]
	return [tag.substr(0, idx), tag.substr(idx)]


static func _rotate_vertical_tag(tag: String, rot: int) -> String:
	if tag.is_empty() or rot % 4 == 0:
		return tag
	var idx := tag.rfind("@")
	if idx == -1:
		return tag
	var base := tag.substr(0, idx)
	var k_str := tag.substr(idx + 1)
	if not k_str.is_valid_int():
		return tag
	var period := 2 if base.begins_with("mesh_y2_") else 4
	var k := (int(k_str) + rot) % period
	return "%s@%d" % [base, k]


static func _parse_directional_tag(tag: String) -> Array[String]:
	if tag.ends_with("_L"):
		return [tag.substr(0, tag.length() - 2), "+", "LR"]
	if tag.ends_with("_R"):
		return [tag.substr(0, tag.length() - 2), "-", "LR"]
	if tag.ends_with("_left"):
		return [tag.substr(0, tag.length() - 5), "+", "lr"]
	if tag.ends_with("_right"):
		return [tag.substr(0, tag.length() - 6), "-", "lr"]
	if tag.ends_with(":a"):
		return [tag.substr(0, tag.length() - 2), "+", "ab"]
	if tag.ends_with(":b"):
		return [tag.substr(0, tag.length() - 2), "-", "ab"]
	if tag.ends_with("+") and tag.length() > 1:
		return [tag.substr(0, tag.length() - 1), "+", "pm"]
	if tag.ends_with("-") and tag.length() > 1:
		return [tag.substr(0, tag.length() - 1), "-", "pm"]
	return [tag, "", ""]


static func _opposite_polarity(pol: String) -> String:
	if pol == "+":
		return "-"
	if pol == "-":
		return "+"
	return ""


static func _extract_module_triangles_flat(mod: WfcModule) -> PackedVector3Array:
	var out := PackedVector3Array()
	if mod.mesh != null:
		_append_mesh_triangles_flat(mod.mesh, Transform3D.IDENTITY, out)
		return out
	if mod.scene != null:
		var inst := mod.scene.instantiate()
		if inst != null:
			_collect_scene_triangles_flat(inst, Transform3D.IDENTITY, out)
			inst.free()
	return out


static func _collect_scene_triangles_flat(node: Node, parent_xform: Transform3D, out: PackedVector3Array) -> void:
	var xform := parent_xform
	if node is Node3D:
		var n3 := node as Node3D
		if not n3.visible:
			return
		xform = parent_xform * n3.transform
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			_append_mesh_triangles_flat(mi.mesh, xform, out)
	for child in node.get_children():
		_collect_scene_triangles_flat(child, xform, out)


static func _append_mesh_triangles_flat(mesh: Mesh, xform: Transform3D, out: PackedVector3Array) -> void:
	var is_ident := xform == Transform3D.IDENTITY
	for surf_idx in mesh.get_surface_count():
		if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(surf_idx) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays := mesh.surface_get_arrays(surf_idx)
		if arrays.is_empty():
			continue
		var vert_var: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (vert_var is PackedVector3Array):
			continue
		var verts: PackedVector3Array = vert_var
		if verts.is_empty():
			continue
		var idx_var: Variant = arrays[Mesh.ARRAY_INDEX]
		var indices: PackedInt32Array = idx_var as PackedInt32Array if idx_var is PackedInt32Array else PackedInt32Array()
		if indices.is_empty():
			var count := (verts.size() / 3) * 3
			if count <= 0:
				continue
			var base := out.size()
			out.resize(base + count)
			if is_ident:
				for i in count:
					out[base + i] = verts[i]
			else:
				for i in count:
					out[base + i] = xform * verts[i]
		else:
			var count := (indices.size() / 3) * 3
			if count <= 0:
				continue
			var base := out.size()
			out.resize(base + count)
			if is_ident:
				for i in count:
					out[base + i] = verts[indices[i]]
			else:
				for i in count:
					out[base + i] = xform * verts[indices[i]]


static func _edge_v4(ax: int, ay: int, bx: int, by: int) -> Vector4i:
	if bx < ax or (bx == ax and by < ay):
		return Vector4i(bx, by, ax, ay)
	return Vector4i(ax, ay, bx, by)


static func _accumulate_face_tri(
	d: int,
	on0: bool, on1: bool, on2: bool,
	u0: float, v0: float,
	u1: float, v1: float,
	u2: float, v2: float,
	inv_step: float,
	face_has_cap: Array[bool],
	face_cap_edges: Array,
	face_wall_edges: Array
) -> void:
	var q0x := roundi(u0 * inv_step) if on0 else 0
	var q0y := roundi(v0 * inv_step) if on0 else 0
	var q1x := roundi(u1 * inv_step) if on1 else 0
	var q1y := roundi(v1 * inv_step) if on1 else 0
	var q2x := roundi(u2 * inv_step) if on2 else 0
	var q2y := roundi(v2 * inv_step) if on2 else 0

	if on0 and on1 and on2:
		if (q0x != q1x or q0y != q1y) and (q1x != q2x or q1y != q2y) and (q2x != q0x or q2y != q0y):
			face_has_cap[d] = true
			var cap_dict: Dictionary = face_cap_edges[d]
			var e0 := _edge_v4(q0x, q0y, q1x, q1y)
			cap_dict[e0] = int(cap_dict.get(e0, 0)) + 1
			var e1 := _edge_v4(q1x, q1y, q2x, q2y)
			cap_dict[e1] = int(cap_dict.get(e1, 0)) + 1
			var e2 := _edge_v4(q2x, q2y, q0x, q0y)
			cap_dict[e2] = int(cap_dict.get(e2, 0)) + 1
	else:
		var wall_dict: Dictionary = face_wall_edges[d]
		if on0 and on1 and (q0x != q1x or q0y != q1y):
			wall_dict[_edge_v4(q0x, q0y, q1x, q1y)] = true
		if on1 and on2 and (q1x != q2x or q1y != q2y):
			wall_dict[_edge_v4(q1x, q1y, q2x, q2y)] = true
		if on2 and on0 and (q2x != q0x or q2y != q0y):
			wall_dict[_edge_v4(q2x, q2y, q0x, q0y)] = true


static func _canonical_boundary_edges_v4(edge_counts: Dictionary) -> Array[Vector4i]:
	if edge_counts.is_empty():
		return []
	var adj := {}
	for ek_var in edge_counts:
		if (int(edge_counts[ek_var]) & 1) == 0:
			continue
		var ek := ek_var as Vector4i
		var a := Vector2i(ek.x, ek.y)
		var b := Vector2i(ek.z, ek.w)
		var la: Array = adj.get(a, [])
		if la.is_empty():
			adj[a] = la
		la.append(b)
		var lb: Array = adj.get(b, [])
		if lb.is_empty():
			adj[b] = lb
		lb.append(a)

	# Collapse collinear degree-2 vertices so subdivided flat faces match unsubdivided ones.
	var changed := true
	while changed:
		changed = false
		for v_var in adj.keys():
			var v: Vector2i = v_var
			var nbrs: Array = adj[v]
			if nbrs.size() != 2:
				continue
			var n0: Vector2i = nbrs[0]
			var n1: Vector2i = nbrs[1]
			var d0x := v.x - n0.x
			var d0y := v.y - n0.y
			var d1x := n1.x - v.x
			var d1y := n1.y - v.y
			if d0x * d1y == d0y * d1x and (d0x * d1x + d0y * d1y) > 0:
				adj.erase(v)
				var list0: Array = adj[n0]
				list0.erase(v)
				list0.append(n1)
				var list1: Array = adj[n1]
				list1.erase(v)
				list1.append(n0)
				changed = true
				break

	var out_set := {}
	for a_var in adj:
		var a := a_var as Vector2i
		for b: Vector2i in (adj[a_var] as Array):
			out_set[_edge_v4(a.x, a.y, b.x, b.y)] = true
	var out: Array[Vector4i] = []
	for ek_var in out_set:
		out.append(ek_var as Vector4i)
	return out


static func _transform_edge_str(e: Vector4i, mirror_u: bool, rot_steps: int) -> String:
	var ax := -e.x if mirror_u else e.x
	var ay := e.y
	var bx := -e.z if mirror_u else e.z
	var by := e.w
	match rot_steps:
		1:
			var t := ax; ax = ay; ay = -t
			t = bx; bx = by; by = -t
		2:
			ax = -ax; ay = -ay
			bx = -bx; by = -by
		3:
			var t := ax; ax = -ay; ay = t
			t = bx; bx = -by; by = t
	if bx < ax or (bx == ax and by < ay):
		return "%d,%d->%d,%d" % [bx, by, ax, ay]
	return "%d,%d->%d,%d" % [ax, ay, bx, by]


static func _format_face_sig(
	has_cap: bool,
	cap_edges: Array[Vector4i],
	wall_edges: Array,
	mirror_u: bool,
	rot_steps: int
) -> String:
	var cap_strs: Array[String] = []
	cap_strs.resize(cap_edges.size())
	for i in cap_edges.size():
		cap_strs[i] = _transform_edge_str(cap_edges[i], mirror_u, rot_steps)
	cap_strs.sort()

	var wall_strs: Array[String] = []
	wall_strs.resize(wall_edges.size())
	for i in wall_edges.size():
		wall_strs[i] = _transform_edge_str(wall_edges[i] as Vector4i, mirror_u, rot_steps)
	wall_strs.sort()

	return "C:%d|CE:%s|WE:%s" % [1 if has_cap else 0, ";".join(cap_strs), ";".join(wall_strs)]


static func _extract_module_triangles(mod: WfcModule) -> Array[PackedVector3Array]:
	var tris: Array[PackedVector3Array] = []
	if mod.mesh != null:
		_append_mesh_triangles(mod.mesh, Transform3D.IDENTITY, tris)
		return tris
	if mod.scene != null:
		var inst := mod.scene.instantiate()
		if inst != null:
			_collect_scene_triangles(inst, Transform3D.IDENTITY, tris)
			inst.free()
	return tris


static func _collect_scene_triangles(node: Node, parent_xform: Transform3D, out: Array[PackedVector3Array]) -> void:
	var xform := parent_xform
	if node is Node3D:
		var n3 := node as Node3D
		if not n3.visible:
			return
		xform = parent_xform * n3.transform
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			_append_mesh_triangles(mi.mesh, xform, out)
	for child in node.get_children():
		_collect_scene_triangles(child, xform, out)


static func _append_mesh_triangles(mesh: Mesh, xform: Transform3D, out: Array[PackedVector3Array]) -> void:
	for surf_idx in mesh.get_surface_count():
		if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(surf_idx) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays := mesh.surface_get_arrays(surf_idx)
		if arrays.is_empty():
			continue
		var vert_var: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (vert_var is PackedVector3Array):
			continue
		var verts: PackedVector3Array = vert_var
		if verts.is_empty():
			continue
		var idx_var: Variant = arrays[Mesh.ARRAY_INDEX]
		var indices: PackedInt32Array = idx_var as PackedInt32Array if idx_var is PackedInt32Array else PackedInt32Array()
		if indices.is_empty():
			var tri_count := verts.size() / 3
			for t in tri_count:
				var base := t * 3
				out.append(PackedVector3Array([
					xform * verts[base],
					xform * verts[base + 1],
					xform * verts[base + 2],
				]))
		else:
			var tri_count := indices.size() / 3
			for t in tri_count:
				var base := t * 3
				out.append(PackedVector3Array([
					xform * verts[indices[base]],
					xform * verts[indices[base + 1]],
					xform * verts[indices[base + 2]],
				]))


static func _project_face_2d(v: Vector3, dir_idx: int) -> Vector2:
	# Right-handed outward basis (right, up) for horizontal faces so u-mirroring
	# matches opposite faces cleanly and Y-rotations preserve (u, v).
	match dir_idx:
		DIR_POS_X:
			return Vector2(-v.z, v.y)
		DIR_NEG_Z:
			return Vector2(-v.x, v.y)
		DIR_NEG_X:
			return Vector2(v.z, v.y)
		DIR_POS_Z:
			return Vector2(v.x, v.y)
		DIR_POS_Y, DIR_NEG_Y:
			return Vector2(v.x, v.z)
	return Vector2.ZERO


static func _on_face_plane(v: Vector3, dir_idx: int, half: Vector3, tol: float) -> bool:
	match dir_idx:
		DIR_POS_X:
			return absf(v.x - half.x) <= tol
		DIR_NEG_Z:
			return absf(v.z + half.z) <= tol
		DIR_NEG_X:
			return absf(v.x + half.x) <= tol
		DIR_POS_Z:
			return absf(v.z - half.z) <= tol
		DIR_POS_Y:
			return absf(v.y - half.y) <= tol
		DIR_NEG_Y:
			return absf(v.y + half.y) <= tol
	return false


static func _quantize_2d(p: Vector2, step: float, mirror_u: bool, rot_steps: int) -> Vector2i:
	var u := -p.x if mirror_u else p.x
	var v := p.y
	# Rotate by rot_steps * +90 deg around Y (x' = z, z' = -x)
	for _r in (rot_steps % 4):
		var nu := v
		var nv := -u
		u = nu
		v = nv
	return Vector2i(roundi(u / step), roundi(v / step))


static func _edge_key(a: Vector2i, b: Vector2i) -> String:
	var first := a
	var second := b
	if b.x < a.x or (b.x == a.x and b.y < a.y):
		first = b
		second = a
	return "%d,%d->%d,%d" % [first.x, first.y, second.x, second.y]


static func _build_face_signature_raw(
	triangles: Array[PackedVector3Array],
	dir_idx: int,
	half: Vector3,
	tol: float,
	step: float,
	mirror_u: bool,
	rot_steps: int
) -> String:
	var has_cap := false
	var cap_edge_counts := {}
	var wall_edge_set := {}

	for tri in triangles:
		var on0 := _on_face_plane(tri[0], dir_idx, half, tol)
		var on1 := _on_face_plane(tri[1], dir_idx, half, tol)
		var on2 := _on_face_plane(tri[2], dir_idx, half, tol)

		var q0 := _quantize_2d(_project_face_2d(tri[0], dir_idx), step, mirror_u, rot_steps) if on0 else Vector2i.ZERO
		var q1 := _quantize_2d(_project_face_2d(tri[1], dir_idx), step, mirror_u, rot_steps) if on1 else Vector2i.ZERO
		var q2 := _quantize_2d(_project_face_2d(tri[2], dir_idx), step, mirror_u, rot_steps) if on2 else Vector2i.ZERO

		if on0 and on1 and on2:
			if q0 != q1 and q1 != q2 and q2 != q0:
				has_cap = true
				for pair in [[q0, q1], [q1, q2], [q2, q0]]:
					var ek := _edge_key(pair[0], pair[1])
					cap_edge_counts[ek] = int(cap_edge_counts.get(ek, 0)) + 1
		else:
			if on0 and on1 and q0 != q1:
				wall_edge_set[_edge_key(q0, q1)] = true
			if on1 and on2 and q1 != q2:
				wall_edge_set[_edge_key(q1, q2)] = true
			if on2 and on0 and q2 != q0:
				wall_edge_set[_edge_key(q2, q0)] = true

	var cap_boundary := _canonical_boundary_edges(cap_edge_counts)

	var wall_edges: Array[String] = []
	for ek in wall_edge_set.keys():
		wall_edges.append(ek)
	wall_edges.sort()

	if not has_cap and wall_edges.is_empty():
		return ""
	return "C:%d|CE:%s|WE:%s" % [1 if has_cap else 0, ";".join(cap_boundary), ";".join(wall_edges)]


static func _canonical_boundary_edges(edge_counts: Dictionary) -> Array[String]:
	var adj := {}
	for ek in edge_counts.keys():
		if int(edge_counts[ek]) % 2 != 1:
			continue
		var parts := str(ek).split("->")
		if parts.size() != 2:
			continue
		var pa := parts[0].split(",")
		var pb := parts[1].split(",")
		var a := Vector2i(int(pa[0]), int(pa[1]))
		var b := Vector2i(int(pb[0]), int(pb[1]))
		if not adj.has(a):
			adj[a] = []
		if not adj.has(b):
			adj[b] = []
		(adj[a] as Array).append(b)
		(adj[b] as Array).append(a)

	# Collapse collinear degree-2 vertices so subdivided flat faces match unsubdivided ones.
	var changed := true
	while changed:
		changed = false
		for v_var in adj.keys():
			var v: Vector2i = v_var
			var nbrs: Array = adj[v]
			if nbrs.size() != 2:
				continue
			var n0: Vector2i = nbrs[0]
			var n1: Vector2i = nbrs[1]
			var d0: Vector2i = v - n0
			var d1: Vector2i = n1 - v
			if d0.x * d1.y == d0.y * d1.x and (d0.x * d1.x + d0.y * d1.y) > 0:
				adj.erase(v)
				var list0: Array = adj[n0]
				list0.erase(v)
				list0.append(n1)
				var list1: Array = adj[n1]
				list1.erase(v)
				list1.append(n0)
				changed = true
				break

	var out_set := {}
	for a in adj.keys():
		for b in (adj[a] as Array):
			out_set[_edge_key(a, b)] = true
	var out: Array[String] = []
	for ek in out_set.keys():
		out.append(str(ek))
	out.sort()
	return out


static func _build_horizontal_face_signature(
	triangles: Array[PackedVector3Array],
	dir_idx: int,
	half: Vector3,
	tol: float,
	step: float,
	mirror_u: bool = false
) -> String:
	return _build_face_signature_raw(triangles, dir_idx, half, tol, step, mirror_u, 0)


static func _build_vertical_face_tag(
	triangles: Array[PackedVector3Array],
	dir_idx: int,
	half: Vector3,
	tol: float,
	step: float
) -> String:
	var rots: Array[String] = []
	for r in 4:
		# apply_rot(sig, r) checks how the unrotated face looks under -r / +r:
		# We want `sig == apply_rot(canon, k)`, i.e. rotating `sig` by `-k` yields `canon`.
		# Computing signature rotated by `r` gives `apply_rot(sig, r)`, so if `apply_rot(sig, r) == canon`,
		# then `sig == apply_rot(canon, (4 - r) % 4)`.
		rots.append(_build_face_signature_raw(triangles, dir_idx, half, tol, step, false, r))

	if rots[0].is_empty():
		return "mesh_empty"

	if rots[0] == rots[1] and rots[0] == rots[2] and rots[0] == rots[3]:
		return "mesh_y_%s" % _short_hash(rots[0])

	var best_r := 0
	for r in range(1, 4):
		if rots[r] < rots[best_r]:
			best_r = r

	var canon := rots[best_r]
	var k := (4 - best_r) % 4
	if rots[0] == rots[2]:
		return "mesh_y2_%s@%d" % [_short_hash(canon), k % 2]
	return "mesh_y4_%s@%d" % [_short_hash(canon), k]


static func _short_hash(text: String) -> String:
	return text.sha1_text().substr(0, 12)
