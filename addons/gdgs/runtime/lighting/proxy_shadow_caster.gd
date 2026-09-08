@tool
extends RefCounted

## Mounts the baked lighting proxy as `_GdgsLightingProxy`: a SHADOWS_ONLY
## MeshInstance3D on the default layers. Invisible to every camera, it still
## writes the hull into every light's shadow map so ordinary geometry receives
## the splat scene's shadow.
##
## The receive hull is not mounted here. It lives in the proxy-shadow
## SubViewport's private world, so this SHADOWS_ONLY copy cannot coplanar-
## shadow it.

const MATH := preload("res://addons/gdgs/runtime/lighting/proxy_shadow_math.gd")

const CASTER_NAME := MATH.CASTER_NAME
const RECEIVER_NAME := MATH.RECEIVER_NAME
const EXTRA_CULL_MARGIN := 16384.0


static func sync(node: Node3D, lighting: Object, enabled: bool) -> void:
	_sync_named(
		node, lighting, enabled, CASTER_NAME,
		GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY,
		1,
		null
	)


## Frees a leftover receive hull from older builds. Receiving now happens
## inside `proxy_shadow_buffer.gd`'s private world, not on the splat node.
static func clear_receiver(node: Node3D) -> void:
	if node == null or not is_instance_valid(node):
		return
	_free_named(node, RECEIVER_NAME)


static func clear(node: Node3D) -> void:
	if node == null or not is_instance_valid(node):
		return
	_free_named(node, CASTER_NAME)
	_free_named(node, RECEIVER_NAME)


static func _sync_named(
	node: Node3D,
	lighting: Object,
	enabled: bool,
	child_name: String,
	shadow_mode: GeometryInstance3D.ShadowCastingSetting,
	layers: int,
	material: Material
) -> void:
	if node == null or not is_instance_valid(node) or not node.is_inside_tree():
		return
	var mesh: ArrayMesh = null
	if enabled and lighting != null and is_instance_valid(lighting):
		if lighting.has_method("build_proxy_mesh") and bool(lighting.call("has_proxy_mesh")):
			mesh = lighting.call("build_proxy_mesh")
	if mesh == null:
		_free_named(node, child_name)
		return

	var instance := node.get_node_or_null(NodePath(child_name)) as MeshInstance3D
	if instance == null:
		instance = MeshInstance3D.new()
		instance.name = child_name
		node.add_child(instance, false, Node.INTERNAL_MODE_BACK)
	instance.transform = Transform3D.IDENTITY
	instance.mesh = mesh
	instance.cast_shadow = shadow_mode
	instance.layers = layers
	instance.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	instance.extra_cull_margin = EXTRA_CULL_MARGIN
	instance.material_override = material


static func _free_named(node: Node3D, child_name: String) -> void:
	var instance := node.get_node_or_null(NodePath(child_name)) as MeshInstance3D
	if instance != null:
		instance.queue_free()
