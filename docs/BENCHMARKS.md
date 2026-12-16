# Godot Terrain Toolkit — Benchmark & Speedup Report

> **Engine:** Godot `4.7.2.stable` (Forward+)
> **CPU Threads:** Detected at runtime by `bench_run.gd`
> **GPU:** Vulkan 1.4 (Forward+ — AMD Radeon RX 6900 XT)

All measurements compare **identical seeds, chunk sizes, and workloads** captured immediately before and immediately after each Phase 2 milestone (`R3`, `R4`, `R5`), plus baseline suites for `terrain_heightmap` and `terrain_clipmap` (`R6`/`R7`).

---

## R3: `terrain_voxels` (CPU Upload Throttling + Dual-Bank GPU Pipelining)

### Headless CPU Fallback Burst (`tests/voxels/bench_voxels.gd`)
Workload: `VoxelNoise3DDensity`, `chunk_voxels = 32`, `view_distance = 2`, `collision_distance = 2`, `collision_stride = 1` (`26` surface chunks).

| Metric | Before (Unthrottled `_drain_results`) | After (`cpu_uploads_per_frame = 2`) | Delta |
| :--- | :--- | :--- | :--- |
| **`p95_ms` frame time** | `20.39 ms` | `9.73 ms` | **`-52.3%`** (`2.10x` lower spike) |
| **`max_ms` peak frame** | `25.69 ms` | `12.80 ms` | **`-50.2%`** (`2.01x` lower peak) |
| **`mean_ms` frame time** | `7.14 ms` | `6.30 ms` | `-11.8%` |
| **`median_ms` frame time** | `6.90 ms` | `6.90 ms` | `0.0%` |
| **Total settle `wall_ms`** | `207.21 ms` | `182.71 ms` | `-11.8%` |

### Windowed Vulkan GPU Compute (`tests/voxels/windowed/bench_voxels_gpu.gd`)
Workload: `VoxelMarchingCubesGPU` multi-batch sphere surface dispatch under `128 MiB` budget.

| Workload | Metric | Before (Single-Bank, 5 tris/vox) | After (Dual-Bank + 2 tris/vox + Reused Staging) | Speedup / Delta |
| :--- | :--- | :--- | :--- | :--- |
| **`chunk_voxels = 32` (`24` chunks)** | Throughput | `231.1 chunks/s` (`103.86 ms`) | **`379.0 chunks/s`** (`63.32 ms`) | **`+64.0%`** (`1.64x`) |
| **`chunk_voxels = 32` (`24` chunks)** | Allocated slots / VRAM | `4` slots (`~11.8 MiB/slot`) | `8` slots in 2 banks (`4.66 MiB/slot`) | **`-60.5% VRAM/slot`** |
| **`chunk_voxels = 64` (`8` chunks)** | Throughput | `53.3 chunks/s` (`150.08 ms`) | **`120.1 chunks/s`** (`66.62 ms`) | **`+125.3%`** (`2.25x`) |
| **`chunk_voxels = 64` (`8` chunks)** | Allocated slots / VRAM | `1` slot (`~94.4 MiB/slot`) | **`3` slots in 2 banks** (`37.14 MiB/slot`) | **`3x` concurrency, `-60.7% VRAM/slot`** |

---

## R4: `terrain_hex` (Async `WorkerThreadPool` Baking & Bounded Height Memo)

*Pending execution of R4.*

---

## R5: `terrain_wfc` (1D Grid + Entropy Buckets & `live_mode` MultiMesh Batching)

*Pending execution of R5.*

---

## R6/R7: `terrain_heightmap` & `terrain_clipmap` Baselines

*Pending execution of R6/R7.*
