shader_type spatial;
render_mode cull_disabled;

// Ground for baked valleys. The bake supplies one colour per 5 m vertex; this adds
// grass, sand and rock detail on top, in world space, so it stays sharp however
// far the camera zooms in. Detail comes from procedural noise, not textures, and
// each layer fades out once it is finer than a pixel (so it never shimmers).

uniform float detail_strength : hint_range(0.0, 2.0) = 1.4;

varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
			mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x), f.y);
}

// Noise at `freq` cycles per metre, zero-centred, faded out as it gets finer than
// `pixel` (metres per screen pixel).
float layer(vec2 p, float freq, float pixel) {
	float fade = 1.0 - smoothstep(0.25, 0.6, pixel * freq);
	// Turned a little differently for each frequency, so the grid never lines up.
	float turn = freq * 2.399;
	mat2 rotate = mat2(vec2(cos(turn), sin(turn)), vec2(-sin(turn), cos(turn)));
	return (value_noise(rotate * p * freq + freq * 17.3) - 0.5) * fade;
}

vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, step(c, vec3(0.04045)));
}

void fragment() {
	// Godot hands the bake's colours over encoded once more; decoding once gives
	// the colour as baked, which is also what the original vertex-colour material
	// lit (so the ground keeps its familiar brightness).
	vec3 baked = srgb_to_linear(COLOR.rgb);
	vec3 base = baked;
	vec2 p = world_pos.xz;
	float pixel = max(length(fwidth(p)), 0.0001);

	float slope = 1.0 - clamp(world_normal.y, 0.0, 1.0);
	float water = smoothstep(0.0, 0.15, baked.b - max(baked.r, baked.g) + 0.05);
	float sand = smoothstep(0.05, 0.2, baked.r - baked.b) * smoothstep(0.25, 0.0, abs(baked.r - baked.g - 0.06));
	float rock = smoothstep(0.3, 0.55, slope);
	float grass = clamp(1.0 - sand - rock, 0.0, 1.0) * (1.0 - water);

	// Brightness: patches of lush and dry ground, then finer mottling and grain.
	float patches = layer(p, 0.045, pixel) * 0.5 + layer(p, 0.18, pixel) * 0.5;
	float mottle = layer(p, 0.9, pixel);
	float grain = layer(p, 4.5, pixel);
	float blades = layer(vec2(p.x * 0.35, p.y * 2.6), 5.0, pixel);

	float shade = patches * 0.55 + mottle * 0.45 * grass + grain * 0.35 + blades * 0.3 * grass;
	// Rock: strata across the slope, and a cooler, greyer tone.
	float strata = layer(vec2(p.x * 0.4 + p.y * 0.3, world_pos.y * 2.4), 1.1, pixel) * 2.0;
	shade += strata * rock * 0.6;
	// Sand: faint ripples.
	shade += layer(vec2(p.x * 0.5, p.y * 3.0), 2.2, pixel) * sand * 0.5;

	// Colour drift: grass varies between yellower and bluer greens.
	vec3 drift = vec3(1.0 + patches * 0.25, 1.0, 1.0 - patches * 0.25);
	vec3 color = base * mix(vec3(1.0), drift, grass);
	color = mix(color, color * vec3(0.92, 0.95, 1.0), rock);
	color *= 1.0 + shade * detail_strength * (1.0 - 0.8 * water);
	ALBEDO = color;
	ROUGHNESS = 1.0;

	// Small bumps for the light to catch, from the slope of the fine layers.
	vec2 e = vec2(0.12, 0.0);
	float bump_here = layer(p, 3.0, pixel) + layer(p, 0.9, pixel) * 0.8;
	float bump_x = layer(p + e.xy, 3.0, pixel) + layer(p + e.xy, 0.9, pixel) * 0.8;
	float bump_z = layer(p + e.yx, 3.0, pixel) + layer(p + e.yx, 0.9, pixel) * 0.8;
	vec3 tilt = vec3(-(bump_x - bump_here), 0.0, -(bump_z - bump_here)) * 3.5 * detail_strength * (1.0 - water);
	// Tilt the normal Godot already gives (it faces away on the far side of a
	// two-sided mesh), so the light falls as it did before.
	vec3 tilt_view = (VIEW_MATRIX * vec4(tilt, 0.0)).xyz;
	NORMAL = normalize(NORMAL + (FRONT_FACING ? 1.0 : -1.0) * tilt_view);
}
