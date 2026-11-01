@tool
extends RefCounted
## One canonical document transaction/preflight lifetime, shared by its views.
const Commands = preload("author_group_commands.gd")
const Artifact = preload("editor_artifact.gd")
const Fields = preload("actuator_fields.gd")
const Service = preload("compile_service.gd")
var host: Node3D
var pending: Dictionary = {}
var compiler: Node
var serial := 0

func initialize(value: Node3D) -> void:
	host = value

func apply(scope: String, command: Dictionary, history: bool, origin: Node) -> Dictionary:
	if not host.world_design: return {"error":"Assign the canonical World document first"}
	if not Engine.is_editor_hint(): return {"error":"Design changes must be requested from the editor"}
	var actuator: bool = command.get("op", "") in ["add_actuator", "update_actuator", "delete_actuator", "actuator"]
	if not pending.is_empty() and actuator: return {"error":"Wait for the pending actuator edit", "pending":true}
	command = command.duplicate(true)
	command._author_scope = scope
	if command.get("op") in ["update_actuator", "actuator"] and command.get("values", {}).has("gear"):
		var identity: String = command.get("actuator_id", command.get("id", ""))
		var record: Dictionary = host.world_design.actuator(identity)
		if not record.is_empty() and not record.attrs.has("gear") and command.values.gear != null:
			var accepted: Dictionary = Fields.native_index(origin if is_instance_valid(origin) else host).get(str(record.attrs.get("name", "")), {})
			if accepted.get("gear", []).size() != 6: return {"error":"Wait for current effective gear before editing its first component"}
			command.effective_gear = accepted.gear.duplicate()
	var result := Commands.execute(host.world_design, scope, command)
	if not result.error.is_empty(): host.last_error = result.error; return result
	var plugin: Variant = editor_plugin()
	if not pending.is_empty(): cancel("A newer document edit superseded pending actuator validation")
	if result.get("confirmation_required", false):
		if is_instance_valid(plugin) and plugin.has_method("confirm_author_command"): plugin.confirm_author_command(origin if is_instance_valid(origin) else host, command, result)
		return result
	if actuator: return _validate(scope, command, result, history, plugin, origin)
	if history and is_instance_valid(plugin) and plugin.has_method("record_author_command"): plugin.record_author_command(host, command, result)
	else: host.restore_author_snapshot(result.after)
	return result

func editor_plugin() -> Variant:
	if not Engine.is_editor_hint(): return null
	var control := EditorInterface.get_base_control()
	return control.get_meta("mujoco_author_plugin") if control.has_meta("mujoco_author_plugin") else null

func _validate(scope: String, command: Dictionary, result: Dictionary, history: bool, plugin: Variant, origin: Node) -> Dictionary:
	if not host.is_inside_tree(): return {"error":"Validate actuator edits on an active editor World"}
	if history and not is_instance_valid(plugin): return {"error":"Enable the MuJoCo editor before editing actuator design"}
	if not is_instance_valid(compiler):
		compiler = Service.new(); compiler.name = "_MjDocumentCandidate"
		host.add_child(compiler, false, Node.INTERNAL_MODE_BACK)
		compiler.completed.connect(_finished)
	serial += 1
	var token := str(host.get_instance_id()) + ":" + str(serial)
	host.author_command_pending = true; host.last_error = ""
	var source_origin: Node = origin if is_instance_valid(origin) else host
	pending = {"token":token, "design":weakref(host.world_design), "instance":host.design_instance_id, "context":host.compilation_signature(), "scope":scope, "origin":weakref(source_origin), "origin_instance":str(source_origin.get("design_instance_id")), "command":command, "transaction":result, "history":history, "plugin":weakref(plugin) if is_instance_valid(plugin) else null, "history_state":history_state(plugin)}
	compiler.submit({"op":"verify_or_compile", "author":result.after, "revision":result.after.revision, "generation":token, "context":host.compilation_context(), "editor_artifact_stamp":host.world_design.editor_artifact_stamp, "payload":Artifact.payload(host.world_design)})
	return {"error":"", "pending":true, "status":"pending", "request":token, "selected":result.get("selected", ""), "group_id":scope}

func history_state(plugin: Variant) -> Dictionary:
	if not is_instance_valid(plugin) or not plugin.has_method("get_undo_redo"): return {}
	var manager: Variant = plugin.get_undo_redo()
	var identity: int = manager.get_object_history_id(host)
	var history: Variant = manager.get_history_undo_redo(identity)
	return {"id":identity, "version":int(history.get_version()) if history else 0}

func has_native_intent(plugin: Variant) -> bool:
	if host.author_scene and not host.author_scene.pending_transforms.is_empty(): return true
	if host.author_groups_have_native_intent(): return true
	return is_instance_valid(plugin) and plugin.has_method("native_edit_intents") and not plugin.native_edit_intents(host).is_empty()

func _finished(compiled: Dictionary) -> void:
	if pending.is_empty() or compiled.get("generation") != pending.token: return
	var request := pending
	var transaction: Dictionary = request.transaction
	var origin: Variant = request.origin.get_ref()
	var same: bool = is_instance_valid(host) and host.is_inside_tree() and not host.is_queued_for_deletion() and request.design.get_ref() == host.world_design and request.instance == host.design_instance_id and request.context == host.compilation_signature() and host.world_design.matches_author_snapshot(transaction.before)
	pending = {}; host.author_command_pending = false
	var error: String = compiled.get("error", "")
	var plugin: Variant = editor_plugin()
	if not same: error = "Document/context/World lifetime changed before the candidate committed"
	elif not is_instance_valid(origin) or not origin.is_inside_tree() or str(origin.get("design_instance_id")) != request.origin_instance or (origin != host and (origin.author_document_host() != host or origin.group_id != request.scope)): error = "The originating group closed or changed identity before the candidate committed"
	elif request.scope not in ["", "@world"] and not host.world_design.groups.has(request.scope): error = "The originating group was removed"
	elif request.history and (request.plugin == null or request.plugin.get_ref() != plugin): error = "Editor Undo owner changed before the candidate committed"
	elif not request.history_state.is_empty() and request.history_state != history_state(plugin): error = "Native Undo history changed before the candidate committed"
	elif has_native_intent(plugin): error = "Native document edits must synchronize before the actuator candidate commits"
	elif not compiled.get("success", false):
		if error.is_empty(): error = "Actuator candidate validation failed"
	elif compiled.get("author_digest") != Artifact.digest(transaction.after) or compiled.get("context_digest") != Artifact.digest(host.compilation_context()): error = "Candidate publication identity mismatch"
	if not error.is_empty():
		host.last_error = error
		_emit(request, {"error":error, "success":false, "status":"failed", "request":request.token, "group_id":request.scope})
		return
	if request.history and is_instance_valid(plugin) and plugin.has_method("record_author_command"): plugin.record_author_command(host, request.command, transaction)
	else: host.restore_author_snapshot(transaction.after)
	if host.author_scene: host.author_scene.stage_validated_candidate(compiled)
	var outcome := transaction.duplicate(true)
	outcome.merge({"success":true, "pending":false, "status":"committed", "request":request.token, "group_id":request.scope}, true)
	_emit(request, outcome)

func _emit(request: Dictionary, outcome: Dictionary) -> void:
	host.author_command_finished.emit(outcome)
	var origin: Variant = request.origin.get_ref()
	if is_instance_valid(origin) and origin != host: origin.author_command_finished.emit(outcome)

func cancel(reason: String) -> void:
	if pending.is_empty(): return
	var request := pending
	pending = {}; host.author_command_pending = false
	if is_instance_valid(compiler): compiler.cancel()
	_emit(request, {"success":false, "error":reason, "status":"cancelled", "request":request.token, "group_id":request.scope})

func shutdown() -> void:
	cancel("World document closed")
	if is_instance_valid(compiler): compiler.queue_free()
	compiler = null
