shader_type spatial;

// Coarse-LOD inner-clip shader for HexTerrain (lod >= 1).
// Discards fragments inside `inner_clip_radius` around `viewer_xz` on the XZ plane
// so overlapping coarse macro-hex rings never poke through finer nearby chunks.

uniform vec2 viewer_xz = vec2(0.0, 0.0);
uniform float inner_clip_radius = 0.0;
uniform float roughness_val : hint_range(0.0, 1.0) = 1.0;
uniform float metallic_val : hint_range(0.0, 1.0) = 0.0;

varying vec2 v_world_xz;

void vertex() {
	vec4 world_pos = MODEL_MATRIX * vec4(VERTEX, 1.0);
	v_world_xz = world_pos.xz;
}

void fragment() {
	if (inner_clip_radius > 0.0) {
		vec2 delta = v_world_xz - viewer_xz;
		if (dot(delta, delta) < inner_clip_radius * inner_clip_radius) {
			discard;
		}
	}
	ALBEDO = COLOR.rgb;
	ROUGHNESS = roughness_val;
	METALLIC = metallic_val;
}
