extends ToolkitTestCase

const PlanetTestHost := preload("planet_test_host.gd")
const DVec3 := VoxelPlanet.DVec3

const PALETTE := [&"color_low", &"color_mid", &"color_high", &"color_peak", &"color_steep"]
const WAIT_SECONDS := 10.0

class UnboundedConfig extends VoxelPlanetConfig:
	func make_density() -> VoxelPlanetDensity:
		var result := super.make_density()
		(result.surface_noise as FastNoiseLite).noise_type = FastNoiseLite.TYPE_CELLULAR
		return result

func _small_config(airless: bool) -> VoxelPlanetConfig:
	var config := VoxelPlanetConfig.new()
	config.seed = 11
	config.radius = 1500.0
	config.surface_noise_frequency = 0.00021
	config.surface_noise_octaves = 4
	config.surface_amplitude = 40.0
	config.detail_noise_frequency = 0.0045
	config.detail_amplitude = 2.0
	config.color_low = Color(0.37, 0.14, 0.11, 1)
	config.color_mid = Color(0.78, 0.36, 0.19, 1)
	config.color_high = Color(0.93, 0.66, 0.38, 1)
	config.color_steep = Color(0.46, 0.235, 0.17, 1)
	config.color_peak = Color(1, 0.84, 0.6, 1)
	config.mid_grid = 16
	config.terrain_settings.chunk_voxels = 16
	config.terrain_settings.voxel_size = 4.0
	config.terrain_settings.view_distance = 2
	config.has_atmosphere = not airless
	config.atmosphere_color = Color(1, 0.6, 0.32, 1)
	config.atmosphere_height = 250.0
	config.atmosphere_density = 1.05
	return config

func _world(config: VoxelPlanetConfig) -> VoxelPlanet:
	var host := PlanetTestHost.new()
	scene_root.add_child(host)
	var viewer := Node3D.new()
	host.add_child(viewer)
	host.set_viewer(viewer)
	var p := VoxelPlanet.new()
	p.config = config
	host.add_child(p)
	host.register_planet(p, DVec3.new())
	host.teleport_viewer(DVec3.new(0.0, 0.0, 50000.0))
	return p

func _sample_keys(p: VoxelPlanet) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	var terrain := p.near_terrain()
	if terrain != null:
		for key in terrain._chunks:
			if terrain._chunks[key].mesh != null:
				keys.append(key)
				if keys.size() == 4:
					break
	return keys

func _check_vertices(p: VoxelPlanet, keys: Array[Vector3i], move: String) -> void:
	var terrain := p.near_terrain()
	for key in keys:
		var chunk := terrain._chunks[key].mesh
		var vertices: PackedVector3Array = chunk.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		var chunk_to_planet := p.world_to_planet() * chunk.global_transform
		for i in [0, vertices.size() >> 1, vertices.size() - 1]:
			var expected := terrain.chunk_origin(key) + vertices[i]
			var actual := chunk_to_planet * vertices[i]
			assert_true(actual.distance_to(expected) <= 0.001, "%s, chunk %s, vertex %d" % [move, key, i])

func test_world_to_planet_maps_chunk_vertices() -> void:
	var p := _world(_small_config(true))
	var host := p.get_parent() as PlanetTestHost
	p.rotate_z(0.37)
	host.teleport_viewer(DVec3.new(0.0, 0.0, 1515.0))
	if not assert_true(await wait_until(func(): return _sample_keys(p).size() >= 4, WAIT_SECONDS),
			"near terrain produced four distinct chunk meshes"):
		return
	var keys := _sample_keys(p)
	_check_vertices(p, keys, "initial")
	p.viewer.position += Vector3(31.0, 12.0, -7.0)
	host.rebase()
	_check_vertices(p, keys, "rebase")
	host.teleport_viewer(DVec3.new(1420.0, -410.0, -150.0))
	_check_vertices(p, keys, "teleport")

func _check_uniforms(p: VoxelPlanet, move: String) -> void:
	var expected := Projection(p.global_transform.affine_inverse())
	for layer in 3:
		var transform_uniform: Variant = p.surface_material(layer).get_shader_parameter("world_to_planet")
		assert_eq(transform_uniform, expected, "%s, layer %d" % [move, layer])

func test_uniform_updated_on_move() -> void:
	var p := _world(_small_config(true))
	var host := p.get_parent() as PlanetTestHost
	host.drive_lod = false
	await wait_frames(1)
	p.viewer.position = Vector3(24.5, -85.0, 9.0)
	host.rebase()
	await wait_frames(1)
	_check_uniforms(p, "rebase")
	host.teleport_viewer(DVec3.new(-1234.0, 56.0, 78.0))
	await wait_frames(1)
	_check_uniforms(p, "teleport")
	p.position = Vector3(234.0, -311.0, 416.0)
	p.rotate_y(0.45)
	await wait_frames(1)
	_check_uniforms(p, "direct move")

func test_material_layers() -> void:
	var p := _world(_small_config(false))
	var host := p.get_parent() as PlanetTestHost
	p.update_lod(host.player_offset(p), host)
	var materials: Array[ShaderMaterial] = []
	for layer in 3:
		var material := p.surface_material(layer)
		assert_true(not materials.has(material), "layer %d has its own material" % layer)
		materials.append(material)
		assert_eq(material.shader, materials[0].shader, "all layers use the same shader")
		assert_eq(material.get_shader_parameter("layer"), layer, "layer index")
		assert_eq(material.get_shader_parameter("flat_mode"), layer == VoxelPlanet.LAYER_FAR, "far palette mode")
		for uniform_name in PALETTE:
			assert_eq(material.get_shader_parameter(uniform_name), p.config.get(uniform_name),
					"layer %d uses configured %s" % [layer, uniform_name])

func test_airless_has_no_shell() -> void:
	for airless in [true, false]:
		var p := _world(_small_config(airless))
		var host := p.get_parent() as PlanetTestHost
		for pair in [[&"far", 50000.0], [&"mid", 20000.0], [&"near", 1515.0]]:
			var tier: StringName = pair[0]
			host.teleport_viewer(DVec3.new(0.0, 0.0, pair[1]))
			if not assert_true(await wait_until(func(): return p.current_tier() == tier, WAIT_SECONDS),
					"reached %s with airless=%s" % [tier, airless]):
				return
			var shell := p.get_node_or_null("Atmosphere") as MeshInstance3D
			if airless:
				assert_eq(shell, null, "%s has no airless shell" % tier)
			elif assert_true(shell != null, "%s has an atmosphere node" % tier):
				assert_true(shell.is_visible_in_tree() and shell.mesh != null, "visible shell in %s" % tier)

func test_shell_radius() -> void:
	var p := VoxelPlanet.new()
	scene_root.add_child(p)
	for proven in [true, false]:
		var config := VoxelPlanetConfig.new() if proven else UnboundedConfig.new()
		config.radius = 1000.0
		config.surface_amplitude = -80.0
		config.detail_amplitude = 12.0
		config.terrain_settings.iso_level = -2.0
		config.has_atmosphere = true
		var density := config.make_density()
		assert_eq(density.has_proven_bounds(), proven, "fixture bound")
		var top := config.radius + absf(config.surface_amplitude)
		if proven:
			top = density.surface_radius_bounds(config.terrain_settings.iso_level).y
		p.config = config
		p.auto_regenerate = true
		for height in [5.0, 500.0]:
			config.atmosphere_height = height
			config.emit_changed()
			var expected := maxf(config.radius + height, top + 0.01 * config.radius)
			var node := p.get_node_or_null("Atmosphere") as MeshInstance3D
			if not assert_true(node != null and node.mesh is SphereMesh, "shell has sphere geometry"):
				return
			var sphere := node.mesh as SphereMesh
			assert_near(p.atmosphere_radius(), expected, 0.001, "shared atmosphere radius")
			assert_near(sphere.radius, expected, 0.001, "shell equatorial radius")
			assert_near(sphere.height * 0.5, expected, 0.001, "shell polar radius")
			assert_true(sphere.radius > top, "shell clears the terrain")

func _check_shader(shader: Shader, required: Array) -> void:
	var material := ShaderMaterial.new()
	material.shader = shader
	assert_true(not material.shader.code.is_empty(), "shader source present")
	var names: Array[StringName] = []
	for uniform_info in material.shader.get_shader_uniform_list():
		names.append(uniform_info.name)
	for uniform_name in required:
		assert_true(names.has(uniform_name), "%s declares %s" % [shader.resource_path, uniform_name])

func test_shaders_compile() -> void:
	_check_shader(VoxelPlanet.SURFACE_SHADER, [&"world_to_planet", &"hide_center", &"hide_radius", &"flat_mode"])
	_check_shader(VoxelPlanet.ATMOSPHERE_SHADER, [&"atmosphere_color", &"atmosphere_density"])
