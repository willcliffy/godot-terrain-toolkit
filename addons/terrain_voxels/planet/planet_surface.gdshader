shader_type spatial;

uniform mat4 world_to_planet = mat4(1.0);
uniform float planet_radius = 1000.0;
uniform vec4 color_low : source_color = vec4(1.0);
uniform vec4 color_mid : source_color = vec4(1.0);
uniform vec4 color_high : source_color = vec4(1.0);
uniform vec4 color_peak : source_color = vec4(1.0);
uniform vec4 color_steep : source_color = vec4(1.0);
// Low, mid, high and peak heights above the base radius, in meters.
uniform vec4 altitude_bands = vec4(-400.0, -40.0, 240.0, 480.0);
uniform vec2 slope_thresholds = vec2(0.07, 0.36);
uniform float noise_scale = 0.003;
uniform bool flat_mode = false;

// Mid and near surfaces overlap by one voxel while the near terrain streams in.
uniform int layer = 0; // Far = 0, mid = 1, near = 2.
uniform vec3 hide_center = vec3(0.0);
uniform float hide_radius = 0.0;
uniform float overlap = 0.0;

// Scene depth fog would obscure far and mid planets. Only streamed terrain
// receives depth fog, using the active atmosphere's range, density and tint.
uniform vec4 fog_color : source_color = vec4(1.0);
uniform float fog_density = 0.0;
uniform float fog_depth_end = 1.0;

varying vec3 planet_pos;
varying vec3 planet_normal;

void vertex() {
	mat4 model_to_planet = world_to_planet * MODEL_MATRIX;
	planet_pos = (model_to_planet * vec4(VERTEX, 1.0)).xyz;
	planet_normal = transpose(inverse(mat3(model_to_planet))) * NORMAL;
}

float lattice_value(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}

float value_noise(vec3 p) {
	vec3 cell = floor(p);
	vec3 w = fract(p);
	w = w * w * (3.0 - 2.0 * w);
	vec3 x = vec3(1.0, 0.0, 0.0);
	vec3 y = x.zxy;
	vec3 z = x.yzx;
	float a = mix(lattice_value(cell), lattice_value(cell + x), w.x);
	float b = mix(lattice_value(cell + y), lattice_value(cell + y + x), w.x);
	float c = mix(lattice_value(cell + z), lattice_value(cell + z + x), w.x);
	float d = mix(lattice_value(cell + z + y), lattice_value(cell + z + y + x), w.x);
	return mix(mix(a, b, w.y), mix(c, d, w.y), w.z);
}

void fragment() {
	float d = distance(planet_pos, hide_center);
	if ((layer == 1 && d < hide_radius) || (layer == 2 && d > hide_radius + overlap)) {
		discard;
	}
	ROUGHNESS = 1.0;
	float fog_amount = layer == 2 ? fog_density * clamp(-VERTEX.z / fog_depth_end, 0.0, 1.0) : 0.0;
	FOG = vec4(fog_color.rgb, fog_amount);
	if (flat_mode) {
		ALBEDO = (color_low.rgb + 2.0 * color_mid.rgb + color_high.rgb) * 0.25;
	} else {
		float altitude = length(planet_pos) - planet_radius;
		float slope = 1.0 - dot(normalize(planet_normal), normalize(planet_pos));
		vec3 color = mix(color_low.rgb, color_mid.rgb, smoothstep(altitude_bands.x, altitude_bands.y, altitude));
		color = mix(color, color_high.rgb, smoothstep(altitude_bands.y, altitude_bands.z, altitude));
		color = mix(color, color_peak.rgb, smoothstep(altitude_bands.z, altitude_bands.w, altitude));
		color = mix(color, color_steep.rgb, smoothstep(slope_thresholds.x, slope_thresholds.y, slope));
		ALBEDO = color * mix(0.90, 1.10, value_noise(planet_pos * noise_scale));
	}
}
