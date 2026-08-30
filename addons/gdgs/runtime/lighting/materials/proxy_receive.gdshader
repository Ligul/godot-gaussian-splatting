shader_type spatial;
// cull_front + flipped NORMAL: the proxy winding that is correct for the
// SHADOWS_ONLY caster reads inside-out under Godot's lit pass in the side
// buffer (far-side interior, opposite terminator). Drawing the other face and
// flipping N restores an outward shell for Lambert / shadow receiving.
render_mode diffuse_lambert, specular_disabled, ambient_light_disabled, fog_disabled, cull_front;

// White Lambert hull for the proxy-shadow SubViewport. Ambient is disabled so
// the buffer holds Godot's shadowed direct light, which the splat shaders
// swap in for their own unshadowed light-rig loop.
//
// ALPHA + scissor stays in the opaque pipeline (casts and receives shadows)
// while writing framebuffer alpha 1 against the transparent clear, so splat
// shaders can tell hull pixels from empty space.

void fragment() {
	NORMAL = -NORMAL;
	ALBEDO = vec3(1.0);
	ROUGHNESS = 1.0;
	METALLIC = 0.0;
	SPECULAR = 0.0;
	ALPHA = 1.0;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
}
