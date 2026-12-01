@tool
extends RefCounted
## Bounded production-Editor probe for the first canonical import. Full GUI,
## persistence, rendering and regression validation is intentionally separate.
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")

var plugin: EditorPlugin
var tree: SceneTree
var controller: Node
var root: Node3D
var first: Node3D
var second: Node3D
var results: Array[Dictionary] = []
var checks: Array[Dictionary] = []
var source_path := "res://fixtures/fresh.xml"

func check(condition: bool, label: String) -> void:
	checks.append({"name":label, "passed":condition})
	if not condition: print("FAIL ", label)

func wait_for(condition: Callable, label: String, timeout := 40000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout
	while Time.get_ticks_msec() < deadline:
		if condition.call(): return true
		await tree.process_frame
	check(false, label)
	return false

func timeline() -> UndoRedo:
	var manager := plugin.get_undo_redo()
	return manager.get_history_undo_redo(manager.get_object_history_id(root))

func terminal(identity: String) -> Dictionary:
	await wait_for(func(): return results.any(func(row): return row.operation_id == identity), "fresh import has a terminal acknowledgement")
	var matching := results.filter(func(row): return row.operation_id == identity)
	check(matching.size() == 1, "fresh import terminates exactly once")
	return matching[0] if matching.size() == 1 else {}

func cancelled_import() -> void:
	var before := timeline().get_current_action()
	var admitted: Dictionary = controller.begin_new(ProjectSettings.globalize_path(source_path), first)
	check(admitted.get("accepted", false), "first import admits a private canonical candidate")
	if not admitted.get("accepted", false): return
	var operation: Dictionary = controller.operation_snapshot()
	check(operation.get("new_world", false) and first.get_child_count() == 0, "staging exposes no World or Model in the scene")
	controller.cancel(admitted.operation_id)
	var outcome := await terminal(admitted.operation_id)
	check(outcome.get("status") == "cancelled" and first.get_child_count() == 0 and timeline().get_current_action() == before,
		"cancel publishes neither nodes nor native history")
	await wait_for(func(): return not DirAccess.dir_exists_absolute(operation.directory), "cancel retires the worker before removing private input storage", 15000)

func stale_parent() -> void:
	var before := timeline().get_current_action()
	var pose := first.transform
	var admitted: Dictionary = controller.begin_new(ProjectSettings.globalize_path(source_path), first)
	check(admitted.get("accepted", false), "parent-change case begins a private import")
	if not admitted.get("accepted", false): return
	var operation: Dictionary = controller.operation_snapshot()
	first.position.x += .25
	var outcome := await terminal(admitted.operation_id)
	check(outcome.get("status") == "cancelled" and first.get_child_count() == 0 and timeline().get_current_action() == before,
		"an unrecorded original-parent transform change cannot inherit the admitted target")
	first.transform = pose
	await wait_for(func(): return not DirAccess.dir_exists_absolute(operation.directory), "stale-parent input storage is retired", 15000)

func committed_import() -> void:
	var original := FileAccess.get_sha256(source_path)
	var before := timeline().get_current_action()
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(first)
	var state := {"callback":false}
	var callback := func(node: Node):
		if node is World and controller.operation_snapshot().get("state") == "committing":
			state.callback = true
			controller.cancel("", "Synchronous post-commit cancellation")
	tree.node_added.connect(callback)
	plugin.panel.import_file(ProjectSettings.globalize_path(source_path))
	var operation: Dictionary = controller.operation_snapshot()
	check(not operation.is_empty() and operation.get("new_world", false), "ordinary panel import selects canonical fresh admission")
	if operation.is_empty(): tree.node_added.disconnect(callback); return
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(second)
	var outcome := await terminal(operation.operation_id)
	tree.node_added.disconnect(callback)
	check(outcome.get("success", false) and outcome.get("new_world", false) and state.callback,
		"successful native qualification retains its committed outcome across a synchronous cancel callback")
	if not outcome.get("success", false): return
	var world: Variant = instance_from_id(int(outcome.world_object_id))
	check(is_instance_valid(world) and world is World and world.get_parent() == first and second.get_child_count() == 0,
		"selection changes during the worker wait do not retarget the new World")
	if not is_instance_valid(world) or not world is World: return
	check(world.canonical_authoring and world.world_design.groups.size() == 1 and world.author_group_views().size() == 1,
		"the first import creates one World authority and one group")
	var source: Resource = world.world_design
	var view: Node = world.author_group_views()[0]
	var view_id := view.get_instance_id()
	check(view.design == source and view.author_document_host() == world,
		"the first Model reads through to its owning World source")
	var independent := view.get_property_list().filter(func(row): return row.name == "design" and (int(row.usage) & PROPERTY_USAGE_STORAGE) != 0)
	check(independent.is_empty(), "the canonical Model does not persist another design Resource")
	var lights := Xml.walk(source.tree).filter(func(row): return row.tag == "light")
	check(lights.size() == 1 and source.actuators().size() == 1 and FileAccess.get_sha256(source_path) == original,
		"source light/actuator appear once and the external input is unchanged")
	check(timeline().get_current_action() == before + 1 and world.owner == root and view.owner == root,
		"one native history action owns the complete World and saved scene owners")
	await wait_for(func(): return plugin.author_model_ready(world, true), "committed first import reaches shared editor readiness")
	var snapshot: Dictionary = source.author_snapshot()
	timeline().undo()
	check(world.get_parent() == null and first.get_child_count() == 0 and DirAccess.dir_exists_absolute(outcome.directory),
		"one Undo removes the complete World and retains imported assets for Redo")
	timeline().redo()
	await wait_for(func(): return plugin.author_model_ready(world, true), "Redo reinitializes the retained World's closed preview")
	check(world.get_parent() == first and world.world_design == source and source.matches_author_snapshot(snapshot)
		and world.author_group_views()[0].get_instance_id() == view_id and world.owner == root and view.owner == root,
		"one Redo restores the same World/source/Model and valid scene owners")
	check(DirAccess.dir_exists_absolute(outcome.directory), "successful import storage survives callback cancellation and whole-World history")

func committed_script_retirement() -> void:
	var state := {"retired":false}
	var callback := func(node: Node):
		if node is World and controller.operation_snapshot().get("state") == "committing":
			state.retired = true
			node.set_script(null)
	tree.node_added.connect(callback)
	var admitted: Dictionary = controller.begin_new(ProjectSettings.globalize_path(source_path), second)
	check(admitted.get("accepted", false), "post-commit script-lifetime case is admitted")
	if admitted.get("accepted", false):
		var outcome := await terminal(admitted.operation_id)
		check(state.retired and outcome.get("success", false) and DirAccess.dir_exists_absolute(outcome.directory),
			"synchronous script retirement after attachment preserves committed assets without stale World method calls")
	tree.node_added.disconnect(callback)

func run(editor: EditorPlugin) -> void:
	plugin = editor; tree = plugin.get_tree()
	# The plugin dispatches before the Editor finishes restoring its old layout.
	# Open our fixture after that startup work, as the other Editor probes do.
	for index in 20: await tree.process_frame
	var fixture := Node3D.new()
	fixture.name = "FreshImport"
	for label in ["First", "Second"]:
		var parent := Node3D.new()
		parent.name = label
		fixture.add_child(parent)
		parent.owner = fixture
	fixture.get_node("First").position = Vector3(.3, .2, -.1)
	var packed := PackedScene.new()
	var fixture_path := "res://evidence/fresh-import-" + Xml.uuid() + ".tscn"
	check(packed.pack(fixture) == OK and ResourceSaver.save(packed, fixture_path) == OK, "fresh-import fixture is saved")
	fixture.free()
	EditorInterface.open_scene_from_path(fixture_path)
	if not await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == fixture_path, "fresh-import fixture opens in the real editor"):
		finish(); return
	for index in 20: await tree.process_frame
	if EditorInterface.get_edited_scene_root() == null or EditorInterface.get_edited_scene_root().scene_file_path != fixture_path:
		check(false, "the Editor retains the newly opened fresh-import fixture")
		finish(); return
	root = EditorInterface.get_edited_scene_root()
	first = root.get_node("First"); second = root.get_node("Second")
	controller = plugin.panel.canonical_importer
	controller.completed.connect(func(value: Dictionary): results.append(value.duplicate(true)))
	await cancelled_import()
	await stale_parent()
	await committed_import()
	await committed_script_retirement()
	finish()

func finish() -> void:
	var failed := checks.filter(func(row): return not row.passed).size()
	print("MJCF_FRESH_IMPORT_RESULT ", JSON.stringify({"checks":checks, "failed":failed, "outcomes":results}))
	tree.quit(1 if failed else 0)
