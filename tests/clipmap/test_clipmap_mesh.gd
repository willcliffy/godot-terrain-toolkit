extends ToolkitTestCase

const MeshBuilder := preload("res://addons/terrain_clipmap/clipmap_mesh_builder.gd")


func test_ring_count_and_surfaces() -> void:
	var m1 := MeshBuilder.build(16, 1, 1.0, 128.0)
	assert_ne(m1, null, "1-ring mesh should build")
	assert_eq(m1.get_surface_count(), 1, "1-ring mesh should have 1 surface")

	var m4 := MeshBuilder.build(32, 4, 1.5, 160.0)
	assert_ne(m4, null, "4-ring mesh should build")
	assert_eq(m4.get_surface_count(), 4, "4-ring mesh should have 4 surfaces")

	var m5 := MeshBuilder.build(64, 5, 1.0, 200.0)
	assert_ne(m5, null, "5-ring mesh should build")
	assert_eq(m5.get_surface_count(), 5, "5-ring mesh should have 5 surfaces")


func test_vertex_index_validity_and_winding() -> void:
	var cell_size := 1.25
	var ring_count := 4
	var mesh := MeshBuilder.build(32, ring_count, cell_size, 150.0)
	assert_eq(mesh.get_surface_count(), ring_count, "expected 4 ring surfaces")

	for s in range(ring_count):
		var arrays := mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
		var uv2s: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]

		assert_gt(verts.size(), 0, "surface %d has vertices" % s)
		assert_eq(normals.size(), verts.size(), "surface %d normal count matches vertices" % s)
		assert_eq(uvs.size(), verts.size(), "surface %d UV count matches vertices" % s)
		assert_eq(uv2s.size(), verts.size(), "surface %d UV2 count matches vertices" % s)
		assert_gt(indices.size(), 0, "surface %d has indices" % s)
		assert_eq(indices.size() % 3, 0, "surface %d index count divisible by 3" % s)

		var expected_step := cell_size * float(1 << s)
		for i in range(verts.size()):
			var v := verts[i]
			var nrm := normals[i]
			assert_true(v.is_finite(), "surface %d vertex %d is finite" % [s, i])
			assert_true(nrm.is_finite(), "surface %d normal %d is finite" % [s, i])
			assert_near(uv2s[i].x, float(s), 1e-4, "surface %d UV2.x encodes ring index" % s)
			assert_near(uv2s[i].y, expected_step, 1e-4, "surface %d UV2.y encodes ring step" % s)

		for ti in range(0, indices.size(), 3):
			var ia := indices[ti]
			var ib := indices[ti + 1]
			var ic := indices[ti + 2]
			assert_true(ia >= 0 and ia < verts.size(), "surface %d idx a in bounds" % s)
			assert_true(ib >= 0 and ib < verts.size(), "surface %d idx b in bounds" % s)
			assert_true(ic >= 0 and ic < verts.size(), "surface %d idx c in bounds" % s)
			var a := verts[ia]
			var b := verts[ib]
			var c := verts[ic]
			# Godot front faces on XZ plane point +Y when (c - a) x (b - a) has positive Y.
			var cross_y := (c - a).cross(b - a).y
			assert_gt(cross_y, 0.0, "surface %d tri %d has upward CW winding" % [s, ti / 3])


func test_power_of_2_ring_extents() -> void:
	var n := 32
	var cell_size := 2.0
	var ring_count := 4
	var mesh := MeshBuilder.build(n, ring_count, cell_size, 128.0)

	for s in range(ring_count):
		var arrays := mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var min_x := INF
		var max_x := -INF
		var min_z := INF
		var max_z := -INF
		for v in verts:
			min_x = minf(min_x, v.x)
			max_x = maxf(max_x, v.x)
			min_z = minf(min_z, v.z)
			max_z = maxf(max_z, v.z)
		var expected_extent := float(n / 2) * cell_size * float(1 << s)
		assert_near(min_x, -expected_extent, 1e-4, "ring %d min_x" % s)
		assert_near(max_x, expected_extent, 1e-4, "ring %d max_x" % s)
		assert_near(min_z, -expected_extent, 1e-4, "ring %d min_z" % s)
		assert_near(max_z, expected_extent, 1e-4, "ring %d max_z" % s)


func test_seam_stitching_vertices_match() -> void:
	var n := 24
	var cell_size := 1.0
	var ring_count := 4
	var mesh := MeshBuilder.build(n, ring_count, cell_size, 128.0)

	for s in range(1, ring_count):
		var inner_verts: PackedVector3Array = mesh.surface_get_arrays(s - 1)[Mesh.ARRAY_VERTEX]
		var outer_verts: PackedVector3Array = mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]
		var outer_set := {}
		for v in outer_verts:
			var key := Vector2i(int(round(v.x * 1000.0)), int(round(v.z * 1000.0)))
			outer_set[key] = true

		var boundary_r := float(n / 2) * cell_size * float(1 << (s - 1))
		var checked := 0
		for v in inner_verts:
			if absf(absf(v.x) - boundary_r) < 1e-4 or absf(absf(v.z) - boundary_r) < 1e-4:
				var key := Vector2i(int(round(v.x * 1000.0)), int(round(v.z * 1000.0)))
				assert_true(outer_set.has(key), "ring %d shares boundary vertex %s from ring %d" % [s, str(v), s - 1])
				checked += 1
		assert_gt(checked, 0, "ring %d boundary vertex count > 0" % s)


func test_aabb_height_margin() -> void:
	var mesh := MeshBuilder.build(32, 4, 1.0, 240.0)
	var aabb := mesh.custom_aabb
	assert_gt(aabb.size.y, 0.0, "mesh custom_aabb has positive vertical extent")
	assert_near(aabb.size.y, 480.0, 1e-3, "mesh custom_aabb height covers +-height_margin")
