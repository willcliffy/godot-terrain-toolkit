extends RefCounted
class_name VoxelMarchingCubesCPU
## CPU marching cubes, used for collision (and as a mesh fallback when no GPU is available).
##
## The render density grid has n + 3 samples per axis for a chunk of n voxels.
## Grid index g corresponds to voxel corner g - 1 so the GPU mesher can compute
## gradient normals at chunk borders. Collision can use a compact grid instead.

const CORNERS: Array[Vector3i] = [
	Vector3i(0, 0, 0), Vector3i(1, 0, 0), Vector3i(1, 0, 1), Vector3i(0, 0, 1),
	Vector3i(0, 1, 0), Vector3i(1, 1, 0), Vector3i(1, 1, 1), Vector3i(0, 1, 1),
]

## Returns triangle vertices (3 per triangle) in chunk-local space, marching every
## `stride`th voxel. `n` must be divisible by `stride`. With `padded` disabled,
## density contains only the n / stride + 1 corners per axis used by these cells.
static func march(density: PackedFloat32Array, n: int, stride: int, iso: float, voxel_size: float, padded: bool = true) -> PackedVector3Array:
	var faces := PackedVector3Array()
	if density.is_empty():
		return faces

	var offsets := VoxelMarchingCubesTables.offsets
	var lengths := VoxelMarchingCubesTables.lengths
	var lookup := VoxelMarchingCubesTables.lookup
	var edge_a := VoxelMarchingCubesTables.corner_a
	var edge_b := VoxelMarchingCubesTables.corner_b

	var cells := n / stride
	var d := n + 3 if padded else cells + 1
	var padding := 1 if padded else 0
	var grid_stride := stride if padded else 1
	var index_offsets := PackedInt32Array()
	var position_offsets := PackedVector3Array()
	for c in CORNERS:
		index_offsets.append(grid_stride * (c.x + d * (c.y + d * c.z)))
		position_offsets.append(Vector3(c) * stride * voxel_size)

	var values := PackedFloat32Array()
	values.resize(8)
	var cell_size := stride * voxel_size

	var cap := 64
	faces.resize(cap)
	var write_idx := 0

	for cz in cells:
		for cy in cells:
			var row := padding + d * ((cy * grid_stride + padding) + d * (cz * grid_stride + padding))
			for cx in cells:
				var base := row + cx * grid_stride
				var cube := 0
				for k in 8:
					var v := density[base + index_offsets[k]]
					values[k] = v
					if v < iso:
						cube |= 1 << k
				if cube == 0 or cube == 255:
					continue

				var origin := Vector3(cx, cy, cz) * cell_size
				var start := offsets[cube]
				var end := start + lengths[cube]
				if write_idx + lengths[cube] > cap:
					while write_idx + lengths[cube] > cap:
						cap *= 2
					faces.resize(cap)
				for i in range(start, end):
					var edge := lookup[i]
					var a := edge_a[edge]
					var b := edge_b[edge]
					var t := (iso - values[a]) / (values[b] - values[a])
					faces[write_idx] = origin + position_offsets[a].lerp(position_offsets[b], t)
					write_idx += 1
	faces.resize(write_idx)
	return faces

## Flat per-face normals for faces produced by `march()`.
static func flat_normals(faces: PackedVector3Array) -> PackedVector3Array:
	var normals := PackedVector3Array()
	normals.resize(faces.size())
	for i in range(0, faces.size(), 3):
		var raw := -(faces[i + 1] - faces[i]).cross(faces[i + 2] - faces[i])
		var n := raw.normalized() if raw.length_squared() > 1e-12 else Vector3.UP
		normals[i] = n
		normals[i + 1] = n
		normals[i + 2] = n
	return normals
