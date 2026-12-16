extends RefCounted
## Builds the mid-distance planet mesh from a VoxelPlanetDensity.
##
## A cube-sphere: each of the six cube faces is a regular grid of `grid` x `grid`
## quads; every grid vertex is pushed onto the unit sphere by normalizing it and then
## moved to `radius + surface_height(dir)` along that direction. No caves or overhangs
## (the base surface only). Reads the density only, so it is safe on a worker thread
## as long as nothing mutates the density meanwhile (pass an independent copy).

## Face normals; each face's grid axes are derived from its normal in _face_axes().
const _FACE_NORMALS: Array[Vector3] = [
	Vector3(1, 0, 0), Vector3(-1, 0, 0),
	Vector3(0, 1, 0), Vector3(0, -1, 0),
	Vector3(0, 0, 1), Vector3(0, 0, -1),
]

## Returns mesh arrays (as accepted by ArrayMesh.add_surface_from_arrays): vertices,
## normals and 32-bit indices, with (grid + 1)^2 shared vertices per face. Returns an
## empty array on bad input.
##
## Normals: interior vertices use central differences of their in-face neighbors.
## Face-edge vertices (shared by two or three faces, duplicated per face) use central
## differences of the surface sampled at analytic neighbors on the sphere, in a
## tangent frame that depends only on the vertex direction. Edge vertices are computed
## from bitwise-identical cube points on every face that shares them, so their
## positions and normals match exactly across the seam.
static func build(density: VoxelPlanetDensity, grid: int) -> Array:
	if density == null or grid < 1:
		push_error("MidMeshBuilder.build: needs a density and grid >= 1")
		return []
	var n := grid
	var side := n + 1
	var per_face := side * side
	var radius := density.radius
	# Angular step comparable to one grid cell near a face edge.
	var eps := 1.0 / n

	var vertices := PackedVector3Array()
	vertices.resize(6 * per_face)
	var normals := PackedVector3Array()
	normals.resize(6 * per_face)
	var indices := PackedInt32Array()
	indices.resize(6 * n * n * 6)

	# Grid coordinate k in [-1, 1], as (2k - n) / n so that mirrored indices give
	# exactly negated values (shared edges then produce identical cube points).
	var coords := PackedFloat64Array()
	coords.resize(side)
	for k in side:
		coords[k] = float(2 * k - n) / n

	var ii := 0
	for f in 6:
		var normal := _FACE_NORMALS[f]
		var axes := _face_axes(normal)
		var a: Vector3 = axes[0]
		var b: Vector3 = axes[1]
		var base := f * per_face

		for j in side:
			var v := coords[j]
			for i in side:
				var u := coords[i]
				var dir := (normal + a * u + b * v).normalized()
				var idx := base + j * side + i
				vertices[idx] = dir * (radius + density.surface_height(dir))
				if i == 0 or j == 0 or i == n or j == n:
					normals[idx] = _analytic_normal(density, dir, radius, eps)

		for j in range(1, n):
			for i in range(1, n):
				var idx := base + j * side + i
				var du := vertices[idx + 1] - vertices[idx - 1]
				var dv := vertices[idx + side] - vertices[idx - side]
				var nrm := du.cross(dv).normalized()
				normals[idx] = -nrm if nrm.dot(vertices[idx]) < 0.0 else nrm

		# a x b == normal, so (p00, p10, p01) winds counter-clockwise seen from
		# outside. Godot's front faces are clockwise, hence (p00, p01, p10).
		for j in n:
			for i in n:
				var i00 := base + j * side + i
				var i10 := i00 + 1
				var i01 := i00 + side
				var i11 := i01 + 1
				indices[ii] = i00
				indices[ii + 1] = i01
				indices[ii + 2] = i10
				indices[ii + 3] = i10
				indices[ii + 4] = i01
				indices[ii + 5] = i11
				ii += 6

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	return arrays

## [a, b] grid axes for a face with this normal; components are exactly 0 or +-1 and
## a.cross(b) == normal.
static func _face_axes(normal: Vector3) -> Array[Vector3]:
	var a := Vector3(normal.y, normal.z, normal.x)
	return [a, normal.cross(a)]

## Outward normal of the base surface at unit direction `dir`, from central
## differences at directions rotated by `eps` radians along a tangent frame that is a
## function of `dir` alone.
static func _analytic_normal(density: VoxelPlanetDensity, dir: Vector3, radius: float, eps: float) -> Vector3:
	var helper := Vector3.UP if absf(dir.y) < 0.9 else Vector3.RIGHT
	var t1 := dir.cross(helper).normalized()
	var t2 := dir.cross(t1)
	var d1 := _surface_point(density, (dir + t1 * eps).normalized(), radius) \
		- _surface_point(density, (dir - t1 * eps).normalized(), radius)
	var d2 := _surface_point(density, (dir + t2 * eps).normalized(), radius) \
		- _surface_point(density, (dir - t2 * eps).normalized(), radius)
	var nrm := d1.cross(d2).normalized()
	return -nrm if nrm.dot(dir) < 0.0 else nrm

static func _surface_point(density: VoxelPlanetDensity, dir: Vector3, radius: float) -> Vector3:
	return dir * (radius + density.surface_height(dir))
