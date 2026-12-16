shader_type spatial;
render_mode unshaded, blend_add, cull_front, depth_draw_never, fog_disabled;

uniform vec4 atmosphere_color : source_color = vec4(0.44, 0.72, 1.0, 1.0);
uniform float atmosphere_density = 1.0;

void fragment() {
	float facing = clamp(abs(dot(normalize(NORMAL), VIEW)), 0.0, 1.0);
	// Back faces show through the clear sky around the silhouette and from inside.
	// Feather the grazing edge so the shell falls away into space.
	float rim = pow(1.0 - facing, 2.0) * smoothstep(0.0, 0.26, facing);
	ALBEDO = atmosphere_color.rgb * atmosphere_density;
	ALPHA = rim;
}
