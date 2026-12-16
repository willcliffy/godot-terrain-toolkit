extends ToolkitTestCase
## Tests for VoxelPlanetDensity: exact base surface, proven radius bounds,
## fill() correctness, culling only with proof, and determinism.

const RADIUS := 1000.0
const SURFACE_AMPLITUDE := 50.0

## A script-extended FastNoiseLite stands in for a custom Noise subclass to
## exercise the "has a script / not a plain FastNoiseLite" rejection.
class ScriptedNoise extends FastNoiseLite:
	pass

func _fbm(seed_value: int, frequency: float = 0.01) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = 4
	n.seed = seed_value
	n.frequency = frequency
	return n

func _planet(with_detail: bool, falloff: float = 8.0) -> VoxelPlanetDensity:
	var pd := VoxelPlanetDensity.new()
	pd.radius = RADIUS
	pd.surface_noise = _fbm(11, 0.004)
	pd.surface_amplitude = SURFACE_AMPLITUDE
	pd.falloff = falloff
	if with_detail:
		pd.detail_noise = _fbm(23, 0.02)
		pd.detail_amplitude = 1.0
	return pd

func _random_dirs(count: int, seed_value: int) -> Array[Vector3]:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var dirs: Array[Vector3] = []
	while dirs.size() < count:
		var v := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		if v.length_squared() > 0.01 and v.length_squared() <= 1.0:
			dirs.append(v.normalized())
	return dirs

# The documented formula, written independently of VoxelPlanetDensity.fill().
func _density(pd: VoxelPlanetDensity, p: Vector3) -> float:
	var r := p.length()
	var d := (pd.radius + pd.surface_height(p / r) - r) / pd.falloff
	if pd.detail_noise != null and pd.detail_amplitude != 0.0:
		d += pd.detail_amplitude * pd.detail_noise.get_noise_3dv(p)
	return d

func test_base_surface_exact() -> void:
	var pd := _planet(false)
	var dirs := _random_dirs(250, 1)
	var worst := 0.0
	for dir in dirs:
		var lo := 0.5 * RADIUS  # solid
		var hi := 2.0 * RADIUS  # air
		if not assert_true(_density(pd, dir * lo) > 0.0 and _density(pd, dir * hi) < 0.0, "ray brackets surface %s" % dir):
			continue
		for i in 60:
			var mid := 0.5 * (lo + hi)
			if _density(pd, dir * mid) > 0.0:
				lo = mid
			else:
				hi = mid
		var expected := RADIUS + pd.surface_height(dir)
		worst = maxf(worst, absf(0.5 * (lo + hi) - expected))
		assert_near(0.5 * (lo + hi), expected, 1e-3, "crossing along %s" % dir)
	assert_true(worst < 1e-3, "worst error %s" % worst)
	# The base surface actually varies (not a degenerate flat sphere).
	var mn := INF
	var mx := -INF
	for dir in dirs:
		var h := pd.surface_height(dir)
		mn = minf(mn, h)
		mx = maxf(mx, h)
	assert_true(mx - mn > 10.0, "surface height range %s" % (mx - mn))

func _check_detail_crossings(pd: VoxelPlanetDensity, iso: float, dirs: Array[Vector3]) -> int:
	var bounds := pd.surface_radius_bounds(iso)
	assert_true(pd.has_proven_bounds(), "bounds proven")
	assert_true(bounds.x < RADIUS and bounds.y > RADIUS, "bounds bracket radius %s" % bounds)
	var crossings := 0
	var step := 1.0
	var steps := int((2.0 * RADIUS - 0.5 * RADIUS) / step)
	for dir in dirs:
		var prev_r := 0.5 * RADIUS
		var prev := _density(pd, dir * prev_r) - iso
		for i in range(1, steps + 1):
			var r := 0.5 * RADIUS + i * step
			var cur := _density(pd, dir * r) - iso
			if (prev >= 0.0) != (cur >= 0.0):
				var a := prev_r
				var b := r
				var a_solid := prev >= 0.0
				for k in 24:
					var m := 0.5 * (a + b)
					if (_density(pd, dir * m) - iso >= 0.0) == a_solid:
						a = m
					else:
						b = m
				var cr := 0.5 * (a + b)
				crossings += 1
				if cr < bounds.x or cr > bounds.y:
					assert_true(false, "crossing %s outside bounds %s (iso %s, dir %s)" % [cr, bounds, iso, dir])
			prev_r = r
			prev = cur
	return crossings

func test_detail_within_bounds() -> void:
	var pd := _planet(true, 12.0)
	var dirs := _random_dirs(200, 2)
	for iso in [0.3, -0.3]:
		var crossings := _check_detail_crossings(pd, iso, dirs)
		assert_true(crossings >= dirs.size(), "iso %s found %d crossings" % [iso, crossings])

	for iso in [0.3, -0.3]:
		var bounds := pd.surface_radius_bounds(iso)
		var row := pd.fill(Vector3(0.5 * RADIUS, 0, 0), 1.0, Vector3i(1501, 1, 1), iso)
		assert_true(not row.is_empty(), "axis row has a surface")
		var found := 0
		for i in range(1, row.size()):
			if (row[i - 1] >= iso) != (row[i] >= iso):
				found += 1
				var r0 := 0.5 * RADIUS + (i - 1)
				assert_true(r0 + 1.0 >= bounds.x and r0 <= bounds.y, "axis crossing at ~%s outside %s" % [r0, bounds])
		assert_true(found >= 1, "axis crossings found")

func test_fill_matches_formula() -> void:
	for with_detail in [false, true]:
		var pd := _planet(with_detail)
		var origin := Vector3(978.0, -11.0, 31.0)
		var spacing := 3.5
		var dims := Vector3i(9, 7, 5)
		var out := pd.fill(origin, spacing, dims, 0.0)
		assert_eq(out.size(), dims.x * dims.y * dims.z, "grid size (detail %s)" % with_detail)
		if out.size() != dims.x * dims.y * dims.z:
			continue
		var signs := {}
		for z in dims.z:
			for y in dims.y:
				for x in dims.x:
					var p := origin + Vector3(x, y, z) * spacing
					var expected := _density(pd, p)
					var got := out[x + dims.x * (y + dims.y * z)]
					assert_near(got, expected, 1e-4, "index (%d,%d,%d) detail %s" % [x, y, z, with_detail])
					signs[got >= 0.0] = true
		assert_eq(signs.size(), 2, "region straddles the surface (detail %s)" % with_detail)

func test_fill_culls_only_with_proof() -> void:
	var proven := _planet(false)
	var spacing := 2.0
	var dims := Vector3i(5, 5, 5)
	var max_radius := proven.surface_radius_bounds(0.0).y

	var outside := Vector3(max_radius + 20.0, 0, 0)
	assert_true(proven.fill(outside, spacing, dims, 0.0).is_empty(), "proven outside culled")
	assert_true(proven.fill(Vector3(-4, -4, -4), spacing, dims, 0.0).is_empty(), "proven deep inside culled")
	var on_surface := Vector3(RADIUS + proven.surface_height(Vector3.RIGHT) - 4.0, -4.0, -4.0)
	assert_true(not proven.fill(on_surface, spacing, dims, 0.0).is_empty(), "proven straddling region kept")

	var wild := _planet(false)
	var noise := wild.surface_noise as FastNoiseLite
	noise.fractal_octaves = 5
	noise.fractal_weighted_strength = 5.0
	assert_true(not wild.has_proven_bounds(), "weighted 5.0 is unproven")
	var twin := _planet(false)
	(twin.surface_noise as FastNoiseLite).fractal_weighted_strength = 1.0
	var twin_max := twin.surface_radius_bounds(0.0).y
	var hand_dir := Vector3.ZERO
	for dir in _random_dirs(20000, 3):
		if wild.surface_height(dir) > SURFACE_AMPLITUDE * 1.4:
			hand_dir = dir
			break
	if not assert_true(hand_dir != Vector3.ZERO, "found a direction with an out-of-bound surface"):
		return
	var surface_r := RADIUS + wild.surface_height(hand_dir)
	var center := hand_dir * surface_r
	var region_origin := center - Vector3(4, 4, 4)
	var region := AABB(region_origin, Vector3(4, 4, 4) * spacing)
	assert_true(center.length() - 7.0 > twin_max, "region beyond twin max radius %s" % twin_max)
	assert_true(not twin.may_contain_surface(region, 0.0), "twin may_contain_surface false for region")
	assert_true(twin.fill(region_origin, spacing, dims, 0.0).is_empty(), "twin fill culls region")
	assert_true(wild.may_contain_surface(region, 0.0), "unproven never culls")
	var out := wild.fill(region_origin, spacing, dims, 0.0)
	assert_true(not out.is_empty(), "unproven source keeps the straddling region")
	var has_solid := false
	var has_air := false
	for d in out:
		if d >= 0.0:
			has_solid = true
		else:
			has_air = true
	assert_true(has_solid and has_air, "hand-placed surface crosses the region")

	var far := Vector3(3.0 * RADIUS, 0, 0)
	assert_true(wild.may_contain_surface(AABB(far, Vector3(8, 8, 8)), 0.0), "unproven may_contain far region")
	assert_true(wild.fill(far, spacing, dims, 0.0).is_empty(), "far region all air")
	var far_samples := 0
	for z in dims.z:
		for y in dims.y:
			for x in dims.x:
				if _density(wild, far + Vector3(x, y, z) * spacing) < 0.0:
					far_samples += 1
	assert_eq(far_samples, dims.x * dims.y * dims.z, "every far sample is air")

func test_unknown_bounds() -> void:
	var aabbs: Array[AABB] = [
		AABB(Vector3(-10, -10, -10), Vector3(20, 20, 20)),
		AABB(Vector3(RADIUS, 0, 0), Vector3(10, 10, 10)),
		AABB(Vector3(10.0 * RADIUS, 0, 0), Vector3(10, 10, 10)),
		AABB(Vector3(-2.0 * RADIUS, -2.0 * RADIUS, -2.0 * RADIUS), Vector3(4.0 * RADIUS, 4.0 * RADIUS, 4.0 * RADIUS)),
	]
	var cellular := FastNoiseLite.new()
	cellular.noise_type = FastNoiseLite.TYPE_CELLULAR
	var weighted := _fbm(5)
	weighted.fractal_weighted_strength = 2.0
	var cases := {"cellular": cellular, "scripted": ScriptedNoise.new(), "weighted 2.0": weighted}
	for label in cases:
		for slot in ["surface", "detail"]:
			var pd := VoxelPlanetDensity.new()
			pd.radius = RADIUS
			pd.surface_amplitude = SURFACE_AMPLITUDE
			pd.detail_amplitude = 1.0
			pd.falloff = 8.0
			if slot == "surface":
				pd.surface_noise = cases[label]
				pd.detail_noise = _fbm(1)
			else:
				pd.surface_noise = _fbm(2)
				pd.detail_noise = cases[label]
			var id := "%s as %s" % [label, slot]
			assert_true(not pd.has_proven_bounds(), "%s: not proven" % id)
			var b := pd.surface_radius_bounds(0.0)
			assert_true(b.x == -INF and b.y == INF, "%s: unknown bounds %s" % [id, b])
			for aabb in aabbs:
				assert_true(pd.may_contain_surface(aabb, 0.0), "%s: may_contain %s" % [id, aabb])
	var ok := _planet(true)
	assert_true(ok.has_proven_bounds(), "control proven")
	assert_true(not ok.may_contain_surface(aabbs[2], 0.0), "control culls far box")
	var off := _planet(false)
	off.detail_noise = cellular
	off.detail_amplitude = 0.0
	assert_true(off.has_proven_bounds(), "zero-amplitude detail is disabled, not unknown")

func test_may_contain_surface() -> void:
	var pd := _planet(false)
	var b := pd.surface_radius_bounds(0.0)
	assert_near(b.x, RADIUS - SURFACE_AMPLITUDE, 1e-3, "min radius")
	assert_near(b.y, RADIUS + SURFACE_AMPLITUDE, 1e-3, "max radius")
	var inside := AABB(Vector3(-100, -100, -100), Vector3(200, 200, 200))
	var outside := AABB(Vector3(b.y + 50.0, -5, -5), Vector3(10, 10, 10))
	var straddle_min := AABB(Vector3(b.x - 60.0, -5, -5), Vector3(100, 10, 10))
	var straddle_max := AABB(Vector3(b.y - 20.0, -5, -5), Vector3(40, 10, 10))
	assert_eq(pd.may_contain_surface(inside, 0.0), false, "wholly inside min_radius")
	assert_eq(pd.may_contain_surface(outside, 0.0), false, "wholly outside max_radius")
	assert_eq(pd.may_contain_surface(straddle_min, 0.0), true, "straddles min_radius")
	assert_eq(pd.may_contain_surface(straddle_max, 0.0), true, "straddles max_radius")
	assert_eq(pd.may_contain_surface(AABB(Vector3(-2000, -2000, -2000), Vector3(4000, 4000, 4000)), 0.0), true, "encloses planet")
	assert_eq(pd.may_contain_surface(AABB(Vector3(b.y + 60.0, 5, 5), Vector3(-10, -10, -10)), 0.0), false, "negative size outside")

	var detail := _planet(true, 10.0)
	var bd := detail.surface_radius_bounds(0.5)
	assert_near(bd.x, RADIUS - SURFACE_AMPLITUDE - 10.0 * (1.0 + 0.5), 1e-3, "min with detail and iso")
	assert_near(bd.y, RADIUS + SURFACE_AMPLITUDE + 10.0 * (1.0 - 0.5), 1e-3, "max with detail and iso")
	var just_outside := AABB(Vector3(bd.y + 1.0, -1, -1), Vector3(2, 2, 2))
	assert_eq(detail.may_contain_surface(just_outside, 0.5), false, "outside at iso 0.5")
	assert_eq(detail.may_contain_surface(just_outside, -0.5), true, "same box inside bound at iso -0.5")

func _fill_args(pd: VoxelPlanetDensity) -> PackedFloat32Array:
	return pd.fill(Vector3(985.0, -9.0, 20.0), 2.5, Vector3i(8, 8, 6), 0.1)

func test_determinism() -> void:
	var a := _planet(true)
	var b := _planet(true)
	var out_a := _fill_args(a)
	var out_b := _fill_args(b)
	assert_true(not out_a.is_empty(), "region has a surface")
	assert_true(out_a.to_byte_array() == out_b.to_byte_array(), "two instances are byte-identical")
	assert_true(out_a.to_byte_array() == _fill_args(a).to_byte_array(), "repeat fill identical")
	var snap := a.snapshot() as VoxelPlanetDensity
	assert_true(snap != null and snap != a, "snapshot is a separate VoxelPlanetDensity")
	assert_true(snap.surface_noise != a.surface_noise and snap.detail_noise != a.detail_noise, "snapshot deep-copies noise")
	assert_true(out_a.to_byte_array() == _fill_args(snap).to_byte_array(), "snapshot is byte-identical")
	a.radius = 900.0
	assert_true(out_a.to_byte_array() == _fill_args(snap).to_byte_array(), "snapshot unaffected by edits")
	assert_true(out_a.to_byte_array() != _fill_args(a).to_byte_array(), "edit changes the original")

func _legacy_has_unit_noise_bound(noise: Noise) -> bool:
	var fast_noise := noise as FastNoiseLite
	if fast_noise == null or fast_noise.get_class() != &"FastNoiseLite" or fast_noise.get_script() != null:
		return false
	if fast_noise.noise_type == FastNoiseLite.TYPE_CELLULAR:
		return false
	if fast_noise.fractal_type == FastNoiseLite.FRACTAL_NONE:
		return true
	return ((fast_noise.fractal_type == FastNoiseLite.FRACTAL_FBM
		or fast_noise.fractal_type == FastNoiseLite.FRACTAL_RIDGED)
		and fast_noise.fractal_weighted_strength >= 0.0
		and fast_noise.fractal_weighted_strength <= 1.0)

func _noise_case(noise_type: int, fractal: int, weight: float) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = noise_type
	n.fractal_type = fractal
	n.fractal_weighted_strength = weight
	return n

func test_heightmap_unit_bound_unchanged() -> void:
	var cases: Array = [
		["null", null, false],
		["scripted", ScriptedNoise.new(), false],
		["cellular, no fractal", _noise_case(FastNoiseLite.TYPE_CELLULAR, FastNoiseLite.FRACTAL_NONE, 0.0), false],
		["cellular, fbm", _noise_case(FastNoiseLite.TYPE_CELLULAR, FastNoiseLite.FRACTAL_FBM, 0.0), false],
		["no fractal", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_NONE, 0.0), true],
		["no fractal, weight 5", _noise_case(FastNoiseLite.TYPE_PERLIN, FastNoiseLite.FRACTAL_NONE, 5.0), true],
		["fbm w0", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_FBM, 0.0), true],
		["fbm w0.5", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_FBM, 0.5), true],
		["fbm w1", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_FBM, 1.0), true],
		["fbm w-0.1", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_FBM, -0.1), false],
		["fbm w1.1", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_FBM, 1.1), false],
		["fbm w2", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_FBM, 2.0), false],
		["ridged w0", _noise_case(FastNoiseLite.TYPE_PERLIN, FastNoiseLite.FRACTAL_RIDGED, 0.0), true],
		["ridged w1", _noise_case(FastNoiseLite.TYPE_PERLIN, FastNoiseLite.FRACTAL_RIDGED, 1.0), true],
		["ridged w-1", _noise_case(FastNoiseLite.TYPE_PERLIN, FastNoiseLite.FRACTAL_RIDGED, -1.0), false],
		["ridged w3", _noise_case(FastNoiseLite.TYPE_PERLIN, FastNoiseLite.FRACTAL_RIDGED, 3.0), false],
		["ping-pong w0", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_PING_PONG, 0.0), false],
		["ping-pong w0.5", _noise_case(FastNoiseLite.TYPE_SIMPLEX, FastNoiseLite.FRACTAL_PING_PONG, 0.5), false],
	]
	for c in cases:
		var label: String = c[0]
		var noise: Noise = c[1]
		var expected: bool = c[2]
		var shared := VoxelDensitySource.has_unit_noise_bound(noise)
		assert_eq(shared, expected, "shared helper: %s" % label)
		assert_eq(shared, _legacy_has_unit_noise_bound(noise), "matches legacy logic: %s" % label)
		var hd := VoxelHeightmapDensity.new()
		hd.noise = noise
		assert_eq(hd._has_unit_noise_bound(), expected, "VoxelHeightmapDensity: %s" % label)
