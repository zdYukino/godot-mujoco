@tool
@icon("res://addons/godot_mujoco/icons/mj_world.svg")
class_name MjRuntimeWorld
extends Node3D
const AuthorBridge = preload("author_live_bridge.gd")
const Layout = preload("world_layout.gd")
const Author = preload("author_resource.gd")
const Collision = preload("collision_settings.gd")
const RenderSettings = preload("../native_view/settings.gd")
const AuthorScene = preload("author_scene.gd")
const DocumentController = preload("author_document_controller.gd")
const DocumentViews = preload("author_document_views.gd")
const GroupCommands = preload("author_group_commands.gd")
const ActuatorRetirement = preload("actuators_retirement.gd")
const Xml = preload("author_xml.gd")
const SceneFields = preload("scene_fields.gd")
const SceneProjection = preload("scene_projection.gd")
const SceneAssetOperation = preload("scene_asset_operation.gd")
const CanonicalRuntime = preload("canonical_runtime.gd")
@export var world_design: MjAuthorResource
## Internal explicit opt-in. User activation follows native/migration gates.
@export_storage var canonical_authoring := false
@export_storage var design_instance_id := ""
var design: MjAuthorResource:
	get: return world_design
	set(value): world_design = value
var author_scene: RefCounted
var author_command_pending := false
var actuator_projection_pending: int:
	get:
		var count := 0
		for node in author_group_views(): count += node.actuator_projection_pending
		return maxi(count, ActuatorRetirement.pending_for_host(self))
var visuals := {}
var scales := {}
signal author_command_finished(result: Dictionary)
signal author_modified
var _document_controller: RefCounted
var _scene_projection: RefCounted
var _scene_asset_operation: RefCounted
signal scene_asset_finished(result: Dictionary)
var _document_views: RefCounted
var _initializing_author_scene := false
static var _document_owners := {}
@export var start_paused := false
@export var native_view_experimental := false
@export var native_view_direct_experimental := false
var native_view_active := false
var native_view_error := ""
var native_view: Control
var native_view_autostart_armed := false
var _view_session: Node
var _presentation_suspended := false
var space := RID()
var last_error := ""
var ready_for_models := false
## Committed direct saved-world replacement; optional UI observes without activating.
signal runtime_replaced(world: Node3D, host: Node)
signal command_finished(result: Dictionary)
var command_request := 0
var game_elapsed := 0.0
var last_command_result := {}
var author_compiler: Node
var queued_design_revision := -1
var author_started := false
var resume_after_capture := false
var manual_resume_required := false
signal world_ready
signal editor_connection_changed(connected: bool)
signal design_request_finished(result: Dictionary)
var author_live_id := ""
var editor_connected := false
var source_layout: Dictionary = {}
var pending_author_views := {}
var retiring_nodes: Array[Node] = []
var views_pending := false
var publish_at := 0
var trace_state := {}
var _canonical_runtime := CanonicalRuntime.new()
var _canonical_pending := {}
var _canonical_map_nodes := {}
var _canonical_map_error := ""
var canonical_document_rid := RID()

func _enter_tree() -> void:
	if Engine.is_editor_hint(): return
	if canonical_authoring:
		last_error = canonical_runtime_error()
		if not last_error.is_empty(): ready_for_models = false; return
	native_view_error = ""
	process_mode = Node.PROCESS_MODE_ALWAYS
	last_error = ""
	author_started = false
	editor_connected = false
	manual_resume_required = false
	queued_design_revision = -1
	views_pending = false
	_canonical_map_error = ""
	if ProjectSettings.get_setting("physics/3d/run_on_separate_thread", false):
		last_error = "MjRuntimeWorld currently requires the default main-thread physics mode"
		push_error(last_error)
		return
	if not PhysicsServer3D.has_method("scene_enable_authoring"):
		last_error = "Select MuJoCo as the project's 3D physics engine and restart"
		push_error(last_error)
		return
	if not world_design:
		last_error = "Assign a world_design author resource to define global MuJoCo options"
		push_error(last_error)
		return
	var world := get_world_3d()
	if world.has_meta("mj_runtime_owner") and is_instance_valid(world.get_meta("mj_runtime_owner").get_ref()):
		last_error = "Only one MjRuntimeWorld may own a World3D; use a separate SubViewport for another world"
		push_error(last_error)
		return
	space = world.space
	if not PhysicsServer3D.call("scene_enable_authoring",space,world_design.worker_xml()):
		last_error = PhysicsServer3D.call("scene_info",space).last_error; push_error(last_error); return
	world.set_meta("mj_runtime_owner",weakref(self))
	ready_for_models = true

func _ready() -> void:
	if canonical_authoring:
		ensure_author_scene()
		if Engine.is_editor_hint(): return
		process_mode = Node.PROCESS_MODE_ALWAYS
	if not Engine.is_editor_hint() and ready_for_models and world_design:
		author_compiler = preload("compile_service.gd").new()
		add_child(author_compiler, false, Node.INTERNAL_MODE_BACK)
		author_compiler.completed.connect(author_world_compiled)
		source_layout = Layout.capture(self)
		if canonical_authoring and not _stage_canonical_layout(source_layout, world_design) and _canonical_map_error.is_empty(): return
		AuthorBridge.attach(self)
		# Explicit project choices override legacy per-scene experimental flags.
		native_view_experimental = RenderSettings.requested(native_view_experimental)
		if RenderSettings.mode() != RenderSettings.INHERIT: native_view_direct_experimental = false
		native_view_autostart_armed = native_view_experimental
		if native_view_autostart_armed and not world_ready.is_connected(_start_native_view_when_ready):
			world_ready.connect(_start_native_view_when_ready, CONNECT_ONE_SHOT)
		_ensure_view_session()
		return

func _exit_tree() -> void:
	if canonical_authoring:
		for node in _canonical_pending.get("created", []):
			if is_instance_valid(node) and not node.get_parent(): node.free()
		for node in _canonical_map_nodes.values():
			if is_instance_valid(node) and not node.get_parent(): node.free()
		_canonical_map_nodes.clear()
		_canonical_pending = {}; canonical_document_rid = RID()
		if _document_controller: _document_controller.shutdown()
		if _scene_asset_operation: _scene_asset_operation.shutdown()
		if _scene_projection: _scene_projection.pending_transforms.clear()
		if author_scene: author_scene.shutdown()
		author_scene = null
		request_ready()
		if Engine.is_editor_hint(): return
	if Engine.is_editor_hint(): return
	if is_instance_valid(_view_session): _view_session.shutdown()
	_view_session=null
	native_view_autostart_armed = false
	if world_ready.is_connected(_start_native_view_when_ready): world_ready.disconnect(_start_native_view_when_ready)
	if is_instance_valid(native_view): native_view.stop("World removed"); native_view.queue_free(); native_view=null
	if not author_live_id.is_empty(): AuthorBridge.detach(self)
	if author_compiler:
		author_compiler.cancel(); author_compiler.queue_free(); author_compiler = null
	if world_design and ready_for_models: PhysicsServer3D.call("scene_close_authoring", space)
	if command_request != 0: PhysicsServer3D.call("scene_cancel_world_command",command_request)
	command_request = 0
	# Even a failed first entry consumed _ready; recovery must run it again.
	request_ready()
	if not ready_for_models: return
	PhysicsServer3D.call("scene_pause", space, true)
	var world := get_world_3d()
	if world and world.has_meta("mj_runtime_owner"):
		world.remove_meta("mj_runtime_owner")
	ready_for_models = false
	preload("author_trace.gd").flush()

func set_paused(value: bool) -> bool:
	if world_design and not value and (views_pending or not author_started): return false
	return ready_for_models and PhysicsServer3D.call("scene_pause", space, value)

func info() -> Dictionary:
	return PhysicsServer3D.call("scene_info", space) if ready_for_models else {"last_error":last_error}

# These APIs enqueue work; model/data mutation occurs only at the native step boundary.
func request_command(command: String, count: int = 1) -> bool:
	if not ready_for_models or command_request != 0 or (command in ["resume","step","reset","capture"] and not author_started):
		last_error = "Wait for the pending simulation command"
		return false
	command_request = PhysicsServer3D.call("scene_request_world_command",space,command,count)
	if command_request == 0:
		last_error = "Simulation command queue is full"
		return false
	last_error = ""
	return true

func request_pause(paused: bool) -> bool:
	return request_command("pause" if paused else "resume")

func step_simulation(count: int = 1) -> bool:
	return request_command("step",count)

func capture_snapshot() -> bool:
	return request_command("capture")

func reset_simulation() -> bool:
	# Retain topology, resources and runtime additions. This does not save design data.
	return request_command("reset")

func reset_initial() -> bool:
	return request_command("reset_initial")

func restore_snapshot() -> bool:
	return request_command("restore_snapshot")

func _ensure_view_session() -> Node:
	if Engine.is_editor_hint() or not ready_for_models: return null
	if not is_instance_valid(_view_session):
		_view_session=preload("../viewer/viewer_session.gd").new()
		_view_session.runtime_world=self
		add_child(_view_session,false,Node.INTERNAL_MODE_BACK)
	return _view_session

func _activate_presentation() -> void:
	_presentation_suspended=false
	_ensure_view_session()
	if author_started and native_view_autostart_armed: _start_native_view_when_ready()

func _process(delta: float) -> void:
	if canonical_authoring:
		if author_scene:
			if Engine.is_editor_hint(): author_scene.poll()
			else: author_scene.build_geometry_step()
		if Engine.is_editor_hint(): return
	if Engine.is_editor_hint(): return
	game_elapsed += delta
	if Time.get_ticks_msec() > publish_at:
		publish_at = Time.get_ticks_msec() + 250
		AuthorBridge.publish_instances(self)
	if world_design: poll_author_world()
	if command_request == 0: return
	var result: Dictionary = PhysicsServer3D.call("scene_world_command_result",command_request)
	if result.is_empty(): return
	command_request = 0
	last_error = result.error
	last_command_result = result
	if resume_after_capture and result.get("success", false) and result.get("command") == "capture":
		resume_after_capture = false
		set_paused(false)
	command_finished.emit(result)

func _physics_process(_delta: float) -> void:
	if canonical_authoring and not Engine.is_editor_hint() and canonical_document_rid.is_valid() and author_scene and not native_view_active:
		author_scene.update_runtime(PhysicsServer3D.call("scene_state", space, canonical_document_rid))

func poll_author_world() -> void:
	if not ready_for_models or not author_compiler: return
	var state := info()
	if not _canonical_map_error.is_empty():
		# An unrelated native dirty signal must not queue the rejected layout.
		if state.get("compile_status") != "failed": PhysicsServer3D.call("scene_async_error", space, _canonical_map_error)
		return
	if preload("author_trace.gd").enabled():
		var observed={"status":state.get("compile_status"),"revision":state.get("design_revision"),"committed":state.get("committed_design_revision"),"views_pending":views_pending,"queued":queued_design_revision,"busy":author_compiler.busy()}
		if observed!=trace_state:
			preload("author_trace.gd").event("game_poll",observed);trace_state=observed
	var revision := int(state.get("design_revision", -1))
	if views_pending and not state.get("design_pending", true): commit_author_views()
	if views_pending and state.get("compile_status") == "rendering" and all_author_visuals_ready():
		views_pending = false
		PhysicsServer3D.call("scene_author_views_ready", space)
	if state.get("design_pending", false) and revision != queued_design_revision:
		var snapshot: Dictionary = PhysicsServer3D.call("scene_async_snapshot", space)
		if not snapshot.is_empty():
			queued_design_revision = revision
			if snapshot.has("error"):
				PhysicsServer3D.call("scene_async_error", space, snapshot.error)
			else:
				snapshot.limits = Collision.limits()
				snapshot.generation = str(space.get_id())
				author_compiler.submit(snapshot)
	if state.get("compile_status") == "ready" and command_request==0 and (not author_started or not state.get("has_checkpoint",false)):
		author_started = true
		resume_after_capture = not start_paused and not manual_resume_required
		capture_snapshot()
		world_ready.emit()

func author_world_compiled(result: Dictionary) -> void:
	if not ready_for_models or str(result.get("generation")) != str(space.get_id()): return
	var revision := int(info().get("design_revision", -1))
	if int(result.get("revision", -2)) != revision: return
	if not result.get("success", false):
		last_error = result.get("error", "World compilation failed")
		PhysicsServer3D.call("scene_async_error", space, last_error)
		return
	if not PhysicsServer3D.call("scene_submit_async", space, revision, result): last_error = "Compiled world became obsolete"

func request_editor_design(_command: Dictionary) -> int:
	last_error="设计修改请在 Godot 编辑器执行；运行窗口只修改仿真状态。"
	return 0

func cancel_author_compile() -> void:
	if not world_design or not ready_for_models: return
	PhysicsServer3D.call("scene_pause_for_author",space)
	queued_design_revision = int(info().design_revision)
	if author_compiler: author_compiler.cancel()
	last_error = "世界编译已取消；继续编辑或恢复已提交设计。"
	PhysicsServer3D.call("scene_async_error",space,last_error)

func stage_editor_layout(layout: Dictionary) -> void:
	if not editor_connected: return
	if canonical_authoring:
		if layout.get("mode") != "canonical": last_error = "Runtime World requires a canonical layout"; return
		manual_resume_required = true; resume_after_capture = false
		PhysicsServer3D.call("scene_pause_for_author", space)
		var candidate := Author.new()
		var error: String = candidate.restore_author(layout.get("world_author", {}))
		if not error.is_empty(): PhysicsServer3D.call("scene_async_error", space, error); return
		_restore_canonical_preview(candidate, layout.get("world_preview", {}))
		if _stage_canonical_layout(layout, candidate): apply_physical_layout(layout.get("physical", []))
		return
	manual_resume_required = true
	resume_after_capture = false
	PhysicsServer3D.call("scene_pause_for_author", space)
	if not str(layout.get("world_xml", "")).is_empty():
		if not PhysicsServer3D.call("scene_enable_authoring", space, layout.world_xml):
			last_error = info().get("last_error", "Invalid world options")
			return
	if layout.has("world_author"):
		var updated_world := Author.new()
		var world_error: String = updated_world.restore_author(layout.world_author)
		if not world_error.is_empty(): PhysicsServer3D.call("scene_async_error", space, world_error); return
		world_design = updated_world
	var existing := {}
	for node in Layout.nodes(self):
		if node is MjModelInstance and node.find_world() == self and node.design: existing[node.design_instance_id] = node
	var keep := {}
	for value in layout.get("models", []):
		var instance_id: String = value.instance_id
		keep[instance_id] = true
		var design_resource := Author.new()
		var error: String = design_resource.restore_author(value.author)
		if not error.is_empty(): PhysicsServer3D.call("scene_async_error", space, error); return
		design_resource.cache_path = value.get("cache_path", "")
		design_resource.compiled_snapshot = value.get("compiled_snapshot", {}).duplicate(true)
		design_resource.cached_entities = value.get("cached_entities", []).duplicate(true)
		design_resource.cached_geometry = value.get("cached_geometry", []).duplicate(true)
		design_resource.cached_actuator_markers = value.get("cached_actuator_markers", {}).duplicate(true)
		design_resource.collision_geometry = value.get("collision_geometry", []).duplicate(true)
		design_resource.collision_stats = value.get("collision_stats", []).duplicate(true)
		design_resource.validated_context = value.get("validated_context", "")
		design_resource.validated_revision = design_resource.revision
		var node: Node3D = existing.get(instance_id)
		if not node:
			node = load("res://addons/godot_mujoco/model/model_instance.gd").new()
			node.design = design_resource
			node.design_instance_id = instance_id
			node.name = value.name
			node.author_registration_deferred = true
			node.visible = false
			add_child(node)
			node.space = space
		var definition: Dictionary = node.author_definition_for(design_resource, value.pose)
		node.model_rid = PhysicsServer3D.call("scene_stage_author_model", space, node.model_rid, definition)
		node.ensure_live_id()
		pending_author_views[instance_id] = {"node":node, "design":design_resource, "pose":value.pose}
	for key in existing:
		if not keep.has(key):
			PhysicsServer3D.call("scene_stage_author_remove", space, existing[key].model_rid)
			existing[key].model_rid = RID()
			existing[key].live_id = ""
			retiring_nodes.append(existing[key])
	apply_physical_layout(layout.get("physical", []))
	source_layout = layout.duplicate(true)
	views_pending = true

func commit_author_views() -> void:
	if canonical_authoring:
		_commit_canonical_views()
		return
	PhysicsServer3D.call("scene_pause_for_author", space, false)
	for value in pending_author_views.values():
		var node: Node = value.node
		if not is_instance_valid(node): continue
		node.design = value.design
		node.global_transform = value.pose
		if node.author_scene: node.author_scene.shutdown()
		node.author_scene = load("res://addons/godot_mujoco/model/author_scene.gd").new()
		node.author_scene.initialize(node, false)
		node.visible = true
	pending_author_views.clear()
	for node in retiring_nodes:
		if is_instance_valid(node): node.queue_free()
	retiring_nodes.clear()

func all_author_visuals_ready() -> bool:
	for node in Layout.nodes(self):
		if node.has_method("author_definition") and node.author_scene and not node.author_scene.geometry_queue.is_empty(): return false
	return pending_author_views.is_empty()

func apply_physical_layout(values: Array) -> void:
	var previous := {}
	for value in source_layout.get("physical", []):
		if not canonical_authoring or value.kind != "map": previous[value.path] = value
	var keep := {}
	for value in values:
		if canonical_authoring and value.kind == "map": continue
		keep[value.path] = true
		var node := get_node_or_null(value.path)
		if previous.get(value.path, {}) == value and (value.kind != "map" or not retiring_nodes.has(node)): continue
		if not node:
			var parent := get_node_or_null(str(value.path).get_base_dir())
			if not parent: parent = self
			if value.kind == "shape": node = CollisionShape3D.new()
			elif value.kind == "terrain": node = load("res://addons/godot_mujoco/model/static_heightfield.gd").new()
			elif value.kind == "map": node = load("res://addons/godot_mujoco/map/map_root.gd").new()
			elif ClassDB.is_parent_class(value.kind, "CollisionObject3D"): node = ClassDB.instantiate(value.kind)
			if not node: continue
			node.name = str(value.path).get_file()
			parent.add_child(node)
		if value.kind == "shape":
			node.shape = Layout.make_shape(value.shape)
			node.transform = value.pose
			node.disabled = value.disabled
		elif value.kind == "terrain":
			var data: Resource = load("res://addons/godot_mujoco/model/heightfield_data.gd").new()
			data.width = value.design.width; data.depth = value.design.depth; data.heights = value.design.heights.duplicate()
			node.design = data
			node.global_transform = value.pose
			node.collision_layer = value.design.get("layer", 1); node.collision_mask = value.design.get("mask", 1)
			node.set_meta("mujoco_editor_staging",true)
			node.request_apply()
			node.remove_meta("mujoco_editor_staging")
		elif value.kind == "map":
			retiring_nodes.erase(node)
			node.native_collisions = value.collisions
			node.global_transform = value.pose
			node.set_meta("mujoco_editor_staging",true)
			node.load_collisions()
			node.remove_meta("mujoco_editor_staging")
		else:
			if not previous.has(value.path) or previous[value.path].pose != value.pose:
				node.global_transform = value.pose
				if node is RigidBody3D: PhysicsServer3D.call("scene_reset_author_body",space,node.get_rid())
			for key in value.properties:
				if key == "material":
					var material := PhysicsMaterial.new()
					for field in value.properties.material: material.set(field, value.properties.material[field])
					node.physics_material_override = material
				else: node.set(key, value.properties[key])
	for path in previous:
		if keep.has(path): continue
		var node := get_node_or_null(path)
		if node and not retiring_nodes.has(node):
			if node is PhysicsBody3D: PhysicsServer3D.body_set_space(node.get_rid(), RID())
			elif node is Area3D: PhysicsServer3D.area_set_space(node.get_rid(), RID())
			elif previous[path].kind == "map" and node.has_method("stage_author_collisions"): node.stage_author_collisions([])
			retiring_nodes.append(node)

func _get_property_list() -> Array[Dictionary]:
	var fields: Array[Dictionary] = [{"name":"MJCF 碰撞", "type":TYPE_NIL, "usage":PROPERTY_USAGE_GROUP, "hint_string":"mjcf/collision_"}]
	if not world_design: return []
	for key in Collision.WORLD_DEFAULTS:
		var field := {"name":"mjcf/collision_" + key,"type":TYPE_BOOL if key in ["nativeccd","multiccd"] else TYPE_FLOAT if key == "ccd_tolerance" else TYPE_INT,"usage":PROPERTY_USAGE_EDITOR}
		if key not in ["nativeccd","multiccd"]:
			field.hint = PROPERTY_HINT_RANGE
			field.hint_string = "0,100,0.000001" if key == "ccd_tolerance" else "0,1000,1"
		fields.append(field)
	if canonical_authoring:
		fields.append({"name":"MJCF Headlight", "type":TYPE_NIL, "usage":PROPERTY_USAGE_GROUP, "hint_string":"mjcf/headlight_"})
		for key in SceneFields.HEADLIGHT_DEFAULTS:
			fields.append({"name":"mjcf/headlight_" + key,"type":TYPE_BOOL if key == "active" else TYPE_COLOR,"hint":PROPERTY_HINT_NONE if key == "active" else PROPERTY_HINT_COLOR_NO_ALPHA,"usage":PROPERTY_USAGE_EDITOR})
	return fields

func _get(property_name: StringName) -> Variant:
	if canonical_authoring and String(property_name).begins_with("mjcf/headlight_"):
		return SceneFields.snapshot(world_design).headlight.fields.get(String(property_name).trim_prefix("mjcf/headlight_"),{}).get("value")
	var key := String(property_name).trim_prefix("mjcf/collision_")
	if world_design and Collision.WORLD_DEFAULTS.has(key): return Collision.world_values(world_design.tree)[key]
	return null

func _set(property_name: StringName, value: Variant) -> bool:
	if canonical_authoring and String(property_name).begins_with("mjcf/headlight_"):
		var result := apply_scene_command({"op":"scene_set_headlight","values":{String(property_name).trim_prefix("mjcf/headlight_"):value}},false)
		return str(result.get("error", "")).is_empty()
	var key := String(property_name).trim_prefix("mjcf/collision_")
	if not world_design or not Collision.WORLD_DEFAULTS.has(key): return false
	var snapshot: Dictionary = world_design.author_snapshot()
	last_error = Collision.write_world(snapshot.tree,{key:value})
	if not last_error.is_empty(): return false
	snapshot.revision += 1
	restore_world_snapshot(snapshot)
	return true

func restore_world_snapshot(snapshot: Dictionary) -> void:
	if canonical_authoring:
		restore_author_snapshot(snapshot)
		return
	last_error = world_design.restore_author(snapshot)
	if not last_error.is_empty(): return
	if Engine.is_editor_hint():
		var plugin: Node = (EditorInterface.get_base_control().get_meta("mujoco_author_plugin") if EditorInterface.get_base_control().has_meta("mujoco_author_plugin") else null)
		if plugin and plugin.author_debugger: plugin.author_debugger.pause_world(self)
		for node in Layout.nodes(self):
			if node.has_method("author_definition") and node.author_scene: node.author_scene.queue_compile()

func canonical_runtime_error() -> String:
	var supported: bool = ClassDB.class_has_method("MjPhysicsServer3D", "scene_stage_author_document") if Engine.is_editor_hint() else PhysicsServer3D.has_method("scene_stage_author_document")
	return "Select the current MuJoCo physics extension and restart to run a canonical World" if canonical_authoring and not supported else ""

func canonical_actuator_descriptor(group_id: String, instance_id: String) -> Dictionary:
	return _canonical_runtime.descriptor(self, world_design, group_id, instance_id).duplicate(true) if world_design else {}

func _restore_canonical_preview(candidate: Resource, payload: Dictionary) -> void:
	var fields := {"entities":"cached_entities", "geometry":"cached_geometry", "actuator_markers":"cached_actuator_markers", "collision_geometry":"collision_geometry", "collision_stats":"collision_stats", "snapshot":"compiled_snapshot"}
	for key in fields:
		if payload.has(key): candidate.set(fields[key], payload[key].duplicate(true))
	candidate.validated_revision = candidate.revision
	candidate.validated_context = Collision.signature(Collision.context(null, candidate))

func _preflight_canonical_maps(physical: Variant, proposals: Dictionary) -> String:
	if not physical is Array: return "Invalid canonical physical layout"
	for value in physical:
		if not value is Dictionary: return "Invalid canonical physical entry"
		if value.get("kind") != "map": continue
		var path: Variant = value.get("path")
		if not path is String or path.is_empty() or proposals.has(path): return "Invalid or duplicate canonical map path"
		var existing := get_node_or_null(path)
		if existing and (not existing is Node3D or not existing.has_method("stage_author_collisions")):
			return "Invalid canonical map owner at " + path
		if not PhysicsServer3D.has_method("scene_validate_map_collisions"):
			return "Select the current MuJoCo physics extension to run canonical map collisions"
		var error: String = PhysicsServer3D.call("scene_validate_map_collisions", value.get("pose"), value.get("collisions"))
		if not error.is_empty(): return path + ": " + error
		proposals[path] = value
	return ""

func _stage_canonical_maps(proposals: Dictionary, rids: Dictionary) -> String:
	for path in proposals:
		var value: Dictionary = proposals[path]
		var node: Node3D = _canonical_map_nodes.get(path)
		if not is_instance_valid(node): node = get_node_or_null(path)
		if not is_instance_valid(node):
			node = load("res://addons/godot_mujoco/map/map_root.gd").new()
			node.name = path.get_file()
		_canonical_map_nodes[path] = node
		var result: Dictionary = PhysicsServer3D.call("scene_stage_map_collisions", space, node.get_instance_id(), value.pose, value.collisions)
		if not result.success: return path + ": " + result.error
		rids[path] = result.rids
	for path in _canonical_map_nodes:
		if proposals.has(path): continue
		var node: Node = _canonical_map_nodes[path]
		if not is_instance_valid(node): continue
		var result: Dictionary = PhysicsServer3D.call("scene_stage_map_collisions", space, node.get_instance_id(), Transform3D.IDENTITY, [])
		if not result.success: return path + ": " + result.error
	return ""

func _fail_canonical_maps(error: String) -> bool:
	_canonical_map_error = error
	last_error = error
	PhysicsServer3D.call("scene_async_error", space, error)
	return false

func _stage_canonical_layout(layout: Dictionary, candidate: Resource) -> bool:
	var maps := {}
	var map_error := _preflight_canonical_maps(layout.get("physical", []), maps)
	if not map_error.is_empty(): return _fail_canonical_maps(map_error)
	var existing := {}
	for node in author_group_views(): existing[node.group_id] = node
	var views := {}
	var created: Array[Node] = []
	for value in layout.get("models", []):
		var identity: String = value.get("group_id", "")
		if identity.is_empty() or views.has(identity) or not candidate.groups.has(identity):
			last_error = "Invalid or duplicate canonical group view"
			for node in created: node.free()
			return false
		var node: Variant = existing.get(identity)
		if not is_instance_valid(node) or node.design_instance_id != value.instance_id:
			node = load("res://addons/godot_mujoco/model/model_instance.gd").new()
			node.group_id = identity; node.design_instance_id = value.instance_id; node.source_world = weakref(self)
			node.name = value.name; node.author_registration_deferred = true
			created.append(node)
		views[identity] = node
	if views.size() != candidate.groups.size():
		last_error = "Canonical layout is missing a group view"
		for node in created: node.free()
		return false
	var pose: Transform3D = layout.get("world_transform", global_transform)
	var definition := _canonical_runtime.definition(self, candidate, views, pose)
	if not definition.error.is_empty():
		last_error = definition.error
		for node in created: node.free()
		return false
	if not PhysicsServer3D.call("scene_enable_authoring", space, definition.xml):
		last_error = info().get("last_error", "Invalid canonical World options")
		for node in created: node.free()
		return false
	var staged: Dictionary = PhysicsServer3D.call("scene_stage_author_document", space, definition)
	if not staged.get("success", false):
		last_error = staged.get("error", "Canonical document staging failed")
		PhysicsServer3D.call("scene_async_error", space, last_error)
		for node in created: node.free()
		return false
	var map_rids := {}
	map_error = _stage_canonical_maps(maps, map_rids)
	if not map_error.is_empty():
		for node in created: node.free()
		return _fail_canonical_maps(map_error)
	_canonical_map_error = ""
	# Retire only unpublished views from an obsolete candidate. Committed Models
	# retain their handles, source resource and bindings until native publication.
	for old in _canonical_pending.get("created", []):
		if is_instance_valid(old) and not created.has(old) and not old.is_inside_tree(): old.free()
	_canonical_pending = {"design":candidate, "views":views, "created":created, "layout":layout.duplicate(true), "handles":staged.group_handles, "document_handle":staged.document_handle, "pose":pose, "map_rids":map_rids}
	views_pending = true
	return true

func _commit_canonical_physical_views(physical: Array, poses: Dictionary, rids: Dictionary) -> void:
	for value in physical:
		if value.kind != "map":
			if poses.has(value.path):
				var existing := get_node_or_null(value.path)
				if existing is Node3D: existing.global_transform = poses[value.path]
			continue
		var node: Node3D = _canonical_map_nodes[value.path]
		if not is_instance_valid(node): continue
		if not node.get_parent():
			var parent := get_node_or_null(value.path.get_base_dir())
			(parent if parent else self).add_child(node)
		node.global_transform = value.pose
		node.native_collisions.assign(value.collisions)
		node.native_rids.assign(rids[value.path])
		node.last_error = ""
	for path in _canonical_map_nodes.keys():
		if rids.has(path): continue
		var node: Node = _canonical_map_nodes[path]
		_canonical_map_nodes.erase(path)
		if is_instance_valid(node):
			node.native_rids.clear()
			node.queue_free()

func _commit_canonical_views() -> void:
	if _canonical_pending.is_empty():
		# Applying accepted poses can queue a second native rebuild for static
		# descendants. Its ready state still needs to finish the rendering phase.
		if info().get("compile_status") == "ready": PhysicsServer3D.call("scene_pause_for_author", space, false)
		return
	var accepted := _canonical_pending
	_canonical_pending = {}
	var previous := author_group_views()
	if author_scene: author_scene.shutdown(); author_scene = null
	world_design = accepted.design
	var physical_poses := {}
	for value in accepted.layout.get("physical", []):
		if value.kind in ["shape", "map"]: continue
		var node := get_node_or_null(value.path)
		if node is Node3D: physical_poses[value.path] = node.global_transform
	global_transform = accepted.pose
	for identity in accepted.views:
		var node: Node3D = accepted.views[identity]
		if not is_instance_valid(node): continue
		if not node.get_parent(): add_child(node)
		node.source_world = weakref(self); node.space = space
		node.model_rid = accepted.handles[identity]; node.ensure_live_id()
		if _document_views:
			var old: Variant = _document_views.registered.get(identity)
			if old == null or old.get_ref() != node: _document_views.applied.erase(identity)
			_document_views.registered[identity] = weakref(node)
	for node in previous:
		if accepted.views.get(node.group_id) == node: continue
		node.model_rid = RID(); node.live_id = ""; node.queue_free()
	canonical_document_rid = accepted.document_handle
	refresh_author_groups()
	ensure_author_scene(false)
	# Physical layout uses PhysicsServer-global coordinates. Moving World must
	# not multiply those already captured global poses a second time. Apply parents
	# before their children, including ordinary physics nodes under a moved map.
	_commit_canonical_physical_views(accepted.layout.get("physical", []), physical_poses, accepted.map_rids)
	source_layout = accepted.layout
	PhysicsServer3D.call("scene_pause_for_author", space, false)

func find_world() -> Node:
	return self

func author_document_host() -> Node:
	return self if canonical_authoring else null

func author_document() -> MjAuthorResource:
	return world_design

func _ensure_document_helpers() -> void:
	if not _document_controller:
		_document_controller = DocumentController.new(); _document_controller.initialize(self)
	if not _document_views:
		_document_views = DocumentViews.new(); _document_views.initialize(self)
	if not _scene_projection:
		_scene_projection = SceneProjection.new(); _scene_projection.initialize(self)
	if not _scene_asset_operation:
		_scene_asset_operation = SceneAssetOperation.new(); _scene_asset_operation.initialize(self)
		_scene_asset_operation.finished.connect(func(result): scene_asset_finished.emit(result))

func ensure_author_document_unique() -> bool:
	if not canonical_authoring or not world_design: return false
	var key := world_design.get_instance_id()
	var previous: Variant = _document_owners.get(key)
	var owner: Variant = previous.get_ref() if previous is WeakRef else null
	var forked: bool = is_instance_valid(owner) and owner != self and owner.world_design == world_design
	if forked:
		world_design = world_design.fork()
		design_instance_id = Xml.uuid()
		key = world_design.get_instance_id()
	_document_owners[key] = weakref(self)
	if design_instance_id.is_empty(): design_instance_id = Xml.uuid()
	return forked

func configure_author_document(document: MjAuthorResource = null, create_group_views := true) -> String:
	if not document:
		var created := Author.from_xml("<mujoco><worldbody/></mujoco>")
		document = created.design
	var probe := Author.new()
	var error := probe.restore_author(document.author_snapshot())
	if not error.is_empty(): return error
	if author_scene: author_scene.shutdown(); author_scene = null
	if _document_controller: _document_controller.cancel("Canonical document replaced")
	if _scene_asset_operation: _scene_asset_operation.cancel("Canonical document replaced")
	if _scene_projection: _scene_projection.shutdown(); _scene_projection = null
	world_design = document; canonical_authoring = true
	ensure_author_document_unique(); _ensure_document_helpers()
	if create_group_views: ensure_author_scene()
	return ""

func ensure_author_scene(reuse_existing := true) -> RefCounted:
	if not canonical_authoring or not world_design: return null
	ensure_author_document_unique(); _ensure_document_helpers()
	if _initializing_author_scene: return author_scene
	if not author_scene:
		_initializing_author_scene = true
		author_scene = AuthorScene.new()
		_document_views.refresh()
		author_scene.initialize(self, reuse_existing)
		_scene_projection.refresh()
		_initializing_author_scene = false
	return author_scene

func author_scope_snapshot(group_id := "") -> Dictionary:
	return world_design.scope_snapshot(group_id) if world_design else {}

func author_ungrouped_snapshot() -> Dictionary:
	return author_scope_snapshot("@world")

func author_group_views() -> Array[Node]:
	if _document_views: return _document_views.views()
	var empty: Array[Node] = []
	return empty

func author_group_view(group_id: String) -> Node:
	return _document_views.view(group_id) if _document_views else null

func author_projection_owners() -> Dictionary:
	var result := {}
	for group_id in world_design.groups:
		var view := author_group_view(group_id)
		for identity in world_design.groups[group_id].entity_ids: result[identity] = view
	return result

func refresh_author_groups() -> void:
	_ensure_document_helpers(); _document_views.refresh()

func author_groups_have_native_intent() -> bool:
	return _document_views != null and not _document_views.intents().is_empty()

func reconcile_author_groups() -> bool:
	return _document_views != null and _document_views.reconcile()

func author_command_candidate(group_id: String, command: Dictionary) -> Dictionary:
	if not canonical_authoring or not world_design: return {"error":"This World has not adopted canonical authoring"}
	return GroupCommands.execute(world_design, group_id, command)

func prepare_author_history_views(command: Dictionary, result: Dictionary) -> Dictionary:
	_ensure_document_helpers()
	var references: Dictionary = _document_views.prepare_history(command, result)
	var scene_references: Dictionary = _scene_projection.prepare_history(command, result)
	references.do.append_array(scene_references.do); references.undo.append_array(scene_references.undo)
	return references

func apply_scoped_author_command(group_id: String, command: Dictionary, record_history := true, origin: Node = null) -> Dictionary:
	if not canonical_authoring: return {"error":"Consolidate the legacy World before canonical editing"}
	_ensure_document_helpers()
	return _document_controller.apply(group_id, command, record_history, origin if is_instance_valid(origin) else self)

func apply_author_command(command: Dictionary, record_history := true) -> Dictionary:
	return apply_scoped_author_command(str(command.get("_author_scope", "")), command, record_history, self)

func restore_author_snapshot(snapshot: Dictionary) -> void:
	_ensure_document_helpers()
	_document_controller.cancel("Document changed before the candidate committed")
	if not world_design: world_design = Author.new()
	last_error = world_design.restore_author(snapshot)
	if not last_error.is_empty(): return
	_document_views.refresh()
	_scene_projection.refresh()
	var manager := ensure_author_scene()
	if manager:
		manager.refresh_nodes(); manager.queue_compile()
	author_modified.emit()
	for view in author_group_views(): view.author_modified.emit()

func author_source_mutated() -> void:
	if _scene_projection: _scene_projection.refresh()
	author_modified.emit()
	for view in author_group_views(): view.author_modified.emit()

func scene_snapshot() -> Dictionary:
	return SceneFields.snapshot(world_design) if canonical_authoring and world_design else {}

func scene_views() -> Array[Node]:
	return _scene_projection.views() if _scene_projection else []

func scene_view(identity: String) -> Node:
	return _scene_projection.view(identity) if _scene_projection else null

func scene_node_transform_changed(node: Node3D) -> void:
	if _scene_projection: _scene_projection.node_transform_changed(node)

func scene_native_intents() -> Array[Dictionary]:
	return _scene_projection.capture_intents() if _scene_projection else []

func restore_scene_native_intent(intent: Dictionary) -> bool:
	return _scene_projection.restore_intent(intent) if _scene_projection else true

func reconcile_scene_nodes() -> bool:
	return _scene_projection.reconcile() if _scene_projection else false

func flush_scene_transforms() -> void:
	if _scene_projection: _scene_projection.flush_transforms()

func scene_author_pending() -> bool:
	return (_scene_projection != null and _scene_projection.pending()) or (_scene_asset_operation != null and _scene_asset_operation.busy())

func apply_scene_command(command: Dictionary, record_history := true) -> Dictionary:
	if not Engine.is_editor_hint() or not is_inside_tree(): return {"error":"Scene edits require an active editor World"}
	if not canonical_authoring or not world_design: return {"error":"Consolidate the legacy World before scene editing"}
	_ensure_document_helpers()
	var candidate := author_command_candidate("",command)
	if not str(candidate.get("error", "")).is_empty(): last_error = str(candidate.error); return candidate
	if candidate.get("unchanged",false): return candidate
	if candidate.get("requires_native_validation",false): return {"error":"Use the complete sky source editor to validate file replacements before committing"}
	if _scene_asset_operation: _scene_asset_operation.cancel("A newer scene edit superseded the pending sky source")
	return apply_scoped_author_command("",command,record_history,self)

func replace_scene_sky_source(target: Node, command: Dictionary, files: Dictionary) -> Dictionary:
	_ensure_document_helpers()
	return _scene_asset_operation.begin(target,command,files)

func cancel_scene_asset_operation() -> void:
	if _scene_asset_operation: _scene_asset_operation.cancel()

func compilation_context() -> Dictionary:
	return Collision.context(self, world_design) if world_design else {}

func compilation_signature() -> String:
	return Collision.signature(compilation_context())

func notify_native_author_intent() -> void:
	if _document_controller: _document_controller.cancel("A newer native document edit superseded pending actuator validation")
	if _scene_asset_operation: _scene_asset_operation.cancel("A native document edit superseded the pending sky source")
	if author_scene: author_scene.request_pause()

func prepare_author_document() -> String:
	if not canonical_authoring or not world_design: return "Assign a canonical World document first"
	var manager := ensure_author_scene()
	if scene_author_pending(): return "Synchronize or cancel pending scene edits before preparing the document"
	last_error = await manager.prepare_document()
	return last_error

func _notification(what: int) -> void:
	if what == NOTIFICATION_EDITOR_PRE_SAVE and canonical_authoring:
		if _scene_projection: _scene_projection.flush_transforms()
		if author_scene: author_scene.flush_transforms()
		for view in author_group_views(): ActuatorRetirement.sanitize(view)
	if what == NOTIFICATION_PREDELETE:
		if canonical_authoring:
			if _document_controller: _document_controller.shutdown()
			if _scene_asset_operation: _scene_asset_operation.shutdown()
			if _scene_projection: _scene_projection.shutdown()
			if author_scene: author_scene.shutdown()
		if _document_views: _document_views.shutdown()

func _start_native_view_when_ready() -> void:
	if native_view_autostart_armed and is_inside_tree() and not _presentation_suspended:
		native_view_autostart_armed = false
		if not start_native_view(): push_warning("MuJoCo 原生渲染未启动，继续使用 Godot："+native_view_error)

func start_native_view() -> bool:
	if Engine.is_editor_hint() or not native_view_experimental or not ready_for_models: return false
	if info().get("compile_status", "") == "closed":
		last_error = "Shared world is closed"; native_view_error=last_error; return false
	var session: Node=_ensure_view_session()
	if not is_instance_valid(session): native_view_error="Presentation session unavailable"; return false
	if is_instance_valid(native_view):
		native_view.request_direct_to_screen=native_view_direct_experimental
		var started: bool = not native_view.stopped or native_view.start_for(self)
		native_view_error = "" if started else native_view.last_error
		if not started: last_error=native_view_error
		return started
	native_view=preload("../native_view/runtime_view.gd").new()
	native_view.z_index=-100
	native_view.name="ExperimentalMuJoCoView";native_view.enabled=true;native_view.request_direct_to_screen=native_view_direct_experimental
	get_viewport().add_child(native_view);native_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if native_view.start_for(self): native_view_error=""; return true
	last_error=native_view.last_error;native_view_error=last_error;native_view.queue_free();native_view=null;return false

func rendering_status() -> String:
	if native_view_active: return "MuJoCo 原生"
	if not native_view_error.is_empty(): return "Godot（原生回退："+native_view_error+"）"
	if is_instance_valid(native_view) and not native_view.stopped: return "Godot（原生启动中）"
	return "Godot"

func sync_native_view_fallback() -> void:
	for node in Layout.nodes(self):
		if node != self and node.has_method("sync_native_view_fallback"): node.sync_native_view_fallback()

func stop_native_view() -> Dictionary:
	native_view_autostart_armed = false
	return native_view.stop() if is_instance_valid(native_view) else {}
