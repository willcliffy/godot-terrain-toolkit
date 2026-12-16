extends ToolkitTestCase
## Tests for HeightmapSource, NoiseHeightmapSource, and ImageHeightmapSource.

const NoiseSourceScript := preload("res://addons/terrain_heightmap/noise_heightmap_source.gd")
const ImageSourceScript := preload("res://addons/terrain_heightmap/image_heightmap_source.gd")


func test_noise_determinism_and_normal() -> void:
	var n1 := FastNoiseLite.new()
	n1.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n1.seed = 4242
	n1.frequency = 0.015
	n1.fractal_type = FastNoiseLite.FRACTAL_FBM
	n1.fractal_octaves = 4

	var n2 := FastNoiseLite.new()
	n2.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n2.seed = 4242
	n2.frequency = 0.015
	n2.fractal_type = FastNoiseLite.FRACTAL_FBM
	n2.fractal_octaves = 4

	var s1 := NoiseSourceScript.new()
	s1.noise = n1
	s1.amplitude = 18.0
	s1.base_height = 5.0

	var s2 := NoiseSourceScript.new()
	s2.noise = n2
	s2.amplitude = 18.0
	s2.base_height = 5.0

	assert_false(s1.has_finite_bounds(), "noise source should be unbounded")
	assert_eq(s1.get_bounds_rect(), Rect2(), "noise source bounds rect should be empty")

	for p in [Vector2(0.0, 0.0), Vector2(37.5, -19.25), Vector2(-120.0, 88.4)]:
		var h1 := s1.sample_height(p.x, p.y)
		var h2 := s2.sample_height(p.x, p.y)
		assert_near(h1, h2, 0.0001, "identical noise settings should be deterministic at %s" % p)
		var expected := 5.0 + 18.0 * n1.get_noise_2d(p.x, p.y)
		assert_near(h1, expected, 0.0001, "height should match base + amplitude * noise")

		var normal := s1.sample_normal(p.x, p.y, 0.5)
		assert_near(normal.length(), 1.0, 0.001, "sample_normal should be unit length")
		assert_gt(normal.y, 0.0, "heightfield normal should point upward")


func test_noise_snapshot_isolation() -> void:
	var fnl := FastNoiseLite.new()
	fnl.seed = 777
	fnl.frequency = 0.02

	var src := NoiseSourceScript.new()
	src.noise = fnl
	src.amplitude = 20.0
	src.base_height = 3.0

	var before := src.sample_height(15.0, -28.0)
	var snap := src.snapshot()
	assert_true(snap != src, "snapshot must return a new instance")

	src.amplitude = 999.0
	src.base_height = -400.0
	fnl.seed = 123456

	assert_near(snap.sample_height(15.0, -28.0), before, 0.0001, "snapshot must stay isolated from noise/param edits")


func test_image_bilinear_interpolation_accuracy() -> void:
	var img := Image.create(2, 2, false, Image.FORMAT_RF)
	img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 1.0))
	img.set_pixel(1, 0, Color(1.0, 0.0, 0.0, 1.0))
	img.set_pixel(0, 1, Color(0.5, 0.0, 0.0, 1.0))
	img.set_pixel(1, 1, Color(0.5, 0.0, 0.0, 1.0))

	var src := ImageSourceScript.new()
	src.image = img
	src.terrain_size = Vector2(100.0, 100.0)
	src.max_height = 20.0
	src.base_height = 10.0
	src.wrap_mode = ImageSourceScript.WrapMode.CLAMP

	# Exact corners
	assert_near(src.sample_height(-50.0, -50.0), 10.0, 0.001, "top-left corner")
	assert_near(src.sample_height(50.0, -50.0), 30.0, 0.001, "top-right corner")
	assert_near(src.sample_height(-50.0, 50.0), 20.0, 0.001, "bottom-left corner")
	assert_near(src.sample_height(50.0, 50.0), 20.0, 0.001, "bottom-right corner")

	# Edge midpoint and center bilinear averages
	assert_near(src.sample_height(0.0, -50.0), 20.0, 0.001, "top edge midpoint")
	assert_near(src.sample_height(-25.0, -50.0), 15.0, 0.001, "top edge quarter")
	assert_near(src.sample_height(0.0, 0.0), 20.0, 0.001, "center bilinear average of 4 corners")


func test_image_clamp_vs_repeat_wrap() -> void:
	var img := Image.create(4, 4, false, Image.FORMAT_RF)
	for z in 4:
		for x in 4:
			var val := float(x + z * 4) / 15.0
			img.set_pixel(x, z, Color(val, val, val, 1.0))

	var src := ImageSourceScript.new()
	src.image = img
	src.terrain_size = Vector2(100.0, 100.0)
	src.max_height = 30.0
	src.base_height = 0.0
	src.wrap_mode = ImageSourceScript.WrapMode.CLAMP

	assert_true(src.has_finite_bounds(), "CLAMP image source should report finite bounds")
	assert_eq(src.get_bounds_rect(), Rect2(Vector2(-50.0, -50.0), Vector2(100.0, 100.0)), "bounds rect should match centered terrain_size")
	assert_near(src.sample_height(250.0, -50.0), src.sample_height(50.0, -50.0), 0.001, "CLAMP +X edge")
	assert_near(src.sample_height(-250.0, 250.0), src.sample_height(-50.0, 50.0), 0.001, "CLAMP -X/+Z corner")

	src.wrap_mode = ImageSourceScript.WrapMode.REPEAT
	assert_false(src.has_finite_bounds(), "REPEAT image source tiles infinitely")
	for p in [Vector2(-25.0, -10.0), Vector2(12.5, 33.0), Vector2(0.0, 0.0)]:
		var h0 := src.sample_height(p.x, p.y)
		var h1 := src.sample_height(p.x + 100.0, p.y - 200.0)
		var h2 := src.sample_height(p.x - 300.0, p.y + 100.0)
		assert_near(h0, h1, 0.001, "REPEAT should tile periodically (+100, -200)")
		assert_near(h0, h2, 0.001, "REPEAT should tile periodically (-300, +100)")


func test_image_texture_snapshot_isolation() -> void:
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.25, 0.25, 0.25, 1.0))
	var tex := ImageTexture.create_from_image(img)

	var src := ImageSourceScript.new()
	src.texture = tex
	src.terrain_size = Vector2(40.0, 40.0)
	src.max_height = 16.0
	src.base_height = 2.0

	var before := src.sample_height(0.0, 0.0)
	assert_near(before, 2.0 + 0.25 * 16.0, 0.07, "RGBA8 texture luminance conversion")

	var snap := src.snapshot()
	img.fill(Color(1.0, 1.0, 1.0, 1.0))
	tex.update(img)
	src.texture = tex
	src.max_height = 500.0
	src.base_height = 100.0

	assert_near(snap.sample_height(0.0, 0.0), before, 0.001, "image snapshot must stay isolated from texture/param edits")
