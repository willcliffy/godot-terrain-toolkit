shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx;

// World-space slope and elevation terrain shader blending valley meadow,
// upland grass, steep rock cliffs, and high-altitude snow caps.

uniform vec4 low_color : source_color = vec4(0.16, 0.34, 0.13, 1.0);
uniform vec4 flat_color : source_color = vec4(0.30, 0.49, 0.21, 1.0);
uniform vec4 slope_color : source_color = vec4(0.43, 0.38, 0.34, 1.0);
uniform vec4 snow_color : source_color = vec4(0.92, 0.94, 0.97, 1.0);

uniform float low_height = -8.0;
uniform float mid_height = 10.0;
uniform float snow_height = 24.0;
uniform float snow_blend_range = 6.0;

uniform float slope_threshold : hint_range(0.0, 1.0, 0.01) = 0.74;
uniform float slope_blend : hint_range(0.01, 0.5, 0.01) = 0.14;
uniform float snow_slope_min : hint_range(0.0, 1.0, 0.01) = 0.58;

uniform float roughness_grass : hint_range(0.0, 1.0, 0.01) = 0.88;
uniform float roughness_rock : hint_range(0.0, 1.0, 0.01) = 0.92;
uniform float roughness_snow : hint_range(0.0, 1.0, 0.01) = 0.52;
uniform float detail_strength : hint_range(0.0, 0.25, 0.01) = 0.06;

varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 wn = normalize(world_normal);
	float flatness = clamp(wn.y, 0.0, 1.0);

	// Subtle deterministic world-space variation to break up uniform bands.
	float wave = sin(world_pos.x * 0.08) * cos(world_pos.z * 0.08) * 0.5
			   + sin((world_pos.x - world_pos.z) * 0.21) * 0.5;
	float h = world_pos.y + wave * 1.4;

	float alt_t = smoothstep(low_height, mid_height, h);
	vec3 meadow = mix(low_color.rgb, flat_color.rgb, alt_t);

	float grass_mask = smoothstep(slope_threshold - slope_blend, slope_threshold + slope_blend, flatness);
	vec3 base_col = mix(slope_color.rgb, meadow, grass_mask);
	float base_rough = mix(roughness_rock, roughness_grass, grass_mask);

	float snow_alt = smoothstep(snow_height - snow_blend_range, snow_height + snow_blend_range, h);
	float snow_slope = smoothstep(snow_slope_min - 0.1, snow_slope_min + 0.1, flatness);
	float snow_mask = snow_alt * snow_slope;

	vec3 final_col = mix(base_col, snow_color.rgb, snow_mask);
	final_col *= 1.0 + wave * detail_strength;

	ALBEDO = clamp(final_col, vec3(0.0), vec3(1.0));
	ROUGHNESS = mix(base_rough, roughness_snow, snow_mask);
	SPECULAR = mix(0.25, 0.45, snow_mask);
}
