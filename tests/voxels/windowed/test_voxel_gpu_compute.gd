extends SceneTree
## Windowed GPU compute verification for VoxelMarchingCubesGPU & VoxelTerrain.
## Run with:
##   .\godot.ps1 --path . --script res://tests/voxels/windowed/test_voxel_gpu_compute.gd

const FIXTURES := [
	"res://tests/voxels/fixtures/planar_heightmap.tscn",
	"res://tests/voxels/fixtures/planar_noise3d.tscn",
]


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	# 1. Direct VoxelMarchingCubesGPU compute dispatch test on a heightmap chunk
	var n := 16
	var voxel_size := 1.0
	var iso := 0.0
	var hm := VoxelHeightmapDensity.new()
	hm.base_height = 8.0
	hm.amplitude = 6.0

	var grid_dim := n + 3
	var density := hm.fill(Vector3(-voxel_size, -voxel_size, -voxel_size), voxel_size, Vector3i(grid_dim, grid_dim, grid_dim), iso)
	if density.is_empty():
		_fail("heightmap density grid unexpectedly empty")
		return

	var gpu := VoxelMarchingCubesGPU.create(n, 2, 32)
	if gpu == null:
		_fail("VoxelMarchingCubesGPU.create returned null (no RenderingDevice or shader compile failed)")
		return

	gpu.dispatch([["direct_chunk", density]], iso, voxel_size)
	var results := []
	var deadline := Time.get_ticks_msec() + 10000
	while results.is_empty() and Time.get_ticks_msec() < deadline:
		results = gpu.collect()
		if results.is_empty():
			await process_frame

	if results.is_empty():
		gpu.release()
		_fail("VoxelMarchingCubesGPU.collect timed out")
		return

	var positions: PackedVector3Array = results[0][1]
	var normals: PackedVector3Array = results[0][2]
	if positions.is_empty() or positions.size() % 3 != 0:
		gpu.release()
		_fail("invalid GPU vertex count: %d" % positions.size())
		return
	if normals.size() != positions.size():
		gpu.release()
		_fail("normals count %d != positions count %d" % [normals.size(), positions.size()])
		return

	for i in positions.size():
		var p := positions[i]
		var nrm := normals[i]
		if not p.is_finite() or not nrm.is_finite():
			gpu.release()
			_fail("non-finite vertex/normal at index %d" % i)
			return
		if absf(nrm.length() - 1.0) > 1e-3:
			gpu.release()
			_fail("non-unit normal at index %d: len=%f" % [i, nrm.length()])
			return

	print("GPU DIRECT PASS: %d vertices (%d triangles), all finite with unit normals" % [positions.size(), positions.size() / 3])
	gpu.release()

	# 2. Fixture scenes end-to-end on the GPU backend
	for path in FIXTURES:
		var scene := load(path) as PackedScene
		if scene == null:
			_fail("could not load " + path)
			return
		var instance := scene.instantiate()
		root.add_child(instance)
		var camera := instance.get_node("Camera") as Camera3D
		camera.position.y = -20.0
		var terrain := instance.get_node("Terrain") as VoxelTerrain
		var completed: Array[bool] = []
		terrain.chunk_mesh_completed.connect(func(_key: Vector3i, geometry: bool): completed.append(geometry))
		var fix_deadline := Time.get_ticks_msec() + 30000
		while not completed.has(true) and Time.get_ticks_msec() < fix_deadline:
			await process_frame
		var geometry_count := 0
		for has_geometry in completed:
			if has_geometry:
				geometry_count += 1
		if completed.is_empty() or geometry_count == 0 or terrain.meshing_backend() != "gpu":
			_fail("%s backend=%s completed=%d geometry=%d" % [path, terrain.meshing_backend(), completed.size(), geometry_count])
			return
		print("WINDOWED FIXTURE PASS path=%s backend=gpu completed=%d geometry=%d" % [path, completed.size(), geometry_count])
		instance.queue_free()
		await process_frame

	quit(0)


func _fail(reason: String) -> void:
	push_error("WINDOWED VOXEL GPU TEST FAILED: " + reason)
	quit(1)
