extends ToolkitTestCase
## Tests for spherical streaming on VoxelTerrain: shell culling, 3D ball, no collision
## bodies, alignment under a moving parent, stop/idle, and the covered radius.
##
## Every test uses a small planet (radius 1,500 m, voxel 4 m, 16-voxel chunks of 64 m,
## view_distance 3) so a run settles in seconds on the CPU meshing path.

const RADIUS := 1500.0
const AMPLITUDE := 40.0
const VOXEL := 4.0
const CHUNK_VOXELS := 16
const SIZE := 64.0  # chunk_world_size()
const VIEW := 3
const SETTLE_TIMEOUT_S := 30.0

class ScriptedNoise extends FastNoiseLite:
	pass

func _noise(scripted: bool) -> FastNoiseLite:
	var n: FastNoiseLite
	if scripted:
		n = ScriptedNoise.new()
	else:
		n = FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = 3
	n.seed = 7
	n.frequency = 0.004
	return n

func _settings(proven: bool = true, spherical: bool = true) -> VoxelTerrainSettings:
	var pd := VoxelPlanetDensity.new()
	pd.radius = RADIUS
	pd.surface_noise = _noise(not proven)
	pd.surface_amplitude = AMPLITUDE
	pd.falloff = 8.0
	var s := VoxelTerrainSettings.new()
	s.density = pd
	s.chunk_voxels = CHUNK_VOXELS
	s.voxel_size = VOXEL
	s.view_distance = VIEW
	s.collision_distance = 1
	s.streaming_shape = VoxelTerrainSettings.StreamingShape.SPHERICAL if spherical else VoxelTerrainSettings.StreamingShape.PLANAR
	return s

func _above_surface(dir: Vector3, height: float) -> Vector3:
	var pd := _settings().density as VoxelPlanetDensity
	return dir * (RADIUS + pd.surface_height(dir) + height)

func _viewer(pos: Vector3) -> Node3D:
	var v := Node3D.new()
	v.position = pos
	scene_root.add_child(v)
	return v

func _terrain(s: VoxelTerrainSettings, viewer: Node3D, collision: bool = false, parent: Node = null) -> VoxelTerrain:
	var t := VoxelTerrain.new()
	t.settings = s
	t.generate_collision = collision
	t.add_viewer(viewer)
	(parent if parent != null else scene_root).add_child(t)
	return t

func _cell_of(pos: Vector3) -> Vector3i:
	return Vector3i((pos / SIZE).floor())

func _cell_center(cell: Vector3i) -> Vector3:
	return (Vector3(cell) + Vector3.ONE * 0.5) * SIZE

func _complete(t: VoxelTerrain, key: Vector3i) -> bool:
	var c = t._chunks.get(key)
	return c != null and (c.has_mesh or c.empty)

func _settled(t: VoxelTerrain) -> bool:
	if t._mesh_keys.is_empty() or not t.is_idle():
		return false
	for key in t._mesh_keys:
		if not _complete(t, key):
			return false
	for key in t._collision_keys:
		var c = t._chunks.get(key)
		if c == null or not (c.has_collision or c.empty):
			return false
	return true

func _settle(t: VoxelTerrain, label: String) -> void:
	var ok: bool = await wait_until(func(): return _settled(t), SETTLE_TIMEOUT_S)
	assert_true(ok, "%s settled within %ss" % [label, SETTLE_TIMEOUT_S])

func _finish(t: VoxelTerrain) -> void:
	t.stop_streaming()
	await wait_until(func(): return t.is_idle(), SETTLE_TIMEOUT_S)

func _ball(cell: Vector3i, radius: int) -> Dictionary:
	var out := {}
	for dz in range(-radius, radius + 1):
		for dy in range(-radius, radius + 1):
			for dx in range(-radius, radius + 1):
				if dx * dx + dy * dy + dz * dz <= radius * radius:
					out[cell + Vector3i(dx, dy, dz)] = true
	return out

func _padded_aabb(key: Vector3i) -> AABB:
	var pad := Vector3.ONE * VOXEL
	return AABB(Vector3(key) * SIZE - pad, Vector3.ONE * SIZE + 2.0 * pad)

func _gap(p: Vector3, key: Vector3i) -> float:
	var o := Vector3(key) * SIZE
	var d := Vector3(
		maxf(maxf(o.x - p.x, p.x - (o.x + SIZE)), 0.0),
		maxf(maxf(o.y - p.y, p.y - (o.y + SIZE)), 0.0),
		maxf(maxf(o.z - p.z, p.z - (o.z + SIZE)), 0.0))
	return d.length()

func _same_keys(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for k in a:
		if not b.has(k):
			return false
	return true

func _expected_wanted(s: VoxelTerrainSettings, cell: Vector3i) -> Dictionary:
	var out := {}
	var ball := _ball(cell, s.view_distance)
	for key in ball:
		if s.density.may_contain_surface(_padded_aabb(key), s.iso_level):
			out[key] = true
	return out

func _expected_radius(t: VoxelTerrain, s: VoxelTerrainSettings, p: Vector3) -> float:
	var cap := s.view_distance * SIZE
	var best := cap
	var lo := _cell_of(p - Vector3.ONE * cap)
	var hi := _cell_of(p + Vector3.ONE * cap)
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				var key := Vector3i(x, y, z)
				var d := _gap(p, key)
				if d >= best:
					continue
				var incomplete: bool
				if t._mesh_keys.has(key):
					incomplete = not _complete(t, key)
				else:
					incomplete = s.density.may_contain_surface(_padded_aabb(key), s.iso_level)
				if incomplete:
					best = d
	return best

func test_no_false_culling() -> void:
	var proven_s := _settings(true)
	var unknown_s := _settings(false)
	assert_true((proven_s.density as VoxelPlanetDensity).has_proven_bounds(), "culled run has proven bounds")
	assert_true(not (unknown_s.density as VoxelPlanetDensity).has_proven_bounds(), "unculled run has unproven bounds")
	var viewer := _viewer(_above_surface(Vector3.UP, 10.0))
	var culled := _terrain(proven_s, viewer)
	var unculled := _terrain(unknown_s, viewer)
	await _settle(culled, "culled run")
	await _settle(unculled, "unculled run")

	var meshed := 0
	for key in unculled._chunks:
		var uc = unculled._chunks[key]
		if uc.mesh == null:
			continue
		meshed += 1
		if not assert_true(culled._mesh_keys.has(key), "key %s meshed geometry unculled but is not wanted when culled" % key):
			continue
		var cc = culled._chunks.get(key)
		assert_true(cc != null and cc.mesh != null, "culled run also meshed geometry at %s" % key)
	assert_true(meshed > 0, "unculled run meshed some geometry (got %d)" % meshed)
	assert_true(culled._mesh_keys.size() < unculled._mesh_keys.size(),
		"culling removed keys (%d culled vs %d unculled)" % [culled._mesh_keys.size(), unculled._mesh_keys.size()])
	print("  %d geometry chunks; wanted %d culled vs %d unculled" % [meshed, culled._mesh_keys.size(), unculled._mesh_keys.size()])
	await _finish(culled)
	await _finish(unculled)

func test_unknown_bounds_cull_nothing() -> void:
	var s := _settings(false)
	var viewer := _viewer(_above_surface(Vector3.UP, 10.0))
	var t := _terrain(s, viewer)
	var ok: bool = await wait_until(func(): return not t._mesh_keys.is_empty(), 10.0)
	assert_true(ok, "keys became wanted")
	var cell := t.world_to_chunk(t.to_local(viewer.global_position))
	var expected := _ball(cell, VIEW)
	assert_eq(expected.size(), 123, "ball of radius 3 has 123 cells")
	assert_true(_same_keys(t._mesh_keys, expected),
		"unknown bounds: wanted set is the full ball (%d wanted vs %d expected)" % [t._mesh_keys.size(), expected.size()])
	await _finish(t)

func test_ball_is_3d() -> void:
	var s := _settings(true)
	var viewer := _viewer(_above_surface(Vector3.DOWN, 0.0))
	var t := _terrain(s, viewer)
	var ok: bool = await wait_until(func(): return not t._mesh_keys.is_empty(), 10.0)
	assert_true(ok, "spherical keys became wanted")
	var cell := t.world_to_chunk(t.to_local(viewer.global_position))
	assert_true(cell.y < s.chunk_y_min, "viewer cell is far below the planar layers (cell.y = %d)" % cell.y)
	var below := 0
	var above := 0
	for key in t._mesh_keys:
		assert_true(key.y < s.chunk_y_min or key.y > s.chunk_y_max,
			"spherical key %s is outside the planar y layers" % key)
		assert_true(absi(key.y - cell.y) <= VIEW, "key %s within the ball vertically" % key)
		if key.y < cell.y:
			below += 1
		elif key.y > cell.y:
			above += 1
	assert_true(below > 0, "chunks wanted below the viewer (got %d)" % below)
	assert_true(_same_keys(t._mesh_keys, _expected_wanted(s, cell)), "wanted set equals ball minus proven-empty keys")
	print("  south pole cell %s: %d wanted (%d below, %d above)" % [cell, t._mesh_keys.size(), below, above])
	await _finish(t)

	var ps := _settings(true, false)
	ps.chunk_y_min = -1
	ps.chunk_y_max = 1
	var planar := _terrain(ps, viewer)
	ok = await wait_until(func(): return not planar._mesh_keys.is_empty(), 10.0)
	assert_true(ok, "planar keys became wanted")
	var layers := {}
	for key in planar._mesh_keys:
		layers[key.y] = true
		assert_true(key.y >= -1 and key.y <= 1, "planar key %s inside chunk_y_min..chunk_y_max" % key)
	assert_eq(layers.size(), 3, "planar mode has exactly the 3 configured layers")
	assert_eq(planar._mesh_keys.size(), 29 * 3, "planar disc of radius 3 over 3 layers")
	await _finish(planar)

func test_no_collision() -> void:
	var s := _settings(true)
	var viewer := _viewer(_above_surface(Vector3.UP, 10.0))
	var t := _terrain(s, viewer, false)
	await _settle(t, "no-collision run")
	var meshes := 0
	var bodies := 0
	var stack: Array[Node] = [t]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is StaticBody3D:
			bodies += 1
		if n is MeshInstance3D:
			meshes += 1
		stack.append_array(n.get_children())
	assert_true(meshes > 0, "run produced meshes (got %d)" % meshes)
	assert_eq(bodies, 0, "generate_collision = false produces no StaticBody3D descendants")
	assert_true(t._collision_keys.is_empty(), "no collision keys wanted")
	await _finish(t)

	var control := _terrain(_settings(true), viewer, true)
	await _settle(control, "collision control run")
	var control_bodies := 0
	for c in control.get_children():
		if c is StaticBody3D:
			control_bodies += 1
	assert_true(control_bodies > 0, "control run with collision has StaticBody3D children (got %d)" % control_bodies)
	await _finish(control)

func test_moving_parent() -> void:
	var s := _settings(false)
	var delta := Vector3(3000, -2000, 500)
	var surface_point := _above_surface(Vector3.UP, 10.0)
	var viewer := _viewer(surface_point + delta)
	var parent := Node3D.new()
	scene_root.add_child(parent)
	var t := _terrain(s, viewer, false, parent)
	var ok: bool = await wait_until(func(): return not t._mesh_keys.is_empty(), 10.0)
	assert_true(ok, "keys wanted before the move")
	var old_cell := t.world_to_chunk(t.to_local(viewer.global_position))
	assert_true(_same_keys(t._mesh_keys, _ball(old_cell, VIEW)), "wanted set centred on the pre-move cell")
	assert_true(not t.is_idle(), "work is in flight when the parent moves")

	parent.position = delta
	await _settle(t, "moved run")

	var new_cell := t.world_to_chunk(t.to_local(viewer.global_position))
	assert_true(new_cell != old_cell, "the viewer's local cell changed (%s -> %s)" % [old_cell, new_cell])
	assert_eq(new_cell, _cell_of(surface_point), "viewer's post-move local cell is the surface cell")
	assert_true(_same_keys(t._mesh_keys, _ball(new_cell, VIEW)), "wanted set centred on the post-move local cell")
	assert_true(not t._mesh_keys.has(old_cell), "pre-move cell is no longer wanted")

	var checked := 0
	for key in t._chunks:
		var c = t._chunks[key]
		if c.mesh == null:
			continue
		checked += 1
		var expected := parent.global_transform * t.chunk_origin(key)
		var actual: Vector3 = c.mesh.global_position
		assert_true((actual - expected).length() < 1e-3,
			"chunk %s mesh at %s, expected %s" % [key, actual, expected])
	assert_true(checked > 0, "some chunk meshes were checked (got %d)" % checked)
	print("  %d chunk meshes aligned under the moved parent" % checked)
	await _finish(t)

func test_stop_streaming_and_idle() -> void:
	var s := _settings(true)
	var viewer := _viewer(_above_surface(Vector3.UP, 10.0))
	var t := _terrain(s, viewer, true)
	var started: bool = await wait_until(func(): return not t._tasks.is_empty(), 10.0)
	assert_true(started, "jobs started")
	assert_true(not t.is_idle(), "work is in flight")

	t.stop_streaming()
	assert_true(t._job_queue.is_empty(), "job queue empty right after stop")
	assert_true(t._gpu_queue.is_empty(), "GPU queue empty right after stop")
	var known := {}
	for child in t.get_children():
		known[child.get_instance_id()] = true

	var deadline := Time.get_ticks_msec() + int(SETTLE_TIMEOUT_S * 1000.0)
	var frames := 0
	while not t.is_idle() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		frames += 1
		assert_true(t._job_queue.is_empty() and t._gpu_queue.is_empty(), "queues stay empty after stop")
		for child in t.get_children():
			if not known.has(child.get_instance_id()):
				assert_true(false, "new chunk node %s appeared after stop" % child.name)
				known[child.get_instance_id()] = true
	assert_true(t.is_idle(), "terrain became idle within %ss" % SETTLE_TIMEOUT_S)
	await wait_frames(3)
	for child in t.get_children():
		assert_true(known.has(child.get_instance_id()), "no new chunk node after idle: %s" % child.name)
	assert_true(t.is_idle(), "terrain stays idle")
	print("  idle after %d frames" % frames)

	assert_true(t.is_idle(), "idle when freed")
	assert_true(t._tasks.is_empty(), "no worker task outstanding when freed")
	assert_true(t._gpu == null or t._gpu.free_slot_count() > 0, "GPU mesher not busy when freed")
	var t0 := Time.get_ticks_usec()
	t.free()
	var free_ms := (Time.get_ticks_usec() - t0) / 1000.0
	assert_true(not is_instance_valid(t), "terrain freed")
	assert_true(free_ms < 5.0, "terrain.free() took %.2f ms (limit 5 ms)" % free_ms)
	print("  terrain.free(): %.2f ms" % free_ms)

func test_covered_radius() -> void:
	var s := _settings(true)
	var cap := VIEW * SIZE
	var pole_cell := _cell_of(_above_surface(Vector3.UP, 10.0))
	var center := _cell_center(pole_cell)
	var viewer := _viewer(center)
	var t := _terrain(s, viewer, false)

	var ok: bool = await wait_until(func(): return not t._mesh_keys.is_empty(), 10.0)
	assert_true(ok, "keys became wanted")
	var early := t.covered_radius(t.to_local(viewer.global_position))
	assert_true(early == 0.0 or early < SIZE, "(a) radius before any chunk completes is %s" % early)
	assert_true(not _complete(t, pole_cell), "(a) the viewer's own cell is not complete yet")

	await _settle(t, "centre run")
	var p := t.to_local(viewer.global_position)
	assert_eq(_cell_of(p), pole_cell, "viewer is in the intended cell")
	assert_true(_same_keys(t._mesh_keys, _expected_wanted(s, pole_cell)), "(b) wanted set equals ball minus proven-empty keys")
	var radius := t.covered_radius(p)
	assert_true(radius >= (VIEW - 1) * SIZE, "(b) radius %s >= %s" % [radius, (VIEW - 1) * SIZE])
	assert_true(radius <= cap, "(b) radius %s <= cap %s" % [radius, cap])
	var nearest_unwanted := cap
	var lo := _cell_of(p - Vector3.ONE * cap)
	var hi := _cell_of(p + Vector3.ONE * cap)
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				var key := Vector3i(x, y, z)
				if not t._mesh_keys.has(key) and s.density.may_contain_surface(_padded_aabb(key), s.iso_level):
					nearest_unwanted = minf(nearest_unwanted, _gap(p, key))
	assert_true(radius <= nearest_unwanted + 1e-3,
		"(b) radius %s <= distance %s to nearest unwanted unculled chunk" % [radius, nearest_unwanted])
	assert_near(radius, _expected_radius(t, s, p), 1e-3, "(b) radius matches the independent computation")
	print("  centre: radius %.3f (nearest unwanted unculled %.3f, cap %.1f)" % [radius, nearest_unwanted, cap])

	var old_keys: Dictionary = t._mesh_keys.duplicate()
	viewer.position += Vector3(SIZE, 0, 0)
	await wait_frames(1)
	var p2 := t.to_local(viewer.global_position)
	var nearest_new := INF
	for key in t._mesh_keys:
		if not old_keys.has(key):
			nearest_new = minf(nearest_new, _gap(p2, key))
	assert_true(nearest_new < INF, "(c) the move produced newly wanted chunks")
	var moved_radius := t.covered_radius(p2)
	assert_true(moved_radius <= nearest_new + 1e-3,
		"(c) radius %s <= distance %s to nearest newly wanted chunk" % [moved_radius, nearest_new])
	print("  moved: radius %.3f (nearest newly wanted %.3f)" % [moved_radius, nearest_new])

	t.stop_streaming()
	assert_eq(t.covered_radius(p2), 0.0, "(d) radius is 0 after stop_streaming")
	await _finish(t)

func test_covered_radius_corner() -> void:
	var s := _settings(true)
	var cap := VIEW * SIZE
	var pole_cell := _cell_of(_above_surface(Vector3.UP, 10.0))
	var corner := Vector3(pole_cell) * SIZE + Vector3.ONE * 0.01
	var viewer := _viewer(corner)
	var t := _terrain(s, viewer, false)
	await _settle(t, "corner run")
	var p := t.to_local(viewer.global_position)
	assert_eq(_cell_of(p), pole_cell, "viewer is in the intended cell")

	var nearest_outside := INF
	var nearest_key := Vector3i.ZERO
	var lo := _cell_of(p - Vector3.ONE * cap)
	var hi := _cell_of(p + Vector3.ONE * cap)
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				var key := Vector3i(x, y, z)
				var offset := key - pole_cell
				var outside_ball := offset.x * offset.x + offset.y * offset.y + offset.z * offset.z > VIEW * VIEW
				var d := _gap(p, key)
				if outside_ball and d < cap and not t._mesh_keys.has(key) \
						and s.density.may_contain_surface(_padded_aabb(key), s.iso_level) and d < nearest_outside:
					nearest_outside = d
					nearest_key = key
	assert_true(nearest_outside < cap, "a chunk outside the ball but inside the cap may hold surface (nearest %s)" % nearest_outside)
	var radius := t.covered_radius(p)
	assert_true(radius < cap, "(b2) radius %s stays below the cap %s" % [radius, cap])
	assert_true(radius <= nearest_outside + 1e-3,
		"(b2) radius %s <= distance %s to outside-ball chunk %s" % [radius, nearest_outside, nearest_key])
	assert_near(radius, _expected_radius(t, s, p), 1e-3, "(b2) radius matches the independent computation")
	print("  corner: radius %.3f, nearest outside-ball chunk %s at %.3f" % [radius, nearest_key, nearest_outside])
	await _finish(t)

func test_empty_chunks_count_as_covered() -> void:
	var s := _settings(true)
	var cap := VIEW * SIZE
	var center := _cell_center(_cell_of(_above_surface(Vector3.UP, 10.0)) + Vector3i(0, 2, 0))
	var viewer := _viewer(center)
	var t := _terrain(s, viewer, false)
	await _settle(t, "high run")
	var p := t.to_local(viewer.global_position)

	var empty_count := 0
	var geometry_count := 0
	var nearest_empty := INF
	for key in t._mesh_keys:
		var c = t._chunks[key]
		if c.empty:
			empty_count += 1
			nearest_empty = minf(nearest_empty, _gap(p, key))
		elif c.mesh != null:
			geometry_count += 1
	assert_true(empty_count > 0, "some wanted chunks completed empty (%d empty, %d with geometry)" % [empty_count, geometry_count])
	assert_true(empty_count > geometry_count, "most wanted chunks are empty (%d empty, %d with geometry)" % [empty_count, geometry_count])
	assert_true(nearest_empty < (VIEW - 1) * SIZE, "an empty chunk lies within (view_distance - 1) chunks (%s)" % nearest_empty)

	var radius := t.covered_radius(p)
	assert_true(radius > nearest_empty, "radius %s exceeds the nearest empty chunk %s" % [radius, nearest_empty])
	assert_true(radius >= (VIEW - 1) * SIZE, "radius %s >= %s" % [radius, (VIEW - 1) * SIZE])
	assert_true(radius <= cap, "radius %s <= cap %s" % [radius, cap])
	assert_near(radius, _expected_radius(t, s, p), 1e-3, "radius matches the independent computation")
	print("  high viewer: %d empty, %d geometry, radius %.3f (nearest empty %.3f, cap %.1f)" % [empty_count, geometry_count, radius, nearest_empty, cap])
	await _finish(t)
