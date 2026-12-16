extends ToolkitTestCase

const DemoTileset := preload("res://demos/wfc/wfc_demo_tileset.gd")


func test_y_rotation_socket_permutation() -> void:
	var mod := WfcModule.new()
	mod.id = "asymmetric"
	mod.allow_rotations = true
	mod.pos_x = "east"
	mod.neg_z = "north"
	mod.neg_x = "west"
	mod.pos_z = "south"
	mod.pos_y = "top"
	mod.neg_y = "bot"

	var protos := WfcAdjacencyBuilder.build_from_modules([mod])
	assert_eq(protos.size(), 4, "allow_rotations=true should produce 4 prototypes")

	# rot 0 (0 deg)
	assert_eq(protos[0].mesh_rotation, 0)
	assert_eq(protos[0].pos_x, "east")
	assert_eq(protos[0].neg_z, "north")
	assert_eq(protos[0].neg_x, "west")
	assert_eq(protos[0].pos_z, "south")

	# rot 1 (+90 deg around Y): +X -> -Z -> -X -> +Z -> +X
	assert_eq(protos[1].mesh_rotation, 1)
	assert_eq(protos[1].neg_z, "east", "+X rotates to -Z")
	assert_eq(protos[1].neg_x, "north", "-Z rotates to -X")
	assert_eq(protos[1].pos_z, "west", "-X rotates to +Z")
	assert_eq(protos[1].pos_x, "south", "+Z rotates to +X")
	assert_eq(protos[1].pos_y, "top")
	assert_eq(protos[1].neg_y, "bot")

	# rot 2 (180 deg)
	assert_eq(protos[2].neg_x, "east")
	assert_eq(protos[2].pos_z, "north")
	assert_eq(protos[2].pos_x, "west")
	assert_eq(protos[2].neg_z, "south")

	# rot 3 (270 deg)
	assert_eq(protos[3].pos_z, "east")
	assert_eq(protos[3].pos_x, "north")
	assert_eq(protos[3].neg_z, "west")
	assert_eq(protos[3].neg_x, "south")


func test_symmetric_vs_paired_sockets() -> void:
	assert_true(WfcAdjacencyBuilder.sockets_match("grass", "grass"), "symmetric match")
	assert_false(WfcAdjacencyBuilder.sockets_match("grass", "stone"), "different symmetric tags")

	assert_true(WfcAdjacencyBuilder.sockets_match("cliff_L", "cliff_R"), "_L matches _R")
	assert_true(WfcAdjacencyBuilder.sockets_match("cliff_R", "cliff_L"), "_R matches _L")
	assert_false(WfcAdjacencyBuilder.sockets_match("cliff_L", "cliff_L"), "_L must not match _L")
	assert_false(WfcAdjacencyBuilder.sockets_match("cliff_R", "cliff_R"), "_R must not match _R")

	assert_true(WfcAdjacencyBuilder.sockets_match("edge:a", "edge:b"), ":a matches :b")
	assert_false(WfcAdjacencyBuilder.sockets_match("edge:a", "edge:a"), ":a must not match :a")

	assert_true(WfcAdjacencyBuilder.sockets_match("slope+", "slope-"), "+ matches -")
	assert_false(WfcAdjacencyBuilder.sockets_match("slope+", "slope+"), "+ must not match +")

	assert_true(WfcAdjacencyBuilder.sockets_match("cap@2", "cap@2"), "matching @k")
	assert_false(WfcAdjacencyBuilder.sockets_match("cap@1", "cap@2"), "mismatched @k")


func test_mesh_boundary_signature_matching() -> void:
	var mat := StandardMaterial3D.new()
	var air_mod := WfcModule.new()
	air_mod.id = "air"
	air_mod.is_empty = true
	air_mod.allow_rotations = false

	var earth_mod := WfcModule.new()
	earth_mod.id = "earth"
	earth_mod.mesh = DemoTileset._mesh_earth_fill(mat)
	earth_mod.allow_rotations = false

	var cliff_mod := WfcModule.new()
	cliff_mod.id = "cliff"
	cliff_mod.mesh = DemoTileset._mesh_cliff_straight(mat)
	cliff_mod.allow_rotations = true

	var ramp_mod := WfcModule.new()
	ramp_mod.id = "ramp"
	ramp_mod.mesh = DemoTileset._mesh_sloped_ramp(mat)
	ramp_mod.allow_rotations = true

	earth_mod.pos_x = "manual_keep"
	var mods: Array[WfcModule] = [air_mod, earth_mod, cliff_mod, ramp_mod]
	var tags_by_mod := WfcAdjacencyBuilder.infer_face_signatures_from_meshes(mods, Vector3(2.0, 2.0, 2.0), 0.02)

	# Non-mutating guarantee: authored WfcModule tags stay untouched
	assert_eq(earth_mod.pos_x, "manual_keep", "infer_face_signatures_from_meshes must not mutate input WfcModule")

	var air_tags: PackedStringArray = tags_by_mod[air_mod]
	var earth_tags: PackedStringArray = tags_by_mod[earth_mod]
	var cliff_tags: PackedStringArray = tags_by_mod[cliff_mod]

	# Air faces should be mesh_empty
	assert_eq(air_tags[WfcAdjacencyBuilder.DIR_POS_X], "mesh_empty")
	assert_eq(air_tags[WfcAdjacencyBuilder.DIR_POS_Y], "mesh_empty")

	# Earth's 6 faces are full solid squares -> all match each other symmetrically
	assert_ne(earth_tags[WfcAdjacencyBuilder.DIR_POS_X], "mesh_empty")
	assert_eq(earth_tags[WfcAdjacencyBuilder.DIR_POS_X], earth_tags[WfcAdjacencyBuilder.DIR_NEG_X])
	assert_eq(earth_tags[WfcAdjacencyBuilder.DIR_POS_X], earth_tags[WfcAdjacencyBuilder.DIR_POS_Z])
	assert_true(
		WfcAdjacencyBuilder.sockets_match(
			earth_tags[WfcAdjacencyBuilder.DIR_POS_X],
			earth_tags[WfcAdjacencyBuilder.DIR_NEG_X]
		),
		"earth +X/-X match"
	)

	# Cliff's -Z face is full solid square (same as earth), while +Z is empty/bottom edge (not solid square)
	assert_eq(cliff_tags[WfcAdjacencyBuilder.DIR_NEG_Z], earth_tags[WfcAdjacencyBuilder.DIR_POS_Z], "cliff back matches solid earth")
	assert_ne(cliff_tags[WfcAdjacencyBuilder.DIR_POS_Z], earth_tags[WfcAdjacencyBuilder.DIR_POS_Z], "cliff front does not match solid earth")

	# Cliff's +X and -X are asymmetric profiles -> must pair with each other via :a / :b, NOT self-match
	assert_true(
		WfcAdjacencyBuilder.sockets_match(
			cliff_tags[WfcAdjacencyBuilder.DIR_POS_X],
			cliff_tags[WfcAdjacencyBuilder.DIR_NEG_X]
		),
		"cliff +X and -X must pair together"
	)
	assert_false(
		WfcAdjacencyBuilder.sockets_match(
			cliff_tags[WfcAdjacencyBuilder.DIR_POS_X],
			cliff_tags[WfcAdjacencyBuilder.DIR_POS_X]
		),
		"asymmetric cliff +X must not match +X"
	)

	# Build rotated prototypes and confirm cliff_r0 (+X) connects to cliff_r0 (-X) and NOT reversed cliff_r180 (-X)
	var protos := WfcAdjacencyBuilder.build_from_modules(mods, tags_by_mod)
	var cliff_r0: WfcPrototype = null
	var cliff_r180: WfcPrototype = null
	for p in protos:
		if p.id == "cliff_r0":
			cliff_r0 = p
		elif p.id == "cliff_r180":
			cliff_r180 = p
	assert_true(cliff_r0 != null and cliff_r180 != null, "cliff_r0 and cliff_r180 built")
	assert_true(
		"cliff_r0" in cliff_r0.valid_neighbors[WfcAdjacencyBuilder.DIR_POS_X],
		"aligned cliff_r0 neighbors along +X"
	)
	assert_false(
		"cliff_r180" in cliff_r0.valid_neighbors[WfcAdjacencyBuilder.DIR_POS_X],
		"flipped cliff_r180 must not neighbor cliff_r0 along +X"
	)
	# Ramp's top/side geometry shouldn't false-match air on solid earth face
	assert_true(
		"earth" in cliff_r0.valid_neighbors[WfcAdjacencyBuilder.DIR_NEG_Z],
		"cliff_r0 -Z allows earth (got %s, cliff_neg_z=%s, earth_pos_z=%s)" % [
			str(cliff_r0.valid_neighbors[WfcAdjacencyBuilder.DIR_NEG_Z]),
			cliff_r0.neg_z,
			earth_tags[WfcAdjacencyBuilder.DIR_POS_Z],
		]
	)


func test_json_schema_loader() -> void:
	var sample_json := JSON.stringify({
		"p-1": {
			"mesh_name": "",
			"mesh_rotation": 0,
			"posX": "air",
			"negX": "air",
			"posY": "air",
			"negY": "air",
			"posZ": "air",
			"negZ": "air",
			"constrain_to": "",
			"constrain_from": "bot",
			"weight": 2.0,
			"valid_neighbours": [["p-1", "p0"], ["p-1"], ["p-1"], ["p-1"], ["p-1"], ["p-1", "p0"]]
		},
		"p0": {
			"mesh_name": "ground",
			"mesh_rotation": 1,
			"posX": "g",
			"negX": "g",
			"posY": "g",
			"negY": "g",
			"posZ": "air",
			"negZ": "solid",
			"constrain_to": "bot",
			"constrain_from": "",
			"weight": 1.5,
			"valid_neighbours": [["p0"], ["p0"], ["p0"], ["p0"], ["p-1"], []]
		}
	})

	var ts := WfcTileset.new()
	var err := ts.load_from_json(sample_json)
	assert_eq(err, OK)
	assert_eq(ts.prototypes.size(), 2)
	assert_true(ts.cap_top_with_empty, "p-1 sentinel enables top empty cap")

	var idx_empty := ts.get_prototype_index("p-1")
	var idx_ground := ts.get_prototype_index("p0")
	assert_ge(idx_empty, 0)
	assert_ge(idx_ground, 0)

	var p_empty := ts.prototypes[idx_empty]
	var p_ground := ts.prototypes[idx_ground]
	assert_true(p_empty.is_empty)
	assert_eq(p_empty.constrain_from, "bottom")
	assert_eq(p_ground.constrain_to, "bottom")
	assert_eq(p_ground.mesh_rotation, 1)
	assert_true(idx_empty in p_ground.valid_neighbor_indices[WfcAdjacencyBuilder.DIR_POS_Y])


func assert_ge(a: int, b: int, msg: String = "") -> bool:
	return assert_true(a >= b, "%s (%d >= %d)" % [msg, a, b])
