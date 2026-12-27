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
	var o1 := grid_stride
	var o2 := grid_stride * (1 + d * d)
	var o3 := grid_stride * (d * d)
	var o4 := grid_stride * d
	var o5 := grid_stride * (1 + d)
	var o6 := grid_stride * (1 + d + d * d)
	var o7 := grid_stride * (d + d * d)

	var cell_size := stride * voxel_size
	var position_offsets := PackedVector3Array([
		Vector3(0.0, 0.0, 0.0),
		Vector3(cell_size, 0.0, 0.0),
		Vector3(cell_size, 0.0, cell_size),
		Vector3(0.0, 0.0, cell_size),
		Vector3(0.0, cell_size, 0.0),
		Vector3(cell_size, cell_size, 0.0),
		Vector3(cell_size, cell_size, cell_size),
		Vector3(0.0, cell_size, cell_size),
	])

	var values := PackedFloat32Array()
	values.resize(8)

	var cap := 256
	faces.resize(cap)
	var write_idx := 0

	for cz in cells:
		var z_off := d * (cz * grid_stride + padding)
		var fz := float(cz) * cell_size
		for cy in cells:
			var row := padding + d * ((cy * grid_stride + padding) + z_off)
			var fy := float(cy) * cell_size
			# Preload left X-face corners once per row; slide (v1,v2,v5,v6) -> (v0,v3,v4,v7) across cx.
			var v0 := density[row]
			var v3 := density[row + o3]
			var v4 := density[row + o4]
			var v7 := density[row + o7]
			var left_bits := (1 if v0 < iso else 0) \
				| (8 if v3 < iso else 0) \
				| (16 if v4 < iso else 0) \
				| (128 if v7 < iso else 0)
			var base := row
			var fx := 0.0
			for cx in cells:
				var v1 := density[base + o1]
				var v2 := density[base + o2]
				var v5 := density[base + o5]
				var v6 := density[base + o6]
				var right_bits := (2 if v1 < iso else 0) \
					| (4 if v2 < iso else 0) \
					| (32 if v5 < iso else 0) \
					| (64 if v6 < iso else 0)
				var cube := left_bits | right_bits
				if cube != 0 and cube != 255:
					values[0] = v0
					values[1] = v1
					values[2] = v2
					values[3] = v3
					values[4] = v4
					values[5] = v5
					values[6] = v6
					values[7] = v7
					var origin := Vector3(fx, fy, fz)
					var start := offsets[cube]
					var tri_verts := lengths[cube]
					var end := start + tri_verts
					if write_idx + tri_verts > cap:
						while write_idx + tri_verts > cap:
							cap *= 2
						faces.resize(cap)
					for i in range(start, end):
						var edge := lookup[i]
						var a := edge_a[edge]
						var b := edge_b[edge]
						var va := values[a]
						var t := (iso - va) / (values[b] - va)
						faces[write_idx] = origin + position_offsets[a].lerp(position_offsets[b], t)
						write_idx += 1
				v0 = v1
				v3 = v2
				v4 = v5
				v7 = v6
				left_bits = ((right_bits & 34) >> 1) | ((right_bits & 68) << 1)
				base += grid_stride
				fx += cell_size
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
