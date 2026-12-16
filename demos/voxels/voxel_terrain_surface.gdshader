shader_type spatial;

uniform vec4 color_low : source_color = vec4(0.18, 0.34, 0.16, 1.0);
uniform vec4 color_mid : source_color = vec4(0.32, 0.46, 0.22, 1.0);
uniform vec4 color_high : source_color = vec4(0.46, 0.43, 0.38, 1.0);
uniform vec4 color_peak : source_color = vec4(0.86, 0.87, 0.90, 1.0);
uniform vec4 color_cliff : source_color = vec4(0.28, 0.25, 0.23, 1.0);
uniform vec4 color_cave : source_color = vec4(0.16, 0.14, 0.13, 1.0);
uniform vec4 height_bands = vec4(-14.0, -2.0, 10.0, 22.0);
uniform float noise_scale = 0.08;

varying vec3 world_pos;
varying vec3 world_nrm;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_nrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float hash3(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

float vnoise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash3(i);
	float n100 = hash3(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash3(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash3(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash3(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash3(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash3(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash3(i + vec3(1.0, 1.0, 1.0));
	return mix(
		mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
		mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y),
		f.z
	);
}

void fragment() {
	vec3 n = normalize(world_nrm);
	float up = n.y;
	float h = world_pos.y;
	vec3 base = mix(color_low.rgb, color_mid.rgb, smoothstep(height_bands.x, height_bands.y, h));
	base = mix(base, color_high.rgb, smoothstep(height_bands.y, height_bands.z, h));
	base = mix(base, color_peak.rgb, smoothstep(height_bands.z, height_bands.w, h));
	float cliff_factor = smoothstep(0.84, 0.52, up);
	vec3 col = mix(base, color_cliff.rgb, cliff_factor);
	float overhang_factor = smoothstep(0.05, -0.35, up);
	col = mix(col, color_cave.rgb, overhang_factor);
	float grain = mix(0.88, 1.12, vnoise(world_pos * noise_scale));
	ALBEDO = col * grain;
	ROUGHNESS = 0.92;
}
