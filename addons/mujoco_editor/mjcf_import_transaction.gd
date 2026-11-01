@tool
extends Node
## One pinned World import lifetime. Planning is pure; only a fully qualified
## merged source reaches the existing single World Undo action.
signal completed(result: Dictionary)
signal status_changed(message: String)
signal choices_required(operation_id: String, operation: Dictionary)
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Collision = preload("res://addons/godot_mujoco/model/collision_settings.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
const Assets = preload("res://addons/godot_mujoco/model/asset_files.gd")
const Service = preload("res://addons/godot_mujoco/model/compile_service.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Builder = preload("res://addons/godot_mujoco/model/author_builder.gd")
const Conflicts = preload("mjcf_import_conflicts.gd")
const MODAL_OWNER := "mujoco_import_modal_owner"
var plugin: EditorPlugin
var compiler: Node
var dialog: ConfirmationDialog
var _active: Dictionary = {}
var _candidate_serial := 0
var _next_guard_ms := 0
var _starting := false
var _finishing := false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	compiler = Service.new(); compiler.name = "_MjcfImportCompiler"
	add_child(compiler, false, Node.INTERNAL_MODE_BACK)
	compiler.completed.connect(_worker_finished)
	compiler.status_changed.connect(_worker_status)
	compiler.worker_retiring.connect(_worker_retiring)

func pending() -> bool:
	return not _active.is_empty()

func operation_snapshot() -> Dictionary:
	if _active.is_empty(): return {}
	var result := {}
	for key in ["operation_id", "state", "directory", "document_id", "generation", "plan", "resolved", "source_manifest", "project_manifest", "history_state", "new_world"]:
		if _active.has(key): result[key] = _active[key]
	return result.duplicate(true)

func begin(path: String, target_world: Node, options: Dictionary = {}) -> Dictionary:
	return _begin(path, target_world, options)

func begin_new(path: String, parent: Node, options: Dictionary = {}) -> Dictionary:
	if not is_instance_valid(parent): return _rejected("The original import parent closed")
	return _begin(path, null, options, parent)

func _begin(path: String, target_world: Node, options: Dictionary, new_parent: Node = null) -> Dictionary:
	if _starting or _finishing: return _rejected("The previous import is changing lifetime")
	if not _active.is_empty() and _active.state == "committing": return _rejected("The previous import is committing")
	if pending(): cancel("", "A newer import superseded this operation")
	if pending(): return _rejected("A completion callback started a newer import")
	if not is_inside_tree() or not is_instance_valid(plugin): return _rejected("Import requires an active MuJoCo editor")
	var scene := EditorInterface.get_edited_scene_root()
	if not scene is Node3D: return _rejected("Open a 3D scene before importing")
	var fresh := is_instance_valid(new_parent)
	if fresh:
		if not _new_parent_valid(scene, new_parent): return _rejected("Select a parent outside an existing World for a new import")
	elif not is_instance_valid(target_world) or not target_world.is_inside_tree() or not target_world.get("canonical_authoring") or not target_world.get("world_design"):
		return _rejected("Select a canonical World before importing")
	elif target_world != scene and not scene.is_ancestor_of(target_world): return _rejected("The target World is not in the edited 3D scene")
	if path.get_extension().to_lower() != "xml": return _rejected("Only MJCF XML can be imported")
	if path.begins_with("res://") or path.begins_with("user://"): path = ProjectSettings.globalize_path(path)
	path = path.simplify_path()
	if not path.is_absolute_path() or not FileAccess.file_exists(path): return _rejected("Missing MJCF source: " + path)
	# Flush completed native/Inspector intents before capturing the immutable base.
	_starting = true
	plugin._apply_changes()
	_starting = false
	if not is_instance_valid(plugin) or EditorInterface.get_edited_scene_root() != scene:
		return _rejected("The selected World changed while synchronizing native edits")
	if fresh:
		if not _new_parent_valid(scene, new_parent): return _rejected("The original import parent changed while synchronizing native edits")
	elif not is_instance_valid(target_world) or not target_world.is_inside_tree() or not target_world.get("canonical_authoring") or not target_world.get("world_design"):
		return _rejected("The selected World changed while synchronizing native edits")
	if plugin.author_sync_pending or plugin.modal_pending or (not fresh and not plugin.author_model_ready(target_world, true)): return _rejected("Wait for the World and native edits to finish validating")
	if fresh:
		target_world = World.new()
		target_world.name = "MuJoCoWorld"
		var error: String = target_world.configure_author_document(null, false)
		if not error.is_empty(): target_world.free(); return _rejected(error)
	var source: Resource = target_world.world_design
	var identity := Xml.uuid()
	var reserved := Assets.create_import_directory(source.document_id, identity)
	if not reserved.error.is_empty():
		if fresh: target_world.free()
		return _rejected(reserved.error)
	_active = {"operation_id":identity, "state":"staging", "directory":reserved.directory, "document_id":source.document_id, "source":weakref(source), "world":weakref(target_world), "scene":weakref(scene), "plugin":weakref(plugin), "world_script":target_world.get_script(), "source_script":source.get_script(), "plugin_script":plugin.get_script(), "world_instance":str(target_world.design_instance_id), "before":source.author_snapshot(), "base_context":target_world.compilation_context().duplicate(true), "history_state":_history_state(scene if fresh else target_world), "generation":identity + ":source", "source_manifest":{}, "options":options.duplicate(true), "modal_owned":false, "new_world":fresh}
	if fresh:
		_active.staged_world = target_world
		_active.parent = weakref(new_parent)
		_active.parent_script = new_parent.get_script()
		_active.parent_parent_id = new_parent.get_parent().get_instance_id()
		_active.parent_owner_id = new_parent.owner.get_instance_id() if new_parent.owner else 0
		_active.parent_path = new_parent.get_path()
		_active.parent_transform = new_parent.global_transform
	var request := {"op":"stage_import", "source":path, "source_sha256":FileAccess.get_sha256(path), "destination":reserved.directory, "operation_id":identity, "document_id":source.document_id, "generation":_active.generation, "revision":0}
	compiler.submit(request)
	return {"accepted":true, "error":"", "operation_id":identity}

func _new_parent_valid(scene: Node, parent: Variant) -> bool:
	if not is_instance_valid(scene) or not is_instance_valid(parent) or not parent is Node3D or not parent.is_inside_tree() or parent.is_queued_for_deletion(): return false
	if parent != scene and not scene.is_ancestor_of(parent): return false
	var node: Node = parent
	while node:
		if node is World or node.has_method("runtime_group_descriptor") or node.has_method("author_kind"): return false
		if node == scene: return true
		node = node.get_parent()
	return false

func resolve_choices(identity: String, choices: Dictionary, amendments: Dictionary = {}) -> Dictionary:
	if _active.is_empty() or identity != _active.operation_id or _active.state != "choices": return _rejected("This import is no longer waiting for choices")
	var error := _guard(true)
	if not error.is_empty():
		_finish("cancelled", error)
		return _rejected(error)
	var resolved := Merge.resolve(_active.plan, choices, amendments)
	if not resolved.get("ready", false) or not str(resolved.get("error", "")).is_empty():
		error = str(resolved.get("error", "Resolve each conflicting attribute first"))
		if is_instance_valid(dialog): dialog.set_validation_error(error)
		return _rejected(error)
	_validate(resolved)
	return {"accepted":true, "pending":true, "error":"", "operation_id":identity}

func cancel(identity := "", reason := "取消导入") -> void:
	if _active.is_empty() or (not identity.is_empty() and identity != _active.operation_id) or _active.state in ["committing", "terminal"]: return
	_finish("cancelled", reason)

func _process(_delta: float) -> void:
	if _active.is_empty() or _active.state == "committing" or Time.get_ticks_msec() < _next_guard_ms: return
	_next_guard_ms = Time.get_ticks_msec() + 100
	var error := _guard(false)
	if not error.is_empty(): _finish("cancelled", error)

func _worker_status(message: String) -> void:
	if not _active.is_empty(): status_changed.emit(message)

func _worker_retiring(pid: int, generation: String) -> void:
	if _active.is_empty() or not generation.begins_with(_active.operation_id + ":"): return
	if not _active.has("retiring_pids"): _active.retiring_pids = []
	if not _active.retiring_pids.has(pid): _active.retiring_pids.append(pid)

func _worker_finished(result: Dictionary) -> void:
	if _active.is_empty() or result.get("generation", "") != _active.generation: return
	var error := _guard(true)
	if not error.is_empty(): _finish("cancelled", error); return
	if _active.state == "staging":
		if not result.get("success", false): _finish("failed", str(result.get("error", "Cannot stage MJCF source"))); return
		if result.get("operation_id") != _active.operation_id or result.get("destination") != _active.directory or not result.get("source_manifest") is Dictionary or not result.get("project_manifest") is Dictionary:
			_finish("failed", "Staged import ownership or source manifest mismatch"); return
		_active.source_manifest = result.source_manifest.duplicate(true)
		_active.project_manifest = result.project_manifest.duplicate(true)
		error = _manifest_error()
		if not error.is_empty(): _finish("cancelled", error); return
		var incoming := Author.new()
		error = incoming.restore_author(result.get("author", {}))
		if not error.is_empty(): _finish("failed", error); return
		var options: Dictionary = _active.options.duplicate(true)
		options.merge({"context":_active.base_context, "generation":_active.operation_id, "group_id":_active.operation_id}, true)
		var plan := Merge.plan(_active.source.get_ref(), incoming, options)
		if not str(plan.get("error", "")).is_empty(): _finish("failed", plan.error); return
		_active.plan = plan
		var resolved := Merge.resolve(plan)
		if plan.conflicts.is_empty() and resolved.get("ready", false): _validate(resolved)
		else: _show_choices()
	elif _active.state == "validating":
		if not result.get("success", false): _validation_failed(str(result.get("error", "Native MJCF validation failed"))); return
		var resolved: Dictionary = _active.resolved
		var context: Dictionary = _active.candidate_context
		if result.get("author_digest") != Artifact.digest(resolved.after) or result.get("context_digest") != Artifact.digest(context) or result.get("author") != resolved.after or result.get("context") != Collision.signature(context):
			_validation_failed("Native publication does not match this import candidate"); return
		error = Artifact.candidate_reason(resolved.after, context, Artifact.result_payload(result), result.get("editor_artifact_stamp", {}))
		if not error.is_empty(): _validation_failed(error); return
		for path in result.editor_artifact_stamp.preview_files:
			if not FileAccess.file_exists(path) or FileAccess.get_sha256(path) != result.editor_artifact_stamp.preview_files[path]:
				_validation_failed("Native preview changed before import commit"); return
		_commit(result)

func _show_choices() -> void:
	var error := _take_modal()
	if not error.is_empty(): _finish("cancelled", error); return
	_active.state = "choices"
	var identity: String = _active.operation_id
	var view := Conflicts.new()
	dialog = view
	view.choices_submitted.connect(func(choices, amendments): resolve_choices(identity, choices, amendments))
	view.cancelled.connect(func(): cancel(identity))
	add_child(view)
	if not _choices_view_current(identity, view): return
	view.present(_active.plan)
	if not _choices_view_current(identity, view): return
	choices_required.emit(identity, _active.plan.duplicate(true))

func _choices_view_current(identity: String, view: Variant) -> bool:
	if _active.is_empty() or _active.operation_id != identity: return false
	if not is_instance_valid(view) or view != dialog or not view.is_inside_tree() or view.is_queued_for_deletion():
		_finish("cancelled", "The import conflict dialog closed")
		return false
	return true

func _validate(resolved: Dictionary) -> void:
	var error := _guard(true)
	if error.is_empty(): error = Merge.check_current(resolved, _active.source.get_ref(), _active.base_context, _active.operation_id)
	if not error.is_empty(): _finish("cancelled", error); return
	var candidate := Author.new()
	error = candidate.restore_author(resolved.after)
	if not error.is_empty(): _validation_failed(error); return
	_candidate_serial += 1
	_active.resolved = resolved
	# Guard the original World context above, but compile the candidate's globals.
	_active.candidate_context = Collision.context(null, candidate)
	_active.generation = _active.operation_id + ":candidate:" + str(_candidate_serial)
	_active.state = "validating"
	if is_instance_valid(dialog): dialog.set_busy(true)
	compiler.submit({"op":"compile", "author":resolved.after, "revision":resolved.after.revision, "generation":_active.generation, "context":_active.candidate_context, "editor_artifact_stamp":_active.source.get_ref().editor_artifact_stamp})

func _validation_failed(error: String) -> void:
	if is_instance_valid(dialog):
		_active.state = "choices"
		dialog.set_busy(false)
		dialog.set_validation_error(error)
		status_changed.emit(error)
	else: _finish("failed", error)

func _commit(compiled: Dictionary) -> void:
	var identity: String = _active.operation_id
	# _apply_changes is a real barrier only after this operation releases its modal.
	_close_dialog()
	if _active.is_empty() or _active.operation_id != identity: return
	_release_modal()
	plugin._apply_changes()
	if _active.is_empty() or _active.operation_id != identity: return
	var error := _guard(true)
	if error.is_empty() and (plugin.author_sync_pending or plugin.modal_pending): error = "Native editor edits have not synchronized"
	if error.is_empty(): error = Merge.check_current(_active.resolved, _active.source.get_ref(), _active.base_context, _active.operation_id)
	if not error.is_empty(): _finish("cancelled", error); return
	var target: Node = _active.world.get_ref()
	var source: Resource = _active.source.get_ref()
	var resolved: Dictionary = _active.resolved
	if _active.get("new_world", false):
		_commit_new_world(target, source, resolved, compiled)
		return
	# Native history callbacks are synchronous and may reenter, edit or close the
	# scene. Crossing this boundary transfers asset ownership permanently to Undo.
	_active.state = "committing"
	_active.committed = true
	plugin.record_author_command(target, {"op":"import_mjcf", "group_id":resolved.group.id}, resolved)
	# A committed callback can retire/rebind scripts or switch scenes. Preserve
	# the successful history outcome, but never dereference or publish into that
	# replacement lifetime.
	var same_editor: bool = is_inside_tree() and is_instance_valid(plugin) and _active.plugin.get_ref() == plugin and plugin.get_script() == _active.plugin_script and EditorInterface.get_edited_scene_root() == _active.scene.get_ref()
	var same_source: bool = is_instance_valid(source) and source.get_script() == _active.source_script and source.matches_author_snapshot(resolved.after)
	if same_editor and same_source and is_instance_valid(target) and target.get_script() == _active.world_script and target.is_inside_tree() and not target.is_queued_for_deletion() and target.world_design == source and str(target.design_instance_id) == _active.world_instance and target.compilation_context() == _active.candidate_context and is_instance_valid(target.author_scene):
		target.author_scene.stage_validated_candidate(compiled)
	_finish("committed", "", {"group_id":resolved.group.id, "before":resolved.before, "after":resolved.after})

func _commit_new_world(target: Node, source: Resource, resolved: Dictionary, compiled: Dictionary) -> void:
	var error := Builder.apply_result(source, compiled)
	if not error.is_empty(): _finish("failed", error); return
	var parent: Node = _active.parent.get_ref()
	var scene: Node = _active.scene.get_ref()
	# No node/source is published until the same qualified operation owns one
	# whole-World history action. Committed callbacks cannot cancel its assets.
	_active.state = "committing"
	_active.committed = true
	var history := plugin.get_undo_redo()
	history.create_action("载入 MJCF 层级节点", UndoRedo.MERGE_DISABLE, scene)
	history.add_do_method(self, "_attach_created_world", parent, target, scene, compiled.duplicate(true))
	history.add_undo_method(parent, "remove_child", target)
	history.add_do_reference(target)
	history.commit_action()
	_finish("committed", "", {"group_id":resolved.group.id, "before":resolved.before, "after":resolved.after, "new_world":true, "world_object_id":target.get_instance_id() if is_instance_valid(target) else 0})

func _attach_created_world(parent: Node, target: Node, scene: Node, compiled: Dictionary) -> void:
	# Native Undo retains this exact World. Reinitialize its closed preview on
	# Redo instead of manufacturing a second document or replacement Model.
	if not is_instance_valid(parent) or not is_instance_valid(target) or not is_instance_valid(scene) or not target is World: return
	var source: Variant = target.world_design
	if not is_instance_valid(source) or not source is Author: return
	var error: String = target.configure_author_document(source, false)
	if not error.is_empty(): return
	parent.add_child(target, true)
	if not is_instance_valid(target) or not is_instance_valid(parent) or not is_instance_valid(scene) or not target is World or target.is_queued_for_deletion() or parent.is_queued_for_deletion(): return
	if target.get_parent() != parent or not scene.is_ancestor_of(target) or not target.world_design is Author: return
	_set_created_owners(target, scene)
	var manager: Variant = target.ensure_author_scene()
	if is_instance_valid(manager): manager.stage_validated_candidate(compiled)
	if EditorInterface.get_edited_scene_root() == scene: EditorInterface.mark_scene_as_unsaved()

func _set_created_owners(target: Node, scene: Node) -> void:
	target.owner = scene
	for child in target.get_children(): _set_created_owners(child, scene)

func _history_state(target: Node) -> Dictionary:
	if not is_instance_valid(plugin): return {}
	var manager := plugin.get_undo_redo()
	var identity := manager.get_object_history_id(target)
	var history := manager.get_history_undo_redo(identity)
	return {"id":identity, "version":int(history.get_version()) if history else 0}

func _guard(check_files: bool) -> String:
	if _active.is_empty(): return "The import was cancelled"
	if not is_instance_valid(compiler) or not compiler.is_inside_tree(): return "The import compiler closed"
	var target: Variant = _active.world.get_ref()
	var source: Variant = _active.source.get_ref()
	var scene: Variant = _active.scene.get_ref()
	if not is_instance_valid(plugin) or _active.plugin.get_ref() != plugin or plugin.get_script() != _active.plugin_script: return "The import editor owner changed"
	if not is_instance_valid(scene) or scene != EditorInterface.get_edited_scene_root() or not scene.is_inside_tree() or scene.is_queued_for_deletion(): return "The originating edited scene closed or changed"
	if not is_instance_valid(target) or target.is_queued_for_deletion(): return "The originating World closed or moved"
	if _active.get("new_world", false):
		var parent: Variant = _active.parent.get_ref()
		if target.is_inside_tree() or not _new_parent_valid(scene, parent): return "The original new-World import parent closed or moved"
		if parent.get_script() != _active.parent_script or parent.get_parent().get_instance_id() != _active.parent_parent_id or parent.get_path() != _active.parent_path or parent.global_transform != _active.parent_transform: return "The original new-World import parent changed"
		if (parent.owner.get_instance_id() if parent.owner else 0) != _active.parent_owner_id: return "The original new-World import parent changed scene owner"
	elif not target.is_inside_tree() or (scene != target and not scene.is_ancestor_of(target)): return "The originating World closed or moved"
	if target.get_script() != _active.world_script or not is_instance_valid(source) or source.get_script() != _active.source_script: return "The World or author script changed during import"
	if not target.canonical_authoring or target.world_design != source or not is_instance_valid(source) or str(target.design_instance_id) != _active.world_instance or source.document_id != _active.document_id: return "The target World or author Resource changed identity"
	if not source.matches_author_snapshot(_active.before): return "The canonical MJCF changed during import"
	if target.compilation_context() != _active.base_context: return "The World compilation context changed during import"
	if _history_state(scene if _active.get("new_world", false) else target) != _active.history_state: return "Native Undo history changed during import"
	if target.author_command_pending: return "Another canonical document command is pending"
	if target.author_scene and not target.author_scene.pending_transforms.is_empty(): return "Native transform edits must synchronize before importing"
	var fresh: bool = _active.get("new_world", false)
	if target.author_groups_have_native_intent() or not plugin.native_edit_intents(scene if fresh else target, not fresh).is_empty(): return "Native document edits superseded this import"
	if _active.modal_owned and (not plugin.has_meta(MODAL_OWNER) or plugin.get_meta(MODAL_OWNER) != _active.operation_id or not plugin.modal_pending): return "The import modal owner changed"
	if not _active.modal_owned and plugin.modal_pending: return "Another editor confirmation is pending"
	if check_files: return _manifest_error()
	return ""

func _manifest_error() -> String:
	if not Assets.owns_import(_active.directory, _active.operation_id, _active.document_id): return "The private import asset directory changed ownership"
	for manifest in [_active.source_manifest, _active.get("project_manifest", {})]:
		for path in manifest:
			if not FileAccess.file_exists(path) or FileAccess.get_sha256(path) != manifest[path]: return "MJCF source/include/dependency changed during import: " + str(path)
	return ""

func _take_modal() -> String:
	if plugin.modal_pending or plugin.has_meta(MODAL_OWNER): return "Another editor confirmation is pending"
	plugin.set_meta(MODAL_OWNER, _active.operation_id)
	plugin.modal_pending = true
	_active.modal_owned = true
	return ""

func _release_modal() -> void:
	if _active.is_empty() or not _active.modal_owned: return
	if is_instance_valid(plugin) and plugin.has_meta(MODAL_OWNER) and plugin.get_meta(MODAL_OWNER) == _active.operation_id:
		plugin.remove_meta(MODAL_OWNER)
		# A second editor dialog can have opened while native validation ran.
		plugin.modal_pending = _other_confirmation(plugin)
	_active.modal_owned = false

func _other_confirmation(node: Node) -> bool:
	for child in node.get_children():
		if child != dialog and child is AcceptDialog and child.visible: return true
		if _other_confirmation(child): return true
	return false

func _close_dialog() -> void:
	if not is_instance_valid(dialog): return
	var view := dialog
	dialog = null
	view.close_without_cancel()
	view.queue_free()

func _finish(state: String, error: String, values: Dictionary = {}) -> void:
	if _active.is_empty() or _active.state == "terminal": return
	_finishing = true
	_active.state = "terminal"
	var request := _active
	var pid := int(compiler.process_id) if is_instance_valid(compiler) else -1
	_close_dialog()
	_release_modal()
	# Clear identity before synchronous cancel/status/completion callbacks.
	_active = {}
	if is_instance_valid(compiler) and compiler.busy(): compiler.cancel()
	if not request.get("committed", false): Assets.retire_import(get_tree(), request.directory, request.operation_id, request.document_id, pid, request.get("retiring_pids", []))
	if request.get("new_world", false) and not request.get("committed", false):
		var staged: Variant = request.get("staged_world")
		if is_instance_valid(staged) and not staged.is_inside_tree(): staged.free()
	var outcome := {"success":state == "committed", "status":state, "error":error, "operation_id":request.operation_id, "target_document_id":request.document_id, "directory":request.directory}
	outcome.merge(values, true)
	_finishing = false
	completed.emit(outcome)

func _rejected(error: String) -> Dictionary:
	return {"accepted":false, "error":error}

func _exit_tree() -> void:
	if not _active.is_empty() and _active.state != "committing": _finish("cancelled", "The import controller closed")
