@tool
extends RefCounted
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Collision = preload("res://addons/godot_mujoco/model/collision_settings.gd")
const Transaction = preload("res://addons/mujoco_editor/mjcf_import_transaction.gd")
const F = preload("res://scene_fixtures.gd")

var plugin: EditorPlugin
var tree: SceneTree
var controller: Node
var root: Node
var world: Node
var other: Node
var checks: Array[Dictionary] = []
var completions: Array[Dictionary] = []
var native_cases: Array[Dictionary] = []
var compile_contexts: Array[Dictionary] = []
var compiled_files: Array[String] = []
var source_path := "res://fixtures/scene/import.xml"

func check(condition: bool, label: String) -> void:
	checks.append({"name":label, "passed":condition})
	if not condition: print("FAIL ", label)

func wait_for(condition: Callable, label: String, timeout := 80000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout
	while Time.get_ticks_msec() < deadline:
		if condition.call(): return true
		await tree.process_frame
	check(false, label)
	return false

func settle(target: Node) -> bool:
	return await wait_for(func(): return plugin.author_model_ready(target, true), "canonical import target reaches complete source/preview readiness")

func snapshot(target: Node) -> Dictionary:
	return target.author_document().author_snapshot()

func views(target: Node) -> Dictionary:
	var result := {}
	for identity in target.author_scene.nodes:
		var node: Variant = target.author_scene.nodes[identity]
		if is_instance_valid(node): result[identity] = node.get_instance_id()
	return result

func timeline() -> UndoRedo:
	var undo := plugin.get_undo_redo()
	return undo.get_history_undo_redo(undo.get_object_history_id(root))

func choices(plan: Dictionary) -> Dictionary:
	var result := {}
	for conflict in plan.get("conflicts", []):
		result[conflict.path] = "overwrite" if conflict.path in ["option/@cone", "visual/headlight/@active"] else "discard"
	return result

func begin_to_choices(path := "") -> Dictionary:
	await settle(world)
	var result: Dictionary = controller.begin(source_path if path.is_empty() else path, world)
	check(result.get("accepted", false), "real file import is admitted: " + str(result.get("error", "")))
	if not result.get("accepted", false): return {}
	var identity: String = result.operation_id
	var arrived := await wait_for(func(): return controller.operation_snapshot().get("state") == "choices" or not controller.pending(),
		"real staged import reaches explicit choices")
	if not arrived or not controller.pending():
		check(false, "staging cannot terminate before the expected conflict choice boundary")
		return {}
	var operation: Dictionary = controller.operation_snapshot()
	check(operation.operation_id == identity and is_instance_valid(controller.dialog), "choice dialog remains bound to its original operation ID")
	return operation

func terminal(identity: String) -> Dictionary:
	await wait_for(func(): return completions.any(func(row): return row.operation_id == identity), "one terminal import acknowledgement arrives")
	var rows: Array = completions.filter(func(row): return row.operation_id == identity)
	check(rows.size() == 1, "accepted import emits exactly one terminal acknowledgement")
	return rows[0] if rows.size() == 1 else {}

func cleaned(directory: String) -> void:
	await wait_for(func(): return not DirAccess.dir_exists_absolute(directory), "retired uncommitted operation directory is removed", 15000)
	check(not plugin.modal_pending and not controller.pending(), "cancel/error releases only the import's modal/lifetime barrier")

func compiler_result(value: Dictionary) -> void:
	if not value.get("success", false) or not str(value.get("generation", "")).contains(":candidate:"): return
	var path: String = str(value.get("compiled_path", ""))
	if not FileAccess.file_exists(path): return
	var saved := "res://evidence/import-qualified-%02d.mjb" % compiled_files.size()
	var stream := FileAccess.open(saved, FileAccess.WRITE)
	if stream:
		stream.store_buffer(FileAccess.get_file_as_bytes(path))
		compiled_files.append(ProjectSettings.globalize_path(saved))

func unchanged(before: Dictionary, nodes: Dictionary, action: int, label: String) -> void:
	check(world.author_document().matches_author_snapshot(before) and views(world) == nodes
		and timeline().get_current_action() == action, label + ": no partial source, node or native-history publication")

func cancellation_and_stale_files() -> void:
	var before := snapshot(world)
	var nodes := views(world)
	var action := timeline().get_current_action()
	var operation := await begin_to_choices()
	if operation.is_empty(): return
	controller.dialog.canceled.emit()
	var outcome := await terminal(operation.operation_id)
	check(outcome.get("status") == "cancelled", "actual conflict dialog cancel abandons the entire import")
	await cleaned(operation.directory)
	unchanged(before, nodes, action, "dialog cancel")
	var sentinel := "res://evidence/shared-asset-sentinel.txt"
	var file := FileAccess.open(sentinel, FileAccess.WRITE)
	file.store_string("belongs to an existing independent operation\n"); file.close()
	operation = await begin_to_choices()
	if operation.is_empty(): return
	var original_path := ProjectSettings.globalize_path("res://fixtures/scene/incoming_lights.xml")
	var original := FileAccess.get_file_as_bytes(original_path)
	file = FileAccess.open(original_path, FileAccess.WRITE)
	file.store_buffer(original); file.store_string("\n<!-- changed during the choice wait -->\n"); file.close()
	var resolution: Dictionary = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	file = FileAccess.open(original_path, FileAccess.WRITE); file.store_buffer(original); file.close()
	outcome = await terminal(operation.operation_id)
	check(not resolution.get("accepted", false) and outcome.get("status") == "cancelled", "incoming include byte change invalidates explicit approval before native preflight")
	await cleaned(operation.directory)
	unchanged(before, nodes, action, "stale include bytes")
	check(FileAccess.get_file_as_string(sentinel) == "belongs to an existing independent operation\n", "owned cleanup preserves unrelated preexisting file bytes")
	operation = await begin_to_choices()
	if operation.is_empty(): return
	var archive := ""
	for path in operation.project_manifest:
		if str(path).get_extension() == "xml": archive = str(path); break
	check(not archive.is_empty(), "staging exposes hash-qualified actual source/include archives")
	if not archive.is_empty():
		file = FileAccess.open(archive, FileAccess.WRITE); file.store_string("tampered archive\n"); file.close()
	resolution = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	outcome = await terminal(operation.operation_id)
	check(not resolution.get("accepted", false) and outcome.get("status") == "cancelled", "operation-owned archived source tamper invalidates approval")
	await cleaned(operation.directory)
	unchanged(before, nodes, action, "stale staged archive")

func lifetime_fences() -> void:
	var before := snapshot(world)
	var operation := await begin_to_choices()
	if operation.is_empty(): return
	var original_resource: Resource = world.world_design
	var replacement := Author.new()
	check(replacement.restore_author(before).is_empty(), "resource-replacement lifetime fixture restores the exact same source")
	world.world_design = replacement
	var refused: Dictionary = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	var outcome := await terminal(operation.operation_id)
	check(not refused.get("accepted", false) and outcome.get("status") == "cancelled"
		and world.world_design == replacement and replacement.matches_author_snapshot(before), "same-content Resource replacement cannot inherit a stale import authority")
	await cleaned(operation.directory)
	world.configure_author_document(original_resource)
	await settle(world)
	operation = await begin_to_choices()
	if operation.is_empty(): return
	var manual: Node = root.get_node("ManualImportAttachment")
	var undo := plugin.get_undo_redo()
	undo.create_action("Intervening native manual-node edit", UndoRedo.MERGE_DISABLE, world)
	undo.add_do_property(manual, "payload", "intervening native value")
	undo.add_undo_property(manual, "payload", manual.payload)
	undo.commit_action()
	refused = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	outcome = await terminal(operation.operation_id)
	check(not refused.get("accepted", false) and outcome.get("status") == "cancelled"
		and world.author_document().matches_author_snapshot(before) and manual.payload == "intervening native value",
		"native history changes stale the candidate even when canonical source content is unchanged")
	await cleaned(operation.directory)
	timeline().undo()
	await settle(world)
	operation = await begin_to_choices()
	if operation.is_empty(): return
	var intervening := before.duplicate(true)
	Xml.section(intervening.tree, "option").attrs.gravity = "0 0 -7"
	world.restore_author_snapshot(intervening)
	refused = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	outcome = await terminal(operation.operation_id)
	check(not refused.get("accepted", false) and outcome.get("status") == "cancelled"
		and world.author_document().matches_author_snapshot(intervening), "same-revision intervening source/context edit survives stale approval untouched")
	await cleaned(operation.directory)
	world.restore_author_snapshot(before)
	await settle(world)
	var legacy_serial: int = plugin.panel.importer.serial
	var history_action := timeline().get_current_action()
	world.canonical_authoring = false
	plugin.panel.import_file(ProjectSettings.globalize_path(source_path), weakref(world))
	var rerouted: bool = plugin.panel.importer.serial != legacy_serial or plugin.panel.importer.busy()
	world.canonical_authoring = true
	check(not rerouted and not controller.pending() and snapshot(world) == before
		and timeline().get_current_action() == history_action,
		"a formerly canonical pinned World cannot fall through to legacy import after mode changes")

func popup_cancellation() -> void:
	await settle(world)
	var before := snapshot(world)
	var nodes := views(world)
	var action := timeline().get_current_action()
	var callback := func(node: Node):
		if str(node.name) == "MjcfImportConflicts" and controller.pending(): controller.cancel("", "Cancelled by actual popup lifetime callback")
	tree.node_added.connect(callback)
	var accepted: Dictionary = controller.begin(source_path, world)
	check(accepted.get("accepted", false), "popup lifetime callback case begins a real staged import")
	if accepted.get("accepted", false):
		var outcome := await terminal(accepted.operation_id)
		check(outcome.get("status") == "cancelled", "synchronous real dialog tree-entry cancellation terminates once")
		await cleaned(outcome.directory)
		unchanged(before, nodes, action, "popup-time cancellation")
	tree.node_added.disconnect(callback)

func repeated_asset_capture() -> void:
	await settle(world)
	var before := snapshot(world)
	var nodes := views(world)
	var action := timeline().get_current_action()
	var folder := "res://evidence/capture-race"
	DirAccess.make_dir_recursive_absolute(folder)
	var stream := FileAccess.open(folder.path_join(".gdignore"), FileAccess.WRITE)
	stream.close()
	stream = FileAccess.open(folder.path_join("shared.obj"), FileAccess.WRITE)
	stream.store_string("v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 3 2\nf 1 2 4\nf 1 4 3\nf 2 3 4\n"); stream.close()
	stream = FileAccess.open(folder.path_join("input.xml"), FileAccess.WRITE)
	stream.store_string('<mujoco><asset><mesh name="first_mesh" file="shared.obj"/><mesh name="second_mesh" file="shared.obj"/></asset><worldbody><geom name="first_geom" type="mesh" mesh="first_mesh"/><geom name="second_geom" type="mesh" mesh="second_mesh" pos="2 0 0"/></worldbody></mujoco>'); stream.close()
	var first_hash := FileAccess.get_sha256(folder.path_join("shared.obj"))
	var worker: String = controller.compiler.worker_script
	controller.compiler.worker_script = "res://import_capture_race_worker.gd"
	var accepted: Dictionary = controller.begin(ProjectSettings.globalize_path(folder.path_join("input.xml")), world)
	check(accepted.get("accepted", false), "repeated real mesh reference input reaches the production staging worker")
	if accepted.get("accepted", false):
		var outcome := await terminal(accepted.operation_id)
		check(outcome.get("status") in ["failed", "cancelled"] and not outcome.get("success", true)
			and FileAccess.get_sha256(folder.path_join("shared.obj")) != first_hash,
			"changing one original between repeated capture attempts cannot admit mixed asset bytes")
		await cleaned(outcome.directory)
		unchanged(before, nodes, action, "same-original asset capture race")
	controller.compiler.worker_script = worker

func worker_exit() -> void:
	await settle(world)
	var before := snapshot(world)
	var nodes := views(world)
	var action := timeline().get_current_action()
	var exiting := Transaction.new()
	exiting.plugin = plugin
	plugin.add_child(exiting)
	var results: Array[Dictionary] = []
	var retired: Array[int] = []
	exiting.completed.connect(func(row: Dictionary): results.append(row.duplicate(true)))
	exiting.compiler.worker_retiring.connect(func(pid: int, _generation: String): retired.append(pid))
	var accepted: Dictionary = exiting.begin(source_path, world)
	check(accepted.get("accepted", false), "controller exit case starts a real killable staging worker")
	if not accepted.get("accepted", false): exiting.free(); return
	var operation: Dictionary = exiting.operation_snapshot()
	var pid: int = exiting.compiler.process_id
	check(pid > 0, "actual source worker has a live child PID before controller removal")
	exiting.free()
	await wait_for(func(): return not DirAccess.dir_exists_absolute(operation.directory), "child-before-parent shutdown retires worker before owned cleanup", 15000)
	check(retired.has(pid) and not DirAccess.dir_exists_absolute("/proc/" + str(pid)), "worker retirement PID survives Service child exit and is actually retired")
	check(results.size() == 1 and results[0].status == "cancelled" and not plugin.modal_pending,
		"removed controller completes exactly once without leaving a modal/readiness latch")
	unchanged(before, nodes, action, "controller/service exit")

func reentrant_committed_lifetime() -> void:
	await settle(world)
	var before := snapshot(world)
	var current := timeline().get_current_action()
	var state := {"done":false, "replacement":null}
	var callback := func():
		if state.done or controller.operation_snapshot().get("state") != "committing": return
		state.done = true
		var replacement := Author.new()
		if replacement.restore_author(snapshot(world)).is_empty():
			state.replacement = replacement
			world.world_design = replacement
		controller.cancel("", "A synchronous post-commit callback requested cancellation")
	world.author_modified.connect(callback)
	var operation := await begin_to_choices()
	if not operation.is_empty():
		controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
		var outcome := await terminal(operation.operation_id)
		check(state.done and outcome.get("success", false) and outcome.get("status") == "committed"
			and world.world_design == state.replacement,
			"post-commit Resource replacement/cancel callback retains the actual committed outcome")
		check(DirAccess.dir_exists_absolute(operation.directory) and snapshot(world) == outcome.after
			and timeline().get_current_action() == current + 1,
			"post-commit lifetime callbacks retain imported assets and the one complete native action")
	world.author_modified.disconnect(callback)
	await settle(world)
	if state.done:
		timeline().undo(); await settle(world)
		check(snapshot(world) == before, "the reentrant committed import still supports whole-operation Undo")

func bad_native_reply() -> void:
	var before := snapshot(world)
	var nodes := views(world)
	var action := timeline().get_current_action()
	var operation := await begin_to_choices()
	if operation.is_empty(): return
	var result: Dictionary = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	check(result.get("pending", false), "complete corrected source starts the real full-candidate native compiler")
	controller.compiler.set_process(false)
	var result_path: String = str(controller.compiler.active.get("directory", "")).path_join("result.bin")
	var produced := await wait_for(func(): return FileAccess.file_exists(result_path), "actual native worker atomically publishes a result while consumer polling is paused")
	if produced:
		var stream := FileAccess.open(result_path, FileAccess.READ)
		var native_result: Dictionary = stream.get_var(false); stream.close()
		check(native_result.get("success", false), "digest fence is exercised after actual successful native compilation")
		native_result.author_digest = "wrong-final-candidate-digest"
		stream = FileAccess.open(result_path, FileAccess.WRITE); stream.store_var(native_result); stream.close()
	controller.compiler.set_process(true)
	await wait_for(func(): return controller.operation_snapshot().get("state") == "choices" or not controller.pending(), "invalid native publication is rejected into correctable choices")
	unchanged(before, nodes, action, "returned native digest mismatch")
	check(controller.pending() and is_instance_valid(controller.dialog), "native rejection cannot turn diagnostic error.after into a commit")
	controller.cancel(operation.operation_id)
	await terminal(operation.operation_id)
	await cleaned(operation.directory)

func commit_and_history() -> void:
	var before := snapshot(world)
	var other_before := snapshot(other)
	var resource_id: int = world.world_design.get_instance_id()
	var current := timeline().get_current_action()
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(world)
	plugin.panel.select(world)
	plugin.panel.import_file(ProjectSettings.globalize_path(source_path))
	var arrived := await wait_for(func(): return controller.operation_snapshot().get("state") == "choices", "existing import entry point reaches the production attribute dialog")
	if not arrived: return
	var operation: Dictionary = controller.operation_snapshot()
	check(operation.plan.conflicts.size() == 4, "real included-file import compares only actual explicit attribute differences")
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(other)
	plugin.panel.select(other)
	var invalid: Dictionary = controller.resolve_choices(operation.operation_id, choices(operation.plan))
	check(not invalid.get("accepted", false) and controller.pending() and snapshot(world) == before,
		"complete but ignored file/builtin combination remains uncommitted for explicit correction")
	var request: Dictionary = controller.resolve_choices(operation.operation_id, choices(operation.plan), {"asset/skybox/@file":null})
	check(request.get("accepted", false) and request.get("pending", false), "explicit corrected choices enter full merged native preflight")
	var outcome := await terminal(operation.operation_id)
	check(outcome.get("status") == "committed" and outcome.get("success", false), "actual file import commits one qualified complete document")
	if not outcome.get("success", false): return
	await settle(world)
	var after := snapshot(world)
	check(world.world_design.get_instance_id() == resource_id and snapshot(other) == other_before,
		"changing selection cannot retarget the pinned World or fork a second author Resource")
	check(timeline().get_current_action() == current + 1 and timeline().get_history_count() == current + 2,
		"successful import creates exactly one native Undo action, replacing any discarded redo branch")
	var group_id: String = outcome.group_id
	var group: Dictionary = world.author_document().group(group_id)
	var lights: Array = []
	for object in Xml.walk(world.author_document().tree):
		if object.tag == "light": lights.append(object)
	check(lights.size() == 2 and lights[0].id != lights[1].id
		and group.entity_ids.has(lights[0].id) and group.entity_ids.has(lights[1].id),
		"two identical-looking real file lights retain distinct canonical IDs and import membership")
	check(group.provenance.has("source_archives") and group.provenance.source_archives.size() == 3,
		"incoming top source and both expanded includes retain import provenance")
	for original in group.provenance.get("source_archives", {}):
		var archived: String = group.provenance.source_archives[original]
		check(FileAccess.get_file_as_bytes(original) == FileAccess.get_file_as_bytes(archived),
			"archived bytes are exactly the input bytes parsed by the real worker: " + str(original))
	var source: Resource = world.author_document()
	var candidate_context: Dictionary = Collision.context(null, source)
	var contexts := FileAccess.open("res://evidence/import-contexts.json", FileAccess.WRITE)
	contexts.store_string(JSON.stringify({"base":operation.plan.context, "candidate":candidate_context, "requests":compile_contexts}, "\t")); contexts.close()
	check(not compile_contexts.is_empty() and compile_contexts.back() == candidate_context
		and operation.plan.context != candidate_context, "native preflight uses resolved candidate context while the plan retains its original baseline context")
	var xml_name := "import-committed.xml"
	var stream := FileAccess.open("res://evidence/" + xml_name, FileAccess.WRITE)
	stream.store_string(source.worker_xml()); stream.close()
	var state := {"pose":source.native_initial_pose(), "controls":source.native_initial_controls()}
	native_cases.append({"label":"committed", "xml":xml_name, "state":state, "expected_counts":{"body":3, "joint":2, "geom":2, "actuator":2, "light":2},
		"expected_global":{"cone":1, "timestep":.002, "ccd_iterations":47, "gravity":[0,0,-4], "headlight_active":0,
		"headlight_diffuse":[.2,.3,.4], "headlight_ambient":[.09,.08,.07], "headlight_specular":[.2,.3,.4]}})
	if not compiled_files.is_empty(): native_cases.append({"label":"qualified-binary", "xml":compiled_files.back(), "state":state, "compare_to":"committed"})
	check(not compiled_files.is_empty(), "the actual accepted worker binary is archived for independent native context inspection")
	var assets: Dictionary = source.dependencies.duplicate(true)
	check(assets.keys().any(func(path): return str(path).begins_with(operation.directory)), "committed source references operation-owned stable project asset paths")
	timeline().undo()
	await settle(world)
	check(source.matches_author_snapshot(before) and world.author_group_views().is_empty(), "one Undo restores the complete pre-import source and group projections")
	for path in assets: check(FileAccess.file_exists(path) and FileAccess.get_sha256(path) == assets[path], "Undo retains imported asset bytes for Redo")
	timeline().redo()
	await settle(world)
	check(source.matches_author_snapshot(after) and snapshot(other) == other_before, "one Redo restores all source/global/group state without touching another World")
	check(DirAccess.dir_exists_absolute(operation.directory), "committed/history asset ownership survives success and Undo/Redo")
	var exported := "res://evidence/import-export"
	var status: String = plugin.export_author(world.author_group_view(group_id), ProjectSettings.globalize_path(exported))
	check(status.begins_with("已导出"), "existing group export packages the complete post-import World source: " + status)
	native_cases.append({"label":"exported", "xml":ProjectSettings.globalize_path(exported.path_join("model.xml")), "state":state, "compare_to":"committed"})
	F.own(root, root)
	var packed := PackedScene.new()
	check(packed.pack(root) == OK and ResourceSaver.save(packed, "res://ImportAuthor.tscn") == OK,
		"headless fixture is prepared for actual graphical import/history/save/reopen acceptance")

func run(editor: EditorPlugin) -> void:
	plugin = editor; tree = plugin.get_tree()
	for index in 20: await tree.process_frame
	EditorInterface.open_scene_from_path("res://ImportAuthor.tscn")
	var opened := await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == "res://ImportAuthor.tscn", "canonical import fixture opens in the real editor")
	if not opened: finish(); return
	root = EditorInterface.get_edited_scene_root()
	world = root.get_node("WorldA"); other = root.get_node("WorldB")
	controller = plugin.panel.canonical_importer
	controller.completed.connect(func(value: Dictionary): completions.append(value.duplicate(true)))
	controller.compiler.completed.connect(compiler_result)
	controller.compiler.status_changed.connect(func(_message):
		if controller.compiler.active.get("op") == "compile": compile_contexts.append(controller.compiler.active.context.duplicate(true)))
	await settle(world); await settle(other)
	check(controller.compiler != world.author_scene.compiler, "import owns a dedicated worker and cannot consume the document/Actuator compiler channel")
	await cancellation_and_stale_files()
	await lifetime_fences()
	await popup_cancellation()
	await repeated_asset_capture()
	await worker_exit()
	await bad_native_reply()
	await reentrant_committed_lifetime()
	await commit_and_history()
	finish()

func finish() -> void:
	var file := FileAccess.open("res://evidence/import-editor-native.json", FileAccess.WRITE)
	file.store_string(JSON.stringify({"cases":native_cases}, "\t")); file.close()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_IMPORT_EDITOR_RESULT ", JSON.stringify({"checks":checks, "failed":failed}))
	tree.quit(1 if failed else 0)
