extends ToolkitTestCase
## VoxelPlanet LOD tests: tier transitions, hysteresis, mid-mesh caching & tokens,
## overlap hiding, sequenced release, host multi-planet near-slot arbitration, and
## standalone (host == null) operation.

const PlanetTestHost := preload("planet_test_host.gd")
const DVec3 := VoxelPlanet.DVec3

const RADIUS := 1500.0
const AMPLITUDE := 40.0
const VOXEL := 4.0
const CHUNK_VOXELS := 16
const SIZE := 64.0  # chunk_world_size()
const VIEW := 3
const MID_GRID := 32
const CAP := VIEW * SIZE
const NEAR_ENTER := 10000.0
const NEAR_EXIT := 11000.0
const MID_ENTER := 30000.0
const MID_EXIT := 33000.0
const SETTLE_S := 30.0
const PLANET_SPACING := 400000.0
## A heavy mid grid so a build is still in flight on the next frame (token tests).
const HEAVY_GRID := 640
const HEAVY_OCTAVES := 8

## Calls update_lod for every planet each frame after all terrains' _process.
class LodDriver extends Node:
	var host: PlanetTestHost
	var planets: Array[VoxelPlanet] = []
	var on_frame := Callable()
	var frames := 0
	var update_usec: Dictionary = {}
	var max_bodies := 0
	var max_terrains := 0

	func _init() -> void:
		process_priority = 100

	func _process(_delta: float) -> void:
		for p in planets:
			if is_instance_valid(p):
				var t0 := Time.get_ticks_usec()
				p.update_lod(host.player_offset(p), host)
				update_usec[p] = Time.get_ticks_usec() - t0
		frames += 1
		max_bodies = maxi(max_bodies, host.find_children("*", "StaticBody3D", true, false).size())
		max_terrains = maxi(max_terrains, host.find_children("*", "VoxelTerrain", true, false).size())
		if on_frame.is_valid():
			on_frame.call()

## Moves the viewer along a great circle around planet 0 at a fixed height.
class FlightMover extends Node:
	var host: PlanetTestHost
	var viewer: Node3D
	var density: VoxelPlanetDensity
	var planet_world: DVec3
	var height := 50.0
	var speed_per_frame := 200.0
	var frame := 0
	var active := true

	func _init() -> void:
		process_priority = -10

	func _process(_delta: float) -> void:
		if not active:
			return
		frame += 1
		var theta := frame * speed_per_frame / (density.radius + height)
		var dir := Vector3(cos(theta), 0.0, sin(theta))
		var r := density.radius + density.surface_height(dir) + height
		var target := planet_world.add(VoxelPlanet.dvec3_from(dir * r))
		viewer.position = target.sub(host.origin).to_vector3()

# --- Fixtures ----------------------------------------------------------------

func _config(airless: bool, seed_value: int, grid: int = MID_GRID, octaves: int = 3) -> VoxelPlanetConfig:
	var c := VoxelPlanetConfig.new()
	c.seed = seed_value
	c.radius = RADIUS
	c.surface_noise_frequency = 0.004
	c.surface_noise_octaves = octaves
	c.surface_amplitude = AMPLITUDE
	c.detail_noise_frequency = 0.02
	c.detail_noise_octaves = 2
	c.detail_amplitude = 2.0
	c.falloff = 8.0
	c.has_atmosphere = not airless
	c.mid_grid = grid
	var s := VoxelTerrainSettings.new()
	s.chunk_voxels = CHUNK_VOXELS
	s.voxel_size = VOXEL
	s.view_distance = VIEW
	s.collision_distance = 1
	s.streaming_shape = VoxelTerrainSettings.StreamingShape.SPHERICAL
	c.terrain_settings = s
	return c

func _make_world(configs: Array) -> Dictionary:
	var host := PlanetTestHost.new()
	host.drive_lod = false  # the test world runs its own LodDriver (priority 100)
	scene_root.add_child(host)
	var viewer := Node3D.new()
	host.add_child(viewer)
	host.set_viewer(viewer)
	var planets: Array[VoxelPlanet] = []
	var worlds: Array[DVec3] = []
	for i in configs.size():
		var p := VoxelPlanet.new()
		p.config = configs[i]
		host.add_child(p)
		var world := DVec3.new(0.0, 0.0, i * PLANET_SPACING)
		host.register_planet(p, world)
		planets.append(p)
		worlds.append(world)
	var driver := LodDriver.new()
	driver.host = host
	driver.planets = planets
	scene_root.add_child(driver)
	host.teleport_viewer(DVec3.new(0.0, 0.0, -300000.0))
	return {"host": host, "viewer": viewer, "planets": planets, "worlds": worlds, "driver": driver}

func _go(w: Dictionary, idx: int, sd: float) -> void:
	var base: DVec3 = w.worlds[idx]
	(w.host as PlanetTestHost).teleport_viewer(base.add(DVec3.new(RADIUS + sd, 0.0, 0.0)))

func _go_surface(w: Dictionary, idx: int, dir: Vector3, height: float) -> void:
	var d := (w.planets[idx] as VoxelPlanet).config.make_density()
	var r := d.radius + d.surface_height(dir) + height
	var base: DVec3 = w.worlds[idx]
	(w.host as PlanetTestHost).teleport_viewer(base.add(VoxelPlanet.dvec3_from(dir.normalized() * r)))

func _player_local(w: Dictionary, p: VoxelPlanet) -> Vector3:
	var host: PlanetTestHost = w.host
	return p.world_to_planet().basis * host.player_offset(p).to_vector3()

func _terrain_settled(t: VoxelTerrain) -> bool:
	if t == null or t._mesh_keys.is_empty():
		return false
	for key in t._mesh_keys:
		var c = t._chunks.get(key)
		if c == null or not (c.has_mesh or c.empty):
			return false
	return true

func _aabb_dist(p: Vector3, key: Vector3i) -> float:
	var lo := Vector3(key) * SIZE
	var d := Vector3.ZERO
	for a in 3:
		d[a] = maxf(maxf(lo[a] - p[a], p[a] - (lo[a] + SIZE)), 0.0)
	return d.length()

func _nearest_unwanted_unculled(t: VoxelTerrain, p: Vector3) -> float:
	var lo := Vector3i(((p - Vector3.ONE * CAP) / SIZE).floor())
	var hi := Vector3i(((p + Vector3.ONE * CAP) / SIZE).floor())
	var best := INF
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				var key := Vector3i(x, y, z)
				if t._mesh_keys.has(key) or not t._may_contain_surface(key):
					continue
				best = minf(best, _aabb_dist(p, key))
	return best

func _wait_near_active(w: Dictionary, idx: int) -> bool:
	var p: VoxelPlanet = w.planets[idx]
	return await wait_until(func(): return p.current_tier() == &"near" and p.near_terrain() != null, SETTLE_S)

func _wait_settled(w: Dictionary, idx: int) -> bool:
	var p: VoxelPlanet = w.planets[idx]
	return await wait_until(func(): return p.current_tier() == &"near" and _terrain_settled(p.near_terrain()), SETTLE_S)

func _assert_no_bodies(w: Dictionary, what: String) -> void:
	var d: LodDriver = w.driver
	assert_eq(d.max_bodies, 0, "StaticBody3D nodes seen during %s" % what)
	assert_eq(tree.root.find_children("*", "StaticBody3D", true, false).size(), 0, "StaticBody3D in tree after %s" % what)

func _flag(st: Dictionary, msg: String) -> void:
	st.violations += 1
	if st.messages.size() < 5:
		st.messages.append(msg)

func _new_state() -> Dictionary:
	return {"violations": 0, "messages": [], "frames": 0}

func _report(st: Dictionary, what: String) -> void:
	assert_eq(st.violations, 0, "%s violated on %d frames: %s" % [what, st.violations, str(st.messages)])

# --- 0. Standalone operation (host == null) ------------------------------------------

func test_standalone_no_host() -> void:
	var planet := VoxelPlanet.new()
	planet.config = _config(false, 99)
	var viewer := Node3D.new()
	scene_root.add_child(planet)
	scene_root.add_child(viewer)
	planet.viewer = viewer

	# Far
	viewer.position = Vector3(RADIUS + 40000.0, 0.0, 0.0)
	planet.update_lod(viewer.position)  # host omitted (defaults to null)
	assert_eq(planet.current_tier(), &"far", "standalone starts in far")
	assert_false(planet.holds_near_slot(), "no near slot held in far")

	# Mid
	viewer.position = Vector3(RADIUS + 20000.0, 0.0, 0.0)
	for i in 120:
		planet.update_lod(viewer.position)
		await wait_frames(1)
		if planet.current_tier() == &"mid":
			break
	assert_eq(planet.current_tier(), &"mid", "standalone reaches mid without host")

	# Near (standalone grants itself the near slot)
	var d := planet.config.make_density()
	var surface_r := d.radius + d.surface_height(Vector3.RIGHT) + 40.0
	viewer.position = Vector3(surface_r, 0.0, 0.0)
	for i in 120:
		planet.update_lod(viewer.position)
		await wait_frames(1)
		if planet.current_tier() == &"near" and _terrain_settled(planet.near_terrain()):
			break
	assert_eq(planet.current_tier(), &"near", "standalone reaches near with host == null")
	assert_true(planet.holds_near_slot(), "standalone planet holds near slot")
	assert_true(planet.near_terrain() != null, "standalone near terrain active")

	# Release back to mid
	viewer.position = Vector3(RADIUS + 20000.0, 0.0, 0.0)
	for i in 240:
		planet.update_lod(viewer.position)
		await wait_frames(1)
		if not planet.holds_near_slot() and not planet.has_releasing_representation():
			break
	assert_eq(planet.current_tier(), &"mid", "standalone returns to mid")
	assert_false(planet.holds_near_slot(), "standalone slot released")
	assert_eq(planet.near_terrain(), null, "standalone near terrain freed")

# --- 1. Tier selection and hysteresis ------------------------------------------------

func _expect_tier_in(sd: float, current: StringName) -> StringName:
	var near_lim := NEAR_ENTER + (1000.0 if current == &"near" else 0.0)
	if sd < near_lim:
		return &"near"
	var mid_lim := MID_ENTER + (3000.0 if current == &"mid" or current == &"near" else 0.0)
	if sd < mid_lim:
		return &"mid"
	return &"far"

func _oscillate(w: Dictionary, p: VoxelPlanet, lo: float, hi: float, expected: StringName, count: int, st: Dictionary) -> void:
	var before: int = st.changes
	for i in count:
		_go(w, 0, lo if i % 2 == 0 else hi)
		await wait_frames(1)
		assert_eq(p.current_tier(), expected, "oscillation %s..%s at sd=%s" % [lo, hi, lo if i % 2 == 0 else hi])
	assert_eq(st.changes, before, "tier changed while oscillating within the hysteresis margin %s..%s" % [lo, hi])

func test_tier_selection_and_hysteresis() -> void:
	var w := _make_world([_config(true, 1)])
	var p: VoxelPlanet = w.planets[0]
	var st := {"changes": 0}
	p.tier_changed.connect(func(_t): st.changes += 1)

	_go(w, 0, 40000.0)
	await wait_frames(2)
	assert_eq(p.current_tier(), &"far", "deep space")
	assert_true(p.far_proxy().visible and not p.mid_mesh_instance().visible, "far proxy only in deep space")
	_go(w, 0, 32000.0)
	assert_true(await wait_until(func(): return p.has_mid_mesh(), SETTLE_S), "mid mesh built in the pre-build range")
	await wait_frames(2)
	assert_eq(p.current_tier(), &"far", "mid mesh ready but still outside the mid entry distance")

	var seen: Array[StringName] = [&"far"]
	var held: StringName = &"far"
	var sd := 32000.0
	while sd > 200.0:
		sd -= 500.0
		_go(w, 0, sd)
		await wait_frames(1)
		var want := _expect_tier_in(sd, held)
		if not assert_eq(p.current_tier(), want, "inward at sd=%s" % sd):
			break
		held = want
		if seen[-1] != held:
			seen.append(held)
	assert_eq(seen, [&"far", &"mid", &"near"] as Array[StringName], "tier order inward")

	seen = [&"near"]
	held = &"near"
	while sd < 40000.0:
		sd += 500.0
		_go(w, 0, sd)
		await wait_frames(1)
		var want := _expect_tier_in(sd, held)
		if not assert_eq(p.current_tier(), want, "outward at sd=%s" % sd):
			break
		held = want
		if seen[-1] != held:
			seen.append(held)
	assert_eq(seen, [&"near", &"mid", &"far"] as Array[StringName], "tier order outward")
	assert_eq(p.mid_builds_started, 1, "one mid build across the whole walk")

	await wait_until(func(): return not p.has_releasing_representation() and not p.holds_near_slot(), SETTLE_S)
	await _oscillate(w, p, 30100.0, 32900.0, &"far", 10, st)
	_go(w, 0, 29900.0)
	await wait_frames(1)
	assert_eq(p.current_tier(), &"mid", "entered mid at sd=29900")
	await _oscillate(w, p, 29900.0, 32900.0, &"mid", 10, st)
	_go(w, 0, 10100.0)
	await wait_frames(1)
	assert_eq(p.current_tier(), &"mid", "still mid at sd=10100")
	await _oscillate(w, p, 10100.0, 10900.0, &"mid", 10, st)
	_go(w, 0, 9900.0)
	await wait_frames(1)
	assert_eq(p.current_tier(), &"near", "entered near at sd=9900")
	await _oscillate(w, p, 9900.0, 10900.0, &"near", 10, st)
	_assert_no_bodies(w, "tier walk")

# --- 2. Mid mesh cached, tokens ---------------------------------------------------------

func test_mid_mesh_cached_and_token() -> void:
	var w := _make_world([_config(true, 2)])
	var p: VoxelPlanet = w.planets[0]
	_go(w, 0, 32000.0)
	assert_true(await wait_until(func(): return p.has_mid_mesh(), SETTLE_S), "first approach builds the mid mesh")
	assert_eq(p.mid_builds_started, 1, "one build started")
	assert_eq(p.mid_builds_applied, 1, "one build applied")
	var mesh := p.mid_mesh()
	_go(w, 0, 100000.0)
	await wait_frames(3)
	_go(w, 0, 25000.0)
	await wait_frames(3)
	assert_eq(p.current_tier(), &"mid", "re-entered mid range")
	_go(w, 0, 100000.0)
	await wait_frames(2)
	_go(w, 0, 20000.0)
	await wait_frames(3)
	assert_eq(p.mid_builds_started, 1, "leaving and re-entering did not rebuild")
	assert_true(p.mid_mesh() == mesh, "the same cached mesh object")

	await _stale_case("emit")
	await _stale_case("assign")
	await _stale_case("teleport")

func _stale_case(mode: String) -> void:
	var grid := HEAVY_GRID if mode == "teleport" else MID_GRID
	var octaves := HEAVY_OCTAVES if mode == "teleport" else 3
	var w := _make_world([_config(true, 20, grid, octaves)])
	var p: VoxelPlanet = w.planets[0]
	var driver: LodDriver = w.driver
	var st := {"fired": false, "violations": 0, "messages": [], "discarded_at_fire": 0, "applied_before_stale": 0}
	driver.on_frame = func():
		if not st.fired and p.is_mid_build_in_flight():
			st.fired = true
			match mode:
				"emit":
					p.auto_regenerate = true
					p.config.surface_amplitude = AMPLITUDE + 1.0
					p.config.emit_changed()
				"assign":
					p.config = _config(true, 21)
				"teleport":
					_go(w, 0, 100000.0)
		if st.fired and p.mid_builds_applied > p.mid_builds_discarded and mode != "teleport":
			_flag(st, "a build was applied before the stale one was discarded (applied %d, discarded %d)" % [p.mid_builds_applied, p.mid_builds_discarded])
	_go(w, 0, 32000.0)
	assert_true(await wait_until(func(): return st.fired, SETTLE_S), "%s: a build was in flight" % mode)
	if mode == "teleport":
		assert_true(await wait_until(func(): return not p.is_mid_build_in_flight(), 60.0), "teleport: old build finished")
		await wait_frames(3)
		var discarded := p.mid_builds_discarded
		var applied := p.mid_builds_applied
		assert_eq(discarded + applied, 1, "teleport: the single build ended exactly once")
		if discarded == 1:
			assert_true(not p.has_mid_mesh(), "teleport: stale result applied no mesh")
		print("      [info] teleport case: old build was %s" % ("discarded as stale" if discarded == 1 else "already finished (applied)"))
		assert_eq(p.mid_builds_started, 1, "teleport: no rebuild outside the pre-build range")
	else:
		assert_true(await wait_until(func(): return p.has_mid_mesh(), SETTLE_S), "%s: replacement build applied" % mode)
		assert_eq(p.mid_builds_discarded, 1, "%s: the stale build was discarded" % mode)
		assert_eq(p.mid_builds_started, 2, "%s: exactly one replacement build" % mode)
		assert_eq(p.mid_builds_applied, 1, "%s: only the replacement was applied" % mode)
	_report(st, "%s: stale result ordering" % mode)
	driver.on_frame = Callable()
	w.host.queue_free()
	driver.queue_free()
	await tree.process_frame

# --- 3. Far until mid ready -------------------------------------------------------------

func test_far_until_mid_ready() -> void:
	var w := _make_world([_config(true, 3, HEAVY_GRID, HEAVY_OCTAVES)])
	var p: VoxelPlanet = w.planets[0]
	_go(w, 0, 25000.0)
	await wait_frames(1)
	assert_true(p.is_mid_build_in_flight(), "build started on the first update")
	assert_eq(p.current_tier(), &"far", "far while the mid build is in flight")
	assert_true(p.far_proxy().visible, "far proxy visible while mid builds")
	assert_true(not p.mid_mesh_instance().visible, "mid mesh hidden while it builds")
	var frames_in_flight := 0
	while p.is_mid_build_in_flight() and frames_in_flight < 4000:
		await wait_frames(1)
		if p.is_mid_build_in_flight():
			frames_in_flight += 1
			if p.current_tier() != &"far" or not p.far_proxy().visible:
				assert_true(false, "left far while the build was still in flight")
				break
	assert_true(await wait_until(func(): return p.current_tier() == &"mid", SETTLE_S), "reaches mid once built")
	assert_true(p.has_mid_mesh() and p.mid_mesh_instance().visible and not p.far_proxy().visible, "mid shown, far hidden")
	assert_true(frames_in_flight >= 1, "observed at least one in-flight frame after the first")
	_assert_no_bodies(w, "far until mid")

# --- 4. Hidden radius never exceeds covered ----------------------------------------------

func _hidden_check(w: Dictionary, p: VoxelPlanet, st: Dictionary) -> Callable:
	return func():
		st.frames += 1
		var t := p.near_terrain()
		var hidden := p.hidden_radius()
		st.max_hidden = maxf(st.get("max_hidden", 0.0), hidden)
		if t == null:
			if hidden != 0.0:
				_flag(st, "frame %d: hidden %s with no terrain" % [st.frames, hidden])
			return
		var covered := t.covered_radius(_player_local(w, p))
		if hidden > covered + 1e-3:
			_flag(st, "frame %d: hidden %s > covered %s (tier %s)" % [st.frames, hidden, covered, p.current_tier()])

func test_hidden_radius_never_exceeds_covered() -> void:
	var w := _make_world([_config(true, 4)])
	var p: VoxelPlanet = w.planets[0]
	var driver: LodDriver = w.driver
	var st := _new_state()
	driver.on_frame = _hidden_check(w, p, st)

	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await _wait_near_active(w, 0), "(a) near tier reached")
	assert_true(await _wait_settled(w, 0), "(a) terrain settled")
	await wait_frames(2)
	assert_true(p.hidden_radius() > 0.0, "(a) hidden radius grew once terrain completed")
	_report(st, "(a) direct entry: hidden <= covered")
	var frames_a: int = st.frames
	assert_true(frames_a > 0, "(a) frames sampled")

	driver.on_frame = Callable()
	w.host.queue_free()
	driver.queue_free()
	await tree.process_frame
	w = _make_world([_config(true, 4)])
	p = w.planets[0]
	driver = w.driver
	st = _new_state()
	var jobs := {"count": 0, "hooked": null}
	var check := _hidden_check(w, p, st)
	driver.on_frame = func():
		var t := p.near_terrain()
		if t != null and jobs.hooked != t:
			jobs.hooked = t
			t.chunk_loaded.connect(func(_k, _g): jobs.count += 1)
		check.call()
	var mover := FlightMover.new()
	mover.host = w.host
	mover.viewer = w.viewer
	mover.density = p.config.make_density()
	mover.planet_world = w.worlds[0]
	mover.height = 50.0
	mover.speed_per_frame = 200.0
	mover.active = false
	scene_root.add_child(mover)
	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await _wait_near_active(w, 0), "(b) near tier reached before flight")
	var t_start := Time.get_ticks_usec()
	var jobs_start: int = jobs.count
	mover.frame = 0
	mover.active = true
	var tier_frames := {"near": 0}
	for f in 300:
		await tree.process_frame
		if p.current_tier() == &"near":
			tier_frames.near += 1
	mover.active = false
	var elapsed := (Time.get_ticks_usec() - t_start) / 1e6
	var jobs_done: int = jobs.count - jobs_start
	print("      [info] 4(b) fast flight: %d chunks completed in %.2f s over 300 frames = %.1f chunk jobs/s (CPU meshing, signal-counted), %d near frames, max hidden %.1f m" % [
		jobs_done, elapsed, jobs_done / elapsed, tier_frames.near, st.get("max_hidden", 0.0)])
	assert_true(tier_frames.near >= 250, "(b) stayed near through the flight (%d frames)" % tier_frames.near)
	_report(st, "(b) fast low flight: hidden <= covered")
	st.max_hidden = 0.0
	mover.frame = 0
	mover.speed_per_frame = 20.0
	mover.active = true
	await wait_frames(200)
	mover.active = false
	assert_true(st.max_hidden > 0.0, "(b) slow pass built up a non-zero hidden radius (max %s)" % st.max_hidden)
	_report(st, "(b) slow low flight: hidden <= covered")
	assert_true(await _wait_settled(w, 0), "(b) terrain settles after the flight")
	assert_true(p.hidden_radius() > 0.0, "(b) coverage recovers after the flight")

	_go(w, 0, 15000.0)
	var frames_c := 0
	while (p.holds_near_slot() or p.has_releasing_representation()) and frames_c < 600:
		await tree.process_frame
		frames_c += 1
		assert_true(p.hidden_radius() == 0.0 or p.near_terrain() != null, "(c) hidden radius with no terrain")
	assert_true(frames_c < 600, "(c) release completed")
	await wait_frames(2)
	_report(st, "(c) release: hidden <= covered")
	assert_eq(p.hidden_radius(), 0.0, "(c) hidden radius 0 after release")
	_assert_no_bodies(w, "hidden radius scenarios")

# --- 5. Empty chunks count as covered ------------------------------------------------------

func test_empty_chunks_covered() -> void:
	var w := _make_world([_config(true, 5)])
	var p: VoxelPlanet = w.planets[0]
	var height := 100.0
	_go_surface(w, 0, Vector3.RIGHT, height)
	assert_true(await _wait_settled(w, 0), "settled")
	await wait_frames(3)
	var t := p.near_terrain()
	var pl := _player_local(w, p)
	var empty_nearest := INF
	var empties := 0
	var meshes := 0
	for key in t._mesh_keys:
		var c = t._chunks[key]
		if c.empty:
			empties += 1
			empty_nearest = minf(empty_nearest, _aabb_dist(pl, key))
		elif c.has_mesh:
			meshes += 1
	assert_true(empties > 0, "some wanted chunks completed empty (%d empty, %d meshed)" % [empties, meshes])
	assert_true(empties > meshes, "most wanted chunks are empty (%d empty, %d meshed)" % [empties, meshes])
	var covered := t.covered_radius(pl)
	var expected := minf(_nearest_unwanted_unculled(t, pl), CAP)
	assert_near(covered, expected, 1e-3, "covered radius settles at the nearest unwanted, unculled chunk (or the cap)")
	var empties_inside := 0
	for key in t._mesh_keys:
		if t._chunks[key].empty and _aabb_dist(pl, key) < p.hidden_radius():
			empties_inside += 1
	assert_true(empties_inside >= 2, "several empty chunks lie inside the hidden radius (%d)" % empties_inside)
	assert_true(p.hidden_radius() > empty_nearest, "hidden radius %s exceeds distance to nearest empty chunk %s" % [p.hidden_radius(), empty_nearest])
	assert_near(p.hidden_radius(), maxf(0.0, covered - VOXEL), 1e-3, "hidden radius = covered - overlap")
	print("      [info] empty-chunk case: %d empty, %d meshed, nearest empty %.1f m, covered %.1f m, hidden %.1f m, cap %.0f m" % [
		empties, meshes, empty_nearest, covered, p.hidden_radius(), CAP])
	_assert_no_bodies(w, "empty chunks")

# --- 6. Release sequence --------------------------------------------------------------------

func test_release_sequence() -> void:
	var w := _make_world([_config(true, 6)])
	var p: VoxelPlanet = w.planets[0]
	var driver: LodDriver = w.driver
	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await _wait_settled(w, 0), "settled near the surface")
	assert_true(p.hidden_radius() > 0.0, "mid mesh hidden over the finished terrain")
	var terrain := p.near_terrain()
	assert_true(terrain != null and p.holds_near_slot(), "terrain alive and slot held")

	var log: Array = []
	driver.on_frame = func():
		var t := p.near_terrain()
		log.append({
			"hidden": p.hidden_radius(),
			"has_terrain": t != null,
			"stopped": t._streaming_stopped if t != null else true,
			"holds": p.holds_near_slot(),
			"releasing": p.has_releasing_representation(),
			"tier": p.current_tier(),
			"usec": driver.update_usec.get(p, 0),
		})
	_go(w, 0, 20000.0)
	var guard := 0
	while (p.holds_near_slot() or p.has_releasing_representation()) and guard < 600:
		await tree.process_frame
		guard += 1
	await wait_frames(2)
	driver.on_frame = Callable()
	assert_true(guard < 600, "release finished")
	assert_true(log.size() >= 2, "release spanned at least two frames (%d logged)" % log.size())
	assert_eq(log[0].hidden, 0.0, "hidden radius 0 on the first frame after exit")
	assert_true(log[0].has_terrain and log[0].holds, "terrain and slot still held on the first release frame")
	var freed_frame := -1
	for i in log.size():
		if log[i].has_terrain:
			assert_true(log[i].stopped, "frame %d: streaming stopped before the terrain is freed" % i)
			assert_eq(log[i].hidden, 0.0, "frame %d: hidden radius stays 0" % i)
		elif freed_frame < 0:
			freed_frame = i
	assert_true(freed_frame >= 1, "the terrain was freed on a later frame (frame %d)" % freed_frame)
	var slot_release_frame := -1
	for i in log.size():
		if not log[i].holds:
			slot_release_frame = i
			break
	assert_true(slot_release_frame >= 1, "slot released on frame %d, after the first" % slot_release_frame)
	assert_true(slot_release_frame == freed_frame, "terrain freed (frame %d) and slot released (frame %d) together" % [freed_frame, slot_release_frame])
	var usec: int = log[slot_release_frame].usec
	print("      [info] release: %d frames, freeing frame update_lod took %.2f ms" % [slot_release_frame + 1, usec / 1000.0])
	assert_true(usec < 5000, "freeing frame took %d us (< 5 ms)" % usec)
	assert_true(p.near_terrain() == null, "no near terrain after release")
	assert_true(not p.holds_near_slot(), "slot released")
	assert_eq(p.find_children("*", "VoxelTerrain", true, false).size(), 0, "zero VoxelTerrain children")
	for c in p.get_children():
		assert_true(not (c is VoxelTerrain), "child %s is not a terrain" % c.name)
	assert_eq((w.host as PlanetTestHost).near_slot_holder(), null, "host slot empty")
	_assert_no_bodies(w, "release")

func test_disabled_marching_cubes_uses_mid_tier() -> void:
	# First verify the node-level near_terrain_enabled = false toggle (no project setting needed).
	var w := _make_world([_config(true, 7)])
	var planet: VoxelPlanet = w.planets[0]
	planet.near_terrain_enabled = false
	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await wait_until(func(): return planet.has_mid_mesh(), SETTLE_S))
	assert_eq(planet.current_tier(), &"mid")
	assert_eq(planet.near_terrain(), null)
	assert_true(not planet.holds_near_slot())

	# Also verify optional legacy ProjectSettings override when explicitly set to false.
	var setting := "terrain/marching_cubes_enabled"
	var had_setting := ProjectSettings.has_setting(setting)
	var previous: Variant = ProjectSettings.get_setting(setting, true)
	ProjectSettings.set_setting(setting, false)
	var w2 := _make_world([_config(true, 8)])
	var planet2: VoxelPlanet = w2.planets[0]
	_go_surface(w2, 0, Vector3.RIGHT, 50.0)
	assert_true(await wait_until(func(): return planet2.has_mid_mesh(), SETTLE_S))
	assert_eq(planet2.current_tier(), &"mid")
	assert_eq(planet2.near_terrain(), null)
	assert_true(not planet2.holds_near_slot())
	ProjectSettings.set_setting(setting, previous if had_setting else null)

# --- 7. Jump between planets ---------------------------------------------------------------

func _jump_and_check(w: Dictionary, from: int, to: int, st: Dictionary) -> void:
	var a: VoxelPlanet = w.planets[from]
	var b: VoxelPlanet = w.planets[to]
	var host: PlanetTestHost = w.host
	var driver: LodDriver = w.driver
	var log := {"waited_far": 0, "waited_mid": 0}
	driver.on_frame = func():
		st.frames += 1
		var n := host.find_children("*", "VoxelTerrain", true, false).size()
		if n > 1:
			_flag(st, "frame %d: %d terrains alive" % [st.frames, n])
		if b.current_tier() == &"near" and a.holds_near_slot():
			_flag(st, "frame %d: target is near while the source still holds the slot" % st.frames)
		if a.holds_near_slot() and b.holds_near_slot():
			_flag(st, "frame %d: both planets hold the slot" % st.frames)
		if a.holds_near_slot() and b.current_tier() == &"far":
			log.waited_far += 1
		elif a.holds_near_slot() and b.current_tier() == &"mid":
			log.waited_mid += 1
	_go_surface(w, to, Vector3.RIGHT, 50.0)
	assert_true(await wait_until(func(): return b.current_tier() == &"near", SETTLE_S), "target reaches near")
	assert_true(not a.holds_near_slot(), "source slot released by the time the target is near")
	assert_true(a.near_terrain() == null and b.near_terrain() != null, "only the target has a terrain")
	assert_true(b.has_mid_mesh(), "target's mid mesh exists once near")
	print("      [info] jump %d -> %d: target waited %d frames in far and %d in mid while source released/held the slot" % [from, to, log.waited_far, log.waited_mid])
	driver.on_frame = Callable()

func test_jump_between_planets() -> void:
	var w := _make_world([_config(true, 7), _config(false, 8)])
	var a: VoxelPlanet = w.planets[0]
	var b: VoxelPlanet = w.planets[1]
	var st := _new_state()
	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await _wait_settled(w, 0), "A near and settled")
	assert_true(a.holds_near_slot(), "A holds the slot")
	await _jump_and_check(w, 0, 1, st)
	await _wait_settled(w, 1)
	await _jump_and_check(w, 1, 0, st)
	await _wait_settled(w, 0)
	_report(st, "jump invariants (<=1 terrain, no overlap of near slots)")
	assert_true(a.holds_near_slot() and not b.holds_near_slot(), "A holds the slot at the end")
	var driver: LodDriver = w.driver
	assert_true(driver.max_terrains <= 1, "at most one VoxelTerrain ever alive (%d)" % driver.max_terrains)
	_assert_no_bodies(w, "jumps")

# --- 8. No collision bodies ----------------------------------------------------------------

func test_no_collision_bodies() -> void:
	var w := _make_world([_config(true, 9), _config(false, 10)])
	var driver: LodDriver = w.driver
	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await _wait_settled(w, 0), "settled")
	var t: VoxelTerrain = (w.planets[0] as VoxelPlanet).near_terrain()
	assert_true(not t.generate_collision, "near terrain has collision generation off")
	assert_true(t.get_child_count() > 0, "chunk meshes exist")
	assert_eq(tree.root.find_children("*", "StaticBody3D", true, false).size(), 0, "no StaticBody3D with settled terrain")
	assert_eq(tree.root.find_children("*", "CollisionShape3D", true, false).size(), 0, "no CollisionShape3D")
	_go_surface(w, 1, Vector3.RIGHT, 50.0)
	assert_true(await _wait_settled(w, 1), "second planet settled")
	assert_eq(driver.max_bodies, 0, "no StaticBody3D on any frame")
	_assert_no_bodies(w, "streaming and jump")

# --- 9. navigable_radius is the near entry -------------------------------------------------

func _near_entry_scan(cfg: VoxelPlanetConfig, nav: float, margin: float, label: String) -> void:
	var w := _make_world([cfg])
	var p: VoxelPlanet = w.planets[0]
	assert_near(p.navigable_radius(), nav, 1e-6, "%s: planet reports the navigable radius" % label)
	assert_near(cfg.resolved_navigable_radius(), nav, 1e-6, "%s: config resolves it" % label)
	var near_sd := nav - RADIUS
	for t in p.config.resolved_tiers():
		if t.kind == &"near":
			assert_near(t.enter_distance, near_sd, 1e-6, "%s: near tier enter distance is derived" % label)
	_go(w, 0, near_sd + 500.0)
	assert_true(await wait_until(func(): return p.has_mid_mesh(), SETTLE_S), "%s: mid mesh built" % label)
	await wait_frames(2)
	assert_eq(p.current_tier(), &"mid", "%s: mid outside the navigable radius" % label)
	_go(w, 0, near_sd)
	await wait_frames(1)
	assert_eq(p.current_tier(), &"mid", "%s: exactly on the navigable radius is still mid" % label)
	_go(w, 0, near_sd - 0.5)
	await wait_frames(1)
	assert_eq(p.current_tier(), &"near", "%s: 0.5 m inside is near" % label)
	_go(w, 0, near_sd + margin + 50.0)
	await wait_frames(1)
	assert_eq(p.current_tier(), &"mid", "%s: left near beyond the margin" % label)
	assert_true(await wait_until(func(): return not p.has_releasing_representation() and not p.holds_near_slot(), SETTLE_S), "%s: released" % label)
	var step := 10.0
	var sd := near_sd + 100.0
	var first_near := INF
	while sd > near_sd - 100.0:
		_go(w, 0, sd)
		await wait_frames(1)
		if p.current_tier() == &"near":
			first_near = sd
			break
		sd -= step
	assert_true(first_near < INF, "%s: near entered" % label)
	assert_true(first_near < near_sd and near_sd - first_near <= step, "%s: near entered within one step of the navigable radius (sd %s vs %s)" % [label, first_near, near_sd])
	_assert_no_bodies(w, label)

func test_navigable_radius_is_near_entry() -> void:
	await _near_entry_scan(_config(true, 11), RADIUS + 10000.0, 1000.0, "default")
	var cfg := _config(true, 12)
	cfg.navigable_radius = 6000.0
	var far := VoxelPlanetLodTier.new()
	far.kind = &"far"
	far.enter_distance = INF
	var mid := VoxelPlanetLodTier.new()
	mid.kind = &"mid"
	mid.enter_distance = 20000.0
	mid.exit_margin = 2000.0
	var near := VoxelPlanetLodTier.new()
	near.kind = &"near"
	near.enter_distance = 123.0  # overridden by the navigable radius
	near.exit_margin = 500.0
	cfg.tiers = [far, mid, near] as Array[VoxelPlanetLodTier]
	await _near_entry_scan(cfg, 6000.0, 500.0, "custom")

# --- 10. Material layers -------------------------------------------------------------------

func test_material_layers() -> void:
	var w := _make_world([_config(true, 13)])
	var p: VoxelPlanet = w.planets[0]
	var driver: LodDriver = w.driver
	var m_far := p.surface_material(VoxelPlanet.LAYER_FAR)
	var m_mid := p.surface_material(VoxelPlanet.LAYER_MID)
	var m_near := p.surface_material(VoxelPlanet.LAYER_NEAR)
	assert_true(m_far != m_mid and m_mid != m_near and m_far != m_near, "three distinct material instances")
	assert_eq(m_far.get_shader_parameter("layer"), 0, "far layer")
	assert_eq(m_mid.get_shader_parameter("layer"), 1, "mid layer")
	assert_eq(m_near.get_shader_parameter("layer"), 2, "near layer")
	assert_true(p.far_proxy().material_override == m_far, "far proxy uses the far instance")
	assert_true(p.mid_mesh_instance().material_override == m_mid, "mid mesh uses the mid instance")
	var st := _new_state()
	st.checked = 0
	st.nonzero = 0
	driver.on_frame = func():
		var pl := _player_local(w, p)
		var hc_mid: Vector3 = m_mid.get_shader_parameter("hide_center")
		var hc_near: Vector3 = m_near.get_shader_parameter("hide_center")
		var hr_mid: float = m_mid.get_shader_parameter("hide_radius")
		var hr_near: float = m_near.get_shader_parameter("hide_radius")
		if hc_mid != hc_near or hr_mid != hr_near:
			_flag(st, "frame %d: mid (%s, %s) != near (%s, %s)" % [st.frames, hc_mid, hr_mid, hc_near, hr_near])
		if hr_mid != p.hidden_radius():
			_flag(st, "frame %d: pushed hide_radius %s != hidden_radius() %s" % [st.frames, hr_mid, p.hidden_radius()])
		if not hc_mid.is_equal_approx(pl):
			_flag(st, "frame %d: hide_center %s != player_local %s" % [st.frames, hc_mid, pl])
		st.frames += 1
		st.checked += 1
		if hr_mid > 0.0:
			st.nonzero += 1
	_go_surface(w, 0, Vector3.RIGHT, 50.0)
	assert_true(await _wait_settled(w, 0), "settled")
	await wait_frames(5)
	var t := p.near_terrain()
	assert_true(t.settings.material == m_near, "near terrain's VoxelTerrainSettings.material is the near instance")
	assert_true(st.nonzero > 0, "hide radius was non-zero on some frames")
	assert_true(st.checked > 5, "frames checked")
	assert_eq(m_mid.get_shader_parameter("overlap"), VOXEL, "overlap is one voxel on mid")
	assert_eq(m_near.get_shader_parameter("overlap"), VOXEL, "overlap is one voxel on near")
	(w.viewer as Node3D).position += Vector3(30.0, 20.0, 10.0)
	await wait_frames(2)
	_report(st, "material hide parameters")
	_assert_no_bodies(w, "material layers")

# --- 11. Pre-build token --------------------------------------------------------------------

func test_prebuild_token() -> void:
	var w := _make_world([_config(true, 14, HEAVY_GRID, HEAVY_OCTAVES)])
	var p: VoxelPlanet = w.planets[0]
	_go(w, 0, 36000.0)
	await wait_frames(3)
	assert_eq(p.mid_builds_started, 0, "no build outside the pre-build range")
	_go(w, 0, 32500.0)
	await wait_frames(1)
	assert_eq(p.mid_builds_started, 1, "entering the pre-build range starts a build")
	assert_true(p.is_mid_build_in_flight(), "build in flight")
	assert_eq(p.current_tier(), &"far", "far tier while it builds")
	_go(w, 0, 36000.0)
	await wait_frames(1)
	var left_in_flight := p.is_mid_build_in_flight()
	assert_true(await wait_until(func(): return not p.is_mid_build_in_flight(), 60.0), "old build finished")
	await wait_frames(2)
	if left_in_flight:
		assert_eq(p.mid_builds_discarded, 1, "result discarded after leaving before completion")
		assert_true(not p.has_mid_mesh(), "no mesh applied from the discarded build")
	else:
		print("      [info] prebuild token: build finished before the leave frame; discard path covered by test_mid_mesh_cached_and_token")
	assert_eq(p.mid_builds_started, 1, "no rebuild while outside the range")
	_go(w, 0, 32500.0)
	assert_true(await wait_until(func(): return p.has_mid_mesh(), 60.0), "second build applied")
	var started := p.mid_builds_started
	var applied := p.mid_builds_applied
	_go(w, 0, 36000.0)
	await wait_frames(3)
	_go(w, 0, 32500.0)
	await wait_frames(3)
	_go(w, 0, 25000.0)
	await wait_frames(3)
	assert_eq(p.mid_builds_started, started, "no rebuild after the mesh was applied")
	assert_eq(p.mid_builds_applied, applied, "no further apply")
	assert_true(p.has_mid_mesh(), "mesh cached")
	_assert_no_bodies(w, "prebuild token")

	var w2 := _make_world([_config(true, 15, HEAVY_GRID, HEAVY_OCTAVES)])
	var p2: VoxelPlanet = w2.planets[0]
	var driver2: LodDriver = w2.driver
	_go(w2, 0, 32500.0)
	await wait_frames(1)
	assert_true(p2.is_mid_build_in_flight(), "second planet's build in flight")
	driver2.planets.erase(p2)
	p2.get_parent().remove_child(p2)
	p2.free()
	assert_true(await wait_until(func(): return VoxelPlanet._orphan_jobs.is_empty(), 60.0), "orphaned build reaped")
	await wait_frames(3)
	assert_true(driver2.is_inside_tree(), "no crash after freeing a planet mid-build")

# --- 12. Covered radius at a cell corner ---------------------------------------------------

func test_covered_radius_corner() -> void:
	var w := _make_world([_config(true, 16)])
	var p: VoxelPlanet = w.planets[0]
	var host: PlanetTestHost = w.host
	var cell := Vector3i(floori((RADIUS + 60.0) / SIZE), 0, 0)
	var corner := (Vector3(cell) + Vector3.ONE * 0.97) * SIZE
	var base: DVec3 = w.worlds[0]
	host.teleport_viewer(base.add(VoxelPlanet.dvec3_from(corner)))
	assert_true(await _wait_settled(w, 0), "settled at the cell corner")
	await wait_frames(3)
	var t := p.near_terrain()
	var pl := _player_local(w, p)
	assert_true(t.world_to_chunk(pl) == cell, "player is in the intended cell")
	var nearest := _nearest_unwanted_unculled(t, pl)
	assert_true(nearest < CAP, "the cap sphere reaches an unwanted, unculled chunk outside the wanted ball (%s m < cap %s m)" % [nearest, CAP])
	var covered := t.covered_radius(pl)
	assert_true(covered <= nearest + 1e-3, "covered %s stays at or below the nearest such chunk %s" % [covered, nearest])
	assert_true(covered < CAP, "covered %s is below the cap %s" % [covered, CAP])
	assert_near(covered, nearest, 1e-3, "covered equals the distance to the nearest unwanted, unculled chunk")
	assert_true(p.hidden_radius() <= covered, "hidden radius within covered radius")
	print("      [info] corner case: covered %.1f m, nearest unwanted unculled %.1f m, cap %.0f m" % [covered, nearest, CAP])
	_assert_no_bodies(w, "corner")
