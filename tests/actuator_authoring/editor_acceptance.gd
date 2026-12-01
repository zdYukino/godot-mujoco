@tool
extends RefCounted
const F = preload("res://fixtures.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const SceneBuilder = preload("res://addons/godot_mujoco/model/scene_builder.gd")
const Fields = preload("res://addons/godot_mujoco/model/actuator_fields.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
var plugin: EditorPlugin
var checks: Array[Dictionary] = []
var observations: Array[Dictionary] = []

class LateResultRelay extends RefCounted:
	var model: WeakRef
	var control: WeakRef
	var collection: WeakRef
	var canonical: WeakRef
	var payload: Dictionary
	var done := false
	var result := {}
	func first_hop() -> void:
		call_deferred("second_hop")
	func second_hop() -> void:
		var host: Variant = model.get_ref()
		var view: Variant = control.get_ref()
		var old: Variant = collection.get_ref()
		var replacement: Variant = canonical.get_ref()
		result = {"view_alive":is_instance_valid(view), "view_queued":is_instance_valid(view) and view.is_queued_for_deletion(), "old_script_gone":is_instance_valid(old) and old.get_script() == null}
		if not is_instance_valid(host) or not is_instance_valid(view) or not is_instance_valid(replacement): done = true; return
		var listeners: int = host.author_command_finished.get_connections().filter(func(item): return item.callable.get_object() == view).size()
		var before := {"pending":view.get("_pending_was_add"), "bound_id":view.get("_bound_id"), "status":view.status.text}
		var selected: String = replacement.selected_id
		host.author_command_finished.emit(payload)
		result.merge({"listeners":listeners, "view_unchanged":before == {"pending":view.get("_pending_was_add"), "bound_id":view.get("_bound_id"), "status":view.status.text}, "selection_unchanged":replacement.selected_id == selected})
		done = true

func check(ok: bool, label: String) -> void:
	checks.append({"name":label, "passed":ok})
	if not ok: print("FAIL ", label)

func wait_for(condition: Callable, label: String, seconds := 30.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < deadline:
		if condition.call(): return true
		await plugin.get_tree().process_frame
	check(false, label)
	return false

func ready(model: Node) -> bool:
	return is_instance_valid(model) and model.author_scene and model.author_scene.editor_ready() and not model.author_command_pending

func settle(model: Node) -> bool:
	return await wait_for(func(): return ready(model), "current editor qualification settles: " + str(model.name))

func settle_scene(edited: Node) -> bool:
	var models: Array = plugin.all_nodes(edited).filter(func(node): return node is Model)
	var ok: bool = await wait_for(func(): return models.all(func(node): return plugin.author_model_ready(node, true)), "every model reaches the current explicit file-qualified run gate")
	if not ok:
		var states := []
		var details := []
		for model in models:
			var manager: Variant = model.author_scene
			states.append({"name":str(model.name), "shared_ready":plugin.author_model_ready(model), "editor_ready":manager.editor_ready(), "state":manager.verification_state, "status":manager.compiled_status, "error":model.last_error, "validation_error":model.design.validation_error, "pending":model.author_command_pending, "projection_pending":model.actuator_projection_pending, "revision":model.design.revision, "validated_revision":model.design.validated_revision, "context_match":model.design.validated_context == model.compilation_signature(), "source_match":model.design.matches_author_snapshot(manager.last_valid), "transforms":var_to_str(manager.pending_transforms), "geometry":manager.geometry_queue.size(), "compiler_busy":manager.compiler.busy(), "compiler_serial":manager.compiler.serial})
			details.append({"name":str(model.name), "scheduled_match":model.design.matches_author_snapshot(manager._scheduled_source), "due_ms":manager.due_ms, "now_ms":Time.get_ticks_msec(), "verification_active":manager._verification_active, "recheck_pending":manager._recheck_pending, "dependency_generation":manager._dependency_generation, "request_dependency_generation":manager._request_dependency_generation, "files_due_ms":manager._files_due_ms, "file_observation":manager._file_observation, "current_files":Artifact.observe_files(manager._file_observation.keys()), "stamp":model.design.editor_artifact_stamp, "current_payload_digest":Artifact.payload_digest(Artifact.payload(model.design)), "active_worker":manager.compiler.active.duplicate(true), "geometry":var_to_str(manager.geometry_queue)})
		print("ACTUATOR_READINESS_STATE ", JSON.stringify({"models":states, "sync_pending":plugin.author_sync_pending, "modal":plugin.modal_pending}))
		var path := ProjectSettings.globalize_path("res://").trim_suffix("/").get_base_dir().path_join("readiness-%d-%d.json" % [OS.get_process_id(), Time.get_ticks_msec()])
		var stream := FileAccess.open(path, FileAccess.WRITE); stream.store_string(JSON.stringify({"models":states, "details":details}, "\t")); stream.close()
		print("ACTUATOR_READINESS_DETAILS ", path)
	return ok

func command(model: Node, value: Dictionary, success := true, error_fragment := "") -> Dictionary:
	var before: Dictionary = model.design.author_snapshot()
	check(ready(model), "candidate starts from a qualified accepted source")
	var responses: Array[Dictionary] = []
	var observe := func(result: Dictionary): responses.append(result)
	model.author_command_finished.connect(observe)
	var result: Dictionary = model.apply_author_command(value)
	if result.get("status", "") == "pending":
		check(model.author_command_pending and model.design.author_snapshot() == before, "pending candidate retains accepted source: " + str(value.op))
		check(not plugin.author_model_ready(model), "pending candidate blocks the shared F5/export/live gate")
		await wait_for(func(): return not responses.is_empty(), "candidate returns a bounded terminal response")
		if not responses.is_empty(): result = responses[0]
	if model.author_command_finished.is_connected(observe): model.author_command_finished.disconnect(observe)
	observations.append({"command":value, "success":result.get("success", result.get("error", "").is_empty()), "error":result.get("error", ""), "status":result.get("status", ""), "source_unchanged":model.design.author_snapshot() == before, "ready_after":ready(model)})
	check(result.get("error", "").is_empty() == success and result.get("success", success) == success, "candidate terminal outcome: " + str(value))
	if not success:
		check(str(result.get("error", "")).to_lower().contains(error_fragment.to_lower()), "targeted refusal: " + error_fragment)
		check(model.design.author_snapshot() == before and not model.author_command_pending and ready(model), "failed candidate preserves last accepted source and readiness")
		await settle(model)
		check(model.design.author_snapshot() == before, "failed candidate stays source-identical after settlement")
	else: await settle(model)
	return result

func collections(model: Node) -> Array:
	return plugin.all_nodes(model).filter(func(node): return node is Collection)

func normalize_models(models: Array) -> bool:
	for model in models: model.ensure_actuators()
	return models.all(func(model): return collections(model).size() == 1 and model.actuator_projection_pending == 0 and model.ensure_actuators().get_parent() == model)

func physical(model: Node) -> Array:
	return model.design.cached_entities.filter(func(item): return item.kind in ["body", "joint", "geom"]).duplicate(true)

func detail(model: Node, label: String) -> Dictionary:
	var collection: Node = model.ensure_actuators()
	collection.select_actuator(F.actuator(model.design, label).id)
	return collection.selected_detail()

func near(a: Variant, b: float) -> bool:
	return a != null and is_finite(float(a)) and abs(float(a) - b) <= 1e-12 + 1e-10 * max(abs(float(a)), abs(b))

func defaults_and_atomicity(model: Node) -> void:
	var original_physical := physical(model)
	var position := detail(model, "position_h")
	var velocity := detail(model, "velocity_h")
	var motor := detail(model, "motor_h")
	var joint: Node = model.author_scene.nodes[F.entity(model.design, "hinge").id]
	check(position.type == "position" and near(position.fields.kp.value, 1.0) and near(position.fields.kv.value, 0.0), "native position shortcut defaults are kp=1 and kv=0")
	check(velocity.type == "velocity" and near(velocity.fields.kv.value, 1.0), "native velocity shortcut defaults to kv=1")
	check(near(joint.get("mjcf/actuators/position_h/kp"), 1.0) and near(joint.get("mjcf/actuators/position_h/kv"), 0.0) and near(joint.get("mjcf/actuators/velocity_h/kv"), 1.0), "legacy getters retain actual native position and velocity defaults")
	check(not motor.fields.has("kp") and not motor.fields.has("kv"), "motor detail has no fabricated servo gains")
	check(position.effective.target_joint_type == "hinge" and detail(model, "position_s").effective.target_joint_type == "slide", "accepted effective metadata identifies the native scalar target")
	var inherited := detail(model, "inherited")
	var inherited_id: String = inherited.id
	var inherited_kv: float = float(inherited.fields.kv.value)
	check(not inherited.fields.kp.local and near(inherited.fields.kp.value, 12.0) and not inherited.fields.kv.local and inherited_kv > 0.0, "class gains and reflected-inertia damping are native effective values")
	check(near(joint.get("mjcf/actuators/inherited/kp"), 12.0) and near(joint.get("mjcf/actuators/inherited/kv"), inherited_kv), "legacy getters share qualified inherited gains and native damping")
	check(not inherited.fields.ctrllimited.local and inherited.effective.ctrl_limited and inherited.effective.force_limited and inherited.effective.ctrl_range == [-2.0, 2.0] and inherited.effective.force_range == [-9.0, 9.0], "inherited auto limits retain source absence and native resolved values")
	var defaults: Dictionary = Xml.section(model.design.tree, "default").duplicate(true)
	await command(model, {"op":"update_actuator", "id":inherited_id, "values":{"kv":.4}})
	check(near(detail(model, "inherited").fields.kv.value, .4) and Xml.section(model.design.tree, "default") == defaults, "local kv overrides inherited dampratio without rewriting shared defaults")
	check(near(joint.get("mjcf/actuators/inherited/kv"), .4), "legacy getter observes a local damping override")
	await command(model, {"op":"update_actuator", "id":inherited_id, "values":{"kv":null}})
	check(near(detail(model, "inherited").fields.kv.value, inherited_kv) and not model.design.actuator(inherited_id).attrs.has("kv"), "removing kv resolves inherited native damping again")
	check(near(joint.get("mjcf/actuators/inherited/kv"), inherited_kv), "legacy getter resolves damping again after local override removal")
	await command(model, {"op":"update_actuator", "id":inherited_id, "values":{"gear":-4.0}})
	check(detail(model, "inherited").effective.gear == [-4.0,3.0,4.0,5.0,6.0,7.0], "scalar edit preserves all six inherited gear components")
	await command(model, {"op":"update_actuator", "id":inherited_id, "values":{"gear":null}})
	check(not model.design.actuator(inherited_id).attrs.has("gear") and detail(model, "inherited").effective.gear == [-2.0,3.0,4.0,5.0,6.0,7.0], "removing gear restores the class vector without flattening it")
	for flag in ["false", "auto", null]:
		await command(model, {"op":"update_actuator", "id":inherited_id, "values":{"ctrllimited":flag}})
		var selected := detail(model, "inherited")
		check(selected.fields.ctrllimited.local == (flag != null) and selected.fields.ctrllimited.raw == flag and selected.effective.ctrl_limited == (flag != "false"), "limiter preserves inherited/false/auto state: " + str(flag))
	# The accepted class range is enabled and ascending. Native validation owns
	# its initial-control refusal; explicit true makes the reversed range invalid.
	await command(model, {"op":"update_actuator", "id":inherited_id, "initial_control":3.0}, false, "initial actuator control")
	await command(model, {"op":"update_actuator", "id":inherited_id, "values":{"ctrllimited":"true", "ctrlrange":[2.0, -2.0]}}, false, "increasing endpoints")
	await command(model, {"op":"update_actuator", "id":F.actuator(model.design, "windowed").id, "values":{"ctrlrange":[-.2, .2]}}, false, "inheritrange")
	await command(model, {"op":"update_actuator", "id":F.actuator(model.design, "position_h").id, "values":{"kp":-2.0}})
	await command(model, {"op":"update_actuator", "id":F.actuator(model.design, "velocity_h").id, "values":{"kv":-2.0}})
	check(near(detail(model, "position_h").fields.kp.value, -2.0) and near(detail(model, "velocity_h").fields.kv.value, -2.0), "shortcut validation does not borrow the stricter PD preset whitelist")
	var filtered := detail(model, "filtered")
	check(filtered.type == "position" and filtered.effective.dynamics_parameters.size() > 0 and filtered.source.attrs.timeconst == ".02", "filtered position retains its source family and hidden dynamics")
	check(physical(model) == original_physical, "actuator-only edits leave native body/joint/geom/mass inventory unchanged")
	var position_id: String = F.actuator(model.design, "position_h").id
	await command(model, {"op":"update_actuator", "id":position_id, "initial_control":.125})
	var history: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(EditorInterface.get_edited_scene_root()))
	var version: int = history.get_version()
	await command(model, {"op":"update_actuator", "id":position_id, "type":"velocity", "initial_control":null}, false, "initial control")
	check(model.design.actuator(position_id).tag == "position" and model.design.initial_controls[position_id] == .125 and history.get_version() == version, "null type conversion preserves previous family/control/history")

func effective_qualification(model: Node) -> void:
	await settle(model)
	var manager: Variant = model.author_scene
	var joint: Node = manager.nodes[F.entity(model.design, "hinge").id]
	var identity: String = F.actuator(model.design, "inherited").id
	var source: Dictionary = model.design.author_snapshot()
	var serial: int = manager.compiler.serial
	var candidate_serial: int = model._author_candidate_serial
	var original_state: String = manager.verification_state
	check(not Fields.native_index(model).is_empty(), "qualified accepted source exposes effective metadata")
	var native_before: Array = model.design.cached_entities.duplicate(true)
	var selected := detail(model, "inherited")
	selected.fields.ctrlrange.value[0] = -123.0
	selected.fields.forcerange.value[1] = 123.0
	selected.effective.gear[0] = 99.0
	var next_selected := detail(model, "inherited")
	check(model.design.cached_entities == native_before and model.design.author_snapshot() == source and next_selected.fields.ctrlrange.value == [-2.0, 2.0] and next_selected.fields.forcerange.value == [-9.0, 9.0] and next_selected.effective.gear[0] == -2.0, "public inherited range/detail mutation cannot alter cached native/source or a later reader")
	var index: Dictionary = Fields.native_index(model)
	index.inherited.ctrl_range[0] = -456.0
	index.inherited.force_range[1] = 456.0
	index.inherited.gain_parameters[0] = 999.0
	check(model.design.cached_entities == native_before and Fields.native_index(model).inherited.ctrl_range == [-2.0, 2.0] and Fields.native_index(model).inherited.gain_parameters[0] == 12.0, "public native index nested arrays have independent ownership")
	for state in ["unverified", "pending", "error"]:
		manager.verification_state = state
		var entry := Fields.detail(model, identity, model.design.entity_snapshot(), Fields.native_index(model))
		check(entry.effective.is_empty() and entry.fields.kp.value == null and entry.fields.kv.value == null, "same-author " + state + " metadata is not presented as effective")
		check(joint.get("mjcf/actuators/inherited/kp") == null and joint.get("mjcf/actuators/inherited/kv") == null, "legacy omitted gains stay pending under " + state)
		check(near(joint.get("mjcf/actuators/position_h/kp"), -2.0) and near(joint.get("mjcf/actuators/velocity_h/kv"), -2.0), "explicit legacy source gains remain readable under " + state)
	manager.verification_state = original_state
	check(joint.get("mjcf/actuators/missing/kp") == null and joint.get("mjcf/actuators/position_h/not_gain") == null and joint.get("mjcf/actuators/") == null, "unknown/stale legacy actuator paths return null without crashes")
	var record: Dictionary = Xml.find(model.design.tree, F.actuator(model.design, "position_h").id)
	var old_value: String = record.attrs.kp
	var revision: int = model.design.revision
	record.attrs.kp = "3.75"
	check(near(joint.get("mjcf/actuators/position_h/kp"), 3.75) and model.design.revision == revision, "legacy explicit getter observes same-revision alias writes")
	record.attrs.kp = old_value
	check(model.design.author_snapshot() == source and manager.compiler.serial == serial and model._author_candidate_serial == candidate_serial, "qualification/legacy reads do not mutate author or request compilation")
	# Exercise the real direct publication path, not only transient-state probes.
	manager.apply_compiled({"success":true, "author":source, "entities":model.design.cached_entities.duplicate(true), "geometry":model.design.cached_geometry.duplicate(true), "collision_geometry":model.design.collision_geometry.duplicate(true), "collision_stats":model.design.collision_stats.duplicate(true), "snapshot":model.design.compiled_snapshot.duplicate(true), "context":model.design.validated_context})
	check(Fields.native_index(model).is_empty() and joint.get("mjcf/actuators/inherited/kv") == null and near(joint.get("mjcf/actuators/position_h/kp"), -2.0), "direct unverified publication cannot authorize effective gains but retains explicit source values")
	manager.queue_compile(); await settle(model)
	check(not Fields.native_index(model).is_empty() and near(joint.get("mjcf/actuators/inherited/kp"), 12.0), "successful requalification restores native-backed legacy defaults")

func stale_candidates(model: Node) -> void:
	var identity: String = F.actuator(model.design, "position_s").id
	var before: Dictionary = model.design.author_snapshot()
	var replies: Array[Dictionary] = []
	var observe := func(value: Dictionary): replies.append(value)
	model.author_command_finished.connect(observe)
	var pending: Dictionary = model.apply_author_command({"op":"update_actuator", "id":identity, "values":{"kp":2.5}})
	check(pending.get("status") == "pending", "source validation candidate is asynchronous")
	var concurrent: Dictionary = model.apply_author_command({"op":"update_actuator", "id":identity, "values":{"kp":3.5}})
	check(not concurrent.get("error", "").is_empty() and model.design.author_snapshot() == before, "a second submission cannot replace an active candidate")
	# Same serialized revision, different actual content must retire the candidate.
	Xml.find(model.design.tree, identity).attrs.group = "1"
	var changed: Dictionary = model.design.author_snapshot()
	await wait_for(func(): return not replies.is_empty(), "stale candidate returns a bounded rejection")
	model.author_command_finished.disconnect(observe)
	check(not replies.is_empty() and not replies[0].get("success", true) and model.design.author_snapshot() == changed and not model.design.actuator(identity).attrs.has("kp"), "before-content guard rejects an alias-stale candidate without overwriting newer source")
	model.author_scene.queue_compile()
	await settle(model)
	# Saved initial controls are full author identity, independent of tree epoch.
	before = model.design.author_snapshot(); replies.clear()
	var epoch: int = model.design.entity_snapshot().epoch
	model.author_command_finished.connect(observe)
	pending = model.apply_author_command({"op":"update_actuator", "id":identity, "values":{"kp":2.6}})
	check(pending.get("status") == "pending", "initial-control identity probe starts a native candidate")
	model.design.initial_controls[identity] = .125
	changed = model.design.author_snapshot()
	await wait_for(func(): return not replies.is_empty(), "initial-control-stale candidate returns a bounded rejection")
	model.author_command_finished.disconnect(observe)
	check(not replies.is_empty() and not replies[0].get("success", true) and model.design.entity_snapshot().epoch == epoch and model.design.author_snapshot() == changed, "initial-control alias invalidates candidate identity even with unchanged tree epoch")
	model.author_scene.queue_compile()
	await settle(model)
	# Simulate the exact Undo-owner lifetime boundary without disabling the
	# isolated plugin that owns this test coroutine and its observation hook.
	before = model.design.author_snapshot(); replies.clear()
	var edited := EditorInterface.get_edited_scene_root()
	var history: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(edited))
	var version: int = history.get_version()
	model.author_command_finished.connect(observe)
	pending = model.apply_author_command({"op":"update_actuator", "id":identity, "values":{"kp":2.75}})
	check(pending.get("status") == "pending", "Undo-owner lifetime probe starts a native candidate")
	var base := EditorInterface.get_base_control()
	var previous: Variant = base.get_meta("mujoco_author_plugin")
	base.remove_meta("mujoco_author_plugin")
	await wait_for(func(): return not replies.is_empty(), "retired Undo owner returns a bounded rejection")
	base.set_meta("mujoco_author_plugin", previous)
	model.author_command_finished.disconnect(observe)
	check(not replies.is_empty() and str(replies[0].get("error", "")).contains("Undo owner") and model.design.author_snapshot() == before and history.get_version() == version and ready(model), "retired Undo owner cannot commit source or create history")
	print("ACTUATOR_BOUNDARY_RESULT ", JSON.stringify({"checks":checks.size(), "failed":checks.filter(func(item): return not item.passed).size(), "undo_owner_response":replies[0] if not replies.is_empty() else {}}))

func native_collection_history(model: Node, edited: Node) -> void:
	await settle_scene(edited)
	check(plugin.author_model_ready(model) and not plugin.author_sync_pending and not plugin.modal_pending and not EditorInterface.is_playing_scene(), "retirement begins with stable readiness and no modal or running scene")
	var before: Dictionary = model.design.author_snapshot()
	var undo := plugin.get_undo_redo()
	var history: UndoRedo = undo.get_history_undo_redo(undo.get_object_history_id(edited))
	var collection: Variant = model.ensure_actuators()
	var duplicate: Variant = collection.duplicate()
	undo.create_action("Native Actuators duplicate", UndoRedo.MERGE_DISABLE, model)
	undo.add_do_method(model, "add_child", duplicate, true)
	undo.add_undo_method(model, "remove_child", duplicate)
	undo.add_do_reference(duplicate)
	undo.commit_action()
	EditorInterface.get_selection().clear(); EditorInterface.get_selection().add_node(duplicate)
	EditorInterface.inspect_object(duplicate)
	model.ensure_actuators()
	check(model.actuator_projection_pending > 0 and not plugin.author_model_ready(model), "deferred projection retirement blocks run readiness")
	check(not plugin._build(), "actual F5 build rejects pending projection retirement")
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native duplicate is normalized before Undo")
	await wait_for(func(): return plugin.author_model_ready(model), "shared readiness recovers after retirement without a second explicit barrier", 10.0)
	check(plugin.author_model_ready(model) and not plugin.author_sync_pending, "normal processing automatically restores the shared readiness gate")
	check(not plugin.modal_pending and not EditorInterface.is_playing_scene(), "retirement recovery neither consents to a dependency dialog nor starts a run")
	print("ACTUATOR_NATIVE_HISTORY ", JSON.stringify({"phase":"duplicate_before_undo", "collections":collections(model).size(), "duplicate_valid":is_instance_valid(duplicate), "duplicate_parent":str(duplicate.get_parent()) if is_instance_valid(duplicate) else "freed"}))
	check(EditorInterface.get_inspector().get_edited_object() == model.ensure_actuators(), "retiring the selected projection transfers Inspector to the canonical collection")
	history.undo()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native duplicate Undo keeps exactly one collection")
	history.redo()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native duplicate Redo keeps exactly one collection")
	check(model.design.author_snapshot() == before, "native collection duplicate Undo/Redo cannot change actuator records")
	# Native editor history may restore ownership after the projection has been
	# retired. The explicit save barrier must sanitize it again before packing.
	if is_instance_valid(duplicate):
		undo.create_action("Native retired projection owner", UndoRedo.MERGE_DISABLE, model)
		undo.add_do_property(duplicate, "owner", edited)
		undo.add_undo_property(duplicate, "owner", null)
		undo.commit_action()
		plugin._apply_changes()
		check(duplicate.owner == null and duplicate not in model.get_children() and duplicate in model.get_children(true) and not duplicate.visible, "save synchronization sanitizes native restored ownership on retired projections")
	collection = model.ensure_actuators()
	undo.create_action("Native Actuators delete", UndoRedo.MERGE_DISABLE, model)
	undo.add_do_method(model, "remove_child", collection)
	undo.add_undo_method(model, "add_child", collection, true)
	undo.add_undo_property(collection, "owner", edited)
	undo.add_undo_reference(collection)
	undo.commit_action()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native delete recreates one collection before Undo")
	history.undo()
	model.ensure_actuators()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native delete Undo keeps exactly one collection")
	history.redo()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native delete Redo keeps exactly one collection")
	check(model.design.author_snapshot() == before, "native collection delete Undo/Redo cannot change actuator records")
	await settle_scene(edited)
	check((await SceneBuilder.prepare_tree(edited)).is_empty(), "ordinary builder preparation settles projection retirement")
	var packed := PackedScene.new(); packed.pack(edited)
	check(ResourceSaver.save(packed, "res://NativeCollectionHistory.tscn") == OK, "save after native collection history succeeds")
	var text := FileAccess.get_file_as_string("res://NativeCollectionHistory.tscn")
	check(not text.contains("_MjActuatorHistory_") and not text.contains("_mj_actuators_retired"), "retired native-history placeholders are never serialized")
	var reopened: Node = ResourceLoader.load("res://NativeCollectionHistory.tscn", "", ResourceLoader.CACHE_MODE_IGNORE).instantiate()
	check(collections(reopened.get_node("Model")).size() == 1 and reopened.get_node("Model").design.author_snapshot() == before, "save/reopen after native history preserves one source collection")
	reopened.free()
	history.clear_history()
	for frame in 4: await plugin.get_tree().process_frame
	check(model.actuator_projection_pending == 0 and collections(model).size() == 1 and model.design.author_snapshot() == before, "clearing native history safely releases retired nodes without source changes")
	print("ACTUATOR_NATIVE_HISTORY ", JSON.stringify({"phase":"duplicate_delete_save_history_clear", "checks":checks.size(), "failed":checks.filter(func(item): return not item.passed).size()}))
	# Reparent history uses the same native remove/add operations and inverse.
	collection = model.ensure_actuators()
	var destination: Node = model.get_node("hinged")
	undo.create_action("Native Actuators reparent", UndoRedo.MERGE_DISABLE, model)
	undo.add_do_method(model, "remove_child", collection)
	undo.add_do_method(destination, "add_child", collection)
	undo.add_undo_method(destination, "remove_child", collection)
	undo.add_undo_method(model, "add_child", collection)
	undo.add_do_reference(collection)
	undo.commit_action()
	await wait_for(func(): return model.ensure_actuators().get_parent() == model and collections(model).size() == 1 and model.actuator_projection_pending == 0, "native reparent normalizes before Undo")
	print("ACTUATOR_NATIVE_HISTORY ", JSON.stringify({"phase":"reparent_before_undo", "original_parent":str(collection.get_parent()) if is_instance_valid(collection) else "freed"}))
	history.undo()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native reparent Undo preserves one collection")
	history.redo()
	await wait_for(func(): return collections(model).size() == 1 and model.actuator_projection_pending == 0, "native reparent Redo preserves one collection")
	plugin._apply_changes(); await settle_scene(edited)
	check(model.ensure_actuators().get_parent() == model and model.design.author_snapshot() == before, "native reparent Undo/Redo cannot alter actuator source or ownership")
	var other := Model.new(); other.name = "HistoryForeign"
	other.design = F.design(F.ZERO_XML); edited.add_child(other); other.owner = edited
	await settle_scene(edited)
	var foreign_before: Dictionary = other.design.author_snapshot()
	var container := Node3D.new(); container.name = "ManualContainer"
	model.get_node("hinged").add_child(container); container.owner = edited
	for destination_node in [container, other.get_node("empty_body")]:
		collection = model.ensure_actuators()
		undo.create_action("Native Actuators nested/foreign reparent", UndoRedo.MERGE_DISABLE, model)
		undo.add_do_method(model, "remove_child", collection)
		undo.add_do_method(destination_node, "add_child", collection)
		undo.add_undo_method(destination_node, "remove_child", collection)
		undo.add_undo_method(model, "add_child", collection)
		undo.add_do_reference(collection); undo.commit_action()
		await wait_for(func(): return normalize_models([model, other]), "nested/foreign native reparent normalizes")
		history.undo()
		await wait_for(func(): return normalize_models([model, other]), "nested/foreign reparent Undo normalizes")
		history.redo()
		await wait_for(func(): return normalize_models([model, other]), "nested/foreign reparent Redo normalizes")
		check(model.design.author_snapshot() == before and other.design.author_snapshot() == foreign_before, "nested/foreign reparent history preserves both source designs")
	plugin._apply_changes(); await settle_scene(edited)
	var prepared: String = await SceneBuilder.prepare_tree(edited)
	if not prepared.is_empty(): print("ACTUATOR_PREPARE_ERROR ", prepared)
	check(prepared.is_empty(), "builder prepares repeated native history cycles")
	packed = PackedScene.new(); packed.pack(edited)
	check(ResourceSaver.save(packed, "res://NativeCollectionCycles.tscn") == OK and not FileAccess.get_file_as_string("res://NativeCollectionCycles.tscn").contains("_MjActuatorHistory_"), "repeated nested/foreign cycles never serialize retired placeholders")
	history.clear_history()
	for frame in 4: await plugin.get_tree().process_frame
	check(normalize_models([model, other]) and model.design.author_snapshot() == before and other.design.author_snapshot() == foreign_before, "branch discard/history clear preserves both canonical collections and sources")

func native_candidate_race(model: Node, edited: Node, mode: String) -> Dictionary:
	await settle_scene(edited)
	var identity: String = F.entity(model.design, "hinged").id
	var source_before: Dictionary = model.design.author_snapshot()
	var actor: Variant = model.author_scene.nodes[identity]
	var original_pose: Transform3D = actor.transform
	var original_parent: Node = actor.get_parent()
	var target: Node = model.get_node("slider")
	var expected_pose := original_pose; expected_pose.origin.x += .2
	var responses: Array[Dictionary] = []
	var observe := func(value: Dictionary): responses.append(value)
	model.author_command_finished.connect(observe)
	var candidate: Dictionary = model.apply_author_command({"op":"update_actuator", "id":F.actuator(model.design, "position_h").id, "values":{"kp":9.0}})
	check(candidate.get("status") == "pending", "native " + mode + " race starts an actuator candidate")
	var undo := plugin.get_undo_redo()
	var history: UndoRedo = undo.get_history_undo_redo(undo.get_object_history_id(edited))
	undo.create_action("Native body intent during candidate " + mode, UndoRedo.MERGE_DISABLE, model)
	match mode:
		"rename":
			undo.add_do_property(actor, "name", "race_hinged")
			undo.add_undo_property(actor, "name", "hinged")
		"reparent":
			undo.add_do_method(actor, "reparent", target, true)
			undo.add_undo_method(actor, "reparent", original_parent, true)
		"pose":
			undo.add_do_property(actor, "transform", expected_pose)
			undo.add_undo_property(actor, "transform", original_pose)
	undo.commit_action()
	var immediate := {"name":str(actor.name), "parent":str(actor.get_parent().name), "pose":var_to_str(actor.transform), "source_name":model.design.entity(identity).name, "source_revision":model.design.revision, "candidate_pending":model.author_command_pending, "history_version":history.get_version()}
	await wait_for(func(): return not responses.is_empty(), "native " + mode + " race returns a bounded candidate result")
	model.author_command_finished.disconnect(observe)
	await settle_scene(edited)
	var until := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < until: await plugin.get_tree().process_frame
	var current: Variant = model.author_scene.nodes.get(identity)
	var source: Dictionary = model.design.entity(identity)
	var survives := is_instance_valid(current)
	match mode:
		"rename": survives = survives and str(current.name) == "race_hinged" and source.name == "race_hinged"
		"reparent": survives = survives and current.get_parent() == target and source.parent_id == target.entity_id
		"pose": survives = survives and current.transform.is_equal_approx(expected_pose) and source.transform.is_equal_approx(expected_pose)
	check(survives, "native " + mode + " intent survives actuator candidate completion and reaches source")
	var result := {"mode":mode, "before_author":source_before, "immediate":immediate, "candidate":responses[0] if not responses.is_empty() else {}, "after_author":model.design.author_snapshot(), "after_native":{"valid":is_instance_valid(current), "name":str(current.name) if is_instance_valid(current) else "freed", "parent":str(current.get_parent().name) if is_instance_valid(current) and current.get_parent() else "", "pose":var_to_str(current.transform) if is_instance_valid(current) else ""}, "history_version":history.get_version(), "source_synced":survives, "sync_pending":plugin.author_sync_pending, "model_error":model.last_error}
	return result

func inspector_retirement(model: Node, edited: Node) -> void:
	await settle_scene(edited)
	var collection: Variant = model.ensure_actuators()
	EditorInterface.get_selection().clear(); EditorInterface.inspect_object(edited)
	# Use the production Control in a component-owned fixture. Native Inspector
	# is free to destroy its old custom Control immediately on replacement; this
	# separate ownership lets us measure its own queued-deletion path as well.
	var component := Control.new(); component.name = "ActuatorInspectorFixture"
	plugin.get_tree().root.add_child(component)
	var form: Variant = preload("res://addons/mujoco_editor/actuators_inspector.gd").new()
	form.plugin = plugin; form.bind(collection); component.add_child(form)
	check(form.is_inside_tree(), "retirement component owns the real production Inspector Control")
	form.add_button.pressed.emit()
	form.get("_new_name").text = "retirement_add"
	form.get("_new_initial").text = "0"
	form.get("_create").pressed.emit()
	check(model.author_command_pending and form.get("_pending_was_add"), "real Inspector Add starts pending model validation")
	var relay := LateResultRelay.new()
	relay.model = weakref(model); relay.control = weakref(form); relay.collection = weakref(collection)
	relay.payload = model._author_candidate.transaction.duplicate(true)
	relay.payload.merge({"success":true, "pending":false, "status":"committed", "request":model._author_candidate.token}, true)
	collection.projection_retiring.connect(func(replacement: Node3D): relay.canonical = weakref(replacement))
	collection.script_changed.connect(func():
		if collection.get_script() == null and not relay.done:
			# Native script_changed occurs after script removal, inside the helper
			# frame, before queue_free. Deliver the saved real transaction payload
			# through the actual model signal without changing command/source state.
			relay.second_hop())
	collection.reparent(model.get_node("hinged"), false)
	model.ensure_actuators()
	await wait_for(func(): return relay.done, "late result is delivered in the retirement window")
	check(relay.result.get("view_alive", false) and relay.result.get("view_queued", false) and relay.result.get("old_script_gone", false), "late signal lands after script removal while old Control is queued for deletion")
	check(relay.result.get("listeners", -1) == 0 and relay.result.get("view_unchanged", false) and relay.result.get("selection_unchanged", false), "retired Inspector synchronously detaches and cannot consume a late model result")
	await wait_for(func(): return not model.author_command_pending, "the valid real Add command reaches its own terminal result")
	await settle_scene(edited)
	check(not F.actuator(model.design, "retirement_add").is_empty() and collections(model).size() == 1 and model.ensure_actuators().get_parent() == model, "presentation retirement preserves the valid pending Add and canonical source collection")
	print("ACTUATOR_RETIREMENT_RESULT ", JSON.stringify(relay.result))
	component.queue_free()

func lifecycle(model: Node, edited: Node) -> void:
	var before: Dictionary = model.design.author_snapshot()
	var collection: Node3D = model.ensure_actuators()
	check(collections(model).size() == 1 and collection.get_parent() == model and collection.get_child_count() == 0 and model.author_scene.nodes.size() == 9, "exactly one collection and no per-record author nodes")
	for repeat in 5: model.author_scene.refresh_nodes(); model.ensure_actuators()
	check(collections(model).size() == 1 and model.ensure_actuators() == collection, "repeated refresh preserves the same collection")
	collection.position = Vector3(3, 4, 5)
	await plugin.get_tree().process_frame
	check(collection.transform.is_equal_approx(Transform3D.IDENTITY), "derived collection rejects a native transform")
	var duplicate: Node = collection.duplicate()
	model.add_child(duplicate)
	model.ensure_actuators()
	await plugin.get_tree().process_frame
	check(collections(model).size() == 1 and model.design.author_snapshot() == before, "duplicating a collection cannot copy source records")
	collection.reparent(model.get_node("hinged"), false)
	await wait_for(func(): return normalize_models([model]), "collection reparent is normalized")
	check(model.design.author_snapshot() == before, "collection reparent cannot rebind actuator source")
	collection = model.ensure_actuators()
	model.remove_child(collection); collection.queue_free()
	plugin._apply_changes()
	await wait_for(func(): return collections(model).size() == 1, "native presentation delete recreates one collection")
	check(model.design.author_snapshot() == before, "deleting collection presentation never deletes actuator records")
	var zero := Model.new(); zero.name = "Zero"; zero.design = F.design(F.ZERO_XML)
	edited.add_child(zero); zero.owner = edited
	await settle(zero)
	check(collections(zero).size() == 1 and zero.design.actuators().is_empty() and zero.ensure_actuators().selected_detail().is_empty(), "zero-record model still owns exactly one usable collection")
	var copy: Node = model.duplicate(); copy.name = "IndependentCopy"
	edited.add_child(copy); copy.owner = edited
	await wait_for(func(): return copy.design != model.design and copy.design_instance_id != model.design_instance_id, "model duplication forks source and instance identity")
	await settle(copy)
	check(collections(copy).size() == 1 and copy.ensure_actuators().collection_model() == copy and copy.design.actuators() == model.design.actuators(), "duplicate/fork rebinds exactly one collection to its own model")
	var original: Dictionary = model.design.author_snapshot()
	await command(copy, {"op":"update_actuator", "id":F.actuator(copy.design, "motor_s").id, "name":"copy_motor"})
	check(model.design.author_snapshot() == original and not F.actuator(copy.design, "copy_motor").is_empty(), "duplicate's source edits remain independent")
	await settle_scene(edited)

func history_and_browsing(model: Node, edited: Node) -> void:
	var collection: Node = model.ensure_actuators()
	var history: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(edited))
	var before: Dictionary = model.design.author_snapshot()
	var identity: String = F.actuator(model.design, "position_s").id
	var count: int = history.get_history_count()
	await command(model, {"op":"update_actuator", "id":identity, "name":"one_gesture", "initial_control":.1, "values":{"kp":5.0}})
	var after: Dictionary = model.design.author_snapshot()
	check(history.get_history_count() == count + 1, "one completed source gesture creates exactly one Undo action")
	history.undo(); await settle(model)
	check(model.design.author_snapshot() == before, "one Undo restores the complete pre-gesture source")
	history.redo(); await settle(model)
	check(model.design.author_snapshot() == after, "one Redo restores the complete final source")
	await settle_scene(edited)
	var serial: int = model.author_scene.compiler.serial
	var candidate_serial: int = model._author_candidate_serial
	var version: int = history.get_version()
	collection.select_actuator(F.actuator(model.design, "motor_h").id)
	EditorInterface.get_selection().clear(); EditorInterface.get_selection().add_node(collection)
	EditorInterface.inspect_object(collection)
	await wait_for(func(): return not EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false).is_empty(), "aggregate Inspector appears")
	var forms: Array[Node] = EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false)
	check(forms.size() == 1, "Inspector owns one selected-item detail form")
	if not forms.is_empty():
		var form: Node = forms[0]
		var field_id: int = form.fields.name.get_instance_id()
		# A source-family change legitimately changes the gain widget schema;
		# same-family selections and value refreshes must retain their controls.
		for record in model.design.actuators().filter(func(item): return item.tag == "motor"):
			collection.select_actuator(record.id)
			collection.selected_detail()
			collection.refresh_collection()
		form.search_box.text = "motor"; form.search_box.text_changed.emit("motor")
		form.search_box.text = ""; form.search_box.text_changed.emit("")
		form.advanced_toggle.button_pressed = true
		form.advanced_toggle.toggled.emit(true)
		form.advanced_toggle.button_pressed = false
		form.advanced_toggle.toggled.emit(false)
		var idle_until := Time.get_ticks_msec() + 1250
		while Time.get_ticks_msec() < idle_until: await plugin.get_tree().process_frame
		check(form.fields.name.get_instance_id() == field_id and EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false).size() == 1, "selection and fold refresh preserve stable controls and one form")
	check(model.design.author_snapshot() == after and history.get_version() == version and model.author_scene.compiler.serial == serial and model._author_candidate_serial == candidate_serial, "browse/search/select/fold/read produce zero source, history or compile requests")
	var dependent: String = F.actuator(model.design, "motor_h").id
	var deletion: Dictionary = model.apply_author_command({"op":"delete_actuator", "id":dependent})
	check(deletion.get("confirmation_required", false) and plugin.modal_pending and not plugin.author_model_ready(model) and model.design.author_snapshot() == after, "typed dependent delete is modal and keeps last accepted source")
	for child in plugin.get_children():
		if child is ConfirmationDialog and child.title == "确认关联对象修改": child.canceled.emit()
	await wait_for(func(): return not plugin.modal_pending, "dependency cancellation clears modal barrier")
	check(model.design.author_snapshot() == after and history.get_version() == version and plugin.author_model_ready(model), "cancelled dependent delete leaves source/history/readiness intact")
	await settle_scene(edited)
	check(plugin._build(), "valid current source retains ordinary F5 readiness")

func run(editor: EditorPlugin) -> void:
	plugin = editor
	var root := Node3D.new(); root.name = "ActuatorEditorAcceptance"
	var model := Model.new(); model.name = "Model"; model.design = F.design()
	root.add_child(model); model.owner = root
	var packed := PackedScene.new(); packed.pack(root)
	var path := "res://ActuatorEditor_%d.tscn" % OS.get_process_id()
	check(ResourceSaver.save(packed, path) == OK, "prepare isolated editor acceptance scene")
	root.free()
	EditorInterface.open_scene_from_path(path)
	if not await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == path, "editor opens requested fixture"):
		finish(); return
	var edited := EditorInterface.get_edited_scene_root()
	model = edited.get_node("Model")
	if not await settle(model): finish(); return
	if "--actuator-lifecycle-only" in OS.get_cmdline_user_args():
		await native_collection_history(model, edited)
		finish(); return
	if "--actuator-retirement-only" in OS.get_cmdline_user_args():
		await inspector_retirement(model, edited)
		finish(); return
	await defaults_and_atomicity(model)
	await effective_qualification(model)
	await stale_candidates(model)
	await lifecycle(model, edited)
	await native_collection_history(model, edited)
	await inspector_retirement(model, edited)
	await history_and_browsing(model, edited)
	plugin._apply_changes()
	var saved := PackedScene.new()
	check(saved.pack(edited) == OK and ResourceSaver.save(saved, "res://ActuatorEditorSaved.tscn") == OK, "headless data save packs the qualified collection scene")
	finish()

func finish() -> void:
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_EDITOR_RESULT ", JSON.stringify({"checks":checks, "observations":observations, "failed":failed}))
	plugin.get_tree().quit(1 if failed else 0)
