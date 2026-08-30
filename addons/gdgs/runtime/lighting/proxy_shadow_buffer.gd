@tool
extends Node

## One SubViewport that draws the lighting-proxy hull with Godot lights and
## shadows, producing a texture splat shaders sample in screen space.
##
## Uses a private World3D. Sharing the main world put the SHADOWS_ONLY hull
## (needed so splats still shadow other geometry) into the same shadow maps as the
## receiver, which coplanar-shadowed the whole buffer to black. Lights and
## other casters are mirrored in; the main-world SHADOWS_ONLY proxy is not.
## The receive hull itself casts, so self-shadow works here.

const MATH := preload("res://addons/gdgs/runtime/lighting/proxy_shadow_math.gd")
const RECEIVE_SHADER := preload("res://addons/gdgs/runtime/lighting/materials/proxy_receive.gdshader")

const NODE_NAME := "_GdgsProxyShadowBuffer"
const SIZE_SCALE := 0.5
const MIN_SIZE := 64
const EXTRA_CULL_MARGIN := 16384.0
## Voxel hulls acne easily; floor the mirrored lights' bias so self-shadow
## stays usable without blacking the whole shell out.
const PROXY_SHADOW_BIAS_FLOOR := 0.05
const PROXY_SHADOW_NORMAL_BIAS_FLOOR := 2.0

var _viewport: SubViewport
var _camera: Camera3D
var _lights_root: Node3D
var _casters_root: Node3D
var _hulls_root: Node3D
var _receive_material: ShaderMaterial
var _light_copies: Dictionary = {}
var _caster_copies: Dictionary = {}
var _hull_copies: Dictionary = {}
var _hull_meshes: Dictionary = {}
var _frames_rendered := 0
var _active := false


static func ensure(context: Node) -> Node:
	if context == null or not is_instance_valid(context) or not context.is_inside_tree():
		return null
	var tree := context.get_tree()
	if tree == null or tree.root == null:
		return null
	var existing := tree.root.get_node_or_null(NODE_NAME)
	if existing != null:
		return existing
	var script: Script = load("res://addons/gdgs/runtime/lighting/proxy_shadow_buffer.gd")
	if script == null:
		return null
	var node: Node = (script as GDScript).new()
	node.name = NODE_NAME
	tree.root.add_child(node)
	return node


func _ready() -> void:
	process_priority = -100
	_viewport = SubViewport.new()
	_viewport.name = "ProxyShadowViewport"
	_viewport.own_world_3d = true
	# Clear to alpha 0 so splat shaders can tell hull pixels (opaque, a=1)
	# from empty space.
	_viewport.transparent_bg = true
	_viewport.handle_input_locally = false
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_viewport.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	_viewport.positional_shadow_atlas_size = 2048
	_viewport.size = Vector2i(MIN_SIZE, MIN_SIZE)
	_viewport.msaa_3d = Viewport.MSAA_DISABLED
	add_child(_viewport)
	_camera = Camera3D.new()
	_camera.name = "ProxyShadowCamera"
	_camera.current = true
	_viewport.add_child(_camera)
	_lights_root = Node3D.new()
	_lights_root.name = "MirroredLights"
	_viewport.add_child(_lights_root)
	_casters_root = Node3D.new()
	_casters_root.name = "MirroredCasters"
	_viewport.add_child(_casters_root)
	_hulls_root = Node3D.new()
	_hulls_root.name = "ProxyHulls"
	_viewport.add_child(_hulls_root)
	_receive_material = ShaderMaterial.new()
	_receive_material.shader = RECEIVE_SHADER
	# Editor camera often moves after _process; resync just before draw so the
	# side buffer matches the pose the splat pass will project with.
	if not RenderingServer.frame_pre_draw.is_connected(_on_frame_pre_draw):
		RenderingServer.frame_pre_draw.connect(_on_frame_pre_draw)


func _exit_tree() -> void:
	if RenderingServer.frame_pre_draw.is_connected(_on_frame_pre_draw):
		RenderingServer.frame_pre_draw.disconnect(_on_frame_pre_draw)


func set_active(active: bool) -> void:
	_active = active
	if _viewport == null:
		return
	_viewport.render_target_update_mode = (
		SubViewport.UPDATE_ALWAYS if active else SubViewport.UPDATE_DISABLED
	)
	if not active:
		_frames_rendered = 0


func is_live() -> bool:
	return _active and _frames_rendered >= 2 and _viewport != null


func get_color_texture() -> Texture:
	if _viewport == null or not is_live():
		return null
	return _viewport.get_texture()


func get_rd_texture_rid() -> RID:
	var texture := get_color_texture()
	if texture == null:
		return RID()
	if not RenderingServer.has_method("texture_get_rd_texture"):
		return RID()
	return RenderingServer.call("texture_get_rd_texture", texture.get_rid()) as RID


func _process(_delta: float) -> void:
	if not _active or _viewport == null or _camera == null:
		return
	var source := _find_view_camera()
	if source == null:
		return
	_host_under_view(source)
	_sync_camera(source)
	_sync_environment(source)
	_sync_size(source)
	var scene_root := _find_scene_root()
	if scene_root != null:
		_sync_lights(scene_root)
		_sync_casters(scene_root)
		_sync_hulls(scene_root)
	_frames_rendered += 1


func _on_frame_pre_draw() -> void:
	if not _active or _viewport == null or _camera == null:
		return
	var source := _find_view_camera()
	if source == null:
		return
	_host_under_view(source)
	_sync_camera(source)


## Keep the SubViewport under the viewing Viewport so it updates in that
## viewport's draw pass. Sitting on the scene-tree root made the editor sample
## last frame's buffer while the camera had already moved.
func _host_under_view(source: Camera3D) -> void:
	var host := source.get_viewport()
	if host == null or not is_instance_valid(host) or _viewport.get_parent() == host:
		return
	_viewport.reparent(host)


func _sync_camera(source: Camera3D) -> void:
	_camera.global_transform = source.global_transform
	_camera.fov = source.fov
	_camera.near = source.near
	_camera.far = source.far
	_camera.keep_aspect = source.keep_aspect
	_camera.projection = source.projection
	if source.projection == Camera3D.PROJECTION_ORTHOGONAL:
		_camera.size = source.size
	_camera.attributes = source.attributes


func _sync_environment(source: Camera3D) -> void:
	var parent_viewport := source.get_viewport()
	if parent_viewport == null or parent_viewport.world_3d == null or _viewport.world_3d == null:
		return
	_viewport.world_3d.environment = parent_viewport.world_3d.environment
	_viewport.world_3d.camera_attributes = parent_viewport.world_3d.camera_attributes
	_viewport.world_3d.fallback_environment = parent_viewport.world_3d.fallback_environment


func _sync_size(source: Camera3D) -> void:
	var parent_viewport := source.get_viewport()
	if parent_viewport == null:
		return
	var target := Vector2i(parent_viewport.get_visible_rect().size * SIZE_SCALE)
	target.x = maxi(target.x, MIN_SIZE)
	target.y = maxi(target.y, MIN_SIZE)
	if _viewport.size != target:
		_viewport.size = target


func _sync_lights(scene_root: Node) -> void:
	var wanted: Dictionary = {}
	for node in scene_root.find_children("*", "Light3D", true, false):
		var light := node as Light3D
		if light == null or not light.is_visible_in_tree():
			continue
		wanted[light.get_instance_id()] = light
	_prune_copies(_light_copies, wanted)
	for id in wanted:
		var src: Light3D = wanted[id]
		var copy: Light3D = _light_copies.get(id) as Light3D
		if copy == null or not is_instance_valid(copy):
			copy = src.duplicate() as Light3D
			if copy == null:
				continue
			_lights_root.add_child(copy)
			_light_copies[id] = copy
		_copy_light_state(src, copy)


func _sync_casters(scene_root: Node) -> void:
	var wanted: Dictionary = {}
	for node in scene_root.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		if mesh_instance == null or mesh_instance.mesh == null:
			continue
		if MATH.is_internal_proxy_name(String(mesh_instance.name)):
			continue
		if mesh_instance.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			continue
		if not mesh_instance.is_visible_in_tree():
			continue
		wanted[mesh_instance.get_instance_id()] = mesh_instance
	_prune_copies(_caster_copies, wanted)
	for id in wanted:
		var src: MeshInstance3D = wanted[id]
		var copy: MeshInstance3D = _caster_copies.get(id) as MeshInstance3D
		if copy == null or not is_instance_valid(copy):
			copy = MeshInstance3D.new()
			copy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
			copy.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			copy.extra_cull_margin = EXTRA_CULL_MARGIN
			_casters_root.add_child(copy)
			_caster_copies[id] = copy
		copy.mesh = src.mesh
		copy.global_transform = src.global_transform


func _sync_hulls(scene_root: Node) -> void:
	var wanted: Dictionary = {}
	for node in scene_root.find_children("*", "VisualInstance3D", true, false):
		if not _is_splat_node(node):
			continue
		if not bool(node.get("relight_enabled")) or not bool(node.get("relight_receive_shadows")):
			continue
		var lighting: Variant = node.get("lighting")
		if lighting == null or not is_instance_valid(lighting):
			continue
		if not lighting.has_method("has_proxy_mesh") or not bool(lighting.call("has_proxy_mesh")):
			continue
		wanted[node.get_instance_id()] = node
	_prune_copies(_hull_copies, wanted)
	for id in wanted:
		var splat: Node3D = wanted[id]
		var copy: MeshInstance3D = _hull_copies.get(id) as MeshInstance3D
		if copy == null or not is_instance_valid(copy):
			copy = MeshInstance3D.new()
			copy.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			copy.extra_cull_margin = EXTRA_CULL_MARGIN
			copy.material_override = _receive_material
			_hulls_root.add_child(copy)
			_hull_copies[id] = copy
		# Per-node self-shadow. The main-world SHADOWS_ONLY twin stays out
		# of this private world (that coplanar twin used to blacken the buffer).
		var self_shadow := bool(splat.get("relight_self_shadows"))
		copy.cast_shadow = (
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			if self_shadow
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
		copy.mesh = _hull_mesh_for(splat.get("lighting"))
		copy.global_transform = splat.global_transform


func _hull_mesh_for(lighting: Object) -> ArrayMesh:
	var id := lighting.get_instance_id()
	var cached: ArrayMesh = _hull_meshes.get(id) as ArrayMesh
	if cached != null and is_instance_valid(cached):
		return cached
	var mesh: ArrayMesh = lighting.call("build_proxy_mesh") as ArrayMesh
	if mesh != null:
		_hull_meshes[id] = mesh
	return mesh


func _copy_light_state(src: Light3D, dst: Light3D) -> void:
	dst.global_transform = src.global_transform
	dst.visible = true
	dst.light_color = src.light_color
	dst.light_energy = src.light_energy
	dst.light_indirect_energy = src.light_indirect_energy
	dst.light_specular = src.light_specular
	dst.shadow_enabled = src.shadow_enabled
	dst.shadow_bias = maxf(src.shadow_bias, PROXY_SHADOW_BIAS_FLOOR)
	dst.shadow_normal_bias = maxf(src.shadow_normal_bias, PROXY_SHADOW_NORMAL_BIAS_FLOOR)
	dst.shadow_opacity = src.shadow_opacity
	dst.shadow_blur = src.shadow_blur
	if src is DirectionalLight3D and dst is DirectionalLight3D:
		var src_dir := src as DirectionalLight3D
		var dst_dir := dst as DirectionalLight3D
		dst_dir.light_angular_distance = src_dir.light_angular_distance
		dst_dir.directional_shadow_mode = src_dir.directional_shadow_mode
		dst_dir.directional_shadow_max_distance = src_dir.directional_shadow_max_distance
	elif src is OmniLight3D and dst is OmniLight3D:
		var src_omni := src as OmniLight3D
		var dst_omni := dst as OmniLight3D
		dst_omni.omni_range = src_omni.omni_range
		dst_omni.omni_attenuation = src_omni.omni_attenuation
	elif src is SpotLight3D and dst is SpotLight3D:
		var src_spot := src as SpotLight3D
		var dst_spot := dst as SpotLight3D
		dst_spot.spot_range = src_spot.spot_range
		dst_spot.spot_attenuation = src_spot.spot_attenuation
		dst_spot.spot_angle = src_spot.spot_angle
		dst_spot.spot_angle_attenuation = src_spot.spot_angle_attenuation


func _prune_copies(copies: Dictionary, wanted: Dictionary) -> void:
	var stale: Array = []
	for id in copies:
		if not wanted.has(id) or not is_instance_valid(copies[id]):
			stale.append(id)
	for id in stale:
		var node: Node = copies[id]
		copies.erase(id)
		if node != null and is_instance_valid(node):
			node.queue_free()


func _is_splat_node(node: Node) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	var script: Script = node.get_script() as Script
	if script == null:
		return false
	return String(script.resource_path).ends_with("gaussian_splat_node.gd")


func _find_view_camera() -> Camera3D:
	if Engine.is_editor_hint():
		return _editor_camera()
	var viewport := get_viewport()
	if viewport != null:
		return viewport.get_camera_3d()
	return null


func _find_scene_root() -> Node:
	if Engine.is_editor_hint():
		var edited := _editor_scene_root()
		if edited != null:
			return edited
	var tree := get_tree()
	if tree != null:
		return tree.current_scene
	return null


static func _editor_camera() -> Camera3D:
	if not Engine.has_singleton("EditorInterface"):
		return null
	var editor_interface := Engine.get_singleton("EditorInterface")
	if editor_interface == null or not editor_interface.has_method("get_editor_viewport_3d"):
		return null
	var editor_viewport: Object = editor_interface.call("get_editor_viewport_3d", 0)
	if editor_viewport == null or not editor_viewport.has_method("get_camera_3d"):
		return null
	return editor_viewport.call("get_camera_3d") as Camera3D


static func _editor_scene_root() -> Node:
	if not Engine.has_singleton("EditorInterface"):
		return null
	var editor_interface := Engine.get_singleton("EditorInterface")
	if editor_interface == null or not editor_interface.has_method("get_edited_scene_root"):
		return null
	return editor_interface.call("get_edited_scene_root") as Node
