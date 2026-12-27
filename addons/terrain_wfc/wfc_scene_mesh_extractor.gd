class_name WfcSceneMeshExtractor
extends RefCounted
## Utility that flattens a multi-mesh PackedScene (such as a .glb/.gltf modular kit)
## into a single ArrayMesh so WfcTerrain can render it via MultiMeshInstance3D batching
## and cook trimesh collision instead of instantiating individual scene nodes.


## Instantiates `scene`, walks all visible Node3D/MeshInstance3D descendants accumulating
## root-local transforms (skipping invisible subtrees), merges all non-empty surfaces into
## a single ArrayMesh, and frees the temporary instance before returning.
## Returns null if `scene` is null or yields no valid surfaces.
static func extract_array_mesh(scene: PackedScene) -> ArrayMesh:
	if scene == null:
		return null
	var root := scene.instantiate()
	if root == null:
		return null

	var out_mesh := ArrayMesh.new()
	var root_xform := (root as Node3D).transform if root is Node3D else Transform3D.IDENTITY
	_collect_node_surfaces(root, root_xform, out_mesh, true)
	root.free()

	if out_mesh.get_surface_count() == 0:
		return null
	return out_mesh


static func _collect_node_surfaces(
	node: Node,
	current_xform: Transform3D,
	out_mesh: ArrayMesh,
	is_root: bool
) -> void:
	var xform := current_xform
	if node is Node3D:
		var n3 := node as Node3D
		if not n3.visible:
			return
		if not is_root:
			xform = current_xform * n3.transform

	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			_append_mesh_instance_surfaces(mi, xform, out_mesh)

	for child in node.get_children():
		_collect_node_surfaces(child, xform, out_mesh, false)


static func _append_mesh_instance_surfaces(
	mi: MeshInstance3D,
	xform: Transform3D,
	out_mesh: ArrayMesh
) -> void:
	var src_mesh := mi.mesh
	var surf_count := src_mesh.get_surface_count()
	if surf_count <= 0:
		return

	var det := xform.basis.determinant()
	var flip_winding := det < 0.0
	var normal_basis := xform.basis.inverse().transposed() if absf(det) > 1e-12 else xform.basis

	for surf_idx in surf_count:
		var raw_arrays := src_mesh.surface_get_arrays(surf_idx)
		if raw_arrays.is_empty():
			continue
		var vert_var: Variant = raw_arrays[Mesh.ARRAY_VERTEX]
		if not (vert_var is PackedVector3Array):
			continue
		var src_verts: PackedVector3Array = vert_var
		if src_verts.is_empty():
			continue

		var prim := Mesh.PRIMITIVE_TRIANGLES
		var custom_flags := 0
		if src_mesh is ArrayMesh:
			var am := src_mesh as ArrayMesh
			prim = am.surface_get_primitive_type(surf_idx)
			var fmt := am.surface_get_format(surf_idx)
			custom_flags = fmt & _custom_flags_bitmask()

		var arrays := raw_arrays.duplicate(true)
		var vert_count := src_verts.size()

		# Transform vertices.
		var verts := PackedVector3Array()
		verts.resize(vert_count)
		for i in vert_count:
			verts[i] = xform * src_verts[i]
		arrays[Mesh.ARRAY_VERTEX] = verts

		# Transform normals using inverse-transpose basis.
		var norm_var: Variant = arrays[Mesh.ARRAY_NORMAL]
		if norm_var is PackedVector3Array:
			var src_norms: PackedVector3Array = norm_var
			if src_norms.size() == vert_count:
				var norms := PackedVector3Array()
				norms.resize(vert_count)
				for i in vert_count:
					var tn := normal_basis * src_norms[i]
					norms[i] = tn.normalized() if tn.length_squared() > 1e-12 else Vector3.UP
				arrays[Mesh.ARRAY_NORMAL] = norms

		# Transform tangents and flip tangent handedness when determinant < 0.
		var tang_var: Variant = arrays[Mesh.ARRAY_TANGENT]
		if tang_var is PackedFloat32Array:
			var src_tangs: PackedFloat32Array = tang_var
			if src_tangs.size() == vert_count * 4:
				var tangs := PackedFloat32Array()
				tangs.resize(src_tangs.size())
				for i in vert_count:
					var base := i * 4
					var tv := xform.basis * Vector3(src_tangs[base], src_tangs[base + 1], src_tangs[base + 2])
					if tv.length_squared() > 1e-12:
						tv = tv.normalized()
					tangs[base] = tv.x
					tangs[base + 1] = tv.y
					tangs[base + 2] = tv.z
					tangs[base + 3] = -src_tangs[base + 3] if flip_winding else src_tangs[base + 3]
				arrays[Mesh.ARRAY_TANGENT] = tangs

		# Flip triangle winding on mirrored transforms (both indexed and non-indexed triangles).
		if flip_winding and prim == Mesh.PRIMITIVE_TRIANGLES:
			var idx_var: Variant = arrays[Mesh.ARRAY_INDEX]
			if idx_var is PackedInt32Array and not (idx_var as PackedInt32Array).is_empty():
				var indices: PackedInt32Array = (idx_var as PackedInt32Array).duplicate()
				var tri_count := indices.size() / 3
				for t in tri_count:
					var base := t * 3
					var tmp := indices[base + 1]
					indices[base + 1] = indices[base + 2]
					indices[base + 2] = tmp
				arrays[Mesh.ARRAY_INDEX] = indices
			else:
				_flip_non_indexed_triangles(arrays, vert_count)

		var new_surf_idx := out_mesh.get_surface_count()
		out_mesh.add_surface_from_arrays(prim, arrays, [], {}, custom_flags)

		# Resolve material priority: node override -> surface override -> base mesh material.
		var mat: Material = mi.material_override
		if mat == null:
			mat = mi.get_surface_override_material(surf_idx)
		if mat == null:
			mat = src_mesh.surface_get_material(surf_idx)
		if mat != null:
			out_mesh.surface_set_material(new_surf_idx, mat)


static func _custom_flags_bitmask() -> int:
	return (
		(Mesh.ARRAY_FORMAT_CUSTOM_MASK << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
		| (Mesh.ARRAY_FORMAT_CUSTOM_MASK << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
		| (Mesh.ARRAY_FORMAT_CUSTOM_MASK << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT)
		| (Mesh.ARRAY_FORMAT_CUSTOM_MASK << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT)
	)


static func _flip_non_indexed_triangles(arrays: Array, vert_count: int) -> void:
	var tri_count := vert_count / 3
	if tri_count <= 0:
		return
	for attr_idx in Mesh.ARRAY_MAX:
		if attr_idx == Mesh.ARRAY_INDEX:
			continue
		var attr: Variant = arrays[attr_idx]
		if attr == null:
			continue
		if attr is PackedVector3Array:
			var arr: PackedVector3Array = attr
			if arr.size() == vert_count:
				for t in tri_count:
					var b := t * 3
					var tmp := arr[b + 1]
					arr[b + 1] = arr[b + 2]
					arr[b + 2] = tmp
				arrays[attr_idx] = arr
		elif attr is PackedVector2Array:
			var arr: PackedVector2Array = attr
			if arr.size() == vert_count:
				for t in tri_count:
					var b := t * 3
					var tmp := arr[b + 1]
					arr[b + 1] = arr[b + 2]
					arr[b + 2] = tmp
				arrays[attr_idx] = arr
		elif attr is PackedColorArray:
			var arr: PackedColorArray = attr
			if arr.size() == vert_count:
				for t in tri_count:
					var b := t * 3
					var tmp := arr[b + 1]
					arr[b + 1] = arr[b + 2]
					arr[b + 2] = tmp
				arrays[attr_idx] = arr
		elif attr is PackedFloat32Array:
			var arr: PackedFloat32Array = attr
			if arr.size() > 0 and arr.size() % vert_count == 0:
				var stride := arr.size() / vert_count
				for t in tri_count:
					var i1 := (t * 3 + 1) * stride
					var i2 := (t * 3 + 2) * stride
					for s in stride:
						var tmp := arr[i1 + s]
						arr[i1 + s] = arr[i2 + s]
						arr[i2 + s] = tmp
				arrays[attr_idx] = arr
		elif attr is PackedInt32Array:
			var arr: PackedInt32Array = attr
			if arr.size() > 0 and arr.size() % vert_count == 0:
				var stride := arr.size() / vert_count
				for t in tri_count:
					var i1 := (t * 3 + 1) * stride
					var i2 := (t * 3 + 2) * stride
					for s in stride:
						var tmp := arr[i1 + s]
						arr[i1 + s] = arr[i2 + s]
						arr[i2 + s] = tmp
				arrays[attr_idx] = arr
		elif attr is PackedByteArray:
			var arr: PackedByteArray = attr
			if arr.size() > 0 and arr.size() % vert_count == 0:
				var stride := arr.size() / vert_count
				for t in tri_count:
					var i1 := (t * 3 + 1) * stride
					var i2 := (t * 3 + 2) * stride
					for s in stride:
						var tmp := arr[i1 + s]
						arr[i1 + s] = arr[i2 + s]
						arr[i2 + s] = tmp
				arrays[attr_idx] = arr
