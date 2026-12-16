extends RefCounted
## Shared procedural demo assets for terrain_hex showcase scenes.


## Builds a stylized low-poly conifer tree ArrayMesh (trunk + two foliage tiers)
## with per-surface materials so MultiMesh scatter renders cleanly with zero external assets.
static func make_stylized_tree_mesh() -> ArrayMesh:
	var mesh := ArrayMesh.new()

	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.32, 0.21, 0.13)
	trunk_mat.roughness = 0.92

	var foliage_mat := StandardMaterial3D.new()
	foliage_mat.albedo_color = Color(0.14, 0.38, 0.18)
	foliage_mat.roughness = 0.85

	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.15
	trunk.bottom_radius = 0.24
	trunk.height = 1.6
	trunk.radial_segments = 6
	trunk.rings = 1
	_append_offset_mesh(mesh, trunk, Vector3(0.0, 0.8, 0.0), trunk_mat)

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cone_low := CylinderMesh.new()
	cone_low.top_radius = 0.02
	cone_low.bottom_radius = 1.35
	cone_low.height = 2.4
	cone_low.radial_segments = 7
	cone_low.rings = 1
	st.append_from(cone_low, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, 2.35, 0.0)))

	var cone_top := CylinderMesh.new()
	cone_top.top_radius = 0.02
	cone_top.bottom_radius = 0.95
	cone_top.height = 2.0
	cone_top.radial_segments = 7
	cone_top.rings = 1
	st.append_from(cone_top, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, 3.6, 0.0)))

	var foliage_arrays := st.commit_to_arrays()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, foliage_arrays)
	mesh.surface_set_material(mesh.get_surface_count() - 1, foliage_mat)

	return mesh


static func _append_offset_mesh(target: ArrayMesh, src: Mesh, offset: Vector3, mat: Material) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.append_from(src, 0, Transform3D(Basis.IDENTITY, offset))
	target.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, st.commit_to_arrays())
	target.surface_set_material(target.get_surface_count() - 1, mat)
