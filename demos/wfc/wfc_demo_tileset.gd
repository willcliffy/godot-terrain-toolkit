extends RefCounted
## Clean-room Godot-authored procedural terrain + castle WfcTileset.
## Generates faceted, vertex-colored ArrayMesh building blocks (zero external .glb assets)
## and compiles 6-direction adjacency via WfcAdjacencyBuilder.

const COL_GRASS_TOP := Color(0.24, 0.50, 0.18)
const COL_GRASS_SIDE := Color(0.19, 0.40, 0.14)
const COL_EARTH := Color(0.35, 0.26, 0.19)
const COL_EARTH_DARK := Color(0.26, 0.19, 0.14)
const COL_ROCK := Color(0.43, 0.39, 0.34)
const COL_ROCK_DARK := Color(0.33, 0.30, 0.26)
const COL_COBBLE := Color(0.57, 0.54, 0.47)
const COL_COBBLE_TRIM := Color(0.47, 0.44, 0.38)
const COL_STONE := Color(0.69, 0.67, 0.61)
const COL_STONE_DARK := Color(0.51, 0.49, 0.44)
const COL_WINDOW := Color(0.15, 0.16, 0.20)
const COL_ROOF := Color(0.63, 0.20, 0.15)
const COL_ROOF_TRIM := Color(0.42, 0.14, 0.11)


static func create_terrain_castle_tileset() -> WfcTileset:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.86
	mat.metallic = 0.04

	var tileset := WfcTileset.new()
	tileset.cell_size = Vector3(2.0, 2.0, 2.0)
	tileset.cap_top_with_empty = true
	tileset.cap_bottom_with_empty = false

	var mods: Array[WfcModule] = []

	# --- Terrain blocks ---
	mods.append(_make_mod("air", null, 12.0, false, true, "air", "air", "air", "air", "air", "air", "", "ground"))
	mods.append(_make_mod("earth_fill", _mesh_earth_fill(mat), 2.4, false, false, "solid_side", "solid_side", "earth", "earth", "solid_side", "solid_side", "", "top"))
	mods.append(_make_mod("meadow_block", _mesh_meadow(mat), 10.5, false, false, "solid_side", "solid_side", "air", "earth", "solid_side", "solid_side"))
	mods.append(_make_mod("courtyard_block", _mesh_courtyard(mat), 2.2, false, false, "solid_side", "solid_side", "stone_foundation", "earth", "solid_side", "solid_side", "", "top"))

	mods.append(_make_mod("cliff_straight", _mesh_cliff_straight(mat), 3.4, true, false, "cliff_R", "cliff_L", "air", "earth", "air", "solid_side", "", "ground"))
	mods.append(_make_mod("cliff_outer_corner", _mesh_cliff_outer_corner(mat), 2.0, true, false, "air", "cliff_L", "air", "earth", "air", "cliff_R", "", "ground"))
	mods.append(_make_mod("cliff_inner_corner", _mesh_cliff_inner_corner(mat), 2.0, true, false, "cliff_R", "solid_side", "air", "earth", "cliff_L", "solid_side", "", "ground"))
	mods.append(_make_mod("cliff_peninsula", _mesh_cliff_peninsula(mat), 0.04, true, false, "air", "air", "air", "earth", "air", "solid_side", "", "ground"))
	mods.append(_make_mod("cliff_ridge", _mesh_cliff_ridge(mat), 0.04, true, false, "air", "air", "air", "earth", "solid_side", "solid_side", "", "ground"))
	mods.append(_make_mod("mesa_mound", _mesh_mesa_mound(mat), 0.04, false, false, "air", "air", "air", "earth", "air", "air", "", "ground"))
	mods.append(_make_mod("sloped_ramp", _mesh_sloped_ramp(mat), 2.0, true, false, "cliff_R", "cliff_L", "air", "earth", "air", "solid_side", "", "ground"))

	# --- Castle blocks (require ground/foundation beneath, never spawn at y = 0) ---
	mods.append(_make_mod("courtyard_open", null, 9.5, false, true, "air", "air", "air", "stone_foundation", "air", "air", "", "ground"))
	mods.append(_make_mod("castle_wall", _mesh_castle_wall(mat), 3.2, true, false, "wall_conn", "wall_conn", "mesh_y2_wall_str@0", "stone_foundation", "air", "air", "", "top,bottom"))
	mods.append(_make_mod("castle_corner", _mesh_castle_corner(mat), 2.2, true, false, "wall_conn", "air", "wall_cor@0", "stone_foundation", "wall_conn", "air", "", "top,bottom"))
	mods.append(_make_mod("castle_arch", _mesh_castle_arch(mat), 1.6, true, false, "wall_conn", "wall_conn", "mesh_y2_wall_str@0", "stone_foundation", "air", "air", "", "top,bottom"))
	mods.append(_make_mod("wall_end_turret", _mesh_wall_end_turret(mat), 0.50, true, false, "air", "wall_conn", "air", "stone_foundation", "air", "air", "", "ground"))
	mods.append(_make_mod("battlement_cap", _mesh_battlement_cap(mat), 2.5, true, false, "air", "air", "air", "mesh_y2_wall_str@0", "air", "air", "", "ground"))
	mods.append(_make_mod("battlement_corner_cap", _mesh_battlement_corner_cap(mat), 2.5, true, false, "air", "air", "air", "wall_cor@0", "air", "air", "", "ground"))
	mods.append(_make_mod("keep_body", _mesh_keep_body(mat), 0.28, false, false, "air", "air", "keep_mid", "stone_foundation", "air", "air", "", "top,bottom"))
	mods.append(_make_mod("keep_upper", _mesh_keep_upper(mat), 0.16, false, false, "air", "air", "keep_mid", "keep_mid", "air", "air", "", "top,bottom"))
	mods.append(_make_mod("keep_roof", _mesh_keep_roof(mat), 0.35, false, false, "air", "air", "air", "keep_mid", "air", "air", "", "ground"))

	tileset.modules = mods
	tileset.rebuild_from_modules()
	return tileset


static func _make_mod(
	p_id: String,
	p_mesh: Mesh,
	p_weight: float,
	p_rot: bool,
	p_empty: bool,
	px: String,
	nx: String,
	py: String,
	ny: String,
	pz: String,
	nz: String,
	c_to: String = "",
	c_from: String = ""
) -> WfcModule:
	var m := WfcModule.new()
	m.id = p_id
	m.mesh = p_mesh
	m.weight = p_weight
	m.allow_rotations = p_rot
	m.is_empty = p_empty
	m.pos_x = px
	m.neg_x = nx
	m.pos_y = py
	m.neg_y = ny
	m.pos_z = pz
	m.neg_z = nz
	m.constrain_to = c_to
	m.constrain_from = c_from
	return m


# =====================================================================
# Low-poly SurfaceTool helpers (clockwise front-face winding for Godot)
# =====================================================================

static func _begin_st() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


static func _finish_st(st: SurfaceTool, mat: Material) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var arrays := st.commit_to_arrays()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, mat)
	return mesh


static func _add_tri(st: SurfaceTool, col: Color, v0: Vector3, v1: Vector3, v2: Vector3, ref_normal: Vector3) -> void:
	var nrm := (v1 - v0).cross(v2 - v0)
	if nrm.length_squared() < 1e-10:
		return
	if nrm.dot(ref_normal) < 0.0:
		var tmp := v1
		v1 = v2
		v2 = tmp
		nrm = -nrm
	st.set_color(col)
	st.set_normal(nrm.normalized())
	st.add_vertex(v0)
	st.add_vertex(v2)
	st.add_vertex(v1)


static func _add_quad(st: SurfaceTool, col: Color, a: Vector3, b: Vector3, c: Vector3, d: Vector3, ref_normal: Vector3) -> void:
	_add_tri(st, col, a, b, c, ref_normal)
	_add_tri(st, col, a, c, d, ref_normal)


static func _add_box(st: SurfaceTool, bmin: Vector3, bmax: Vector3, col_top: Color, col_side: Color, col_bot: Color) -> void:
	var p000 := Vector3(bmin.x, bmin.y, bmin.z)
	var p100 := Vector3(bmax.x, bmin.y, bmin.z)
	var p101 := Vector3(bmax.x, bmin.y, bmax.z)
	var p001 := Vector3(bmin.x, bmin.y, bmax.z)
	var p010 := Vector3(bmin.x, bmax.y, bmin.z)
	var p110 := Vector3(bmax.x, bmax.y, bmin.z)
	var p111 := Vector3(bmax.x, bmax.y, bmax.z)
	var p011 := Vector3(bmin.x, bmax.y, bmax.z)

	_add_quad(st, col_top, p010, p110, p111, p011, Vector3.UP)
	_add_quad(st, col_bot, p000, p001, p101, p100, Vector3.DOWN)
	_add_quad(st, col_side, p100, p101, p111, p110, Vector3.RIGHT)
	_add_quad(st, col_side, p001, p000, p010, p011, Vector3.LEFT)
	_add_quad(st, col_side, p001, p101, p111, p011, Vector3.BACK)
	_add_quad(st, col_side, p100, p000, p010, p110, Vector3.FORWARD)


# =====================================================================
# Terrain Procedural Meshes (unit bounds [-1, +1]^3)
# =====================================================================

static func _mesh_earth_fill(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-1, -1, -1), Vector3(1, 1, 1), COL_EARTH, COL_EARTH, COL_EARTH_DARK)
	return _finish_st(st, mat)


static func _mesh_meadow(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-1, -1, -1), Vector3(1, 0.72, 1), COL_EARTH, COL_EARTH, COL_EARTH_DARK)
	_add_box(st, Vector3(-1, 0.72, -1), Vector3(1, 1.0, 1), COL_GRASS_TOP, COL_GRASS_SIDE, COL_EARTH)
	return _finish_st(st, mat)


static func _mesh_courtyard(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-1, -1, -1), Vector3(1, 0.72, 1), COL_COBBLE, COL_EARTH, COL_EARTH_DARK)
	_add_box(st, Vector3(-1, 0.72, -1), Vector3(1, 1.0, 1), COL_COBBLE, COL_COBBLE_TRIM, COL_EARTH)
	_add_box(st, Vector3(-0.72, 1.0, -0.72), Vector3(0.72, 1.04, 0.72), COL_STONE, COL_COBBLE_TRIM, COL_COBBLE)
	return _finish_st(st, mat)


static func _mesh_cliff_straight(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	# High plateau lip along -Z (z in [-1, -0.25]), rocky slope down to z = +0.85, low grass skirt to z = +1
	var z_top := -0.25
	var z_toe := 0.85

	# Bottom & -Z back
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)
	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, 0.72, -1), Vector3(-1, 0.72, -1), Vector3.FORWARD)
	_add_quad(st, COL_GRASS_SIDE, Vector3(-1, 0.72, -1), Vector3(1, 0.72, -1), Vector3(1, 1, -1), Vector3(-1, 1, -1), Vector3.FORWARD)

	# Top grass shelf
	_add_quad(st, COL_GRASS_TOP, Vector3(-1, 1, -1), Vector3(1, 1, -1), Vector3(1, 1, z_top), Vector3(-1, 1, z_top), Vector3.UP)
	# Grass lip overhang & rock face
	_add_quad(st, COL_GRASS_SIDE, Vector3(-1, 1, z_top), Vector3(1, 1, z_top), Vector3(1, 0.76, z_top + 0.08), Vector3(-1, 0.76, z_top + 0.08), Vector3(0, 0.4, 1))
	_add_quad(st, COL_ROCK, Vector3(-1, 0.76, z_top + 0.08), Vector3(1, 0.76, z_top + 0.08), Vector3(1, -0.82, z_toe), Vector3(-1, -0.82, z_toe), Vector3(0, 0.45, 1))
	# Bottom grass apron
	_add_quad(st, COL_GRASS_TOP, Vector3(-1, -0.82, z_toe), Vector3(1, -0.82, z_toe), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.UP)

	# Left (-X) & Right (+X) cross-section caps
	for sx in [-1.0, 1.0]:
		var nrm := Vector3.RIGHT if sx > 0.0 else Vector3.LEFT
		var a := Vector3(sx, -1, -1)
		var b := Vector3(sx, 1, -1)
		var c := Vector3(sx, 1, z_top)
		var d := Vector3(sx, 0.76, z_top + 0.08)
		var e := Vector3(sx, -0.82, z_toe)
		var f := Vector3(sx, -1, 1)
		_add_tri(st, COL_ROCK_DARK, a, b, c, nrm)
		_add_tri(st, COL_ROCK_DARK, a, c, d, nrm)
		_add_tri(st, COL_ROCK_DARK, a, d, e, nrm)
		_add_tri(st, COL_ROCK_DARK, a, e, f, nrm)

	return _finish_st(st, mat)


static func _mesh_cliff_outer_corner(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	var c_top := -0.25
	var c_toe := 0.85

	# Bottom
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)

	# -Z and -X side profile caps matching _mesh_cliff_straight exactly
	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(c_top, -1, -1), Vector3(c_top, 1, -1), Vector3(-1, 1, -1), Vector3.FORWARD)
	_add_tri(st, COL_ROCK_DARK, Vector3(c_top, -1, -1), Vector3(c_toe, -0.82, -1), Vector3(c_top, 1, -1), Vector3.FORWARD)
	_add_tri(st, COL_ROCK_DARK, Vector3(c_top, -1, -1), Vector3(1, -1, -1), Vector3(c_toe, -0.82, -1), Vector3.FORWARD)

	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(-1, -1, c_top), Vector3(-1, 1, c_top), Vector3(-1, 1, -1), Vector3.LEFT)
	_add_tri(st, COL_ROCK_DARK, Vector3(-1, -1, c_top), Vector3(-1, -0.82, c_toe), Vector3(-1, 1, c_top), Vector3.LEFT)
	_add_tri(st, COL_ROCK_DARK, Vector3(-1, -1, c_top), Vector3(-1, -1, 1), Vector3(-1, -0.82, c_toe), Vector3.LEFT)

	# Top grass corner patch
	_add_quad(st, COL_GRASS_TOP, Vector3(-1, 1, -1), Vector3(c_top, 1, -1), Vector3(c_top, 1, c_top), Vector3(-1, 1, c_top), Vector3.UP)

	# Sloped rock facets toward +X, +Z, and outer grass apron
	_add_quad(st, COL_ROCK, Vector3(c_top, 1, -1), Vector3(c_toe, -0.82, -1), Vector3(c_toe, -0.82, c_toe), Vector3(c_top, 1, c_top), Vector3(1, 0.5, 0))
	_add_quad(st, COL_ROCK, Vector3(-1, 1, c_top), Vector3(c_top, 1, c_top), Vector3(c_toe, -0.82, c_toe), Vector3(-1, -0.82, c_toe), Vector3(0, 0.5, 1))
	_add_quad(st, COL_GRASS_TOP, Vector3(c_toe, -0.82, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(c_toe, -0.82, c_toe), Vector3.UP)
	_add_quad(st, COL_GRASS_TOP, Vector3(-1, -0.82, c_toe), Vector3(c_toe, -0.82, c_toe), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.UP)

	return _finish_st(st, mat)


static func _mesh_cliff_inner_corner(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	var c_top := -0.25
	var c_toe := 0.85

	# Full -Z and -X walls
	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, 0.72, -1), Vector3(-1, 0.72, -1), Vector3.FORWARD)
	_add_quad(st, COL_GRASS_SIDE, Vector3(-1, 0.72, -1), Vector3(1, 0.72, -1), Vector3(1, 1, -1), Vector3(-1, 1, -1), Vector3.FORWARD)
	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(-1, -1, 1), Vector3(-1, 0.72, 1), Vector3(-1, 0.72, -1), Vector3.LEFT)
	_add_quad(st, COL_GRASS_SIDE, Vector3(-1, 0.72, -1), Vector3(-1, 0.72, 1), Vector3(-1, 1, 1), Vector3(-1, 1, -1), Vector3.LEFT)

	# Bottom
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)

	# L-shaped top grass plateau
	_add_quad(st, COL_GRASS_TOP, Vector3(-1, 1, -1), Vector3(1, 1, -1), Vector3(1, 1, c_top), Vector3(-1, 1, c_top), Vector3.UP)
	_add_quad(st, COL_GRASS_TOP, Vector3(-1, 1, c_top), Vector3(c_top, 1, c_top), Vector3(c_top, 1, 1), Vector3(-1, 1, 1), Vector3.UP)

	# Inner concave rock slopes meeting at (+X, +Z) toe
	_add_quad(st, COL_ROCK, Vector3(c_top, 1, c_top), Vector3(1, 1, c_top), Vector3(1, -1, c_toe), Vector3(c_toe, -1, c_toe), Vector3(0, 0.5, 1))
	_add_quad(st, COL_ROCK, Vector3(c_top, 1, 1), Vector3(c_top, 1, c_top), Vector3(c_toe, -1, c_toe), Vector3(c_toe, -1, 1), Vector3(1, 0.5, 0))
	_add_quad(st, COL_GRASS_TOP, Vector3(c_toe, -1, c_toe), Vector3(1, -1, c_toe), Vector3(1, -1, 1), Vector3(c_toe, -1, 1), Vector3.UP)

	# +X and +Z side profile caps
	_add_quad(st, COL_ROCK_DARK, Vector3(1, -1, -1), Vector3(1, 1, -1), Vector3(1, 1, c_top), Vector3(1, -1, c_toe), Vector3.RIGHT)
	_add_quad(st, COL_ROCK_DARK, Vector3(-1, -1, 1), Vector3(-1, 1, 1), Vector3(c_top, 1, 1), Vector3(c_toe, -1, 1), Vector3.BACK)

	return _finish_st(st, mat)


static func _mesh_cliff_peninsula(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)
	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, 0.75, -1), Vector3(-1, 0.75, -1), Vector3.FORWARD)
	_add_quad(st, COL_GRASS_SIDE, Vector3(-1, 0.75, -1), Vector3(1, 0.75, -1), Vector3(1, 1, -1), Vector3(-1, 1, -1), Vector3.FORWARD)

	var tip := Vector3(0, 0.75, 0.25)
	_add_tri(st, COL_GRASS_TOP, Vector3(-1, 1, -1), Vector3(1, 1, -1), Vector3(0, 1, 0.15), Vector3.UP)
	_add_quad(st, COL_ROCK, Vector3(-1, 1, -1), Vector3(0, 1, 0.15), tip, Vector3(-1, -1, 1), Vector3(-1, 0.4, 1))
	_add_quad(st, COL_ROCK, Vector3(0, 1, 0.15), Vector3(1, 1, -1), Vector3(1, -1, 1), tip, Vector3(1, 0.4, 1))
	_add_tri(st, COL_ROCK_DARK, Vector3(-1, -1, 1), tip, Vector3(1, -1, 1), Vector3(0, 0.5, 1))
	_add_tri(st, COL_ROCK_DARK, Vector3(-1, -1, -1), Vector3(-1, 1, -1), Vector3(-1, -1, 1), Vector3.LEFT)
	_add_tri(st, COL_ROCK_DARK, Vector3(1, -1, -1), Vector3(1, 1, -1), Vector3(1, -1, 1), Vector3.RIGHT)
	return _finish_st(st, mat)


static func _mesh_cliff_ridge(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)
	for sz in [-1.0, 1.0]:
		var nrm := Vector3.BACK if sz > 0.0 else Vector3.FORWARD
		_add_quad(st, COL_EARTH, Vector3(-1, -1, sz), Vector3(1, -1, sz), Vector3(1, 0.75, sz), Vector3(-1, 0.75, sz), nrm)
		_add_quad(st, COL_GRASS_SIDE, Vector3(-1, 0.75, sz), Vector3(1, 0.75, sz), Vector3(1, 1, sz), Vector3(-1, 1, sz), nrm)
	_add_quad(st, COL_GRASS_TOP, Vector3(-0.35, 1, -1), Vector3(0.35, 1, -1), Vector3(0.35, 1, 1), Vector3(-0.35, 1, 1), Vector3.UP)
	_add_quad(st, COL_ROCK, Vector3(-0.35, 1, -1), Vector3(-0.35, 1, 1), Vector3(-1, -1, 1), Vector3(-1, -1, -1), Vector3(-1, 0.4, 0))
	_add_quad(st, COL_ROCK, Vector3(0.35, 1, -1), Vector3(0.35, 1, 1), Vector3(1, -1, 1), Vector3(1, -1, -1), Vector3(1, 0.4, 0))
	return _finish_st(st, mat)


static func _mesh_mesa_mound(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)
	var b := 0.92
	var t := 0.45
	var h := 0.75
	_add_quad(st, COL_GRASS_TOP, Vector3(-t, h, -t), Vector3(t, h, -t), Vector3(t, h, t), Vector3(-t, h, t), Vector3.UP)
	_add_quad(st, COL_ROCK, Vector3(-b, -1, -b), Vector3(b, -1, -b), Vector3(t, h, -t), Vector3(-t, h, -t), Vector3(0, 0.4, -1))
	_add_quad(st, COL_ROCK, Vector3(-b, -1, b), Vector3(b, -1, b), Vector3(t, h, t), Vector3(-t, h, t), Vector3(0, 0.4, 1))
	_add_quad(st, COL_ROCK, Vector3(-b, -1, -b), Vector3(-b, -1, b), Vector3(-t, h, t), Vector3(-t, h, -t), Vector3(-1, 0.4, 0))
	_add_quad(st, COL_ROCK, Vector3(b, -1, -b), Vector3(b, -1, b), Vector3(t, h, t), Vector3(t, h, -t), Vector3(1, 0.4, 0))
	return _finish_st(st, mat)


static func _mesh_sloped_ramp(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	# Base & -Z back
	_add_quad(st, COL_EARTH_DARK, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1), Vector3.DOWN)
	_add_quad(st, COL_EARTH, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, 1, -1), Vector3(-1, 1, -1), Vector3.FORWARD)

	# Stepped stone ramp treads (6 steps) between stone side cheeks
	var steps := 6
	for i in steps:
		var t0 := float(i) / float(steps)
		var t1 := float(i + 1) / float(steps)
		var z0 := lerpf(-1.0, 1.0, t0)
		var z1 := lerpf(-1.0, 1.0, t1)
		var y_top := lerpf(1.0, -0.75, t0)
		var step_bot := lerpf(1.0, -1.0, t1)
		_add_quad(st, COL_COBBLE, Vector3(-0.76, y_top, z0), Vector3(0.76, y_top, z0), Vector3(0.76, y_top, z1), Vector3(-0.76, y_top, z1), Vector3.UP)
		_add_quad(st, COL_COBBLE_TRIM, Vector3(-0.76, step_bot, z1), Vector3(0.76, step_bot, z1), Vector3(0.76, y_top, z1), Vector3(-0.76, y_top, z1), Vector3.BACK)

	# Left & Right sloped retaining walls
	for sx: float in [-1.0, 1.0]:
		var inner_x: float = sx * 0.76
		var outer_nrm := Vector3.RIGHT if sx > 0.0 else Vector3.LEFT
		var inner_nrm := -outer_nrm
		var p_back_bot := Vector3(sx, -1, -1)
		var p_back_top := Vector3(sx, 1, -1)
		var p_front_bot := Vector3(sx, -1, 1)
		_add_tri(st, COL_STONE_DARK, p_back_bot, p_back_top, p_front_bot, outer_nrm)
		_add_tri(st, COL_STONE_DARK, Vector3(inner_x, -1, -1), Vector3(inner_x, 1, -1), Vector3(inner_x, -1, 1), inner_nrm)
		_add_quad(st, COL_STONE, Vector3(minf(sx, inner_x), 1, -1), Vector3(maxf(sx, inner_x), 1, -1), Vector3(maxf(sx, inner_x), -1, 1), Vector3(minf(sx, inner_x), -1, 1), Vector3(0, 0.7, 0.7))

	return _finish_st(st, mat)


# =====================================================================
# Castle Procedural Meshes (unit bounds [-1, +1]^3)
# =====================================================================

static func _mesh_castle_wall(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-1.0, -1.0, -0.58), Vector3(1.0, -0.65, 0.58), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-1.0, -0.65, -0.50), Vector3(1.0, 1.0, 0.50), COL_STONE, COL_STONE, COL_STONE_DARK)
	# Decorative pilaster ribs on +Z and -Z faces
	_add_box(st, Vector3(-0.18, -0.65, 0.50), Vector3(0.18, 0.95, 0.57), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-0.18, -0.65, -0.57), Vector3(0.18, 0.95, -0.50), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	return _finish_st(st, mat)


static func _mesh_castle_corner(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	# Heavy square bastion core + arms connecting +X and +Z
	_add_box(st, Vector3(-0.68, -1.0, -0.68), Vector3(0.68, -0.65, 0.68), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-0.62, -0.65, -0.62), Vector3(0.62, 1.0, 0.62), COL_STONE, COL_STONE, COL_STONE_DARK)
	# +X arm
	_add_box(st, Vector3(0.62, -1.0, -0.58), Vector3(1.0, -0.65, 0.58), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(0.62, -0.65, -0.50), Vector3(1.0, 1.0, 0.50), COL_STONE, COL_STONE, COL_STONE_DARK)
	# +Z arm
	_add_box(st, Vector3(-0.58, -1.0, 0.62), Vector3(0.58, -0.65, 1.0), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-0.50, -0.65, 0.62), Vector3(0.50, 1.0, 1.0), COL_STONE, COL_STONE, COL_STONE_DARK)
	return _finish_st(st, mat)


static func _mesh_castle_arch(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	# Left & right piers
	_add_box(st, Vector3(-1.0, -1.0, -0.58), Vector3(-0.52, -0.65, 0.58), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-1.0, -0.65, -0.50), Vector3(-0.52, 1.0, 0.50), COL_STONE, COL_STONE, COL_STONE_DARK)
	_add_box(st, Vector3(0.52, -1.0, -0.58), Vector3(1.0, -0.65, 0.58), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(0.52, -0.65, -0.50), Vector3(1.0, 1.0, 0.50), COL_STONE, COL_STONE, COL_STONE_DARK)
	# Overhead lintel + keystone
	_add_box(st, Vector3(-0.52, 0.42, -0.52), Vector3(0.52, 1.0, 0.52), COL_STONE, COL_STONE, COL_STONE_DARK)
	_add_box(st, Vector3(-0.14, 0.36, -0.56), Vector3(0.14, 0.92, 0.56), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	# Chamfered arch haunches
	_add_box(st, Vector3(-0.52, 0.16, -0.48), Vector3(-0.28, 0.42, 0.48), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(0.28, 0.16, -0.48), Vector3(0.52, 0.42, 0.48), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	return _finish_st(st, mat)


static func _mesh_wall_end_turret(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	# Turret shaft + -X connecting arm + integrated crenellation crown
	_add_box(st, Vector3(-0.68, -1.0, -0.68), Vector3(0.68, 1.0, 0.68), COL_STONE_DARK, COL_STONE, COL_STONE_DARK)
	_add_box(st, Vector3(-1.0, -1.0, -0.50), Vector3(-0.68, 1.0, 0.50), COL_STONE, COL_STONE, COL_STONE_DARK)
	# Crown platform & 4 corner merlons
	_add_box(st, Vector3(-0.74, 0.85, -0.74), Vector3(0.74, 1.08, 0.74), COL_COBBLE, COL_STONE_DARK, COL_STONE_DARK)
	for mx in [-0.55, 0.55]:
		for mz in [-0.55, 0.55]:
			_add_box(st, Vector3(mx - 0.18, 1.08, mz - 0.18), Vector3(mx + 0.18, 1.42, mz + 0.18), COL_STONE, COL_STONE, COL_STONE_DARK)
	return _finish_st(st, mat)


static func _mesh_battlement_cap(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	# Walkway slab
	_add_box(st, Vector3(-1.0, -1.0, -0.60), Vector3(1.0, -0.68, 0.60), COL_COBBLE, COL_STONE_DARK, COL_STONE_DARK)
	# Merlons on +Z and -Z parapets
	for x_mid in [-0.72, 0.0, 0.72]:
		_add_box(st, Vector3(x_mid - 0.22, -0.68, 0.36), Vector3(x_mid + 0.22, -0.22, 0.60), COL_STONE, COL_STONE, COL_STONE_DARK)
		_add_box(st, Vector3(x_mid - 0.22, -0.68, -0.60), Vector3(x_mid + 0.22, -0.22, -0.36), COL_STONE, COL_STONE, COL_STONE_DARK)
	# Low parapet sill
	_add_box(st, Vector3(-1.0, -0.68, 0.38), Vector3(1.0, -0.48, 0.58), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-1.0, -0.68, -0.58), Vector3(1.0, -0.48, -0.38), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	return _finish_st(st, mat)


static func _mesh_battlement_corner_cap(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-0.72, -1.0, -0.72), Vector3(0.72, -0.65, 0.72), COL_COBBLE, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(0.72, -1.0, -0.60), Vector3(1.0, -0.68, 0.60), COL_COBBLE, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-0.60, -1.0, 0.72), Vector3(0.60, -0.68, 1.0), COL_COBBLE, COL_STONE_DARK, COL_STONE_DARK)
	for pos in [Vector2(-0.52, -0.52), Vector2(0.0, -0.52), Vector2(0.52, -0.52), Vector2(-0.52, 0.0), Vector2(-0.52, 0.52), Vector2(0.52, 0.52)]:
		_add_box(st, Vector3(pos.x - 0.18, -0.65, pos.y - 0.18), Vector3(pos.x + 0.18, -0.15, pos.y + 0.18), COL_STONE, COL_STONE, COL_STONE_DARK)
	return _finish_st(st, mat)


static func _mesh_keep_body(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-0.84, -1.0, -0.84), Vector3(0.84, -0.55, 0.84), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-0.74, -0.55, -0.74), Vector3(0.74, 1.0, 0.74), COL_STONE, COL_STONE, COL_STONE_DARK)
	# Arrow-slit windows on 4 faces
	_add_box(st, Vector3(-0.10, -0.15, -0.76), Vector3(0.10, 0.45, 0.76), COL_WINDOW, COL_WINDOW, COL_WINDOW)
	_add_box(st, Vector3(-0.76, -0.15, -0.10), Vector3(0.76, 0.45, 0.10), COL_WINDOW, COL_WINDOW, COL_WINDOW)
	return _finish_st(st, mat)


static func _mesh_keep_upper(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-0.74, -1.0, -0.74), Vector3(0.74, 0.70, 0.74), COL_STONE, COL_STONE, COL_STONE_DARK)
	_add_box(st, Vector3(-0.82, 0.70, -0.82), Vector3(0.82, 1.0, 0.82), COL_STONE_DARK, COL_STONE_DARK, COL_STONE_DARK)
	_add_box(st, Vector3(-0.12, -0.25, -0.76), Vector3(0.12, 0.35, 0.76), COL_WINDOW, COL_WINDOW, COL_WINDOW)
	_add_box(st, Vector3(-0.76, -0.25, -0.12), Vector3(0.76, 0.35, 0.12), COL_WINDOW, COL_WINDOW, COL_WINDOW)
	return _finish_st(st, mat)


static func _mesh_keep_roof(mat: Material) -> ArrayMesh:
	var st := _begin_st()
	_add_box(st, Vector3(-0.88, -1.0, -0.88), Vector3(0.88, -0.72, 0.88), COL_ROOF_TRIM, COL_ROOF_TRIM, COL_STONE_DARK)
	var base := 0.94
	var y_b := -0.72
	var apex := Vector3(0.0, 0.88, 0.0)
	var c0 := Vector3(-base, y_b, -base)
	var c1 := Vector3(base, y_b, -base)
	var c2 := Vector3(base, y_b, base)
	var c3 := Vector3(-base, y_b, base)

	_add_quad(st, COL_ROOF_TRIM, c0, c3, c2, c1, Vector3.DOWN)
	_add_tri(st, COL_ROOF, c0, c1, apex, Vector3(0, 0.5, -1))
	_add_tri(st, COL_ROOF, c1, c2, apex, Vector3(1, 0.5, 0))
	_add_tri(st, COL_ROOF, c2, c3, apex, Vector3(0, 0.5, 1))
	_add_tri(st, COL_ROOF, c3, c0, apex, Vector3(-1, 0.5, 0))
	# Spire finial
	_add_box(st, Vector3(-0.08, 0.76, -0.08), Vector3(0.08, 1.12, 0.08), COL_STONE, COL_STONE_DARK, COL_ROOF_TRIM)
	return _finish_st(st, mat)
