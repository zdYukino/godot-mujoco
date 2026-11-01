@tool
extends EditorProperty
## Source identifiers commit as completed text; native Inspector owns Undo.
const Commands = preload("res://addons/godot_mujoco/model/author_commands.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var plugin: EditorPlugin
var edit := LineEdit.new()
var status := Label.new()
var draft := {}
var updating := false
var committing := false
var closing := false

func _init() -> void:
	var box := VBoxContainer.new()
	add_child(box)
	box.add_child(edit); box.add_child(status)
	edit.name = "MjcfSourceName"
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.tooltip_text = "Enter 或移开焦点后写回 MJCF；Escape 取消名称草稿。"
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.add_theme_color_override("font_color", Color(1, .4, .35))
	status.hide()
	add_focusable(edit)
	edit.focus_entered.connect(_begin_draft)
	edit.text_changed.connect(_text_changed)
	edit.text_submitted.connect(func(_value): _commit())
	edit.focus_exited.connect(_commit)
	edit.gui_input.connect(_edit_input)

func _set_read_only(value: bool) -> void:
	edit.editable = not value

func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE: closing = false
	if what in [NOTIFICATION_EXIT_TREE, NOTIFICATION_PREDELETE]:
		closing = true; draft.clear()

func _update_property() -> void:
	if committing or closing: return
	edit.editable = not is_read_only()
	if not is_instance_valid(get_edited_object()): return
	if not draft.is_empty():
		if _target() != null: return # Publication must not overwrite active text.
		draft.clear()
		_message("名称草稿已取消：目标或源文档发生变化。")
	var value: Variant = get_edited_object().get(get_edited_property())
	updating = true
	edit.text = value if value is String else ""
	updating = false

func _history(node: Node) -> Dictionary:
	var manager: Variant = plugin.get_undo_redo()
	var identity: int = manager.get_object_history_id(node)
	var history: Variant = manager.get_history_undo_redo(identity)
	return {"id":identity, "version":int(history.get_version()) if history else 0}

func _begin_draft() -> void:
	if updating or closing or is_read_only() or not draft.is_empty(): return
	var node: Variant = get_edited_object()
	if not is_instance_valid(node) or not node.is_inside_tree() or not node.has_method("author_model") or not is_instance_valid(plugin): return
	var model: Variant = node.author_model()
	var source: Variant = model.get("design") if is_instance_valid(model) else null
	var value: Variant = node.get(get_edited_property())
	if not source is Resource or not value is String: return
	var host: Variant = node.author_document_host()
	if not is_instance_valid(host): return
	var group: String = str(model.group_id) if model.has_method("is_canonical_group") and model.is_canonical_group() else ""
	draft = {"node":weakref(node), "model":weakref(model), "host":weakref(host), "source":weakref(source), "script":weakref(node.get_script()), "id":str(node.entity_id), "instance":str(model.design_instance_id), "group":group, "before":source.author_snapshot(), "name":value, "history":_history(node)}
	_message("")

func _target() -> Node:
	if draft.is_empty() or closing or not is_instance_valid(plugin): return null
	var node: Variant = draft.node.get_ref()
	var model: Variant = draft.model.get_ref()
	var source: Variant = draft.source.get_ref()
	var host: Variant = draft.host.get_ref()
	if not is_instance_valid(source) or not source is Resource: return null
	if not is_instance_valid(node) or node.is_queued_for_deletion() or not node.is_inside_tree() or get_edited_object() != node: return null
	if EditorInterface.get_inspector().get_edited_object() != node or node.get_script() != draft.script.get_ref(): return null
	if not is_instance_valid(model) or model.is_queued_for_deletion() or not is_instance_valid(host) or host.is_queued_for_deletion(): return null
	if node.author_model() != model or node.author_document_host() != host or str(node.entity_id) != draft.id: return null
	if model.get("design") != source or str(model.design_instance_id) != draft.instance or not source.matches_author_snapshot(draft.before): return null
	var group: String = str(model.group_id) if model.has_method("is_canonical_group") and model.is_canonical_group() else ""
	if group != draft.group or _history(node) != draft.history: return null
	return node

func _text_changed(_value: String) -> void:
	if updating or committing: return
	if draft.is_empty(): _begin_draft()
	_message("")

func _commit() -> bool:
	if draft.is_empty() or committing or closing: return true
	if is_read_only():
		_cancel("名称草稿已取消：目标当前只读。"); return true
	var node := _target()
	if node == null:
		_cancel("名称草稿已取消：目标或源文档发生变化。")
		return true
	if edit.text == draft.name:
		draft.clear(); _update_property(); return true
	var command := {"op":"rename", "id":draft.id, "name":edit.text}
	var host: Node = draft.host.get_ref()
	var source: Resource = draft.source.get_ref()
	var scope: String = "@world" if host == draft.model.get_ref() and host.has_method("author_document") else draft.group
	var result: Dictionary = host.author_command_candidate(scope, command) if host.has_method("author_command_candidate") and host.get("canonical_authoring") else Commands.execute(source, command)
	if not str(result.get("error", "")).is_empty():
		_message(str(result.error)); return false
	var accepted: String = str(Xml.find(result.after.tree, draft.id).get("attrs", {}).get("name", ""))
	if accepted == draft.name:
		draft.clear(); _update_property(); return true
	draft.clear(); committing = true
	emit_changed(get_edited_property(), accepted)
	committing = false
	_update_property()
	return true

func _cancel(message := "") -> void:
	draft.clear()
	_update_property()
	_message(message)

func _message(value: String) -> void:
	status.text = value; status.visible = not value.is_empty()

func _edit_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_cancel(); edit.accept_event()

func flush_for_scene(root: Node) -> bool:
	if draft.is_empty(): return true
	var node: Variant = draft.node.get_ref()
	if not is_instance_valid(node) or (node != root and not root.is_ancestor_of(node)):
		_cancel(); return true
	return _commit()
