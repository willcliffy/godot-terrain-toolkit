extends ToolkitTestCase
## Comprehensive tests for terrain_wfc enhancements:
## - Horizontal perimeter capping (`cap_sides_with_empty`) across multiple seeds
## - Pre-pinned cell constraints (prototype ID, index, module family, multi-choice, chunk overlap persistence, fail-fast contradiction)
## - Scene-to-mesh extraction (multi-surface material priority, invisible skip, negative-scale winding/tangent flipping for indexed & non-indexed meshes, MultiMesh batching + collision)
## - Frame-budgeted collision cooking (`collision_chunks_per_frame`, `is_building_collision()`, `collision_completed`, count parity)
## - Per-module shadow casting batch splitting (static & live_mode + JSON propagation)
## - Public cell transform helper (`get_cell_transform`)

const DemoTileset := preload("res://demos/wfc/wfc_demo_tileset.gd")


func _make_capped_tileset() -> WfcTileset:
	var m_air := WfcModule.new()
	m_air.id = "air"
	m_air.is_empty = true
	m_air.allow_rotations = false
	m_air.weight = 1.0
	m_air.pos_x = "air"
	m_air.neg_x = "air"
	m_air.pos_z = "air"
	m_air.neg_z = "air"
	m_air.pos_y = "air"
	m_air.neg_y = "air"

	# Closed block: air on all sides & top, solid or air on bottom
	var m_pillar := WfcModule.new()
	m_pillar.id = "pillar"
	m_pillar.mesh = BoxMesh.new()
	m_pillar.allow_rotations = false
	m_pillar.weight = 2.0
	m_pillar.pos_x = "air"
	m_pillar.neg_x = "air"
	m_pillar.pos_z = "air"
	m_pillar.neg_z = "air"
	m_pillar.pos_y = "air"
	m_pillar.neg_y = "air"

	# Interior wall with non-air socket on +X/-X (cannot sit flush with +X/-X perimeter when capped!)
	var m_bridge := WfcModule.new()
	m_bridge.id = "bridge"
	m_bridge.mesh = BoxMesh.new()
	m_bridge.allow_rotations = true
	m_bridge.weight = 2.5
	m_bridge.pos_x = "wall"
	m_bridge.neg_x = "wall"
	m_bridge.pos_z = "air"
	m_bridge.neg_z = "air"
	m_bridge.pos_y = "air"
	m_bridge.neg_y = "air"

	# Endcap connecting "wall" on -X to "air" on +X/+Z/-Z
	var m_end := WfcModule.new()
	m_end.id = "endcap"
	m_end.mesh = BoxMesh.new()
	m_end.allow_rotations = true
	m_end.weight = 2.0
	m_end.pos_x = "air"
	m_end.neg_x = "wall"
	m_end.pos_z = "air"
	m_end.neg_z = "air"
	m_end.pos_y = "air"
	m_end.neg_y = "air"

	var ts := WfcTileset.new()
	ts.cell_size = Vector3(2.0, 2.0, 2.0)
	ts.cap_top_with_empty = true
	ts.cap_sides_with_empty = true
	ts.modules = [m_air, m_pillar, m_bridge, m_end]
	ts.rebuild_from_modules()
	return ts


func test_horizontal_perimeter_capping() -> void:
	var ts := _make_capped_tileset()
	var empty_ids := ts.get_empty_indices()
	assert_eq(empty_ids.size(), 1, "one empty prototype in capped tileset")

	for s in [101, 202, 303, 404]:
		var terrain := WfcTerrain.new()
		terrain.tileset = ts
		terrain.map_size = Vector3i(6, 3, 6)
		terrain.chunk_size = Vector3i(4, 3, 4)
		terrain.chunk_overlap = 1
		terrain.seed = s
		terrain.auto_generate = false
		terrain.generate_collision = false
		scene_root.add_child(terrain)

		assert_true(terrain.generate_sync(), "capped solve succeeded for seed %d" % s)
		assert_eq(terrain.validate_adjacency(), 0, "zero adjacency violations for seed %d" % s)

		for y in 3:
			for z in 6:
				var px_neg := terrain.get_cell_prototype(Vector3i(0, y, z))
				var px_pos := terrain.get_cell_prototype(Vector3i(5, y, z))
				assert_true(empty_ids[0] in px_neg.valid_neighbor_indices[WfcAdjacencyBuilder.DIR_NEG_X], "x=0 allows empty on -X")
				assert_true(empty_ids[0] in px_pos.valid_neighbor_indices[WfcAdjacencyBuilder.DIR_POS_X], "x=max allows empty on +X")
			for x in 6:
				var pz_neg := terrain.get_cell_prototype(Vector3i(x, y, 0))
				var pz_pos := terrain.get_cell_prototype(Vector3i(x, y, 5))
				assert_true(empty_ids[0] in pz_neg.valid_neighbor_indices[WfcAdjacencyBuilder.DIR_NEG_Z], "z=0 allows empty on -Z")
				assert_true(empty_ids[0] in pz_pos.valid_neighbor_indices[WfcAdjacencyBuilder.DIR_POS_Z], "z=max allows empty on +Z")

		terrain.queue_free()


func test_cell_pinning_modes_persistence_and_contradiction() -> void:
	var ts := _make_capped_tileset()
	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(6, 2, 6)
	terrain.chunk_size = Vector3i(4, 2, 4)
	terrain.chunk_overlap = 2
	terrain.seed = 555
	terrain.auto_generate = false
	terrain.generate_collision = false
	scene_root.add_child(terrain)

	# Exact prototype ID pin inside chunk overlap strip (x=2, z=2)
	var p_exact := Vector3i(2, 0, 2)
	terrain.pin_cell(p_exact, "pillar")
	# Module family ID pin (matches any rotation of endcap) inside overlap strip
	var p_family := Vector3i(3, 0, 2)
	terrain.pin_cell(p_family, "endcap")
	# Multi-choice Array pin (prototype index or ID)
	var air_idx := ts.get_prototype_index("air")
	var p_multi := Vector3i(1, 1, 1)
	terrain.pin_cell(p_multi, [air_idx, "pillar"])
	# Out-of-bounds pin must be ignored gracefully
	terrain.pin_cell(Vector3i(99, 0, 0), "pillar")

	assert_true(terrain.has_pinned_cell(p_exact), "has_pinned_cell reports pinned cell")
	assert_eq(terrain.get_pinned_cells().size(), 4, "get_pinned_cells returns copy of pins")

	assert_true(terrain.generate_sync(), "pinned solve succeeded across overlapping chunks")
	assert_eq(terrain.validate_adjacency(), 0, "pinned solve 100% valid")
	assert_eq(terrain.get_cell_prototype(p_exact).id, "pillar", "exact ID pin preserved across chunk overlap")
	assert_eq(terrain.get_cell_prototype(p_family).module_id, "endcap", "module family pin preserved")
	var multi_id := terrain.get_cell_prototype(p_multi).id
	assert_true(multi_id == "air" or multi_id == "pillar", "multi-choice pin respected (got %s)" % multi_id)

	# Unpin and clear_pins
	terrain.unpin_cell(p_exact)
	assert_false(terrain.has_pinned_cell(p_exact), "unpin_cell removes pin")
	terrain.clear_pins()
	assert_true(terrain.get_pinned_cells().is_empty(), "clear_pins clears all pins")

	# Fail-fast contradiction: pin x=0 perimeter cell to bridge_r0 (whose -X is "wall", violating cap_sides_with_empty!)
	terrain.pin_cell(Vector3i(0, 0, 2), "bridge_r0")
	var ok_contradict := terrain.generate_sync()
	assert_false(ok_contradict, "contradicting pin fails fast")
	var st := terrain.get_stats()
	assert_eq(int(st.retries), 0, "contradicting pin fails fast with 0 retry iterations")
	assert_gt(float(st.failed_cells), 0.0, "contradicting pin reports failed cells")


func _make_triangle_array_mesh(indexed: bool) -> ArrayMesh:
	var verts := PackedVector3Array([
		Vector3(0.0, 0.0, 0.0),
		Vector3(1.0, 0.0, 0.0),
		Vector3(0.0, 1.0, 0.0),
	])
	# Front face normal in Godot CW winding: (v2 - v0).cross(v1 - v0) = (0,1,0)x(1,0,0) = (0,0,-1)
	var norms := PackedVector3Array([
		Vector3(0.0, 0.0, -1.0),
		Vector3(0.0, 0.0, -1.0),
		Vector3(0.0, 0.0, -1.0),
	])
	var tangs := PackedFloat32Array([
		1.0, 0.0, 0.0, 1.0,
		1.0, 0.0, 0.0, 1.0,
		1.0, 0.0, 0.0, 1.0,
	])
	var uvs := PackedVector2Array([
		Vector2(0.0, 0.0),
		Vector2(1.0, 0.0),
		Vector2(0.0, 1.0),
	])
	var colors := PackedColorArray([
		Color(1.0, 0.0, 0.0, 1.0),
		Color(0.0, 1.0, 0.0, 1.0),
		Color(0.0, 0.0, 1.0, 1.0),
	])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TANGENT] = tangs
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colors
	if indexed:
		arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return am


func _pack_scene(root: Node) -> PackedScene:
	var ps := PackedScene.new()
	_set_owner_recursive(root, root)
	ps.pack(root)
	root.free()
	return ps


func _set_owner_recursive(node: Node, owner_node: Node) -> void:
	for child in node.get_children():
		child.owner = owner_node
		_set_owner_recursive(child, owner_node)


func test_scene_to_mesh_extraction_materials_negative_scale_and_batching() -> void:
	# 1. Multi-surface scene with material priority & invisible subtree
	var mat_base := StandardMaterial3D.new()
	var mat_surf_override := StandardMaterial3D.new()
	var mat_node_override := StandardMaterial3D.new()

	var root := Node3D.new()
	var mi_a := MeshInstance3D.new()
	var box_a := BoxMesh.new()
	box_a.material = mat_base
	mi_a.mesh = box_a
	mi_a.set_surface_override_material(0, mat_surf_override)
	mi_a.position = Vector3(0.25, 0.0, 0.0)
	root.add_child(mi_a)

	var mi_b := MeshInstance3D.new()
	var box_b := BoxMesh.new()
	box_b.material = mat_base
	mi_b.mesh = box_b
	mi_b.material_override = mat_node_override
	root.add_child(mi_b)

	var hidden_branch := Node3D.new()
	hidden_branch.visible = false
	var mi_hidden := MeshInstance3D.new()
	mi_hidden.mesh = BoxMesh.new()
	hidden_branch.add_child(mi_hidden)
	root.add_child(hidden_branch)

	var scene := _pack_scene(root)
	var extracted := WfcSceneMeshExtractor.extract_array_mesh(scene)
	assert_ne(extracted, null, "extract_array_mesh succeeded")
	assert_eq(extracted.get_surface_count(), 2, "invisible subtree skipped; 2 visible surfaces extracted")
	assert_eq(extracted.surface_get_material(0), mat_surf_override, "surface override material prioritized over base")
	assert_eq(extracted.surface_get_material(1), mat_node_override, "node material_override prioritized over all")

	# 2. Negative scale winding & tangent handedness flip on BOTH indexed and non-indexed meshes
	for indexed in [true, false]:
		var m_root := Node3D.new()
		var mi := MeshInstance3D.new()
		mi.mesh = _make_triangle_array_mesh(indexed)
		mi.scale = Vector3(-1.0, 1.0, 1.0) # determinant = -1
		m_root.add_child(mi)
		var m_scene := _pack_scene(m_root)
		var out_m := WfcSceneMeshExtractor.extract_array_mesh(m_scene)
		assert_ne(out_m, null, "negative-scale extracted (indexed=%s)" % indexed)
		var arr := out_m.surface_get_arrays(0)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var tangs: PackedFloat32Array = arr[Mesh.ARRAY_TANGENT]
		var uvs: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
		var cols: PackedColorArray = arr[Mesh.ARRAY_COLOR]

		# Tangent handedness must be negated (-1.0)
		for i in 3:
			assert_near(tangs[i * 4 + 3], -1.0, 1e-5, "tangent handedness negated (indexed=%s)" % indexed)

		# Check triangle winding agrees with transformed normal (0, 0, -1) in Godot CW front-face convention:
		# (v2 - v0).cross(v1 - v0) points along front normal
		var v0: Vector3
		var v1: Vector3
		var v2: Vector3
		if indexed:
			var idxs: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			assert_eq(idxs, PackedInt32Array([0, 2, 1]), "indexed triangle winding swapped")
			v0 = verts[idxs[0]]
			v1 = verts[idxs[1]]
			v2 = verts[idxs[2]]
		else:
			v0 = verts[0]
			v1 = verts[1]
			v2 = verts[2]
			# Verify per-vertex attributes stayed paired with swapped vertices:
			# original v1=(1,0,0) -> (-1,0,0) with uv=(1,0), color=green is now at index 2!
			assert_near(verts[2].x, -1.0, 1e-5, "non-indexed vertex 1 moved to slot 2")
			assert_eq(uvs[2], Vector2(1.0, 0.0), "non-indexed UV swapped consistently")
			assert_eq(cols[2], Color(0.0, 1.0, 0.0, 1.0), "non-indexed color swapped consistently")

		var geom_nrm := (v2 - v0).cross(v1 - v0).normalized()
		assert_gt(geom_nrm.dot(norms[0]), 0.99, "flipped winding matches transformed outward normal (indexed=%s)" % indexed)

	# 3. WfcModule.extract_mesh_from_scene batches via MultiMesh and cooks trimesh collision
	var mod := WfcModule.new()
	mod.id = "scene_block"
	mod.scene = scene
	mod.extract_mesh_from_scene = true
	mod.allow_rotations = true
	mod.pos_x = "s"
	mod.neg_x = "s"
	mod.pos_z = "s"
	mod.neg_z = "s"
	mod.pos_y = "s"
	mod.neg_y = "s"

	var ts := WfcTileset.new()
	ts.modules = [mod]
	ts.rebuild_from_modules()
	assert_eq(ts.prototypes.size(), 4, "4 rotated prototypes built")
	var shared_mesh := ts.prototypes[0].mesh
	assert_ne(shared_mesh, null, "extracted ArrayMesh assigned to prototype")
	for p in ts.prototypes:
		assert_eq(p.mesh, shared_mesh, "extracted mesh shared across all rotated prototypes")
		assert_eq(p.scene, null, "scene cleared once extracted to mesh")

	var terrain := WfcTerrain.new()
	terrain.tileset = ts
	terrain.map_size = Vector3i(3, 2, 3)
	terrain.chunk_size = Vector3i(3, 2, 3)
	terrain.auto_generate = false
	terrain.generate_collision = true
	scene_root.add_child(terrain)
	assert_true(terrain.generate_sync(), "extracted-scene tileset solved")

	var vis := terrain.get_node_or_null("_WfcGenerated")
	var mmi_count := 0
	var body_count := 0
	for c in vis.get_children():
		if c is MultiMeshInstance3D:
			mmi_count += 1
		elif c is StaticBody3D:
			body_count += 1
	assert_eq(mmi_count, 1, "extracted scene module renders via single MultiMeshInstance3D batch")
	assert_eq(body_count, 1, "extracted scene module builds trimesh StaticBody3D collision")


func test_frame_budgeted_collision_cooking_and_parity() -> void:
	var ts := DemoTileset.create_terrain_castle_tileset()

	# Baseline synchronous collision
	var t_sync := WfcTerrain.new()
	t_sync.tileset = ts
	t_sync.map_size = Vector3i(8, 4, 8)
	t_sync.chunk_size = Vector3i(4, 4, 4)
	t_sync.chunk_overlap = 1
	t_sync.seed = 1042
	t_sync.auto_generate = false
	t_sync.generate_collision = true
	t_sync.collision_chunks_per_frame = 0
	var sync_col_signals := [0]
	t_sync.collision_completed.connect(func(): sync_col_signals[0] += 1)
	scene_root.add_child(t_sync)
	assert_true(t_sync.generate_sync(), "sync baseline solved")
	assert_false(t_sync.is_building_collision(), "sync run finishes collision immediately")
	assert_eq(sync_col_signals[0], 1, "collision_completed emitted on sync run")

	var count_colliders := func(t: WfcTerrain) -> Vector2i:
		var vis := t.get_node_or_null("_WfcGenerated")
		var bodies := 0
		var faces := 0
		if vis != null:
			for c in vis.get_children():
				if c is StaticBody3D:
					bodies += 1
					var cs := c.get_child(0) as CollisionShape3D
					if cs != null and cs.shape != null:
						faces += cs.shape.get_faces().size()
		return Vector2i(bodies, faces)

	var sync_counts: Vector2i = count_colliders.call(t_sync)
	assert_gt(float(sync_counts.x), 1.0, "multi-chunk map builds multiple collision bodies")

	# Frame-budgeted collision (1 chunk per frame)
	var t_budget := WfcTerrain.new()
	t_budget.tileset = ts
	t_budget.map_size = Vector3i(8, 4, 8)
	t_budget.chunk_size = Vector3i(4, 4, 4)
	t_budget.chunk_overlap = 1
	t_budget.seed = 1042
	t_budget.auto_generate = false
	t_budget.generate_collision = true
	t_budget.collision_chunks_per_frame = 1
	var budget_col_signals := [0]
	t_budget.collision_completed.connect(func(): budget_col_signals[0] += 1)
	scene_root.add_child(t_budget)

	t_budget.generate(false)
	assert_true(t_budget.is_building_collision(), "frame-budgeted collision pending right after generate(false)")
	assert_eq(budget_col_signals[0], 0, "collision_completed not yet emitted while pending")

	assert_true(await wait_until(func(): return not t_budget.is_building_collision(), 10.0), "frame-budgeted collision finished")
	assert_eq(budget_col_signals[0], 1, "collision_completed emitted once on budgeted completion")
	var budget_counts: Vector2i = count_colliders.call(t_budget)
	assert_eq(budget_counts, sync_counts, "frame-budgeted collision body and face counts match sync parity")


func test_per_module_shadow_splitting_and_cell_transform_helper() -> void:
	var shared_mesh := BoxMesh.new()
	var m_shadow := WfcModule.new()
	m_shadow.id = "solid"
	m_shadow.mesh = shared_mesh
	m_shadow.cast_shadow = true
	m_shadow.allow_rotations = false
	m_shadow.pos_x = "s"
	m_shadow.neg_x = "s"
	m_shadow.pos_z = "s"
	m_shadow.neg_z = "s"
	m_shadow.pos_y = "s"
	m_shadow.neg_y = "s"

	var m_noshadow := WfcModule.new()
	m_noshadow.id = "decor"
	m_noshadow.mesh = shared_mesh
	m_noshadow.cast_shadow = false
	m_noshadow.allow_rotations = false
	m_noshadow.pos_x = "s"
	m_noshadow.neg_x = "s"
	m_noshadow.pos_z = "s"
	m_noshadow.neg_z = "s"
	m_noshadow.pos_y = "s"
	m_noshadow.neg_y = "s"

	var ts := WfcTileset.new()
	ts.cell_size = Vector3(2.0, 3.0, 4.0)
	ts.modules = [m_shadow, m_noshadow]
	ts.rebuild_from_modules()

	# Also verify JSON cast_shadow propagation
	var ts_json := WfcTileset.new()
	var err := ts_json.load_from_json('{"p0": {"mesh_name": "a", "cast_shadow": false, "valid_neighbours": [[],[],[],[],[],[]]}}')
	assert_eq(err, OK, "JSON loaded")
	assert_false(ts_json.prototypes[0].cast_shadow, "JSON cast_shadow=false propagated")

	# Static solve shadow batch splitting
	var t_static := WfcTerrain.new()
	t_static.tileset = ts
	t_static.map_size = Vector3i(4, 2, 4)
	t_static.chunk_size = Vector3i(4, 2, 4)
	t_static.seed = 42
	t_static.auto_generate = false
	t_static.generate_collision = false
	t_static.pin_cell(Vector3i(0, 0, 0), "solid")
	t_static.pin_cell(Vector3i(1, 0, 0), "decor")
	scene_root.add_child(t_static)
	assert_true(t_static.generate_sync(), "static shadow split solved")

	var inspect_batches := func(t: WfcTerrain) -> Dictionary:
		var vis := t.get_node_or_null("_WfcGenerated")
		var on_count := 0
		var off_count := 0
		var batch_nodes := 0
		for c in vis.get_children():
			if c is MultiMeshInstance3D:
				batch_nodes += 1
				var mm: MultiMesh = c.multimesh
				var vis_cnt := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
				if c.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON:
					on_count += vis_cnt
				elif c.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
					off_count += vis_cnt
		return {"batches": batch_nodes, "on": on_count, "off": off_count}

	var st_res: Dictionary = inspect_batches.call(t_static)
	assert_eq(int(st_res.batches), 2, "static solve splits shared mesh into 2 shadow batches")
	assert_gt(int(st_res.on), 0, "static shadow-on instances > 0")
	assert_gt(int(st_res.off), 0, "static shadow-off instances > 0")
	assert_eq(int(st_res.on) + int(st_res.off), 32, "static batches cover all 32 cells")

	# live_mode shadow batch splitting
	var t_live := WfcTerrain.new()
	t_live.tileset = ts
	t_live.map_size = Vector3i(4, 2, 4)
	t_live.chunk_size = Vector3i(4, 2, 4)
	t_live.seed = 42
	t_live.auto_generate = false
	t_live.generate_collision = false
	t_live.live_mode = true
	t_live.steps_per_frame = 20
	t_live.pin_cell(Vector3i(0, 0, 0), "solid")
	t_live.pin_cell(Vector3i(1, 0, 0), "decor")
	scene_root.add_child(t_live)
	var live_done := [false]
	t_live.generation_completed.connect(func(_ok: bool): live_done[0] = true)
	t_live.generate()
	assert_true(await wait_until(func(): return live_done[0], 10.0), "live_mode shadow split finished")

	var live_res: Dictionary = inspect_batches.call(t_live)
	assert_eq(int(live_res.batches), 2, "live_mode splits shared mesh into 2 shadow batches")
	assert_eq(int(live_res.on), int(st_res.on), "live_mode shadow-on count matches static")
	assert_eq(int(live_res.off), int(st_res.off), "live_mode shadow-off count matches static")

	# Public cell transform helper
	var xf0 := t_static.get_cell_transform(Vector3i(1, 2, 3), 0)
	assert_eq(xf0.origin, Vector3(3.0, 7.5, 14.0), "get_cell_transform center matches (pos+0.5)*cell_size")
	assert_near(xf0.basis.x.dot(Vector3.RIGHT), 1.0, 1e-5, "rot=0 basis.x is +X")
	var xf1 := t_static.get_cell_transform(Vector3i(0, 0, 0), 1)
	assert_near(xf1.basis.x.dot(Vector3.FORWARD), 1.0, 1e-5, "rot=1 rotates +X to -Z")
	var xf_neg := t_static.get_cell_transform(Vector3i(0, 0, 0), -1)
	var xf3 := t_static.get_cell_transform(Vector3i(0, 0, 0), 3)
	assert_near(xf_neg.basis.x.distance_to(xf3.basis.x), 0.0, 1e-5, "negative rotation wraps via posmod")
