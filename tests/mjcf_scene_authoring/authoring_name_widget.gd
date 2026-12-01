@tool
extends RefCounted
## Exercise the production Inspector widget through its normal Control signals.
const NameProperty = preload("res://addons/mujoco_editor/source_name_property.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const F = preload("res://authoring_fixtures.gd")
var plugin: EditorPlugin
var checks: Array[Dictionary] = []
var world: Node
var other: Node
var root: Node
var identity := ""
var timeline: UndoRedo

func check(ok: bool, label: String) -> void:
	checks.append({"name":label, "passed":ok})
	if not ok: print("FAIL ", label)

func frames(count := 2) -> void:
	for index in count: await plugin.get_tree().process_frame

func settle() -> bool:
	var until := Time.get_ticks_msec() + 60000
	while Time.get_ticks_msec() < until:
		if plugin.author_model_ready(world, true) and plugin.author_model_ready(other, true): return true
		await plugin.get_tree().process_frame
	check(false, "name widget source/preview settles")
	return false

func body() -> Node:
	return world.author_scene.nodes.get(identity)

func property() -> EditorProperty:
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(body())
	EditorInterface.inspect_object(body())
	await frames()
	for control in EditorInterface.get_inspector().find_children("*", "EditorProperty", true, false):
		if control is NameProperty and control.get_edited_property() == "mjcf/name": return control
	check(false, "actual Inspector constructs the production completed-text source-name widget")
	return null

func begin(editor: EditorProperty, value: String) -> void:
	# This is a headless widget signal test, never a claim of native keyboard input.
	editor.edit.focus_entered.emit()
	editor.edit.text = value
	editor.edit.text_changed.emit(value)

func observe(editor: EditorProperty, events: Array) -> void:
	editor.property_changed.connect(func(key, value, field, changing): events.append({"key":key,"value":value,"field":field,"changing":changing}))

func valid_completion(mode: String) -> void:
	var editor := await property()
	if editor == null: return
	var before: Dictionary = world.world_design.author_snapshot()
	var foreign: Dictionary = other.world_design.author_snapshot()
	var count := timeline.get_history_count()
	var active := timeline.get_current_action()
	var serial: int = world.author_scene.compiler.serial
	var events := []
	observe(editor, events)
	var label := "widget_" + mode
	begin(editor, label)
	await frames(4)
	check(world.world_design.matches_author_snapshot(before) and other.world_design.matches_author_snapshot(foreign)
		and timeline.get_history_count() == count and world.author_scene.compiler.serial == serial and events.is_empty(),
		"local %s typing changes no source, history, foreign World or compiler job" % mode)
	match mode:
		"enter": editor.edit.text_submitted.emit(label)
		"focus_exit": editor.edit.focus_exited.emit()
		"save_flush": plugin._apply_changes()
	await settle()
	check(world.world_design.source_name(identity) == label and events.size() == 1
		and timeline.get_current_action() == active + 1 and timeline.get_history_count() == active + 2
		and other.world_design.matches_author_snapshot(foreign),
		"%s completion emits once through native Inspector history to the captured source target" % mode)
	timeline.undo()
	await settle()
	check(world.world_design.matches_author_snapshot(before), "%s native Undo restores the complete author snapshot" % mode)

func escape_and_invalid() -> void:
	var editor := await property()
	if editor == null: return
	var before: Dictionary = world.world_design.author_snapshot()
	var count := timeline.get_history_count()
	var serial: int = world.author_scene.compiler.serial
	var events := []
	observe(editor, events)
	begin(editor, "discard_widget_draft")
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE; escape.pressed = true
	editor.edit.gui_input.emit(escape)
	await frames()
	check(world.world_design.matches_author_snapshot(before) and events.is_empty() and timeline.get_history_count() == count
		and world.author_scene.compiler.serial == serial and editor.edit.text == world.world_design.source_name(identity),
		"Escape discards local text without source, native history, compiler jobs or successful completion")
	begin(editor, "")
	editor.edit.text_submitted.emit("")
	check(world.world_design.matches_author_snapshot(before) and events.is_empty() and timeline.get_history_count() == count
		and editor.edit.text.is_empty() and editor.status.visible and not editor.status.text.is_empty(),
		"invalid completed name preserves the source and local correction text with a visible error")
	editor.edit.gui_input.emit(escape)

func stale_case(mode: String) -> void:
	var editor := await property()
	if editor == null: return
	var target: Node = body()
	var group: Node = world.author_group_view("group_a")
	var original: Resource = world.world_design
	var before: Dictionary = original.author_snapshot()
	var foreign: Dictionary = other.world_design.author_snapshot()
	var old_parent: Node = target.get_parent()
	var old_owner: Node = target.owner
	var old_index := target.get_index()
	var events := []
	observe(editor, events)
	var text := "stale_widget_" + mode
	begin(editor, text)
	match mode:
		"resource":
			var replacement := Author.new()
			replacement.restore_author(before)
			world.world_design = replacement
		"entity": target.entity_id = F.first(world.author_scope_snapshot("group_a"), "body", "child").id
		"group": group.group_id = "group_b"
		"deleted": old_parent.remove_child(target)
		"history":
			var undo := plugin.get_undo_redo()
			undo.create_action("External native history while a source-name draft is open", UndoRedo.MERGE_DISABLE, root)
			undo.add_do_method(world, "set_meta", "name_widget_history_probe", true)
			undo.add_undo_method(world, "remove_meta", "name_widget_history_probe")
			undo.commit_action()
		"external_same_name":
			var result: Dictionary = world.apply_scoped_author_command("group_a", {"op":"rename", "id":identity,"name":text})
			check(result.get("error", "").is_empty(), "external same-name source edit uses the production World command")
	var accepted: Dictionary = world.world_design.author_snapshot()
	var count := timeline.get_history_count()
	if is_instance_valid(editor): editor.edit.text_submitted.emit(text)
	check(world.world_design.matches_author_snapshot(accepted) and other.world_design.matches_author_snapshot(foreign)
		and events.is_empty() and timeline.get_history_count() == count,
		"stale %s fence prevents source/foreign mutation and spurious successful native completion" % mode)
	match mode:
		"resource": world.world_design = original
		"entity": target.entity_id = identity
		"group": group.group_id = "group_a"
		"deleted":
			old_parent.add_child(target); old_parent.move_child(target, old_index)
			target.owner = old_owner; F.own(target, root)
		"history", "external_same_name": timeline.undo()
	await settle()
	check(original.matches_author_snapshot(before), "stale %s cleanup preserves the original complete authority" % mode)

func run(editor: EditorPlugin) -> void:
	plugin = editor
	await frames(30)
	EditorInterface.open_scene_from_path("res://CanonicalAuthor.tscn")
	var until := Time.get_ticks_msec() + 60000
	while Time.get_ticks_msec() < until:
		root = EditorInterface.get_edited_scene_root()
		if root and root.scene_file_path == "res://CanonicalAuthor.tscn": break
		await frames(1)
	world = root.get_node("WorldA"); other = root.get_node("WorldB")
	await settle()
	identity = F.first(world.author_scope_snapshot("group_a"), "body", "root").id
	timeline = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(root))
	for mode in ["enter", "focus_exit", "save_flush"]: await valid_completion(mode)
	await escape_and_invalid()
	for mode in ["resource", "entity", "group", "deleted", "history", "external_same_name"]: await stale_case(mode)
	EditorInterface.get_selection().clear(); EditorInterface.inspect_object(null)
	await settle()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_AUTHORING_NAME_WIDGET_RESULT ", JSON.stringify({"checks":checks,"failed":failed,
		"method":"production Inspector Control signals headlessly; actual keyboard/focus/save/reopen is a separate GUI gate"}))
	plugin.get_tree().quit(1 if failed else 0)
