extends ToolkitTestCase
## Comprehensive tests for terrain_hex enhancements:
## - HexBiomeProfile shaping, water/shoreline coloring, LUT accuracy, and sync-vs-async parity
## - Multi-layer HexFoliageLayer filtering, sync-vs-async parity, coarse-LOD impostors, legacy tree upgrades
## - Coarse-LOD inner-clip shader assignment and immediate unsettled state on viewer movement
## - Oriented OBB zones, smooth multi-zone blending, clear_foliage opt-out, height clamping, grading-only roads
## - Skirt exclusion from collision shapes and collision-toggle cache-byte invariance


func _make_noise(p_seed: int, freq: float = 0.015) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_PERLIN
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = 4
	n.frequency = freq
	n.seed = p_seed
	return n


func test_biome_profile_shaping_coloring_lut_and_async_parity() -> void:
	# 1. Reactivity & sub-resource forwarding
	var bp := HexBiomeProfile.new()
	var change_count := [0]
	bp.changed.connect(func(): change_count[0] += 1)

	bp.ridge_weight = 0.0 # unchanged -> must not emit
	assert_eq(change_count[0], 0, "HexBiomeProfile does not emit changed when value is unchanged")
	bp.ridge_weight = 0.5
	assert_eq(change_count[0], 1, "HexBiomeProfile emits changed when value updates")

	var grad := Gradient.new()
	grad.colors = PackedColorArray([Color(0.1, 0.2, 0.1), Color(0.5, 0.6, 0.2), Color(0.9, 0.85, 0.7)])
	grad.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
	bp.color_gradient = grad
	var c_after_grad: int = change_count[0]
	grad.set_color(1, Color(0.45, 0.65, 0.25))
	assert_gt(float(change_count[0]), float(c_after_grad), "HexBiomeProfile forwards color_gradient.changed")

	var rn := _make_noise(888, 0.02)
	bp.region_noise = rn
	var c_after_rn: int = change_count[0]
	rn.seed = 889
	assert_gt(float(change_count[0]), float(c_after_rn), "HexBiomeProfile forwards region_noise.changed")

	# 2. LUT accuracy vs Gradient.sample
	var lut := HexBiomeProfile.build_gradient_lut(grad, 256)
	assert_eq(lut.size(), 256, "LUT has 256 entries")
	for i in 21:
		var t := float(i) / 20.0
		var expected := grad.sample(t)
		var got := HexBiomeProfile.sample_lut(lut, t)
		assert_near(got.r, expected.r, 0.01, "LUT r matches at t=%s" % t)
		assert_near(got.g, expected.g, 0.01, "LUT g matches at t=%s" % t)
		assert_near(got.b, expected.b, 0.01, "LUT b matches at t=%s" % t)

	# 3. Ridge shaping bounds and frontier fade behavior
	bp.ridge_weight = 0.6
	bp.frontier_origin = Vector2(10.0, -5.0)
	bp.frontier_start_radius = 40.0
	bp.frontier_end_radius = 40.0 # disabled when end <= start
	assert_near(bp.frontier_density_multiplier(Vector2(200.0, 0.0)), 1.0, 1e-5, "disabled frontier density is 1.0")
	assert_near(bp.frontier_factor(Vector2(200.0, 0.0)), 0.0, 1e-5, "disabled frontier factor is 0.0")

	bp.frontier_end_radius = 100.0
	bp.frontier_target_noise = -0.9
	bp.frontier_bias_strength = 1.0
	assert_near(bp.frontier_density_multiplier(Vector2(10.0, -5.0)), 1.0, 1e-5, "inside start radius density is 1.0")
	assert_near(bp.frontier_density_multiplier(Vector2(120.0, -5.0)), 0.0, 1e-5, "outside end radius density is 0.0")
	var mid_d := bp.frontier_density_multiplier(Vector2(80.0, -5.0))
	assert_true(mid_d > 0.0 and mid_d < 1.0, "mid-frontier density smoothly transitions (%s)" % mid_d)

	var shaped_in := bp.shape_noise(0.25, Vector2(10.0, -5.0))
	assert_true(shaped_in >= -1.0 and shaped_in <= 1.0, "shaped noise bounded [-1, 1]")
	var shaped_out := bp.shape_noise(0.5, Vector2(200.0, -5.0))
	assert_near(shaped_out, -0.9, 1e-4, "outer frontier biases noise to target")

	# 4. Water & shoreline coloring
	bp.water_enabled = true
	bp.sea_level = 0.0
	bp.shore_width = 2.0
	bp.seabed_color = Color(0.1, 0.3, 0.5, 1.0)
	bp.seabed_depth_range = 10.0
	bp.shore_color = Color(0.9, 0.85, 0.6, 1.0)
	bp.region_tint_strength = 0.3

	var shallow_col := bp.evaluate_color(0.5, -0.5, Vector2.ZERO)
	var deep_col := bp.evaluate_color(0.5, -9.0, Vector2.ZERO)
	assert_true(deep_col.get_luminance() < shallow_col.get_luminance(), "deeper seabed darkens monotonically")

	var at_shore := bp.evaluate_color(0.5, 0.0, Vector2.ZERO)
	var high_land := bp.evaluate_color(0.5, 5.0, Vector2.ZERO)
	var mid_shore := bp.evaluate_color(0.5, 1.0, Vector2.ZERO)
	assert_near(at_shore.r, bp.shore_color.r, 1e-4, "at sea_level uses shore_color")
	assert_true(
		absf(mid_shore.r - bp.shore_color.r) > 0.01 and absf(mid_shore.r - high_land.r) > 0.01,
		"mid-shore blends smoothly between shore and land"
	)

	# Non-finite sea_level disables water coloring
	bp.sea_level = NAN
	var no_water_col := bp.evaluate_color(0.5, -5.0, Vector2.ZERO)
	assert_near(no_water_col.r, high_land.r, 1e-4, "non-finite sea_level disables water coloring")
	bp.sea_level = 0.0

	# 5. Sync vs Async parity with HexBiomeProfile attached
	var make_terrain := func(async_on: bool) -> HexTerrain:
		var t := HexTerrain.new()
		t.preview_in_editor = false
		t.async_streaming = async_on
		t.noise = _make_noise(5150, 0.015)
		t.biome_profile = bp
		t.lod_distances = PackedFloat32Array([70.0, 150.0])
		t.max_chunk_builds_per_frame = 100 if not async_on else 4
		scene_root.add_child(t)
		return t

	var t_async: HexTerrain = make_terrain.call(true)
	assert_true(await wait_until(func(): return t_async.is_stream_settled(), 20.0), "biome async settled")

	var t_sync: HexTerrain = make_terrain.call(false)
	t_sync.reconcile_now()
	await wait_frames(1)

	var keys := t_async.get_active_chunk_keys()
	keys.sort()
	var sync_keys := t_sync.get_active_chunk_keys()
	sync_keys.sort()
	assert_eq(keys, sync_keys, "biome sync and async active chunk keys match")

	for k in keys:
		var ma: ArrayMesh = t_async.get_chunk_node(k).get_node("Mesh").mesh
		var ms: ArrayMesh = t_sync.get_chunk_node(k).get_node("Mesh").mesh
		var aa := ma.surface_get_arrays(0)
		var as_ := ms.surface_get_arrays(0)
		var va: PackedVector3Array = aa[Mesh.ARRAY_VERTEX]
		var vs: PackedVector3Array = as_[Mesh.ARRAY_VERTEX]
		var ca: PackedColorArray = aa[Mesh.ARRAY_COLOR]
		var cs: PackedColorArray = as_[Mesh.ARRAY_COLOR]
		assert_eq(va.size(), vs.size(), "biome vertex count parity at %s" % k)
		for idx in range(0, va.size(), maxi(1, va.size() / 24)):
			assert_near(va[idx].y, vs[idx].y, 1e-4, "biome vertex y parity at %s" % k)
			assert_near(ca[idx].r, cs[idx].r, 1e-3, "biome vertex color r parity at %s" % k)
			assert_near(ca[idx].g, cs[idx].g, 1e-3, "biome vertex color g parity at %s" % k)
			assert_near(ca[idx].b, cs[idx].b, 1e-3, "biome vertex color b parity at %s" % k)


func test_multilayer_foliage_filters_impostors_and_async_parity() -> void:
	var bp := HexBiomeProfile.new()
	bp.frontier_origin = Vector2.ZERO
	bp.frontier_start_radius = 35.0
	bp.frontier_end_radius = 65.0
	bp.frontier_bias_strength = 0.0 # density fade only, keep natural hills for slope tests

	# Layer 0: upright trees with height/slope filter, frontier fade, and coarse LOD 1 impostor
	var layer_trees := HexFoliageLayer.new()
	var layer_changed := [0]
	layer_trees.changed.connect(func(): layer_changed[0] += 1)
	layer_trees.mesh = BoxMesh.new()
	layer_trees.impostor_mesh = PrismMesh.new()
	layer_trees.max_lod = 1
	layer_trees.impostor_samples_per_cell = 2
	layer_trees.impostor_density_scale = 1.0
	layer_trees.impostor_cast_shadow = false
	layer_trees.cast_shadow = true
	layer_trees.density = 0.85
	layer_trees.min_height = -2.0
	layer_trees.max_height = 12.0
	layer_trees.max_slope_deg = 35.0
	layer_trees.align_to_normal = false
	layer_trees.respect_frontier_fade = true
	layer_trees.seed_offset = 17
	assert_gt(float(layer_changed[0]), 0.0, "HexFoliageLayer emits changed")

	# Layer 1: ground rocks aligned to normal, independent radial fade, deterministic hash fallback (no noise!)
	var layer_rocks := HexFoliageLayer.new()
	layer_rocks.mesh = SphereMesh.new()
	layer_rocks.noise = null
	layer_rocks.density = 0.75
	layer_rocks.align_to_normal = true
	layer_rocks.respect_frontier_fade = false
	layer_rocks.radial_fade_origin = Vector2.ZERO
	layer_rocks.radial_fade_start_radius = 15.0
	layer_rocks.radial_fade_end_radius = 30.0
	layer_rocks.seed_offset = 73

	var build_t := func(async_on: bool) -> HexTerrain:
		var t := HexTerrain.new()
		t.preview_in_editor = false
		t.async_streaming = async_on
		t.noise = _make_noise(303, 0.025)
		t.levels = 12
		t.step_height = 3.0
		t.lod_distances = PackedFloat32Array([70.0, 150.0])
		t.lod_y_sink = 0.5 # exaggerated sink to prove impostor vertical compensation
		t.max_chunk_builds_per_frame = 100 if not async_on else 4
		t.biome_profile = bp
		t.foliage_layers = [layer_trees, layer_rocks]

		var skip := HexTreeSkipZone3D.new()
		skip.radius = 12.0
		skip.position = Vector3(12.0, 0.0, 0.0)
		t.add_child(skip)

		var flat := HexFlattenZone3D.new()
		flat.radius = 10.0
		flat.falloff = 4.0
		flat.height = 4.0
		flat.position = Vector3(-16.0, 0.0, 8.0)
		t.add_child(flat)

		scene_root.add_child(t)
		return t

	var t_async: HexTerrain = build_t.call(true)
	assert_true(await wait_until(func(): return t_async.is_stream_settled(), 20.0), "foliage async settled")

	var t_sync: HexTerrain = build_t.call(false)
	t_sync.reconcile_now()
	await wait_frames(1)

	# Verify LOD 0 layer filters, subset query API, byte accounting, and sync-vs-async parity
	var total_trees_l0 := 0
	var total_rocks_l0 := 0
	var saw_tilted_rock := false
	var saw_impostor_l1 := false

	var snap_async: Dictionary = t_async._current_snapshot()
	var bake_worker := load("res://addons/terrain_hex/hex_bake_worker.gd")

	for k in t_sync.get_active_chunk_keys():
		var ch_s := t_sync.get_chunk_node(k) as HexTerrainChunk
		var ch_a := t_async.get_chunk_node(k) as HexTerrainChunk
		assert_ne(ch_a, null, "async chunk present for %s" % k)
		var origin := t_sync.axial_to_world(k.x, k.y)

		var full_q := t_sync.foliage_transforms_for_chunk(ch_s.center, k.z)
		var sub_q := t_sync.foliage_transforms_for_chunk(ch_s.center, k.z, PackedInt32Array([0]))
		if full_q.has(0):
			assert_eq(sub_q.get(0, []).size(), full_q[0].size(), "subset layer_indices query matches full query")
		var baked_q: Dictionary = bake_worker.bake_chunk(snap_async, ch_a.center, k.z)["foliage_transforms"]

		for layer_idx in [0, 1]:
			var ns := ch_s.get_node_or_null("FoliageLayer_%d" % layer_idx) as MultiMeshInstance3D
			var na := ch_a.get_node_or_null("FoliageLayer_%d" % layer_idx) as MultiMeshInstance3D
			var cnt_s := ns.multimesh.instance_count if (ns != null and ns.multimesh != null) else 0
			var cnt_a := na.multimesh.instance_count if (na != null and na.multimesh != null) else 0
			var xforms_s: Array = full_q.get(layer_idx, [])
			var xforms_a: Array = baked_q.get(layer_idx, [])
			assert_eq(cnt_s, xforms_s.size(), "sync MultiMesh count matches query for layer %d at %s" % [layer_idx, k])
			assert_eq(cnt_a, cnt_s, "foliage layer %d count parity at %s" % [layer_idx, k])
			assert_eq(xforms_a.size(), xforms_s.size(), "worker transform array parity for layer %d at %s" % [layer_idx, k])
			for i in mini(xforms_s.size(), xforms_a.size()):
				var xs: Transform3D = xforms_s[i]
				var xa: Transform3D = xforms_a[i]
				assert_near(xs.origin.distance_to(xa.origin), 0.0, 1e-4, "sync/async foliage origin parity")
				assert_near(xs.basis.y.distance_to(xa.basis.y), 0.0, 1e-4, "sync/async foliage basis parity")

			if k.z == 0 and layer_idx == 0 and cnt_s > 0:
				total_trees_l0 += cnt_s
				assert_eq(ns.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "LOD 0 layer casts shadow")
				for xf: Transform3D in xforms_s:
					var wx := origin.x + xf.origin.x
					var wz := origin.y + xf.origin.z
					assert_true(xf.origin.y >= layer_trees.min_height - 1e-4 and xf.origin.y <= layer_trees.max_height + 1e-4, "height bounds respected")
					assert_true(Vector2(wx, wz).length() <= bp.frontier_end_radius + 1e-3, "frontier fade respected")
					assert_false(t_sync.is_tree_skipped(Vector2(wx, wz)), "skip zone respected")
					assert_near(xf.basis.y.normalized().dot(Vector3.UP), 1.0, 1e-4, "upright layer remains upright")
					var nrm := t_sync.surface_normal(wx, wz)
					assert_true(rad_to_deg(acos(clampf(nrm.y, -1.0, 1.0))) <= layer_trees.max_slope_deg + 0.1, "max_slope_deg respected")
			elif k.z == 0 and layer_idx == 1 and cnt_s > 0:
				total_rocks_l0 += cnt_s
				for xf: Transform3D in xforms_s:
					var wx := origin.x + xf.origin.x
					var wz := origin.y + xf.origin.z
					assert_true(Vector2(wx, wz).length() <= layer_rocks.radial_fade_end_radius + 1e-3, "per-layer radial fade respected")
					if xf.basis.y.normalized().dot(Vector3.UP) < 0.999:
						saw_tilted_rock = true
			elif k.z == 1 and layer_idx == 0 and cnt_s > 0:
				saw_impostor_l1 = true
				assert_eq(ns.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "coarse impostor disables shadow casting")
				for xf: Transform3D in xforms_s:
					var wx := origin.x + xf.origin.x
					var wz := origin.y + xf.origin.z
					var world_y := ch_s.position.y + xf.origin.y
					assert_near(world_y, t_sync.surface_height(wx, wz), 1e-3, "coarse impostor compensates for lod_y_sink")
					assert_near(xf.basis.y.normalized().dot(Vector3.UP), 1.0, 1e-4, "coarse impostor remains upright")

	assert_gt(float(total_trees_l0), 0.0, "LOD 0 trees spawned")
	assert_gt(float(total_rocks_l0), 0.0, "LOD 0 rocks spawned with hash fallback")
	assert_true(saw_tilted_rock, "align_to_normal tilted rocks on sloped hexes")
	assert_true(saw_impostor_l1, "coarse LOD 1 impostors spawned")

	# Verify byte_size includes foliage bytes
	var any_chunk_with_foliage: HexTerrainChunk = null
	for k in t_sync.get_active_chunk_keys():
		if k.z == 0:
			var ch := t_sync.get_chunk_node(k) as HexTerrainChunk
			if ch.get_node_or_null("FoliageLayer_0") != null:
				any_chunk_with_foliage = ch
				break
	assert_ne(any_chunk_with_foliage, null, "found chunk with foliage layer")
	if any_chunk_with_foliage != null:
		var bytes_with := any_chunk_with_foliage.byte_size
		t_sync.foliage_layers = []
		await wait_frames(1)
		assert_lt(float(any_chunk_with_foliage.byte_size), float(bytes_with), "chunk byte_size accounts for foliage instances")
		assert_eq(any_chunk_with_foliage.get_node_or_null("FoliageLayer_0"), null, "unused foliage nodes cleaned up")


func test_coarse_lod_shader_and_immediate_unsettled_on_move() -> void:
	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var t := HexTerrain.new()
	t.preview_in_editor = false
	t.async_streaming = false
	t.viewer = viewer
	t.lod_distances = PackedFloat32Array([70.0, 160.0])
	t.max_chunk_builds_per_frame = 10000
	scene_root.add_child(t)
	t.reconcile_now()
	await wait_frames(1)

	assert_true(t.is_stream_settled(), "terrain settled after reconcile")

	var checked_l0 := false
	var checked_l1 := false
	for k in t.get_active_chunk_keys():
		var ch := t.get_chunk_node(k) as HexTerrainChunk
		var mi := ch.get_node("Mesh") as MeshInstance3D
		if k.z == 0:
			checked_l0 = true
			assert_true(mi.material_override is StandardMaterial3D, "LOD 0 uses StandardMaterial3D")
			assert_eq(mi.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "LOD 0 casts shadows")
		elif k.z == 1:
			checked_l1 = true
			assert_true(mi.material_override is ShaderMaterial, "LOD 1 untextured uses ShaderMaterial")
			assert_eq(mi.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "LOD 1 disables shadows")
			var sm := mi.material_override as ShaderMaterial
			assert_near(float(sm.get_shader_parameter("inner_clip_radius")), 70.0, 1e-3, "settled LOD 1 inner_clip_radius matches LOD 0 distance")
	assert_true(checked_l0 and checked_l1, "verified both LOD 0 and LOD 1 chunks")

	# Moving viewer immediately reports unsettled even before next reconcile/process tick
	viewer.position = Vector3(25.0, 0.0, 0.0)
	assert_false(t.is_stream_settled(), "is_stream_settled immediately reports false when viewer moves")

	# Textured mode falls back to StandardMaterial3D on coarse LODs
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color.WHITE)
	t.ground_texture = ImageTexture.create_from_image(img)
	for k in t.get_active_chunk_keys():
		if k.z == 1:
			var mi := t.get_chunk_node(k).get_node("Mesh") as MeshInstance3D
			assert_true(mi.material_override is StandardMaterial3D, "textured coarse LOD uses StandardMaterial3D")
			break


func test_obb_zones_multi_zone_blending_clamping_foliage_optout_and_grading_road() -> void:
	var t := HexTerrain.new()
	t.preview_in_editor = false
	t.async_streaming = false
	t.lod_distances = PackedFloat32Array()
	t.load_radius = 90.0
	t.unload_radius = 150.0
	t.max_chunk_builds_per_frame = 10000
	t.noise = _make_noise(42, 0.02)
	t.tree_mesh = BoxMesh.new()
	var tn := _make_noise(77, 0.05)
	t.tree_noise = tn
	t.tree_density = 1.0
	scene_root.add_child(t)

	# 1. Oriented rectangular flatten zone (yaw = 45 deg) + clear_foliage = false
	var obb := HexFlattenZone3D.new()
	obb.shape = HexZone3D.Shape.RECT
	obb.extents = Vector2(16.0, 4.0)
	obb.yaw_degrees = 45.0
	obb.falloff = 4.0
	obb.height = 6.0
	obb.snap_to_level = false
	obb.clear_foliage = false
	obb.position = Vector3(0.0, 0.0, 0.0)
	t.add_child(obb)

	# Point along rotated +X axis (cos 45, -sin 45) * 12 should be inside core (weight == 1.0)
	var diag_in := Vector2(12.0 * cos(PI * 0.25), -12.0 * sin(PI * 0.25))
	assert_near(obb.weight_at(diag_in), 1.0, 1e-5, "rotated OBB includes point along rotated long axis")
	# Point along unrotated +X at distance 12 should be outside core (dist > 4)
	assert_lt(obb.weight_at(Vector2(12.0, 0.0)), 1.0, "rotated OBB excludes point outside rotated narrow width")
	assert_true(obb.world_aabb_xz(0.0).has_point(diag_in), "OBB tight AABB encloses rotated point")

	# 2. Inverted height bounds warning + graceful narrow-bound snapping
	var clamp_zone := HexFlattenZone3D.new()
	clamp_zone.height = 10.0
	clamp_zone.min_height = 7.0
	clamp_zone.max_height = 5.0 # inverted
	clamp_zone.snap_to_level = true
	t.add_child(clamp_zone)
	assert_gt(float(clamp_zone._get_configuration_warnings().size()), 0.0, "inverted bounds emit config warning")
	# Between 5.0 and 7.0 with step_height = 4.0, no multiple of 4.0 exists -> must stay clamped in [5, 7]
	var resolved := clamp_zone.resolve_target_height(10.0, 4.0)
	assert_true(resolved >= 5.0 - 1e-4 and resolved <= 7.0 + 1e-4, "narrow bounds clamp gracefully (%s)" % resolved)
	t.remove_child(clamp_zone)
	clamp_zone.free()

	# 3. Smooth multi-zone blending between two overlapping circular pads
	var pad_a := HexFlattenZone3D.new()
	pad_a.radius = 12.0
	pad_a.falloff = 12.0
	pad_a.height = 0.0
	pad_a.snap_to_level = false
	pad_a.position = Vector3(30.0, 0.0, 0.0)
	t.add_child(pad_a)

	var pad_b := HexFlattenZone3D.new()
	pad_b.radius = 12.0
	pad_b.falloff = 12.0
	pad_b.height = 10.0
	pad_b.snap_to_level = false
	pad_b.position = Vector3(48.0, 0.0, 0.0)
	t.add_child(pad_b)

	# 4. Grading-only road with height clamping
	var road := HexRoadPath3D.new()
	var curve := Curve3D.new()
	curve.add_point(Vector3(-50.0, 0.0, -30.0))
	curve.add_point(Vector3(50.0, 0.0, -30.0))
	road.curve = curve
	road.road_width = 8.0
	road.falloff = 6.0
	road.min_height = -1.0
	road.max_height = 1.0
	road.generate_mesh = true
	t.add_child(road)

	t.reconcile_now()
	await wait_frames(2)

	# Check OBB clear_foliage = false allows trees inside flattened OBB
	var trees_in_obb := 0
	for k in t.get_active_chunk_keys():
		var origin := t.axial_to_world(k.x, k.y)
		for xf in t.tree_transforms_for_chunk(Vector2i(k.x, k.y)):
			var wp := Vector2(origin.x + xf.origin.x, origin.y + xf.origin.z)
			if obb.weight_at(wp) >= 0.99:
				trees_in_obb += 1
	assert_gt(float(trees_in_obb), 0.0, "clear_foliage=false permits trees inside flatten zone")

	# Check smooth multi-zone blend midpoint is smoothly between 0 and 10 (near 5.0)
	var mid_h := t.surface_height(39.0, 0.0)
	assert_near(mid_h, 5.0, 1.0, "overlapping flatten zones blend smoothly around midpoint (%s)" % mid_h)

	# Check road clamping + grading-only toggle
	for x_off in range(-45, 46, 15):
		var rh := road.target_height_at(Vector2(float(x_off), -30.0))
		assert_true(rh >= -1.001 and rh <= 1.001, "road height clamped to [-1, 1] (got %s)" % rh)
	assert_ne(road.get_node_or_null("RoadMesh"), null, "RoadMesh created when generate_mesh=true")
	road.generate_mesh = false
	await wait_frames(1)
	assert_eq(road.get_node_or_null("RoadMesh"), null, "RoadMesh immediately cleaned up when generate_mesh=false")
	assert_near(road.weight_at(Vector2(0.0, -30.0)), 1.0, 1e-5, "grading-only road still flattens terrain")

	# Reactive tree_noise change check
	var prev_trees := t.tree_transforms_for_chunk(Vector2i.ZERO)
	tn.seed = 9999
	var next_trees := t.tree_transforms_for_chunk(Vector2i.ZERO)
	assert_ne(prev_trees, next_trees, "changing tree_noise updates tree placement")


func test_skirt_excluded_from_collision_and_cache_bytes_invariant() -> void:
	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var t := HexTerrain.new()
	t.preview_in_editor = false
	t.async_streaming = false
	t.viewer = viewer
	t.lod_distances = PackedFloat32Array([70.0, 150.0])
	t.skirt_depth = 10.0
	t.cache_budget_mb = 64
	t.max_chunk_builds_per_frame = 10000
	t.noise = _make_noise(123, 0.01)
	scene_root.add_child(t)
	t.reconcile_now()
	await wait_frames(1)

	# 1. Verify skirts excluded from LOD 0 collision, surviving collision toggles
	var l0_key := Vector3i.ZERO
	var found_l0 := false
	for k in t.get_active_chunk_keys():
		if k.z == 0:
			l0_key = k
			found_l0 = true
			break
	assert_true(found_l0, "LOD 0 chunk resident")
	var ch := t.get_chunk_node(l0_key) as HexTerrainChunk
	var total_mesh_verts: int = ch.get_node("Mesh").mesh.surface_get_array_len(0)
	var col_faces_before: int = ch.get_node("Body/Collision").shape.get_faces().size()
	assert_eq(col_faces_before, ch.playable_vert_count, "collision uses playable_vert_count")
	assert_lt(float(col_faces_before), float(total_mesh_verts), "collision excludes border skirt vertices")

	t.generate_collision = false
	assert_eq(ch.get_node_or_null("Body"), null, "collision removed when disabled")
	t.generate_collision = true
	var col_faces_after: int = ch.get_node("Body/Collision").shape.get_faces().size()
	assert_eq(col_faces_after, col_faces_before, "skirt exclusion survives collision toggle")

	# 2. Park chunks into LRU cache and verify _cache_bytes stays exact across collision toggles
	viewer.position = Vector3(1000.0, 0.0, 1000.0)
	t.reconcile_now()
	assert_gt(float(t.parked_chunk_count()), 0.0, "chunks parked in LRU cache")

	var sum_parked := func() -> int:
		var total := 0
		for pk in t._cache.values():
			total += pk.byte_size
		return total

	var bytes_on: int = t._cache_bytes
	assert_eq(bytes_on, sum_parked.call(), "cache_bytes matches sum of parked chunk byte_size")

	t.generate_collision = false
	var bytes_off: int = t._cache_bytes
	assert_eq(bytes_off, sum_parked.call(), "cache_bytes stays exact after disabling collision")
	assert_lt(float(bytes_off), float(bytes_on), "cache_bytes decreases when parked collision removed")

	t.generate_collision = true
	var bytes_restored: int = t._cache_bytes
	assert_eq(bytes_restored, sum_parked.call(), "cache_bytes stays exact after re-enabling collision")
	assert_eq(bytes_restored, bytes_on, "cache_bytes restores cleanly when collision re-enabled")
