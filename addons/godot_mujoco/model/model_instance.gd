@tool
@icon("res://addons/godot_mujoco/icons/mj_instance.svg")
class_name MjModelInstance
extends Node3D
const AuthorScene = preload("author_scene.gd")
const AuthorCommands = preload("author_commands.gd")
const Author = preload("author_resource.gd")
const Collision = preload("collision_settings.gd")
const Actuators = preload("actuators_node.gd")
const Artifact = preload("editor_artifact.gd")
const ActuatorRetirement = preload("actuators_retirement.gd")
const Schema = preload("author_merge_schema.gd")
const Xml = preload("author_xml.gd")
const ActuatorLive = preload("actuator_live_protocol.gd")
@export_storage var group_id := ""
var _legacy_design: MjAuthorResource
@export var design: MjAuthorResource:
	get:
		var world := bound_author_world()
		return world.world_design if not group_id.is_empty() and world and world.canonical_authoring else _legacy_design
	set(value):
		var world := bound_author_world()
		if not group_id.is_empty() and world and world.canonical_authoring:
			if value != null and value != world.world_design: last_error = "A canonical group cannot own an independent design"
			return
		_legacy_design = value
@export_storage var design_instance_id := ""
var _legacy_author_scene: RefCounted
var author_scene: RefCounted:
	get:
		var world := bound_author_world()
		return world.author_scene if not group_id.is_empty() and world and world.canonical_authoring else _legacy_author_scene
	set(value):
		if is_canonical_group():
			if value != null and value != bound_author_world().author_scene: last_error = "The World owns canonical preview lifecycle"
			return
		_legacy_author_scene = value
var author_registration_deferred := false
signal author_command_finished(result: Dictionary)
var _legacy_author_pending := false
var author_command_pending: bool:
	get: return bound_author_world().author_command_pending if is_canonical_group() else _legacy_author_pending
	set(value):
		if is_canonical_group(): bound_author_world().author_command_pending = value
		else: _legacy_author_pending = value
var actuator_projection_pending := 0
var _author_candidate: Dictionary = {}
var _author_candidate_compiler: Node
var _author_candidate_serial := 0
signal author_modified
signal edit_finished(result: Dictionary)
var property_revision := 0
var edit_request := 0
var pending_preset := false
var last_preset_result: Dictionary = {}
var live_id := ""
var preset_compiler: Node
var native_control_request := 0
static var control_serial := 0
var preset_revision := 0
var preset_cancelled := false
var model_rid := RID()
var space := RID()
var last_error := ""
var visuals := {}
var scales := {}
var spawn_transform := Transform3D.IDENTITY
var synchronizing_group := false
var displayed_group_transform := Transform3D.IDENTITY
var source_world: WeakRef
var _actuator_input: Dictionary = {}

func ensure_actuators() -> Node3D:
	return Actuators.ensure(self)

func _ready() -> void:
	if is_canonical_group():
		_legacy_design = null
		if design_instance_id.is_empty(): design_instance_id = Xml.uuid()
		set_notify_local_transform(Engine.is_editor_hint())
		# Children become ready before World. Only World's own _ready may add
		# its shared compiler; adding it from a group hits the busy parent guard.
		ensure_actuators()
		if not Engine.is_editor_hint(): process_mode = Node.PROCESS_MODE_ALWAYS
		return
	ensure_actuators()
	if design:
		if design_instance_id.is_empty(): design_instance_id = Crypto.new().generate_random_bytes(16).hex_encode()
		author_scene = AuthorScene.new()
		author_scene.initialize(self)
		property_revision = 0
	if Engine.is_editor_hint(): return
	process_mode = Node.PROCESS_MODE_ALWAYS
	if not author_registration_deferred: load_model()

func find_world() -> MjRuntimeWorld:
	var parent := get_parent()
	while parent:
		if parent is MjRuntimeWorld: return parent
		parent = parent.get_parent()
	return null

func compilation_context() -> Dictionary:
	if is_canonical_group(): return bound_author_world().compilation_context()
	return Collision.context(find_world(),design)

func compilation_signature() -> String:
	return Collision.signature(compilation_context())

func load_model() -> bool:
	var owner_world := find_world()
	if owner_world and owner_world.canonical_authoring:
		last_error = "The owning World publishes canonical group handles after compilation" if not model_rid.is_valid() else ""
		return model_rid.is_valid()
	if model_rid.is_valid(): last_error = "Model is already registered"; return false
	var world := find_world()
	if not design or not world or not world.world_design or not world.ready_for_models:
		last_error = "Model needs an author design and a configured MjRuntimeWorld ancestor"
		return false
	if not design.resource_path.is_empty():
		last_error = design.validate_dependencies()
		if not last_error.is_empty(): return false
	space = world.space
	spawn_transform = global_transform
	model_rid = PhysicsServer3D.call("scene_stage_author_model",space,RID(),author_definition())
	if not model_rid.is_valid(): last_error = world.info().get("last_error", "Model registration failed"); return false
	ensure_live_id()
	return true

func ensure_live_id() -> void:
	if model_rid.is_valid() and live_id.is_empty():
		live_id = str(get_path()) + "#" + str(model_rid.get_id()) + "#" + Crypto.new().generate_random_bytes(8).hex_encode()

func unload_model() -> void:
	cancel_pending_edit()
	if is_canonical_group(): model_rid = RID(); live_id = ""; return
	if model_rid.is_valid():
		PhysicsServer3D.call("scene_stage_author_remove",space,model_rid)
		model_rid = RID()
	live_id = ""

func _exit_tree() -> void:
	if is_canonical_group():
		bound_author_world().notify_native_author_intent()
		cancel_pending_edit()
		model_rid = RID(); live_id = ""
		request_ready()
		return
	_cancel_author_candidate("Model closed")
	if author_scene: author_scene.shutdown()
	unload_model()
	for mesh in visuals.values():
		if is_instance_valid(mesh): mesh.queue_free()
	visuals.clear(); scales.clear()
	request_ready()

func state() -> Dictionary:
	return PhysicsServer3D.call("scene_state",space,model_rid) if model_rid.is_valid() else {}

func set_control(actuator: String, value: float) -> bool:
	return edit_request==0 and model_rid.is_valid() and PhysicsServer3D.call("scene_set_actuator",space,model_rid,actuator,value)

func committed_actuator_binding() -> Dictionary:
	if not model_rid.is_valid() or not PhysicsServer3D.has_method("scene_actuator_binding"): return {"ready":false, "error":"Model instance is unavailable", "identity":{}, "actuators":{}}
	var result: Dictionary = PhysicsServer3D.call("scene_actuator_binding", space, model_rid)
	if edit_request != 0: result.ready = false; result.error = "Wait for the pending control preset"
	return result

func live_actuator_request(request: Dictionary) -> Dictionary:
	var normalized := ActuatorLive.normalize_request(request)
	if not normalized.error.is_empty(): return ActuatorLive.rejected(request, normalized.error)
	var value: Dictionary = normalized.value
	var world := find_world()
	if Engine.is_editor_hint() or is_queued_for_deletion() or not is_inside_tree() or not world or world.author_live_id != value.target.world or live_id.is_empty() or live_id != value.target.instance:
		return ActuatorLive.rejected(value, "Runtime target lifetime changed")
	if edit_request != 0: return ActuatorLive.rejected(value, "Wait for the pending control preset")
	if not model_rid.is_valid(): return ActuatorLive.rejected(value, "Model instance is unavailable")
	return PhysicsServer3D.call("scene_actuator_access", space, model_rid, value)

func show_editor_preview() -> void:
	if is_canonical_group(): bound_author_world().ensure_author_scene(); return
	if design and is_inside_tree() and not author_scene:
		author_scene = AuthorScene.new(); author_scene.initialize(self)

func _physics_process(_delta: float) -> void:
	if is_canonical_group(): return # E publishes committed group bindings.
	if Engine.is_editor_hint() or not model_rid.is_valid(): return
	var runtime_owner := find_world()
	if runtime_owner and runtime_owner.native_view_active: return
	if author_scene: author_scene.update_runtime(state())

func request_control_preset(preset: Dictionary, expected_revision: int) -> bool:
	if Engine.is_editor_hint() or not model_rid.is_valid() or edit_request != 0 or expected_revision < 0:
		last_error = "Preset requires a live instance, explicit revision and no pending edit"; return false
	var world := find_world()
	if not world or world.info().get("compile_status") != "ready":
		last_error = "Wait for the current design to compile"; return false
	control_serial += 1
	edit_request = control_serial
	preset_revision = expected_revision
	pending_preset = true; preset_cancelled = false; last_error = ""
	last_preset_result = {"status":"accepted", "request":edit_request}
	preset_compiler = preload("compile_service.gd").new()
	add_child(preset_compiler, false, Node.INTERNAL_MODE_BACK)
	preset_compiler.completed.connect(preset_prepared)
	preset_compiler.submit({"op":"preset", "author":design.author_snapshot(), "context":compilation_context(), "preset":preset.duplicate(true), "scope":runtime_group_descriptor() if is_canonical_group() else {}})
	return true

func preset_prepared(result: Dictionary) -> void:
	if preset_compiler: preset_compiler.queue_free(); preset_compiler = null
	if edit_request == 0: return
	if not result.get("success", false):
		finish_preset({"success":false, "revision":int(state().get("property_revision", property_revision)), "error":result.get("error", "Preset compilation failed"), "cancelled":preset_cancelled})
		return
	native_control_request = PhysicsServer3D.call("scene_request_control_commit", space, model_rid, {"drives":result.drives, "kinds":result.kinds}, preset_revision)
	if native_control_request == 0: finish_preset({"success":false, "revision":property_revision, "error":"Preset commit queue rejected"})

func cancel_control_preset() -> bool:
	if not pending_preset or edit_request == 0 or preset_cancelled: return false
	if native_control_request != 0:
		preset_cancelled = PhysicsServer3D.call("scene_cancel_control_commit", native_control_request)
	else:
		preset_cancelled = true
		# Finish on the next frame, keeping queued/completed outcomes distinct.
		call_deferred("cancel_preset_worker")
	return preset_cancelled

func cancel_preset_worker() -> void:
	if preset_compiler and pending_preset and preset_cancelled: preset_compiler.cancel()

func cancel_pending_edit() -> void:
	if native_control_request != 0: PhysicsServer3D.call("scene_discard_control_commit", native_control_request)
	native_control_request = 0
	edit_request = 0; pending_preset = false; last_preset_result = {}
	if preset_compiler:
		var service := preset_compiler
		preset_compiler = null
		service.cancel(); service.queue_free()

func _process(_delta: float) -> void:
	if is_canonical_group(): _poll_edit(); return
	if author_scene and Engine.is_editor_hint(): author_scene.poll()
	elif author_scene: author_scene.build_geometry_step()
	_poll_edit()

func _notification(what: int) -> void:
	if what == NOTIFICATION_LOCAL_TRANSFORM_CHANGED and is_canonical_group() and Engine.is_editor_hint() and not synchronizing_group and not transform.is_equal_approx(displayed_group_transform): bound_author_world().notify_native_author_intent()
	if what == NOTIFICATION_EDITOR_PRE_SAVE:
		ActuatorRetirement.sanitize(self)
		if author_scene: author_scene.flush_transforms()

func apply_author_command(command: Dictionary, record_history := true) -> Dictionary:
	if is_canonical_group(): return bound_author_world().apply_scoped_author_command(group_id, command, record_history, self)
	if not design: return {"error":"Assign a current author design first"}
	if not Engine.is_editor_hint():
		return {"error":"Design changes must be requested from the connected editor"}
	var actuator_operation: bool = command.get("op", "") in ["add_actuator", "update_actuator", "delete_actuator", "actuator"]
	if author_command_pending and actuator_operation: return {"error":"Wait for the pending actuator edit to finish", "pending":true}
	if command.get("op") in ["update_actuator", "actuator"] and command.get("values", {}).has("gear"):
		var source_id: String = command.get("actuator_id", command.get("id", ""))
		var record: Dictionary = design.actuator(source_id)
		if not record.is_empty() and not record.attrs.has("gear") and command.values.gear != null:
			var accepted: Dictionary = preload("actuator_fields.gd").native_index(self).get(str(record.attrs.get("name", "")), {})
			if accepted.get("gear", []).size() != 6: return {"error":"Wait for current effective gear before editing its first component"}
			command = command.duplicate(true); command.effective_gear = accepted.gear.duplicate()
	var result := AuthorCommands.execute(design, command)
	if not result.get("error", "").is_empty():
		last_error = result.error
		return result
	var plugin: Node = (EditorInterface.get_base_control().get_meta("mujoco_author_plugin") if EditorInterface.get_base_control().has_meta("mujoco_author_plugin") else null)
	if author_command_pending:
		# Native SceneTree changes already exist in the editor's history. Let
		# their normal source reconciliation run before any candidate refresh.
		_cancel_author_candidate("A newer design edit superseded the pending actuator validation")
	if result.get("confirmation_required", false):
		if plugin and plugin.has_method("confirm_author_command"): plugin.confirm_author_command(self, command, result)
		return result
	if actuator_operation:
		return _validate_author_candidate(command, result, record_history, plugin)
	if record_history and plugin and plugin.has_method("record_author_command"):
		plugin.record_author_command(self, command, result)
	else:
		restore_author_snapshot(result.after)
	return result

func restore_author_snapshot(snapshot: Dictionary) -> void:
	if is_canonical_group(): bound_author_world().restore_author_snapshot(snapshot); return
	_cancel_author_candidate("Design changed before the candidate committed")
	if not design: design = Author.new()
	last_error = design.restore_author(snapshot)
	if not last_error.is_empty(): return
	if author_scene:
		author_scene.refresh_nodes()
		author_scene.queue_compile()
	author_modified.emit()

func author_definition() -> Dictionary:
	if is_canonical_group(): return runtime_group_descriptor()
	return author_definition_for(design, global_transform)

func _freeze_actuator_input(value: Resource) -> Dictionary:
	var context := Collision.context(find_world(), value)
	if _actuator_input.get("instance_id") == design_instance_id and _actuator_input.get("context") == context and value.matches_author_snapshot(_actuator_input.get("author", {})):
		return _actuator_input
	var snapshot: Dictionary = value.author_snapshot()
	# Use the actual source, not runtime_xml's revision-only cached XML choice.
	# This exact XML and metadata travel in the same staged definition.
	var xml: String = value.worker_xml(context.collision_options)
	var source := ActuatorLive.source_metadata(value, context, design_instance_id, xml)
	if not value.matches_author_snapshot(snapshot): return {}
	_actuator_input = {"author":snapshot, "context":context.duplicate(true), "instance_id":design_instance_id, "xml":xml, "source":source}
	return _actuator_input

func actuator_source_descriptor() -> Dictionary:
	if not design: return {}
	if is_canonical_group(): return bound_author_world().canonical_actuator_descriptor(group_id, design_instance_id)
	return _freeze_actuator_input(design).get("source", {}).duplicate(true)

func author_definition_for(value: Resource, pose: Transform3D) -> Dictionary:
	var input := _freeze_actuator_input(value)
	if input.is_empty(): return {"error":"Source changed during runtime staging"}
	return {"xml":input.xml, "actuator_source":input.source.duplicate(true), "mesh_options":value.native_mesh_options(), "initial":value.native_initial_pose(), "initial_controls":value.native_initial_controls(), "entities":value.entities(), "pose":pose, "label":str(get_path()), "owner":get_instance_id(), "instance_id":design_instance_id, "revision":value.revision}

func _poll_edit() -> void:
	if Engine.is_editor_hint() or native_control_request == 0: return
	var result: Dictionary = PhysicsServer3D.call("scene_control_result", native_control_request)
	if result.is_empty(): return
	native_control_request = 0
	finish_preset(result)

func finish_preset(result: Dictionary) -> void:
	result.request = edit_request
	edit_request = 0
	property_revision = int(result.revision)
	last_error = result.error
	last_preset_result = result.duplicate(true)
	last_preset_result.status = "completed" if result.success else ("cancelled" if result.get("cancelled", false) else "failed")
	pending_preset = false
	edit_finished.emit(result)

func sync_native_view_fallback() -> void:
	if is_canonical_group(): return
	if is_inside_tree() and model_rid.is_valid() and author_scene:
		author_scene.update_runtime(state())

func is_canonical_group() -> bool:
	var world := bound_author_world()
	return not group_id.is_empty() and world != null and world.canonical_authoring

func bound_author_world() -> MjRuntimeWorld:
	var original: Variant = source_world.get_ref() if source_world else null
	if is_instance_valid(original): return original
	return find_world()

func author_document_host() -> Node:
	return bound_author_world() if is_canonical_group() else self

func author_scope_snapshot() -> Dictionary:
	if not design: return {}
	return design.scope_snapshot(group_id) if is_canonical_group() else design.entity_snapshot()

func _validate_property(property: Dictionary) -> void:
	if property.name == "design" and not group_id.is_empty(): property.usage = PROPERTY_USAGE_NONE

func runtime_group_descriptor() -> Dictionary:
	if not is_canonical_group() or not design.groups.has(group_id): return {"error":"This Model is not bound to a canonical group"}
	var group: Dictionary = design.groups[group_id]
	var stage: Dictionary = author_scope_snapshot()
	var result := {"error":"", "schema":1, "document_id":design.document_id, "author_revision":design.revision, "group_id":group_id, "instance_id":design_instance_id, "frame_name":design.source_name(str(group.frame_id)), "root_ids":group.root_ids.duplicate(), "entity_ids":group.entity_ids.duplicate(), "actuator_ids":group.actuator_ids.duplicate(), "asset_ids":group.asset_ids.duplicate(), "entities":[], "actuators":[], "initial_pose":{}, "initial_controls":{}, "aliases":{}, "lookup":{}}
	var allowed := {}
	for identity in group.entity_ids: allowed[identity] = true
	var names: Dictionary = group.get("local_names", {})
	for record in Schema.objects(design.tree):
		var identity: String = record.element.id
		if not allowed.has(identity): continue
		var name: String = record.element.attrs.get("name", "")
		var local_name: String = names.get(identity, name)
		if local_name.is_empty(): local_name = name
		result.aliases[identity] = local_name
		for label in [name, local_name]:
			if label.is_empty(): continue
			var key: String = record.kind + ":" + label
			if result.lookup.has(key) and result.lookup[key] != identity: result.error = "Ambiguous group-local name: " + key
			else: result.lookup[key] = identity
		result.entities.append({"id":identity, "kind":record.kind, "name":name, "local_name":local_name, "parent_id":stage.by_id.get(identity, {}).get("parent_id", "")})
		if record.kind == "actuator":
			var joint_name: String = record.element.attrs.get("joint", "")
			var joint_id := ""
			for entity in stage.entities:
				if entity.kind == "joint" and entity.name == joint_name: joint_id = entity.id; break
			result.actuators.append({"id":identity, "name":name, "local_name":local_name, "joint_id":joint_id})
		if design.initial_pose.has(identity): result.initial_pose[identity] = design.initial_pose[identity].duplicate()
		if design.initial_controls.has(identity): result.initial_controls[identity] = design.initial_controls[identity]
	return result

func resolve_author_name(kind: String, label: String) -> Dictionary:
	var descriptor := runtime_group_descriptor()
	if not descriptor.error.is_empty(): return {"error":descriptor.error}
	var identity: String = descriptor.lookup.get(kind + ":" + label, "")
	return {"error":"", "id":identity, "name":design.source_name(identity)} if not identity.is_empty() else {"error":"Unknown group-local " + kind + ": " + label}

func _validate_author_candidate(command: Dictionary, result: Dictionary, record_history: bool, history_owner: Variant) -> Dictionary:
	if not is_inside_tree(): return {"error":"Validate actuator edits on an active editor model"}
	if record_history and not is_instance_valid(history_owner): return {"error":"Enable the MuJoCo editor before editing actuator design"}
	if not _author_candidate_compiler:
		_author_candidate_compiler = preload("compile_service.gd").new()
		_author_candidate_compiler.name = "_MjActuatorCandidate"
		add_child(_author_candidate_compiler, false, Node.INTERNAL_MODE_BACK)
		_author_candidate_compiler.completed.connect(_author_candidate_finished)
	_author_candidate_serial += 1
	var token := str(get_instance_id()) + ":" + str(_author_candidate_serial)
	author_command_pending = true; last_error = ""
	_author_candidate = {"token":token, "design":weakref(design), "instance":design_instance_id, "context":compilation_signature(), "command":command.duplicate(true), "transaction":result, "record_history":record_history, "history_owner":weakref(history_owner) if is_instance_valid(history_owner) else null, "history_state":_author_history_state(history_owner)}
	_author_candidate_compiler.submit({"op":"verify_or_compile", "author":result.after, "revision":result.after.revision, "generation":token, "context":compilation_context(), "editor_artifact_stamp":design.editor_artifact_stamp, "payload":Artifact.payload(design)})
	return {"error":"", "pending":true, "status":"pending", "request":token, "selected":result.get("selected", "")}

func _author_history_state(plugin: Variant) -> Dictionary:
	if not is_instance_valid(plugin) or not plugin.has_method("get_undo_redo"): return {}
	var manager: Variant = plugin.get_undo_redo()
	var identity: int = manager.get_object_history_id(self)
	var history: Variant = manager.get_history_undo_redo(identity)
	return {"id":identity, "version":int(history.get_version()) if history else 0}

func _has_native_author_intent(plugin: Variant) -> bool:
	if author_scene and not author_scene.pending_transforms.is_empty(): return true
	if not is_instance_valid(plugin) or not plugin.has_method("native_edit_intents"): return false
	for intent in plugin.native_edit_intents(self):
		if intent.op in ["edit", "delete"] and intent.model.get_ref() == self: return true
	return false

func _author_candidate_finished(compiled: Dictionary) -> void:
	if _author_candidate.is_empty() or compiled.get("generation") != _author_candidate.token: return
	var pending := _author_candidate
	var transaction: Dictionary = pending.transaction
	var same: bool = is_inside_tree() and not is_queued_for_deletion() and pending.design.get_ref() == design and pending.instance == design_instance_id and pending.context == compilation_signature() and design.matches_author_snapshot(transaction.before)
	_author_candidate = {}; author_command_pending = false
	var error: String = compiled.get("error", "")
	var plugin: Variant = EditorInterface.get_base_control().get_meta("mujoco_author_plugin") if EditorInterface.get_base_control().has_meta("mujoco_author_plugin") else null
	var history_matches: bool = not pending.record_history or (pending.history_owner != null and is_instance_valid(pending.history_owner.get_ref()) and pending.history_owner.get_ref() == plugin)
	if not same: error = "Design/context/model lifetime changed before the candidate committed"
	elif not history_matches: error = "Editor Undo owner changed before the candidate committed"
	elif not pending.history_state.is_empty() and pending.history_state != _author_history_state(plugin): error = "Native Undo history changed before the actuator candidate committed"
	elif _has_native_author_intent(plugin): error = "Native design edits must synchronize before the actuator candidate commits"
	elif not compiled.get("success", false):
		if error.is_empty(): error = "Actuator candidate validation failed"
	elif compiled.get("author_digest") != Artifact.digest(transaction.after) or compiled.get("context_digest") != Artifact.digest(compilation_context()): error = "Candidate publication identity mismatch"
	if not error.is_empty():
		last_error = error
		author_command_finished.emit({"error":error, "success":false, "status":"failed", "request":pending.token})
		return
	if pending.record_history and plugin and plugin.has_method("record_author_command"):
		plugin.record_author_command(self, pending.command, transaction)
	else: restore_author_snapshot(transaction.after)
	if author_scene: author_scene.stage_validated_candidate(compiled)
	var outcome := transaction.duplicate(true)
	outcome.merge({"success":true, "pending":false, "status":"committed", "request":pending.token}, true)
	author_command_finished.emit(outcome)

func _cancel_author_candidate(reason: String) -> void:
	if _author_candidate.is_empty(): return
	var request: String = _author_candidate.token
	_author_candidate = {}; author_command_pending = false
	if is_instance_valid(_author_candidate_compiler): _author_candidate_compiler.cancel()
	author_command_finished.emit({"success":false, "error":reason, "status":"cancelled", "request":request})
