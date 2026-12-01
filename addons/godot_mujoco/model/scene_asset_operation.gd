@tool
extends RefCounted
## One pending source/asset candidate. No unaccepted path reaches the live source.
signal finished(result: Dictionary)
const Service = preload("compile_service.gd")
const Artifact = preload("editor_artifact.gd")
const Xml = preload("author_xml.gd")
const Retirement = preload("scene_asset_retirement.gd")
var host: Node3D
var compiler: Node
var pending: Dictionary = {}
var serial := 0

func initialize(value: Node3D) -> void:
	host = value

func _plugin() -> Variant:
	var base := EditorInterface.get_base_control()
	return base.get_meta("mujoco_author_plugin") if base.has_meta("mujoco_author_plugin") else null

func _history(plugin: Variant) -> Dictionary:
	if not is_instance_valid(plugin): return {}
	var manager: Variant = plugin.get_undo_redo()
	var identity: int = manager.get_object_history_id(host)
	var history: Variant = manager.get_history_undo_redo(identity)
	return {"id":identity,"version":int(history.get_version()) if history else 0}

func begin(target: Node, command: Dictionary, files: Dictionary) -> Dictionary:
	if not Engine.is_editor_hint() or not is_instance_valid(host) or not host.is_inside_tree() or not host.get("canonical_authoring") or not host.world_design: return {"error":"Sky assets require an active canonical World"}
	if not is_instance_valid(target) or not target.has_method("scene_author_kind") or target.scene_author_kind() != "sky" or target.author_document_host() != host or command.get("op") != "scene_set_sky" or str(command.get("id", "")) != str(target.scene_id): return {"error":"Sky replacement requires the current owning Sky node"}
	var plugin: Variant = _plugin()
	if not is_instance_valid(plugin): return {"error":"Enable the MuJoCo editor before replacing sky assets"}
	if plugin.author_sync_pending or plugin.modal_pending or not plugin.native_edit_intents(host).is_empty(): return {"error":"Synchronize native document edits before replacing the sky source"}
	if not pending.is_empty(): cancel("A newer sky source superseded the pending candidate")
	host.notify_native_author_intent()
	if not is_instance_valid(compiler):
		compiler = Service.new(); compiler.name = "_MjSceneAssetCandidate"; compiler.worker_script = "res://addons/godot_mujoco/model/scene_asset_worker.gd"
		host.add_child(compiler,false,Node.INTERNAL_MODE_BACK); compiler.completed.connect(_completed)
		compiler.worker_retiring.connect(_worker_retiring)
	serial += 1
	var token := Xml.uuid().replace("-", "")
	var directory := "res://mujoco_assets/scene/" + token
	pending = {"token":token,"directory":directory,"source":weakref(host.world_design),"instance":str(host.design_instance_id),"before":host.world_design.author_snapshot(),"context":host.compilation_signature(),"history":_history(plugin),"plugin":weakref(plugin),"target":weakref(target),"target_script":weakref(target.get_script()),"target_id":str(target.get("scene_id")),"command":command.duplicate(true),"processes":[]}
	host.last_error = ""
	compiler.submit({"op":"scene_asset","generation":token,"revision":host.world_design.revision,"author":pending.before,"context":host.compilation_context(),"scene_command":command,"files":files,"asset_directory":directory,"editor_artifact_stamp":host.world_design.editor_artifact_stamp,"payload":Artifact.payload(host.world_design)})
	return {"error":"","pending":true,"request":token}

func _completed(result: Dictionary) -> void:
	if pending.is_empty() or result.get("generation") != pending.token: return
	var operation := pending; pending = {}
	var plugin: Variant = _plugin()
	var target: Variant = operation.target.get_ref()
	var error: String = str(result.get("error",""))
	if not is_instance_valid(host) or not host.is_inside_tree() or host.is_queued_for_deletion(): error = "Sky World closed before validation completed"
	elif operation.source.get_ref() != host.world_design or operation.instance != str(host.design_instance_id) or operation.context != host.compilation_signature() or not host.world_design.matches_author_snapshot(operation.before): error = "Sky source or World context changed before validation completed"
	elif not is_instance_valid(target) or not target.is_inside_tree() or target.is_queued_for_deletion() or target.get_script() != operation.target_script.get_ref() or not target.has_method("author_document_host") or target.author_document_host() != host or str(target.scene_id) != operation.target_id: error = "Sky target changed before validation completed"
	elif operation.plugin.get_ref() != plugin or _history(plugin) != operation.history: error = "Editor or Undo history changed before sky validation completed"
	elif plugin.author_sync_pending or plugin.modal_pending or not plugin.native_edit_intents(host).is_empty(): error = "Native document edits superseded the sky source candidate"
	elif not result.get("success",false) or not result.get("scene_transaction") is Dictionary:
		if error.is_empty(): error = "Native sky source validation failed"
	elif result.get("author_digest") != Artifact.digest(result.scene_transaction.after) or result.get("context_digest") != Artifact.digest(host.compilation_context()): error = "Sky candidate publication identity mismatch"
	if error.is_empty():
		for path in result.get("scene_files",{}):
			if FileAccess.get_sha256(path) != result.scene_files[path]: error = "Copied sky bytes changed before commit"; break
	if not error.is_empty():
		_cleanup(operation.directory,operation.get("processes",[]))
		if is_instance_valid(host): host.last_error = error
		finished.emit({"success":false,"error":error}); return
	plugin.record_author_command(host,result.scene_command,result.scene_transaction)
	if host.author_scene: host.author_scene.stage_validated_candidate(result)
	finished.emit({"success":true,"error":"","transaction":result.scene_transaction})

func cancel(reason := "Sky source operation cancelled") -> void:
	if pending.is_empty(): return
	var operation := pending; pending = {}
	# cancel() retires the worker process before deleting only its owned directory.
	if is_instance_valid(compiler):
		if compiler.process_id > 0: operation.processes.append(compiler.process_id)
		compiler.cancel()
	_cleanup(operation.directory,operation.get("processes",[]))
	finished.emit({"success":false,"error":reason,"cancelled":true})

func _worker_retiring(identity: int, generation: String) -> void:
	if not pending.is_empty() and pending.token == generation and identity > 0: pending.processes.append(identity)

func _cleanup(directory: String, pids: Array) -> void:
	var tree: SceneTree = host.get_tree() if is_instance_valid(host) and host.is_inside_tree() else Engine.get_main_loop() as SceneTree
	Retirement.retire(tree,directory,pids)

func busy() -> bool:
	return not pending.is_empty()

func shutdown() -> void:
	cancel("Sky World closed")
	if is_instance_valid(compiler): compiler.queue_free()
	compiler = null
