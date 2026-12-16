shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// Heightmap & clipmap displacement parameters (kept in sync by ClipmapTerrain)
uniform sampler2D heightmap : filter_linear, repeat_enable;
uniform vec2 world_offset = vec2(0.0);
uniform float height_scale = 28.0;
uniform float height_offset = 0.0;
uniform float world_uv_scale = 0.0025;
uniform bool debug_lod_rings = false;

// Biome & slope shading palette
uniform vec3 color_valley : source_color = vec3(0.14, 0.31, 0.13);
uniform vec3 color_meadow : source_color = vec3(0.28, 0.44, 0.19);
uniform vec3 color_alpine : source_color = vec3(0.46, 0.42, 0.35);
uniform vec3 color_rock : source_color = vec3(0.30, 0.27, 0.24);
uniform vec3 color_snow : source_color = vec3(0.90, 0.93, 0.97);
uniform float snow_height : hint_range(0.0, 1.0) = 0.68;
uniform float rock_slope : hint_range(0.0, 1.0) = 0.26;

varying vec2 v_world_xz;
varying float v_height;
varying float v_ring_index;
varying float v_ring_step;


vec3 _ring_debug_color(int idx) {
	int m = idx - (idx / 6) * 6;
	if (m == 0) return vec3(0.15, 0.85, 0.95);
	if (m == 1) return vec3(0.22, 0.85, 0.38);
	if (m == 2) return vec3(0.95, 0.78, 0.18);
	if (m == 3) return vec3(0.96, 0.42, 0.20);
	if (m == 4) return vec3(0.84, 0.28, 0.88);
	return vec3(0.32, 0.48, 0.96);
}


void vertex() {
	// world_offset tracks the snapped XZ mesh origin; MODEL_MATRIX handles both
	// snapped mesh translation and any parent ClipmapTerrain world placement.
	vec2 world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
	vec2 hm_uv = world_xz * world_uv_scale;
	float h = textureLod(heightmap, hm_uv, 0.0).r;
	float disp = h * height_scale + height_offset;
	VERTEX.y += disp;

	vec2 eps_uv = 1.0 / vec2(max(textureSize(heightmap, 0), ivec2(1)));
	vec2 eps_world = eps_uv / max(world_uv_scale, 1e-6);
	float hL = textureLod(heightmap, hm_uv - vec2(eps_uv.x, 0.0), 0.0).r * height_scale;
	float hR = textureLod(heightmap, hm_uv + vec2(eps_uv.x, 0.0), 0.0).r * height_scale;
	float hU = textureLod(heightmap, hm_uv - vec2(0.0, eps_uv.y), 0.0).r * height_scale;
	float hD = textureLod(heightmap, hm_uv + vec2(0.0, eps_uv.y), 0.0).r * height_scale;
	NORMAL = normalize(vec3((hL - hR) / (2.0 * eps_world.x), 1.0, (hU - hD) / (2.0 * eps_world.y)));

	v_world_xz = world_xz;
	v_height = disp;
	v_ring_index = UV2.x;
	v_ring_step = max(UV2.y, 0.01);
}


void fragment() {
	vec2 hm_uv = v_world_xz * world_uv_scale;
	vec2 eps_uv = 1.0 / vec2(max(textureSize(heightmap, 0), ivec2(1)));
	vec2 eps_world = eps_uv / max(world_uv_scale, 1e-6);

	float hL = texture(heightmap, hm_uv - vec2(eps_uv.x, 0.0)).r * height_scale;
	float hR = texture(heightmap, hm_uv + vec2(eps_uv.x, 0.0)).r * height_scale;
	float hU = texture(heightmap, hm_uv - vec2(0.0, eps_uv.y)).r * height_scale;
	float hD = texture(heightmap, hm_uv + vec2(0.0, eps_uv.y)).r * height_scale;
	vec3 world_normal = normalize(vec3((hL - hR) / (2.0 * eps_world.x), 1.0, (hU - hD) / (2.0 * eps_world.y)));
	NORMAL = normalize((VIEW_MATRIX * vec4(world_normal, 0.0)).xyz);

	float h_norm = clamp((v_height - height_offset) / max(height_scale, 0.001), 0.0, 1.0);
	float slope = 1.0 - clamp(world_normal.y, 0.0, 1.0);
	float detail = texture(heightmap, hm_uv * 7.5).r;

	// Height-based vegetation & alpine progression
	vec3 grass = mix(color_valley, color_meadow, smoothstep(0.12, 0.45, h_norm + (detail - 0.5) * 0.12));
	vec3 ground = mix(grass, color_alpine, smoothstep(0.42, 0.68, h_norm + (detail - 0.5) * 0.08));

	// Slope-based stratified rock cliffs
	float strata = 0.88 + 0.16 * sin(v_height * 0.6 + detail * 3.0);
	vec3 rock = color_rock * strata;
	float rock_blend = smoothstep(rock_slope * 0.55, rock_slope, slope);
	vec3 albedo = mix(ground, rock, rock_blend);

	// High-altitude snow on gentler slopes
	float snow_h = smoothstep(snow_height, snow_height + 0.14, h_norm + (detail - 0.5) * 0.06);
	float snow_s = 1.0 - smoothstep(0.18, 0.38, slope);
	float snow_blend = snow_h * snow_s;
	albedo = mix(albedo, color_snow, snow_blend);

	float rough = mix(0.88, 0.62, snow_blend);

	if (debug_lod_rings) {
		int ring_i = int(round(v_ring_index));
		vec3 ring_col = _ring_debug_color(ring_i);
		albedo = mix(albedo, ring_col, 0.62);

		vec2 grid_uv = v_world_xz / v_ring_step;
		vec2 fw = max(fwidth(grid_uv), vec2(1e-4));
		vec2 grid = abs(fract(grid_uv - 0.5) - 0.5) / fw;
		float line = 1.0 - clamp(min(grid.x, grid.y), 0.0, 1.0);
		albedo = mix(albedo, vec3(0.06, 0.07, 0.09), line * 0.72);
	}

	ALBEDO = albedo;
	ROUGHNESS = rough;
	METALLIC = 0.0;
}
