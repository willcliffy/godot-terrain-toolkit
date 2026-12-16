extends SceneTree

## Terrain generation/streaming benchmark (informational; manual script).
## Run: .\godot.ps1 --headless --path . --script res://tests/hex/bench_hex.gd

func _init() -> void:
	_run()


func _run() -> void:
	await process_frame

	var terrain := HexTerrain.new()
	terrain.load_radius = 120.0
	terrain.unload_radius = 200.0
	terrain.max_chunk_builds_per_frame = 100000
	terrain.lod_distances = PackedFloat32Array()
	terrain.tree_mesh = BoxMesh.new()
	var tn := FastNoiseLite.new()
	tn.seed = 99
	terrain.tree_noise = tn
	terrain.tree_density = 0.3

	var road := HexRoadPath3D.new()
	var curve := Curve3D.new()
	curve.add_point(Vector3(-100, 0, 0))
	curve.add_point(Vector3(0, 0, 30))
	curve.add_point(Vector3(100, 0, 0))
	road.curve = curve
	terrain.add_child(road)

	var zone := HexFlattenZone3D.new()
	zone.radius = 15.0
	zone.position = Vector3(-30, 0, -40)
	terrain.add_child(zone)

	var t0 := Time.get_ticks_usec()
	get_root().add_child(terrain)
	terrain.ensure_noise()
	terrain.reconcile_now()
	var t1 := Time.get_ticks_usec()
	print("initial build: %d chunks in %.1f ms" % [terrain.active_chunk_count(), (t1 - t0) / 1000.0])
	await process_frame

	t0 = Time.get_ticks_usec()
	terrain.smooth = false
	terrain.smooth = true
	t1 = Time.get_ticks_usec()
	print("two full rebakes (smooth toggle x2): %.1f ms" % ((t1 - t0) / 1000.0))

	t0 = Time.get_ticks_usec()
	for i in 1000:
		terrain.reconcile_now()
	t1 = Time.get_ticks_usec()
	print("1000 idle reconciles: %.2f ms" % ((t1 - t0) / 1000.0))

	t0 = Time.get_ticks_usec()
	zone.position = Vector3(40, 0, 40)
	await process_frame
	t1 = Time.get_ticks_usec()
	print("zone move + frame: %.1f ms" % ((t1 - t0) / 1000.0))

	t0 = Time.get_ticks_usec()
	road.curve.set_point_position(1, Vector3(0, 0, -20))
	await process_frame
	t1 = Time.get_ticks_usec()
	print("road edit + frame: %.1f ms" % ((t1 - t0) / 1000.0))

	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	t0 = Time.get_ticks_usec()
	var acc := 0.0
	for i in 20000:
		acc += terrain.surface_height(rng.randf_range(-100, 100), rng.randf_range(-100, 100))
	t1 = Time.get_ticks_usec()
	print("20000 surface_height queries: %.1f ms (checksum %f)" % [(t1 - t0) / 1000.0, acc])

	quit(0)
