# `terrain_wfc` — Pure-GDScript Chunked 3D Wave Function Collapse

Self-contained Godot 4.7+ addon for deterministic, chunked 3D Wave Function Collapse (WFC) terrain and modular architecture generation. Uses a flattened 1D cell grid with lazy min-entropy buckets, byte-popcount bitmask AC-3 propagation, overlapping chunk transitions, bounded contradiction retry/recovery, optional `WorkerThreadPool` async solving, incremental `MultiMeshInstance3D`-batched `live_mode`, and a clean-room Godot-native `WfcAdjacencyBuilder`.

![Terrain & Castle Overview](../../docs/screenshots/wfc/terrain_castle_overview.png)

## Quickstart

1. Copy `addons/terrain_wfc/` into your project's `addons/` folder and enable **Terrain WFC** in **Project -> Project Settings -> Plugins**.
2. Create a `WfcTileset` resource and populate its `modules` with `WfcModule` resources (each specifying a `mesh` or `scene`, `weight`, `allow_rotations`, 6-face socket tags, and optional `constrain_to` / `constrain_from` boundary constraints).
3. Click **Rebuild Adjacency** in the `WfcTileset` Inspector (or call `tileset.rebuild_from_modules()` from script) to expand Y-rotations (`0°`/`90°`/`180°`/`270°`) and compile 6-direction `valid_neighbors`.
4. Add a `WfcTerrain` (`Node3D`) to your scene, assign `tileset`, configure `map_size`, `chunk_size`, `chunk_overlap`, and `seed`, and run (or click **Regenerate In Editor**).

## Public Classes

| Class | Base | Purpose |
| :--- | :--- | :--- |
| `WfcTerrain` | `Node3D` | Main generator node: chunked solving, `live_mode`, `WorkerThreadPool` async, `MultiMesh` batching, trimesh collision |
| `WfcTileset` | `Resource` | Holds `modules`, compiled `prototypes`, `cell_size`, `load_from_json()`, and Inspector rebuild trigger |
| `WfcModule` | `Resource` | Authoring unit: `id`, `mesh`/`scene`, `weight`, `allow_rotations`, 6-face socket tags, boundary constraints |
| `WfcPrototype` | `Resource` | Oriented prototype (`mesh_rotation` 0..3) and precomputed 6-direction `valid_neighbors` |
| `WfcAdjacencyBuilder` | `RefCounted` | Clean-room Godot-native adjacency builder (Socket/Face-Tag Mode & Mesh-Boundary Matching Mode) |

## Godot-Native Adjacency Builder (`WfcAdjacencyBuilder`)

`WfcAdjacencyBuilder` removes any dependency on external 3D tools (such as Blender scripts) by computing adjacency rules directly inside Godot in two ways:

1. **Socket / Face-Tag Mode (`build_from_modules(modules)`):**
   - Rotates horizontal faces (`pos_x`, `neg_z`, `neg_x`, `pos_z`) around `+Y` by `0°`, `90°`, `180°`, and `270°`.
   - Matches **symmetric** tags (e.g. `"grass"` <-> `"grass"`).
   - Matches **paired / directional** tags for asymmetric profiles (e.g. `"cliff_L"` <-> `"cliff_R"`, `"edge:a"` <-> `"edge:b"`, `"slope+"` <-> `"slope-"`).
   - Preserves optional `@k` vertical orientation tags on `pos_y` / `neg_y` across rotations.

2. **Automatic Mesh-Boundary Matching Mode (`infer_face_signatures_from_meshes(modules, cell_size, tolerance)` / `WfcTileset.adjacency_mode`):**
   - Extracts surface triangle vertices/edges lying on each of the 6 unit-cell faces (`±X`, `±Y`, `±Z`) of a module's `Mesh` or `PackedScene`.
   - Quantizes and canonicalizes boundary edge loops and face caps (removing interior triangulation diagonals).
   - Non-mutating by default: returns `{WfcModule -> PackedStringArray(6)}` (used directly by `WfcTileset.rebuild_from_modules()` when `adjacency_mode == 1`) without overwriting manual socket fields on `WfcModule`. Use `WfcAdjacencyBuilder.bake_inferred_tags_to_modules()` when you want to write inferred tags back onto `WfcModule` assets.

3. **JSON Import (`WfcTileset.load_from_json(json_text)`):**
   - Loads pre-baked `prototype_data.json` files compatible with the `posX`/`negX`/`posY`/`negY`/`posZ`/`negZ` + `valid_neighbours` + `constrain_to`/`constrain_from` schema.

## Key Exported Properties & Signals (`WfcTerrain`)

- `tileset: WfcTileset` — Tileset resource containing compiled prototypes.
- `map_size: Vector3i = Vector3i(12, 5, 12)` — Grid dimensions in cells.
- `chunk_size: Vector3i = Vector3i(6, 5, 6)` — Solver chunk dimensions.
- `chunk_overlap: int = 2` — Overlapping cell band reset and re-propagated across chunk transitions.
- `seed: int = 1042` — Deterministic RNG seed.
- `max_retries: int = 16` / `max_map_retries: int = 6` — Bounded per-chunk retry attempts and full-map seed retries on contradiction.
- `live_mode: bool = false` / `steps_per_frame: int = 14` — Step-by-step live collapse visualization using per-mesh `MultiMeshInstance3D` batches and incremental `LiveEntropyPreview`.
- `use_worker_thread: bool = false` — Runs full synchronous solve off-thread via `WorkerThreadPool` when not in `live_mode` or headless.
- `generate_collision: bool = true`, `collision_layer: int = 1`, `collision_mask: int = 1` — Per-chunk `StaticBody3D` / `ConcavePolygonShape3D` trimesh collider settings.
- `preview_in_editor: bool = false`, `auto_regenerate: bool = false`, `regenerate_trigger: bool = false` — `@tool` editor preview and `tileset` reactivity controls.
- `WfcTileset.adjacency_mode` (`"Manual Socket Tags"` / `"Infer From Meshes"`) & `inference_tolerance: float = 0.01` — Inspector selector for `rebuild_from_modules()`.
- Signals: `regenerated()`, `chunk_completed(chunk_index: int)`, `cells_changed(changes: Array)`, `generation_completed(success: bool)`.

## Screenshots

| Terrain & Castle Overview | Close-Up Detail | Alternate Seed |
| :---: | :---: | :---: |
| ![Overview](../../docs/screenshots/wfc/terrain_castle_overview.png) | ![Close-Up](../../docs/screenshots/wfc/terrain_castle_closeup.png) | ![Alternate Seed](../../docs/screenshots/wfc/alternate_seed.png) |
