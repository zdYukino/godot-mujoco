@tool
extends RefCounted
const F = preload("res://authoring_fixtures.gd")
const Commands = preload("res://addons/godot_mujoco/model/author_commands.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Fields = preload("res://addons/godot_mujoco/model/actuator_fields.gd")

var plugin: EditorPlugin
var checks: Array[Dictionary] = []
var exports: Array[Dictionary] = []
var native_expected := {}

func vector(value: Array) -> Vector3:
	return Xml.mj_vector(Vector3(value[0],value[1],value[2]))

func native_pose(value: Dictionary) -> Transform3D:
	var q: Array = value.xquat
	return Transform3D(Xml.mj_basis(Basis(Quaternion(q[1],q[2],q[3],q[0]))), vector(value.xpos))

func check(ok: bool, label: String) -> void:
	checks.append({"name":label, "passed":ok})
	if not ok: print("FAIL ", label)

func wait_for(condition: Callable, label: String, timeout := 60000) -> bool:
	var until := Time.get_ticks_msec() + timeout
	while Time.get_ticks_msec() < until:
		if condition.call(): return true
		await plugin.get_tree().process_frame
	check(false, label)
	return false

func frames(count: int) -> void:
	for index in count: await plugin.get_tree().process_frame

func settle(world: Node) -> bool:
	return await wait_for(func(): return plugin.author_model_ready(world, true), "World document reaches shared source/preview readiness: " + str(world.name))

func snapshot(world: Node) -> Dictionary:
	return world.author_document().author_snapshot()

func source_pose_checks(world: Node) -> void:
	var stage: Dictionary = world.author_scope_snapshot()
	var manager: RefCounted = world.author_scene
	check(manager.nodes.size() == stage.entities.size(), "one document manager projects every physical source entity exactly once")
	for group in world.author_group_views():
		check(group.author_scene == manager and group.design == world.world_design, "group shares document manager and Resource: " + str(group.name))
		for item in group.author_scope_snapshot().entities:
			var view: Variant = manager.nodes.get(item.id)
			check(is_instance_valid(view) and view.author_model() == group, "physical projection resolves its scoped command view: " + item.name)
			if is_instance_valid(view):
				var actual: Transform3D = world.global_transform.affine_inverse() * view.global_transform
				var physical: Dictionary = native_expected[str(world.name)].objects[item.kind][item.name]
				var correct: bool
				if item.kind == "joint":
					var body_name: String = str(physical.body).trim_prefix("body:")
					var body_pose := native_pose(native_expected[str(world.name)].objects.body[body_name])
					# A slide marker is authored on the translated body. Native
					# xanchor is its pre-slide reference point, not that marker.
					var marker_origin: Vector3 = body_pose * vector(physical.pos)
					correct = actual.origin.is_equal_approx(marker_origin) and actual.basis.y.normalized().is_equal_approx(vector(physical.xaxis))
				else:
					correct = actual.is_equal_approx(native_pose(physical))
				check(correct, "canonical placement/initial state is applied once to displayed pose: " + item.name)
	var first: Node = world.author_group_view("group_a")
	var second: Node = world.author_group_view("group_b")
	var a: Dictionary = Fields.native_index(first)
	var b: Dictionary = Fields.native_index(second)
	var a_drive: Dictionary = first.author_scope_snapshot().actuators.filter(func(item): return item.tag == "position")[0]
	var b_drive: Dictionary = second.author_scope_snapshot().actuators.filter(func(item): return item.tag == "position")[0]
	check(a.size() == 2 and b.size() == 2 and not a.has(b_drive.attrs.name) and not b.has(a_drive.attrs.name),
		"qualified native Actuator detail indices remain scoped across one accepted full-document payload")
	check(a.has(a_drive.attrs.name) and b.has(b_drive.attrs.name)
		and a[a_drive.attrs.name].gain_parameters[0] == 5 and b[b_drive.attrs.name].gain_parameters[0] == 9,
		"same imported local drive name resolves each group's own accepted native gain")

func history(world: Node, root: Node) -> void:
	var group: Node = world.author_group_view("group_a")
	var identity: String = F.first(group.author_scope_snapshot(), "joint", "hinge").id
	var before := snapshot(world)
	var timeline: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(root))
	var count := timeline.get_history_count()
	var result: Dictionary = group.apply_author_command({"op":"rename", "id":identity, "name":"editor_renamed_joint"})
	check(result.get("error", "").is_empty(), "group entry point records a normal source rename")
	await settle(world)
	var after := snapshot(world)
	check(timeline.get_history_count() == count + 1 and world.world_design.source_name(identity) == "editor_renamed_joint",
		"one gesture records one complete document history action")
	timeline.undo()
	await settle(world)
	check(world.world_design.matches_author_snapshot(before), "one editor Undo restores complete source and group metadata")
	timeline.redo()
	await settle(world)
	check(world.world_design.matches_author_snapshot(after), "one editor Redo restores complete document state")
	timeline.undo()
	await settle(world)

func candidate_race(world: Node, root: Node) -> void:
	var first: Node = world.author_group_view("group_a")
	var second: Node = world.author_group_view("group_b")
	var a: Dictionary = first.author_scope_snapshot()
	var b: Dictionary = second.author_scope_snapshot()
	var actuator: Dictionary = a.actuators.filter(func(item): return item.tag == "position")[0]
	var body := F.first(b, "body", "root")
	var actor: Node = world.author_scene.nodes[body.id]
	var before := snapshot(world)
	var old_gain: String = actuator.attrs.kp
	var local_results: Array[Dictionary] = []
	var foreign_results: Array[Dictionary] = []
	var local_observe := func(value: Dictionary): local_results.append(value)
	var foreign_observe := func(value: Dictionary): foreign_results.append(value)
	first.author_command_finished.connect(local_observe)
	second.author_command_finished.connect(foreign_observe)
	var request: Dictionary = first.apply_author_command({"op":"update_actuator", "id":actuator.id, "values":{"kp":11.0}})
	check(request.get("pending", false) and world.author_command_pending, "group A starts a document-scoped asynchronous Actuator candidate")
	check(not plugin.author_model_ready(world), "pending group candidate blocks the complete World author gate")
	var undo := plugin.get_undo_redo()
	undo.create_action("Native other-group rename during candidate", UndoRedo.MERGE_DISABLE, second)
	undo.add_do_property(actor, "name", "other_group_native_rename")
	undo.add_undo_property(actor, "name", body.name)
	undo.commit_action()
	await wait_for(func(): return not local_results.is_empty() and not world.author_command_pending,
		"other-group native intent retires the pending candidate")
	await settle(world)
	check(not local_results.is_empty() and not local_results[0].get("success", true)
		and local_results[0].get("request") == request.get("request"), "only the originating request receives its stale/cancelled terminal result")
	check(foreign_results.is_empty(), "a foreign group never consumes another group's command completion")
	check(world.world_design.actuator(actuator.id).attrs.kp == old_gain
		and world.world_design.source_name(body.id) == "other_group_native_rename", "candidate cannot overwrite another group's newer native Undo intent")
	first.author_command_finished.disconnect(local_observe)
	second.author_command_finished.disconnect(foreign_observe)
	world.restore_author_snapshot(before)
	await settle(world)

func lifecycle(world: Node, root: Node) -> void:
	var manager: RefCounted = world.author_scene
	var manager_id := manager.get_instance_id()
	var original := snapshot(world)
	var first: Node = world.author_group_view("group_a")
	var second: Node = world.author_group_view("group_b")
	check(world.ensure_author_scene() == manager and first.author_scene == manager and second.author_scene == manager,
		"repeated preview access reuses one document manager")
	await frames(120)
	var serial: int = manager.compiler.serial
	await frames(120)
	check(manager.compiler.serial == serial, "settled group reads do not schedule per-group or repeating document compilation")
	world.apply_author_command({"op":"delete_group", "group_id":"group_b"}, false)
	await settle(world)
	check(world.author_scene.get_instance_id() == manager_id and not world.author_scene._closed
		and first.author_scene == world.author_scene, "removing one group leaves the other group's shared manager open")
	world.restore_author_snapshot(original)
	await settle(world)
	check(world.author_group_views().size() == 2 and world.author_scene.get_instance_id() == manager_id,
		"whole-document restoration reattaches groups to the same manager")
	var copy: Node = world.duplicate()
	copy.name = "IndependentWorld"
	root.add_child(copy)
	copy.owner = root
	await wait_for(func(): return copy.world_design != world.world_design, "independent World duplication forks one authority")
	await settle(copy)
	var forked: Resource = copy.world_design
	var instance_id: String = forked.document_id
	await frames(90)
	check(copy.world_design == forked and copy.world_design.document_id == instance_id
		and copy.author_group_views().all(func(view): return view.design == forked),
		"duplicated World forks once and all its Models stay views of that authority")
	var copy_joint := F.first(copy.author_scope_snapshot("group_a"), "joint", "hinge")
	copy.author_group_view("group_a").apply_author_command({"op":"set", "id":copy_joint.id, "values":{"damping":3.0}}, false)
	await settle(copy)
	check(world.world_design.matches_author_snapshot(original), "editing a duplicated World cannot change the original World")
	root.remove_child(copy)
	copy.queue_free()
	await frames(6)
	check(not manager._closed and plugin.author_model_ready(world), "closing another World leaves this document's preview lifecycle intact")

func export_target(world: Node, target: Node, label: String) -> void:
	var directory := ProjectSettings.globalize_path("res://authoring_exports/" + label)
	DirAccess.make_dir_recursive_absolute(directory)
	var source := snapshot(world)
	var status: String = plugin.export_author(target, directory)
	var path := directory.path_join("model.xml")
	check(FileAccess.file_exists(path), "existing export action writes maintained full document from " + label + ": " + status)
	check(world.world_design.matches_author_snapshot(source), "export does not mutate maintained author data: " + label)
	if not FileAccess.file_exists(path): return
	var canonical := "authoring-" + label + "-canonical.xml"
	var file := FileAccess.open("res://evidence/" + canonical, FileAccess.WRITE)
	file.store_string(world.world_design.worker_xml())
	exports.append({"label":label, "xml":path, "canonical_xml":canonical,
		"state":{"pose":world.world_design.native_initial_pose(), "controls":world.world_design.native_initial_controls()}})

func export_contracts(world: Node, other: Node, root: Node) -> void:
	var untouched := snapshot(other)
	var group: Node = world.author_group_view("group_a")
	var descendant: Node = world.author_scene.nodes[F.first(group.author_scope_snapshot(), "body", "root").id]
	for target in [world, group, descendant]:
		check(plugin.author_document_host(target) == world, "existing action target resolves exactly one owning canonical World")
		plugin.panel.select(target)
		check(plugin.panel.document_target == world, "panel stores a canonical document target from World/group/descendant selection")
	export_target(world, world, "world")
	export_target(world, group, "group")
	export_target(world, descendant, "descendant")
	check(other.world_design.matches_author_snapshot(untouched), "exporting World A leaves World B's source unchanged")
	var minimal := World.new()
	minimal.name = "MinimalWorld"
	check(minimal.configure_author_document().is_empty(), "minimal explicit canonical World configures without a Model")
	root.add_child(minimal)
	minimal.owner = root
	await settle(minimal)
	check(minimal.author_group_views().is_empty(), "minimal World readiness does not require a fabricated group")
	export_target(minimal, minimal, "minimal_world")
	root.remove_child(minimal)
	minimal.queue_free()
	await frames(5)
	plugin.panel.select(world)

func run(editor: EditorPlugin) -> void:
	plugin = editor
	native_expected = JSON.parse_string(FileAccess.get_file_as_string("res://evidence/authoring-preview-native.json"))
	await frames(30)
	EditorInterface.open_scene_from_path("res://CanonicalAuthor.tscn")
	var opened: bool = await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == "res://CanonicalAuthor.tscn", "canonical source fixture opens in the actual editor")
	if not opened:
		plugin.get_tree().quit(1); return
	var root := EditorInterface.get_edited_scene_root()
	var world: Node = root.get_node("WorldA")
	var other: Node = root.get_node("WorldB")
	await settle(world)
	await settle(other)
	check(not world.canonical_runtime_error().is_empty(), "B author readiness is separate from the explicit E/F canonical runtime guard")
	source_pose_checks(world)
	await history(world, root)
	await candidate_race(world, root)
	await lifecycle(world, root)
	await export_contracts(world, other, root)
	source_pose_checks(world)
	plugin._apply_changes()
	await settle(world)
	F.own(root, root)
	var prepared := PackedScene.new()
	check(prepared.pack(root) == OK and ResourceSaver.save(prepared, "res://CanonicalAuthor.tscn") == OK,
		"headless editor packs the prepared fixture; normal Ctrl+S is verified graphically")
	var manifest := FileAccess.open("res://evidence/authoring-exports.json", FileAccess.WRITE)
	manifest.store_string(JSON.stringify({"exports":exports}, "\t"))
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_AUTHORING_EDITOR_RESULT ", JSON.stringify({"checks":checks,"failed":failed}))
	plugin.get_tree().quit(1 if failed else 0)
