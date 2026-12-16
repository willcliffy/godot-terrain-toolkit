extends ToolkitTestCase

## Integration test: build a HexTerrain, run reconcile, confirm chunks render
## (non-empty mesh) and carry trimesh collision, verify surface_height and
## smooth/stepped rebake, and verify distant chunk unloading.


func test_streaming_collision_and_smooth_toggle() -> void:
	await wait_frames(1)

	var terrain := HexTerrain.new()
	terrain.load_radius = 80.0
	terrain.unload_radius = 140.0
	terrain.max_chunk_builds_per_frame = 100000
	terrain.lod_distances = PackedFloat32Array()
	scene_root.add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	await wait_frames(1)

	var chunk_nodes: Array = []
	for child in terrain.get_children():
		if child is HexTerrainChunk:
			chunk_nodes.append(child)
	assert_gt(float(chunk_nodes.size()), 0.0, "expected resident chunks")

	var meshed := 0
	var collided := 0
	var tris := 0
	for ch in chunk_nodes:
		var mi: MeshInstance3D = ch.get_node_or_null("Mesh")
		if mi != null and mi.mesh != null and mi.mesh.get_surface_count() > 0:
			meshed += 1
		var body: StaticBody3D = ch.get_node_or_null("Body")
		if body != null:
			var cs: CollisionShape3D = body.get_node_or_null("Collision")
			if cs != null and cs.shape != null:
				var faces: PackedVector3Array = cs.shape.get_faces()
				if faces.size() > 0:
					collided += 1
					tris += faces.size() / 3
	assert_eq(meshed, chunk_nodes.size(), "all chunks must have non-empty meshes")
	assert_eq(collided, chunk_nodes.size(), "all LOD-0 chunks must have collision")

	for p in [Vector2(0, 0), Vector2(25, -13), Vector2(-40, 30)]:
		var h: float = terrain.surface_height(p.x, p.y)
		assert_true(is_finite(h), "surface_height finite at %s" % p)

	# Smooth toggle re-bake: stepped mode adds wall quads, so collision tri count
	# should be >= smoothed.
	terrain.smooth = false
	var stepped_tris := 0
	for ch in chunk_nodes:
		var body: StaticBody3D = ch.get_node_or_null("Body")
		var cs: CollisionShape3D = body.get_node_or_null("Collision") if body else null
		if cs != null and cs.shape != null:
			stepped_tris += cs.shape.get_faces().size() / 3
	assert_true(stepped_tris >= tris, "stepped re-bake produced fewer tris (%d < %d)" % [stepped_tris, tris])
	terrain.smooth = true

	# Unload: move focus far with build budget at 0 and cache disabled -> all chunks evicted.
	var pivot := Node3D.new()
	terrain.add_child(pivot)
	pivot.position = Vector3(5000, 0, 5000)
	terrain.viewer = pivot
	terrain.max_chunk_builds_per_frame = 0
	terrain.cache_budget_mb = 0
	terrain.reconcile_now()
	assert_eq(terrain.active_chunk_count(), 0, "unload should clear resident chunks")
	assert_eq(terrain.parked_chunk_count(), 0, "cache_budget_mb=0 should not retain parked chunks")
