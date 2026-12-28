extends RefCounted
## Procedural nested-ring clipmap ArrayMesh builder (internal helper).
## Constructs an inner dense grid (level 0) plus concentric 2x-stride hollow rings
## with zero-gap conformal T-junction stitching triangles between LOD boundaries.


## Builds a clipmap ArrayMesh with `ring_count` surfaces (surface L = ring L) and an
## expanded vertical AABB so displaced mountain peaks are never frustum-culled.
static func build(grid_resolution: int, ring_count: int, base_cell_size: float, height_margin: float = 128.0) -> ArrayMesh:
	var n := maxi(8, ((grid_resolution + 3) / 4) * 4)
	var rings := maxi(1, ring_count)
	var cell_size := maxf(0.01, base_cell_size)
	var y_margin := maxf(height_margin, 16.0)

	var mesh := ArrayMesh.new()
	_add_inner_grid(mesh, n, cell_size)
	if rings > 1:
		_add_hollow_rings(mesh, n, cell_size, rings)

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
	normals.fill(Vector3.UP)
	var uvs := PackedVector2Array()
	uvs.resize(vert_count)
	var uv2s := PackedVector2Array()
	uv2s.resize(vert_count)
	uv2s.fill(Vector2(0.0, cell_size))

	var inv_n := 1.0 / float(n)

	for iz in range(side):
		var gz := iz - half_n
		var z := float(gz) * cell_size
		var v_coord := float(iz) * inv_n
		var row_base := iz * side
		for ix in range(side):
			var gx := ix - half_n
			var idx := row_base + ix
			verts[idx] = Vector3(float(gx) * cell_size, 0.0, z)
			uvs[idx] = Vector2(float(ix) * inv_n, v_coord)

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


## Builds the hollow-ring topology (unit XZ coordinates, UVs, normals, and triangle indices)
## once for resolution `n`, then emits surfaces `1 .. rings - 1` by scaling the unit vertices.
static func _add_hollow_rings(mesh: ArrayMesh, n: int, base_cell_size: float, rings: int) -> void:
	var half_n := n / 2
	var q := n / 4
	var side := n + 1
	var band := q + 1
	var mid_rows := 2 * q - 1
	var mid_stride := 2 * band

	var top_count := band * side
	var mid_base := top_count
	var bot_base := mid_base + mid_rows * mid_stride
	var stitch_base := bot_base + band * side
	var east_stitch_base := stitch_base
	var west_stitch_base := east_stitch_base + 2 * q
	var south_stitch_base := west_stitch_base + 2 * q
	var north_stitch_base := south_stitch_base + 2 * q
	var vert_count := north_stitch_base + 2 * q

	var unit_x := PackedFloat32Array()
	var unit_z := PackedFloat32Array()
	unit_x.resize(vert_count)
	unit_z.resize(vert_count)
	var uvs := PackedVector2Array()
	uvs.resize(vert_count)
	var normals := PackedVector3Array()
	normals.resize(vert_count)
	normals.fill(Vector3.UP)

	var inv_n := 1.0 / float(n)
	var inv_2n := 0.5 * inv_n

	# 1. Top rows: iz in [-half_n, -q] (q + 1 rows of side verts)
	for r in range(band):
		var iz := r - half_n
		var uz := float(iz)
		var v_uv := float(r) * inv_n
		var row_base := r * side
		for c in range(side):
			var idx := row_base + c
			unit_x[idx] = float(c - half_n)
			unit_z[idx] = uz
			uvs[idx] = Vector2(float(c) * inv_n, v_uv)

	# 2. Middle rows: iz in [-q + 1, q - 1] (left & right strips of band verts each)
	for m in range(mid_rows):
		var iz := m - q + 1
		var uz := float(iz)
		var v_uv := float(iz + half_n) * inv_n
		var row_base := mid_base + m * mid_stride
		for c in range(band):
			var idx_l := row_base + c
			unit_x[idx_l] = float(c - half_n)
			unit_z[idx_l] = uz
			uvs[idx_l] = Vector2(float(c) * inv_n, v_uv)

			var idx_r := row_base + band + c
			var ix_r := q + c
			unit_x[idx_r] = float(ix_r)
			unit_z[idx_r] = uz
			uvs[idx_r] = Vector2(float(ix_r + half_n) * inv_n, v_uv)

	# 3. Bottom rows: iz in [q, half_n] (q + 1 rows of side verts)
	for b in range(band):
		var iz := q + b
		var uz := float(iz)
		var v_uv := float(iz + half_n) * inv_n
		var row_base := bot_base + b * side
		for c in range(side):
			var idx := row_base + c
			unit_x[idx] = float(c - half_n)
			unit_z[idx] = uz
			uvs[idx] = Vector2(float(c) * inv_n, v_uv)

	# 4. T-junction stitch midpoint vertices along the 4 inner-hole borders
	var two_q := 2 * q
	var fq := float(q)
	var u_east := float(two_q + n) * inv_2n
	var u_west := float(-two_q + n) * inv_2n
	var v_south := u_east
	var v_north := u_west
	for k in range(two_q):
		var mid_coord := float(k - q) + 0.5
		var uv_mid := float(2 * (k - q) + 1 + n) * inv_2n

		var ie := east_stitch_base + k
		unit_x[ie] = fq
		unit_z[ie] = mid_coord
		uvs[ie] = Vector2(u_east, uv_mid)

		var iw := west_stitch_base + k
		unit_x[iw] = -fq
		unit_z[iw] = mid_coord
		uvs[iw] = Vector2(u_west, uv_mid)

		var is_idx := south_stitch_base + k
		unit_x[is_idx] = mid_coord
		unit_z[is_idx] = fq
		uvs[is_idx] = Vector2(uv_mid, v_south)

		var in_idx := north_stitch_base + k
		unit_x[in_idx] = mid_coord
		unit_z[in_idx] = -fq
		uvs[in_idx] = Vector2(uv_mid, v_north)

	# 5. Build triangle index buffer once (shared across all hollow rings)
	var total_quads := n * n - two_q * two_q
	var stitch_quads := 8 * q
	var indices := PackedInt32Array()
	indices.resize(total_quads * 6 + stitch_quads * 3)
	var ii := 0

	# Top strip: iz in [-half_n, -q - 1] -> rows r in [0, q - 1]
	for r in range(q):
		var row0 := r * side
		var row1 := row0 + side
		var is_north_border := (r == q - 1)
		for c in range(n):
			var p00 := row0 + c
			var p10 := p00 + 1
			var p01 := row1 + c
			var p11 := p01 + 1
			if is_north_border and c >= q and c < 3 * q:
				var pm := north_stitch_base + (c - q)
				indices[ii] = p00; indices[ii + 1] = p10; indices[ii + 2] = pm
				indices[ii + 3] = p00; indices[ii + 4] = pm; indices[ii + 5] = p01
				indices[ii + 6] = p10; indices[ii + 7] = p11; indices[ii + 8] = pm
				ii += 9
			else:
				indices[ii] = p00; indices[ii + 1] = p10; indices[ii + 2] = p01
				indices[ii + 3] = p10; indices[ii + 4] = p11; indices[ii + 5] = p01
				ii += 6

	# Middle left & right strips: iz in [-q, q - 1] -> k in [0, 2q - 1]
	for k in range(two_q):
		var r0_left: int
		var r0_right: int
		if k == 0:
			r0_left = q * side
			r0_right = q * side + 3 * q
		else:
			var m0 := mid_base + (k - 1) * mid_stride
			r0_left = m0
			r0_right = m0 + band

		var r1_left: int
		var r1_right: int
		if k == two_q - 1:
			r1_left = bot_base
			r1_right = bot_base + 3 * q
		else:
			var m1 := mid_base + k * mid_stride
			r1_left = m1
			r1_right = m1 + band

		# Left strip: c in [0, q - 1]; c == q - 1 is west stitch border (ix == -q - 1)
		for c in range(q - 1):
			var p00 := r0_left + c
			var p10 := p00 + 1
			var p01 := r1_left + c
			var p11 := p01 + 1
			indices[ii] = p00; indices[ii + 1] = p10; indices[ii + 2] = p01
			indices[ii + 3] = p10; indices[ii + 4] = p11; indices[ii + 5] = p01
			ii += 6
		var wp00 := r0_left + (q - 1)
		var wp10 := wp00 + 1
		var wp01 := r1_left + (q - 1)
		var wp11 := wp01 + 1
		var wpm := west_stitch_base + k
		indices[ii] = wp00; indices[ii + 1] = wp10; indices[ii + 2] = wpm
		indices[ii + 3] = wp00; indices[ii + 4] = wpm; indices[ii + 5] = wp01
		indices[ii + 6] = wpm; indices[ii + 7] = wp11; indices[ii + 8] = wp01
		ii += 9

		# Right strip: c in [0, q - 1]; c == 0 is east stitch border (ix == q)
		var ep00 := r0_right
		var ep10 := ep00 + 1
		var ep01 := r1_right
		var ep11 := ep01 + 1
		var epm := east_stitch_base + k
		indices[ii] = ep00; indices[ii + 1] = ep10; indices[ii + 2] = epm
		indices[ii + 3] = epm; indices[ii + 4] = ep10; indices[ii + 5] = ep11
		indices[ii + 6] = epm; indices[ii + 7] = ep11; indices[ii + 8] = ep01
		ii += 9
		for c in range(1, q):
			var p00 := r0_right + c
			var p10 := p00 + 1
			var p01 := r1_right + c
			var p11 := p01 + 1
			indices[ii] = p00; indices[ii + 1] = p10; indices[ii + 2] = p01
			indices[ii + 3] = p10; indices[ii + 4] = p11; indices[ii + 5] = p01
			ii += 6

	# Bottom strip: iz in [q, half_n - 1] -> b in [0, q - 1]
	for b in range(q):
		var row0 := bot_base + b * side
		var row1 := row0 + side
		var is_south_border := (b == 0)
		for c in range(n):
			var p00 := row0 + c
			var p10 := p00 + 1
			var p01 := row1 + c
			var p11 := p01 + 1
			if is_south_border and c >= q and c < 3 * q:
				var pm := south_stitch_base + (c - q)
				indices[ii] = p00; indices[ii + 1] = pm; indices[ii + 2] = p01
				indices[ii + 3] = pm; indices[ii + 4] = p11; indices[ii + 5] = p01
				indices[ii + 6] = pm; indices[ii + 7] = p10; indices[ii + 8] = p11
				ii += 9
			else:
				indices[ii] = p00; indices[ii + 1] = p10; indices[ii + 2] = p01
				indices[ii + 3] = p10; indices[ii + 4] = p11; indices[ii + 5] = p01
				ii += 6

	# 6. Emit rings 1 .. rings - 1 by scaling unit XZ coordinates (reusing normals, UVs, indices)
	var verts := PackedVector3Array()
	verts.resize(vert_count)
	var uv2s := PackedVector2Array()
	uv2s.resize(vert_count)
	for ring_idx in range(1, rings):
		var step := base_cell_size * float(1 << ring_idx)
		for i in range(vert_count):
			verts[i] = Vector3(unit_x[i] * step, 0.0, unit_z[i] * step)
		uv2s.fill(Vector2(float(ring_idx), step))
		_commit_surface(mesh, verts, normals, uvs, uv2s, indices)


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
