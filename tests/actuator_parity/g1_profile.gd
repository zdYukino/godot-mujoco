extends RefCounted
## Adapted from the archived actual-G1 CPU probe. Run only in a staged project.
const Actuators = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var plugin: EditorPlugin
var report := {"timings":{}, "scenarios":{}, "full_acceptance":false}

func timed(label: String, callback: Callable, count := 1) -> void:
	var samples: Array = []
	for index in count:
		var start := Time.get_ticks_usec()
		callback.call()
		samples.append((Time.get_ticks_usec() - start) / 1000.0)
	samples.sort()
	var total := 0.0
	for value in samples: total += value
	report.timings[label] = {"n":count, "median_ms":samples[count / 2], "mean_ms":total / count, "min_ms":samples[0], "max_ms":samples[-1]}
	print("G1_PROFILE ", label, " ", JSON.stringify(report.timings[label]))

func one_pass_reconcile(model: Node) -> void:
	var stage: Dictionary = model.author_scope_snapshot()
	var seen := {}
	for node in plugin.all_nodes(model):
		if not node.has_method("author_kind") or node.author_model() != model: continue
		assert(not seen.has(node.entity_id))
		seen[node.entity_id] = true
		var item: Dictionary = stage.by_id.get(node.entity_id, {})
		if item.is_empty(): continue
		assert(str(node.name) == model.author_scene.last_names.get(node.entity_id, str(node.name)))
		var parent_id: String = node.get_parent().entity_id if node.get_parent().has_method("author_kind") else ""
		assert(parent_id == item.parent_id)
	for item in stage.entities: assert(seen.has(item.id))

func frames(label: String, seconds: float) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000)
	var previous := Time.get_ticks_usec()
	var samples: Array = []
	while Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
		var current := Time.get_ticks_usec()
		samples.append((current - previous) / 1000.0)
		previous = current
	samples.sort()
	report.scenarios[label] = {"frames":samples.size(), "median_ms":samples[samples.size() / 2], "p95_ms":samples[mini(samples.size() - 1, int(samples.size() * .95))], "max_ms":samples[-1]}

func ready(host: Node, label: String) -> void:
	var start := Time.get_ticks_usec()
	var error: String = await host.prepare_author_document()
	assert(error.is_empty(), label + ": " + error)
	assert(host.author_scene.editor_ready())
	report.timings[label] = {"elapsed_ms":(Time.get_ticks_usec() - start) / 1000.0, "kind":"end_to_end_ready_wall"}

func run(editor: EditorPlugin) -> void:
	plugin = editor
	assert(not PhysicsServer3D.has_method("scene_test_actuator_parity"), "CPU profiling requires the normal test-OFF native build")
	plugin.set_process(false)
	for frame in 5: await plugin.get_tree().process_frame
	report.environment = {"engine":Engine.get_version_info(), "headless":DisplayServer.get_name() == "headless", "max_fps":Engine.max_fps,
		"processors":OS.get_processor_count(), "processor":OS.get_processor_name(), "project":ProjectSettings.globalize_path("res://")}
	var start := Time.get_ticks_usec()
	var packed: PackedScene = load("res://G1.tscn")
	report.timings.resource_load = {"elapsed_ms":(Time.get_ticks_usec() - start) / 1000.0}
	start = Time.get_ticks_usec()
	var detached := packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
	report.timings.detached_instantiate = {"elapsed_ms":(Time.get_ticks_usec() - start) / 1000.0}
	detached.free()
	start = Time.get_ticks_usec()
	EditorInterface.open_scene_from_path("res://G1.tscn")
	report.timings.open_scene_call = {"elapsed_ms":(Time.get_ticks_usec() - start) / 1000.0, "kind":"synchronous_open_call"}
	var deadline := Time.get_ticks_msec() + 30000
	var root: Node
	while Time.get_ticks_msec() < deadline:
		root = EditorInterface.get_edited_scene_root()
		if root and root.scene_file_path == "res://G1.tscn": break
		await plugin.get_tree().process_frame
	assert(root and root.scene_file_path == "res://G1.tscn", "actual G1 editor root did not open")
	for frame in 3: await plugin.get_tree().process_frame
	var host: Node
	for node in plugin.all_nodes(root):
		if node.has_method("prepare_author_document") and node.get("canonical_authoring"):
			assert(host == null, "expected one canonical World host")
			host = node
	assert(host != null)
	await ready(host, "initial_document_ready")
	plugin.scan_at = 0; plugin._process(0.0)
	var models: Array = host.author_group_views()
	var model: Node
	for candidate in models:
		if candidate.author_scope_snapshot().actuators.size() == 29:
			assert(model == null, "expected one actual29-drive G1 group")
			model = candidate
	assert(model != null and model.author_document_host() == host)
	var stage: Dictionary = model.author_scope_snapshot()
	var entities: Array = stage.entities
	var joint: Node
	var geom: Node
	for entity in entities:
		if entity.kind == "joint" and entity.attrs.get("type", "hinge") == "hinge": joint = host.author_scene.nodes[entity.id]
		if entity.kind == "geom" and entity.attrs.get("type", "") == "mesh": geom = host.author_scene.nodes[entity.id]
	assert(joint != null and geom != null)
	var collections := 0
	for candidate in models:
		var local := 0
		for child in candidate.get_children():
			if child is Actuators: local += 1
		assert(local == 1)
		collections += local
	report.counts = {"scene_nodes":plugin.all_nodes(root).size(), "models":models.size(), "robot_entities":entities.size(),
		"robot_nodes":plugin.all_nodes(model).size(), "actuators":stage.actuators.size(), "collections":collections, "world_hosts":1}
	var original: Dictionary = host.design.author_snapshot()
	var serial: int = host.author_scene.compiler.serial
	timed("entity_snapshot", func():model.author_scope_snapshot(), 30)
	timed("entities", func():model.design.entities(), 30)
	timed("entity", func():model.design.entity(entities[-1].id), 30)
	timed("tree_walk", func():plugin.all_nodes(root), 30)
	timed("compilation_signature", func():host.compilation_signature(), 30)
	timed("reconcile_robot", func():plugin.reconcile_nodes(model), 25)
	timed("reconcile_one_snapshot", func():one_pass_reconcile(model), 25)
	timed("refresh_nodes", func():host.author_scene.refresh_nodes(), 5)
	timed("joint_property_list", func():joint.get_property_list(), 10)
	for warmup in 30: joint.get("mjcf/damping")
	timed("joint_read_damping", func():joint.get("mjcf/damping"), 1001)
	timed("geom_property_list", func():geom.get_property_list(), 10)
	for warmup in 30: geom.get("mjcf/friction")
	timed("geom_read_friction", func():geom.get("mjcf/friction"), 1001)
	timed("plugin_scan", func():plugin.scan_at = 0; plugin._process(0.0), 25)
	await frames("startup_settling_scan_disabled", .5)
	await frames("idle_scan_disabled", 2.0)
	plugin.scan_at = 0; plugin.set_process(true)
	await frames("idle_scan_enabled", 3.0)
	plugin.set_process(false)
	var collection: Node = Actuators.ensure(model)
	EditorInterface.get_selection().clear(); EditorInterface.get_selection().add_node(collection)
	EditorInterface.inspect_object(collection)
	deadline = Time.get_ticks_msec() + 10000
	var forms: Array[Node] = []
	while Time.get_ticks_msec() < deadline:
		forms = EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false)
		if forms.size() == 1 and forms[0].collection == collection: break
		await plugin.get_tree().process_frame
	assert(forms.size() == 1 and forms[0].collection == collection)
	var form: Node = forms[0]
	timed("actuator_list_selection", func():
		for record in stage.actuators: collection.select_actuator(record.id), 5)
	timed("actuator_list_filter", func():
		form.search_box.text = "shoulder"; form.search_box.text_changed.emit("shoulder")
		form.search_box.text = ""; form.search_box.text_changed.emit(""), 5)
	timed("selected_actuator_detail", func():collection.selected_detail(), 30)
	assert(host.design.author_snapshot() == original and host.author_scene.compiler.serial == serial, "settled browse/refresh/idle created source or compiler work")
	report.idle_requests_unchanged = true
	# Keep the archived source-application CPU metric distinct from worker latency.
	start = Time.get_ticks_usec()
	var command: Dictionary = host.author_command_candidate(model.group_id, {"op":"set", "id":joint.entity_id, "values":{"damping":.123}})
	report.timings.edit_prepare = {"elapsed_ms":(Time.get_ticks_usec() - start) / 1000.0}
	assert(command.get("error", "").is_empty())
	timed("edit_apply_before_background_compile", func():host.restore_author_snapshot(command.after))
	await ready(host, "ordinary_edit_ready")
	host.restore_author_snapshot(original); await ready(host, "ordinary_edit_restore_ready")
	var selected: String = collection.selected_id
	command = host.author_command_candidate(model.group_id, {"op":"update_actuator", "id":selected, "values":{"kp":11.0}})
	assert(command.get("error", "").is_empty())
	timed("selected_actuator_source_apply_cpu", func():host.restore_author_snapshot(command.after))
	await ready(host, "selected_actuator_edit_ready")
	host.restore_author_snapshot(original); await ready(host, "selected_actuator_restore_ready")
	form._refresh()
	var field: LineEdit = form.fields.kp
	field.text = "11"
	var gesture_start := Time.get_ticks_usec()
	field.text_submitted.emit(field.text)
	report.timings.selected_inspector_submit_cpu = {"elapsed_ms":(Time.get_ticks_usec() - gesture_start) / 1000.0, "kind":"synchronous_submission_only"}
	deadline = Time.get_ticks_msec() + 130000
	while (model.author_command_pending or not host.author_scene.editor_ready()) and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	assert(not model.author_command_pending and host.author_scene.editor_ready() and host.last_error.is_empty())
	assert(float(Xml.find(host.design.tree, selected).attrs.kp) == 11.0)
	report.timings.selected_inspector_end_to_end_ready = {"elapsed_ms":(Time.get_ticks_usec() - gesture_start) / 1000.0, "kind":"submission_through_async_commit_and_ready_wall"}
	report.metric_notes = {"cpu":"synchronous calls only; source apply excludes background worker", "ready":"wall time through actual native qualification; separate from CPU budgets",
		"frame_intervals":"editor process intervals, not graphical FPS", "native_compile_counts":"separate observer required; compiler serial is only a request counter"}
	FileAccess.open("res://profile-result.json", FileAccess.WRITE).store_string(JSON.stringify(report, "\t"))
	print("G1_PROFILE_COMPLETE ", ProjectSettings.globalize_path("res://profile-result.json"))
	plugin.get_tree().quit(0)
