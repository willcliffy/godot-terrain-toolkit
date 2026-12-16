extends SceneTree
## Windowed Vulkan Forward+ benchmark for VoxelMarchingCubesGPU.
## Run: .\godot.ps1 --path . --script res://tests/voxels/windowed/bench_voxels_gpu.gd ['--' --out=path.json]


func _initialize() -> void:
	_run()


func _run() -> void:
	DisplayServer.window_set_size(Vector2i(320, 240))
	var out_path := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			out_path = arg.substr("--out=".length())

	var results: Array[Dictionary] = []
	results.append(await _bench_config(32, 4, 24, 128))
	results.append(await _bench_config(64, 4, 8, 128))

	print("\nGPU BENCHMARKS COMPLETE:")
	for r in results:
		print("  chunk=%d budget=%dMiB -> slots=%d (slot_vram=%.2fMiB) wall=%.2fms throughput=%.1f chunks/s tris=%d" % [
			int(r["chunk_voxels"]),
			int(r["budget_mib"]),
			int(r["allocated_slots"]),
			float(r["slot_vram_mib"]),
			float(r["wall_ms"]),
			float(r["chunks_per_sec"]),
			int(r["total_tris"]),
		])

	if not out_path.is_empty():
		var abs_out := ProjectSettings.globalize_path(out_path) if out_path.begins_with("res://") else out_path
		DirAccess.make_dir_recursive_absolute(abs_out.get_base_dir())
		var f := FileAccess.open(abs_out, FileAccess.WRITE)
		if f != null:
			f.store_string(JSON.stringify({"results": results}, "\t"))
			f.close()

	quit(0)


func _bench_config(chunk_voxels: int, requested_batch: int, num_chunks: int, budget_mib: int) -> Dictionary:
	var gpu := VoxelMarchingCubesGPU.create(chunk_voxels, requested_batch, budget_mib)
	if gpu == null:
		return {
			"chunk_voxels": chunk_voxels,
			"budget_mib": budget_mib,
			"allocated_slots": 0,
			"wall_ms": 0.0,
			"chunks_per_sec": 0.0,
			"total_tris": 0,
		}

	var alloc_slots: int = gpu.total_slot_count() if gpu.has_method("total_slot_count") else gpu.free_slot_count()
	var slot_vram_mib: float = float(gpu.bytes_per_slot()) / float(1024 * 1024) if gpu.has_method("bytes_per_slot") else 0.0
	var d := chunk_voxels + 3
	var density := PackedFloat32Array()
	density.resize(d * d * d)
	var center := float(d - 1) * 0.5
	var rad := float(chunk_voxels) * 0.35
	var idx := 0
	for z in d:
		var dz := float(z) - center
		for y in d:
			var dy := float(y) - center
			for x in d:
				var dx := float(x) - center
				density[idx] = rad - sqrt(dx * dx + dy * dy + dz * dz)
				idx += 1

	# Warmup 1 chunk
	gpu.dispatch([["warmup", density]], 0.0, 1.0)
	while gpu.free_slot_count() == 0 or (gpu.has_method("is_busy") and gpu.is_busy()):
		gpu.collect()
		await process_frame

	var remaining := num_chunks
	var collected := 0
	var total_tris := 0
	var job_id := 0
	var t0 := Time.get_ticks_usec()
	while collected < num_chunks:
		var res := gpu.collect()
		for item in res:
			collected += 1
			total_tris += (item[1] as PackedVector3Array).size() / 3
		while remaining > 0 and gpu.free_slot_count() > 0:
			var count := mini(remaining, gpu.free_slot_count())
			var batch := []
			for _i in count:
				batch.append(["c_%d" % job_id, density])
				job_id += 1
			remaining -= count
			gpu.dispatch(batch, 0.0, 1.0)
		await process_frame
	var wall_ms := float(Time.get_ticks_usec() - t0) / 1000.0
	gpu.release()

	return {
		"chunk_voxels": chunk_voxels,
		"budget_mib": budget_mib,
		"allocated_slots": alloc_slots,
		"slot_vram_mib": snappedf(slot_vram_mib, 0.02),
		"wall_ms": snappedf(wall_ms, 0.01),
		"chunks_per_sec": snappedf(float(num_chunks) / maxf(wall_ms / 1000.0, 1e-6), 0.1),
		"total_tris": total_tris,
	}
