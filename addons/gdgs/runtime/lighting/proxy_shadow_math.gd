@tool
extends RefCounted

## Pure helpers for the screen-space proxy-shadow hack.
##
## Kept free of Nodes so the projection/mix can be unit-tested headless.
## The shaders re-implement the same formulae — keep the comments in parity.

## Layer once used for a main-world receive hull. The receive pass now lives
## in a private SubViewport world; kept so older scenes that stripped bit 20
## on a camera stay valid.
const RECEIVE_LAYER := 20
## Alpha below this is a clear background pixel, not a hull sample. Treating
## those as valid replaces the light rig with black and flattens relight.
const COVERAGE_MIN := 0.1
const CASTER_NAME := "_GdgsLightingProxy"
const RECEIVER_NAME := "_GdgsLightingProxyReceive"


static func receive_layer_mask() -> int:
	return 1 << (RECEIVE_LAYER - 1)


## True for internal proxy meshes that must not be mirrored into the receive
## buffer's private world (they would coplanar-shadow the hull).
static func is_internal_proxy_name(node_name: String) -> bool:
	return node_name == CASTER_NAME or node_name == RECEIVER_NAME or node_name.begins_with("_GdgsProxy")


## Project a world-space point into the proxy buffer's UV (ViewportTexture
## origin top-left). When `proj.y.y` is already negative (Vulkan/Forward+
## render-target flip), NDC is flipped for us; when it is positive
## (gl_compatibility) we apply `1 - y` ourselves. Always flipping inverted
## the buffer on Forward+. `ok` is false behind the camera or outside the frustum.
static func project_world(world: Vector3, view: Projection, proj: Projection) -> Dictionary:
	var clip := proj * view * Vector4(world.x, world.y, world.z, 1.0)
	if clip.w <= 0.0001:
		return {"ok": false, "uv": Vector2.ZERO}
	var ndc := Vector2(clip.x / clip.w, clip.y / clip.w)
	var uv := Vector2(ndc.x * 0.5 + 0.5, ndc.y * 0.5 + 0.5)
	if proj.y.y > 0.0:
		uv.y = 1.0 - uv.y
	var inside := uv.x >= 0.0 and uv.x <= 1.0 and uv.y >= 0.0 and uv.y <= 1.0
	return {"ok": inside, "uv": uv}


## Per-splat directional term after the proxy sample. Confidence still gates
## floaters: a sample on the hull must not light a splat that has no surface.
## `coverage` is the side-buffer alpha; background pixels must keep the rig.
static func combine_direct(
	rig_direct: Vector3,
	proxy_rgb: Vector3,
	confidence: float,
	sample_ok: bool,
	receive: bool,
	coverage: float = 1.0
) -> Vector3:
	var use_proxy := receive and sample_ok and coverage > COVERAGE_MIN
	var direct := proxy_rgb if use_proxy else rig_direct
	return direct * confidence
