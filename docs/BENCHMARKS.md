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

### Flyover Streaming (`tests/hex/bench_hex.gd::bench_flyover_streaming`)
Workload: `HexTerrain` (`chunk_level = 3`, `lod_distances = [140, 320, 680]`, `max_chunk_builds_per_frame = 4`, trees + road + flatten zone), 70 flyover steps + settle.

| Metric | Before (Sync Main-Thread Bake) | After (`WorkerThreadPool` Snapshot Bake) | Delta / Speedup |
| :--- | :--- | :--- | :--- |
| **`median_ms` frame time** | `46.44 ms` | **`7.06 ms`** | **`-84.8%`** (`6.58x` faster) |
| **`p95_ms` frame time** | `57.09 ms` | **`12.24 ms`** | **`-78.6%`** (`4.66x` faster) |
| **`max_ms` peak frame** | `59.84 ms` | **`12.47 ms`** | **`-79.2%`** (`4.80x` faster) |
| **`mean_ms` frame time** | `43.60 ms` | **`7.62 ms`** | **`-82.5%`** |
| **Total settle `wall_ms`** | `3052.23 ms` | **`556.29 ms`** | **`-81.8%`** (`5.49x` faster) |

### Height Memo Eviction Sweep (`tests/hex/bench_hex.gd::bench_memo_eviction_sweep`)
Workload: `22` batches × `4096` unique `surface_height()` lattice queries (`90,112 > 65,536` cap) + `512` hot re-reads per batch.

| Metric | Before (Wholesale `.clear()` at 65,536) | After (Two-Gen `32,768` Warm Rotation) | Delta |
| :--- | :--- | :--- | :--- |
| **`median_ms` batch time** | `33.86 ms` | `28.39 ms` | `-16.2%` |
| **`p95_ms` batch time** | `49.50 ms` | **`30.68 ms`** | **`-38.0%`** |
| **`max_ms` spike batch** | `50.81 ms` | **`33.51 ms`** | **`-34.0%`** |

- `bench_initial_build_and_queries`: `85` chunks sync initial build `109.27 ms` -> `91.27 ms`.

---

## R5: `terrain_wfc` (1D Grid + Entropy Buckets & `live_mode` MultiMesh Batching)

### Synchronous `solve_all()` (`tests/wfc/bench_wfc.gd`)
Workload: `WfcDemoTileset` terrain + castle modules, deterministic fixed seeds (`validate_adjacency() == 0` verified per run).

| Workload | Metric | Before (3D Arrays + Full-Scan + Dict Queue) | After (1D Grid + Entropy Buckets + Byte Popcount LUT) | Speedup / Delta |
| :--- | :--- | :--- | :--- | :--- |
| **`12x5x12` (`5` seeds)** | `median_ms` solve | `328.88 ms` | **`193.98 ms`** | **`-41.0%`** (`1.70x` faster) |
| **`12x5x12` (`5` seeds)** | `mean_ms` solve | `333.34 ms` | **`199.23 ms`** | **`-40.2%`** (`1.67x` faster) |
| **`20x6x20` (`3` seeds)** | `median_ms` solve | `1578.19 ms` | **`775.73 ms`** | **`-50.8%`** (`2.03x` faster) |
| **`20x6x20` (`3` seeds)** | `mean_ms` solve | `1582.58 ms` | **`734.46 ms`** | **`-53.6%`** (`2.15x` faster) |

### Incremental `live_mode` (`tests/wfc/bench_wfc.gd::bench_live_mode`)
Workload: `20x6x20` grid, `chunk_size = (7, 6, 7)`, `steps_per_frame = 60`, `show_uncollapsed_preview = true`.

| Metric | Before (Per-Cell `MeshInstance3D` + Full-Grid Preview Scan) | After (`MultiMeshInstance3D` Batches + Incremental Preview) | Delta / Speedup |
| :--- | :--- | :--- | :--- |
| **`median_ms` frame time** | `27.61 ms` | **`9.85 ms`** | **`-64.3%`** (`2.80x` faster) |
| **`p95_ms` frame time** | `51.00 ms` | **`25.20 ms`** | **`-50.6%`** (`2.02x` faster) |
| **`max_ms` peak frame** | `74.06 ms` | **`46.96 ms`** | **`-36.6%`** (`1.58x` lower peak) |
| **`mean_ms` frame time** | `31.36 ms` | **`12.50 ms`** | **`-60.1%`** (`2.51x` faster) |
| **Total completion `wall_ms`** | `1567.87 ms` | **`774.94 ms`** | **`-50.6%`** (`2.02x` faster) |
| **Visual child nodes** | `730` individual nodes | **`19`** `MultiMeshInstance3D` batches | **`-97.4%`** (`O(unique_meshes)`) |

---

## R6/R7: `terrain_heightmap` & `terrain_clipmap` Baselines

### `terrain_heightmap` (`tests/heightmap/bench_heightmap.gd`)
| Workload | Metrics |
| :--- | :--- |
| **`heightmap_finite_129x129`** (`200x200 m`, `129x129` verts, `HeightMapShape3D`) | `median = 26.29 ms`, `p95 = 26.34 ms`, `max = 26.34 ms`, `20k surface_height() = 8.53 ms` |
| **`heightmap_streamed_flyover`** (`50` steps, `load_radius = 192 m`, `uploads_per_frame = 4`) | `median = 6.90 ms`, `p95 = 6.92 ms`, `max = 6.93 ms`, `wall_ms = 427.81 ms` (`62` chunks) |

### `terrain_clipmap` (`tests/clipmap/bench_clipmap.gd`)
| Workload | Metrics |
| :--- | :--- |
| **`clipmap_regenerate_res64_r5`** (`grid_resolution = 64`, `ring_count = 5`, `HeightMapShape3D`) | Cold mesh build `max = 26.20 ms`, cached rebuild `median = 3.08 ms`, `20k surface_height() = 20.45 ms` |
| **`clipmap_rolling_update`** (`32` rolling snaps + collision updates, `65x65` shape) | `median = 3.06 ms`, `p95 = 3.30 ms`, `max = 3.40 ms` (`mean = 2.99 ms`) |
