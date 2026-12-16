extends RefCounted
## Procedural nested-ring clipmap ArrayMesh builder (internal helper).
## Constructs an inner dense grid (level 0) plus concentric 2x-stride hollow rings
## with zero-gap conformal T-junction stitching triangles between LOD boundaries.


class _RingBuffers extends RefCounted:
	var n: int
	var table_side: int
	var half_step: float
	var inv_2n: float
	var ring_meta: Vector2
	var vert_map: PackedInt32Array
	var verts: PackedVector3Array
	var normals: PackedVector3Array
	var uvs: PackedVector2Array
	var uv2s: PackedVector2Array

	func _init(p_n: int, p_half_step: float, p_ring_idx: int, p_step: float) -> void:
		n = p_n
		table_side = 2 * p_n + 1
		half_step = p_half_step
		inv_2n = 1.0 / float(2 * p_n)
		ring_meta = Vector2(float(p_ring_idx), p_step)
		vert_map = PackedInt32Array()
		vert_map.resize(table_side * table_side)
		vert_map.fill(-1)
		verts = PackedVector3Array()
		normals = PackedVector3Array()
		uvs = PackedVector2Array()
		uv2s = PackedVector2Array()

	func get_or_add(gx2: int, gz2: int) -> int:
		var key := (gz2 + n) * table_side + (gx2 + n)
		var existing := vert_map[key]
		if existing >= 0:
			return existing
		var idx := verts.size()
		vert_map[key] = idx
		verts.append(Vector3(float(gx2) * half_step, 0.0, float(gz2) * half_step))
		normals.append(Vector3.UP)
		uvs.append(Vector2(float(gx2 + n) * inv_2n, float(gz2 + n) * inv_2n))
		uv2s.append(ring_meta)
		return idx


## Builds a clipmap ArrayMesh with `ring_count` surfaces (surface L = ring L) and an
## expanded vertical AABB so displaced mountain peaks are never frustum-culled.
static func build(grid_resolution: int, ring_count: int, base_cell_size: float, height_margin: float = 128.0) -> ArrayMesh:
	var n := maxi(8, ((grid_resolution + 3) / 4) * 4)
	var rings := maxi(1, ring_count)
	var cell_size := maxf(0.01, base_cell_size)
	var y_margin := maxf(height_margin, 16.0)

	var mesh := ArrayMesh.new()
	_add_inner_grid(mesh, n, cell_size)
	for ring_idx in range(1, rings):
		_add_hollow_ring(mesh, n, cell_size, ring_idx)

	var half_n := n / 2
	var max_extent := float(half_n) * cell_size * float(1 << (rings - 1))
	mesh.custom_aabb = AABB(
		Vector3(-max_extent, -y_margin, -max_extent),
		Vector3(max_extent * 2.0, y_margin * 2.0, max_extent * 2.0)
	)
	return mesh


static func _add_inner_grid(mesh: ArrayMesh, n: int, cell_size: float) -> void:
	var side := n + 1
	var half_n := n / 2
	var vert_count := side * side

	var verts := PackedVector3Array()
	verts.resize(vert_count)
	var normals := PackedVector3Array()
	normals.resize(vert_count)
	var uvs := PackedVector2Array()
	uvs.resize(vert_count)
	var uv2s := PackedVector2Array()
	uv2s.resize(vert_count)

	var inv_n := 1.0 / float(n)
	var ring_meta := Vector2(0.0, cell_size)

	for iz in range(side):
		var gz := iz - half_n
		var z := float(gz) * cell_size
		var v_coord := float(iz) * inv_n
		var row_base := iz * side
		for ix in range(side):
			var gx := ix - half_n
			var idx := row_base + ix
			verts[idx] = Vector3(float(gx) * cell_size, 0.0, z)
			normals[idx] = Vector3.UP
			uvs[idx] = Vector2(float(ix) * inv_n, v_coord)
			uv2s[idx] = ring_meta

	var indices := PackedInt32Array()
	indices.resize(n * n * 6)
	var ii := 0
	for iz in range(n):
		var row0 := iz * side
		var row1 := row0 + side
		for ix in range(n):
			var i00 := row0 + ix
			var i10 := i00 + 1
			var i01 := row1 + ix
			var i11 := i01 + 1
			# Clockwise from +Y so Godot front faces point upward.
			indices[ii] = i00
			indices[ii + 1] = i10
			indices[ii + 2] = i01
			indices[ii + 3] = i10
			indices[ii + 4] = i11
			indices[ii + 5] = i01
			ii += 6

	_commit_surface(mesh, verts, normals, uvs, uv2s, indices)


static func _add_hollow_ring(mesh: ArrayMesh, n: int, base_cell_size: float, ring_idx: int) -> void:
	var half_n := n / 2
	var q := n / 4
	var step := base_cell_size * float(1 << ring_idx)
	var buf := _RingBuffers.new(n, step * 0.5, ring_idx, step)
	var indices := PackedInt32Array()

	for iz in range(-half_n, half_n):
		for ix in range(-half_n, half_n):
			if ix >= -q and ix < q and iz >= -q and iz < q:
				continue

			var p00 := buf.get_or_add(2 * ix, 2 * iz)
			var p10 := buf.get_or_add(2 * (ix + 1), 2 * iz)
			var p01 := buf.get_or_add(2 * ix, 2 * (iz + 1))
			var p11 := buf.get_or_add(2 * (ix + 1), 2 * (iz + 1))

			# Stitch inner-hole border quads with 3 triangles sharing the exact midpoint
			# vertex of ring (ring_idx - 1), eliminating all T-junction cracks.
			if ix == q and iz >= -q and iz < q:
				var pm := buf.get_or_add(2 * q, 2 * iz + 1)
				_push_tri(indices, p00, p10, pm)
				_push_tri(indices, pm, p10, p11)
				_push_tri(indices, pm, p11, p01)
			elif ix == -q - 1 and iz >= -q and iz < q:
				var pm := buf.get_or_add(-2 * q, 2 * iz + 1)
				_push_tri(indices, p00, p10, pm)
				_push_tri(indices, p00, pm, p01)
				_push_tri(indices, pm, p11, p01)
			elif iz == q and ix >= -q and ix < q:
				var pm := buf.get_or_add(2 * ix + 1, 2 * q)
				_push_tri(indices, p00, pm, p01)
				_push_tri(indices, pm, p11, p01)
				_push_tri(indices, pm, p10, p11)
			elif iz == -q - 1 and ix >= -q and ix < q:
				var pm := buf.get_or_add(2 * ix + 1, -2 * q)
				_push_tri(indices, p00, p10, pm)
				_push_tri(indices, p00, pm, p01)
				_push_tri(indices, p10, p11, pm)
			else:
				_push_tri(indices, p00, p10, p01)
				_push_tri(indices, p10, p11, p01)

	_commit_surface(mesh, buf.verts, buf.normals, buf.uvs, buf.uv2s, indices)


static func _push_tri(indices: PackedInt32Array, a: int, b: int, c: int) -> void:
	indices.append(a)
	indices.append(b)
	indices.append(c)


static func _commit_surface(
	mesh: ArrayMesh,
	verts: PackedVector3Array,
	normals: PackedVector3Array,
	uvs: PackedVector2Array,
	uv2s: PackedVector2Array,
	indices: PackedInt32Array
) -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
