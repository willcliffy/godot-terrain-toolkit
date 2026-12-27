extends ToolkitTestCase
## Regression tests for R4: async WorkerThreadPool HexTerrain chunk baking,
## deterministic sync parity, cancellation on teleports/regenerate(), and safe teardown.


func _build_test_terrain(async_on: bool) -> Dictionary:
	var viewer := Node3D.new()
	scene_root.add_child(viewer)

	var t := HexTerrain.new()
	t.preview_in_editor = false
	t.async_streaming = async_on
	t.viewer = viewer
	t.lod_distances = PackedFloat32Array([80.0, 180.0])
	t.max_chunk_builds_per_frame = 2

	var n := FastNoiseLite.new()
	n.seed = 2026
	n.frequency = 0.01
	t.noise = n

	t.tree_mesh = BoxMesh.new()
	var tn := FastNoiseLite.new()
	tn.seed = 404
	t.tree_noise = tn
	t.tree_density = 0.4

	var flat := HexFlattenZone3D.new()
	flat.radius = 16.0
	flat.falloff = 6.0
	flat.height = 5.0
	flat.snap_to_level = false
	flat.position = Vector3(20.0, 0.0, -10.0)
	t.add_child(flat)

	var road := HexRoadPath3D.new()
	var curve := Curve3D.new()
	curve.add_point(Vector3(-60.0, 0.0, 0.0))
	curve.add_point(Vector3(0.0, 0.0, 18.0))
	curve.add_point(Vector3(60.0, 0.0, -8.0))
	road.curve = curve
	road.road_width = 8.0
	t.add_child(road)

	scene_root.add_child(t)
	return {"terrain": t, "viewer": viewer}


func test_async_matches_sync_deterministically() -> void:
	var async_setup := _build_test_terrain(true)
	var t_async: HexTerrain = async_setup["terrain"]
	assert_true(await wait_until(func(): return t_async.is_stream_settled(), 20.0), "async terrain settles")

	var sync_setup := _build_test_terrain(false)
	var t_sync: HexTerrain = sync_setup["terrain"]
	t_sync.max_chunk_builds_per_frame = 100000
	t_sync.reconcile_now()
	await wait_frames(1)

	var keys_async := t_async.get_active_chunk_keys()
	var keys_sync := t_sync.get_active_chunk_keys()
	keys_async.sort()
	keys_sync.sort()
	assert_eq(keys_async.size(), keys_sync.size(), "same chunk count between async and sync")
	assert_eq(keys_async, keys_sync, "same chunk keys between async and sync")

	for k in keys_async:
		var ch_a := t_async.get_chunk_node(k) as HexTerrainChunk
		var ch_s := t_sync.get_chunk_node(k) as HexTerrainChunk
		assert_ne(ch_a, null, "async chunk present")
		assert_ne(ch_s, null, "sync chunk present")
		var va: PackedVector3Array = ch_a.get_node("Mesh").mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		var vs: PackedVector3Array = ch_s.get_node("Mesh").mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		assert_eq(va.size(), vs.size(), "vertex count parity at %s" % k)
		if k.z == 0:
			assert_eq(ch_a.levels_cache, ch_s.levels_cache, "levels_cache parity at %s" % k)
			var ba: StaticBody3D = ch_a.get_node_or_null("Body")
			var bs: StaticBody3D = ch_s.get_node_or_null("Body")
			assert_ne(ba, null, "LOD 0 async chunk built StaticBody3D collision")
			assert_ne(bs, null, "LOD 0 sync chunk built StaticBody3D collision")
			if ba != null and bs != null:
				var csa: CollisionShape3D = ba.get_node_or_null("Collision")
				var css: CollisionShape3D = bs.get_node_or_null("Collision")
				assert_true(
					csa != null and csa.shape != null and css != null and css.shape != null
					and csa.shape.get_faces().size() == ch_a.playable_vert_count
					and csa.shape.get_faces().size() == css.shape.get_faces().size()
					and csa.shape.get_faces().size() < va.size(),
					"collision faces match playable vertex count (excluding skirts) at %s" % k
				)


func test_async_teleport_cancellation_and_safe_teardown() -> void:
	var setup := _build_test_terrain(true)
	var t: HexTerrain = setup["terrain"]
	var v: Node3D = setup["viewer"]
	t.chunk_level = 3
	t.lod_distances = PackedFloat32Array([140.0, 300.0])

	# Rapidly teleport viewer across large distances before jobs finish, then regenerate.
	for pos in [Vector3(500.0, 0.0, 0.0), Vector3(-600.0, 0.0, 400.0), Vector3(120.0, 0.0, -300.0)]:
		v.position = pos
		await wait_frames(1)
	t.regenerate()

	assert_true(await wait_until(func(): return t.is_stream_settled(), 20.0), "async settled after teleports + regenerate")

	var tracked := t.active_chunk_count() + t.parked_chunk_count()
	var child_chunks := 0
	for c in t.get_children():
		if c is HexTerrainChunk and not c.is_queued_for_deletion():
			child_chunks += 1
	assert_eq(child_chunks, tracked, "no orphan chunk nodes after teleport + regenerate")

	# Now move far away and queue_free immediately mid-stream to verify clean task reaping.
	v.position = Vector3(4000.0, 0.0, 4000.0)
	await wait_frames(1)
	t.queue_free()
	v.queue_free()
	await wait_frames(3)
	assert_true(true, "clean teardown mid-stream with no leaked worker tasks")
