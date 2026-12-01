@tool
extends EditorProperty
## Completed identifiers use the Inspector's native action, including Ctrl+S.
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var plugin: EditorPlugin
var edit := LineEdit.new()
var status := Label.new()
var draft := {}
var updating := false
var committing := false
var closing := false

func _init() -> void:
	var box := VBoxContainer.new(); add_child(box); box.add_child(edit); box.add_child(status)
	edit.name = "MjcfSceneName"; edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.tooltip_text = "Enter 或移开焦点后写回 MJCF；Escape 取消名称草稿。"
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; status.add_theme_color_override("font_color",Color(1,.4,.35)); status.hide()
	add_focusable(edit)
	edit.focus_entered.connect(_begin)
	edit.text_changed.connect(func(_text):
		if updating or committing: return
		if draft.is_empty(): _begin()
		_message(""))
	edit.text_submitted.connect(func(_text): _commit())
	edit.focus_exited.connect(_commit)
	edit.gui_input.connect(func(event):
		if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE: _cancel(); edit.accept_event())

func _set_read_only(value: bool) -> void:
	edit.editable = not value

func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE: closing = false
	if what in [NOTIFICATION_EXIT_TREE,NOTIFICATION_PREDELETE]: closing = true; draft.clear()

func _update_property() -> void:
	if committing or closing: return
	edit.editable = not is_read_only()
	if not is_instance_valid(get_edited_object()): return
	if not draft.is_empty():
		if _target(): return
		draft.clear(); _message("名称草稿已取消：目标或源文档发生变化。")
	var value: Variant = get_edited_object().get(get_edited_property())
	updating = true; edit.text = value if value is String else ""; updating = false

func _history(host: Node) -> Dictionary:
	var manager: Variant = plugin.get_undo_redo()
	var identity: int = manager.get_object_history_id(host)
	var history: Variant = manager.get_history_undo_redo(identity)
	return {"id":identity,"version":int(history.get_version()) if history else 0}

func _begin() -> void:
	if updating or closing or is_read_only() or not draft.is_empty() or not is_instance_valid(plugin): return
	var node: Variant = get_edited_object()
	if not is_instance_valid(node) or not node.is_inside_tree() or not node.has_method("scene_author_kind"): return
	var host: Variant = node.author_document_host()
	if not is_instance_valid(host) or not host.get("canonical_authoring") or not host.world_design: return
	var value: Variant = node.get(get_edited_property())
	if not value is String: return
	draft = {"node":weakref(node),"host":weakref(host),"source":weakref(host.world_design),"script":weakref(node.get_script()),"id":str(node.scene_id),"instance":str(host.design_instance_id),"before":host.world_design.author_snapshot(),"name":value,"history":_history(host)}
	_message("")

func _target() -> Node:
	if draft.is_empty() or closing or not is_instance_valid(plugin): return null
	var node: Variant = draft.node.get_ref(); var host: Variant = draft.host.get_ref(); var source: Variant = draft.source.get_ref()
	if not is_instance_valid(node) or not node.is_inside_tree() or node.is_queued_for_deletion() or get_edited_object() != node: return null
	if EditorInterface.get_inspector().get_edited_object() != node or node.get_script() != draft.script.get_ref(): return null
	if not is_instance_valid(host) or not host.is_inside_tree() or host.is_queued_for_deletion() or not is_instance_valid(source): return null
	if node.author_document_host() != host or str(node.scene_id) != draft.id or host.world_design != source or str(host.design_instance_id) != draft.instance: return null
	if not source.matches_author_snapshot(draft.before) or _history(host) != draft.history: return null
	return node

func _commit() -> bool:
	if draft.is_empty() or committing or closing: return true
	if is_read_only(): _cancel(); return true
	var node := _target()
	if not node: _cancel("名称草稿已取消：目标或源文档发生变化。"); return true
	if edit.text == draft.name: draft.clear(); _update_property(); return true
	var host: Node = draft.host.get_ref()
	var command := {"op":"scene_rename_sky" if node.scene_author_kind() == "sky" else "scene_rename_light","id":draft.id,"name":edit.text}
	var result: Dictionary = host.author_command_candidate("",command)
	if not str(result.get("error","")).is_empty(): _message(str(result.error)); return false
	var accepted: String = str(Xml.find(result.after.tree,draft.id).get("attrs",{}).get("name",""))
	draft.clear(); committing = true; emit_changed(get_edited_property(),accepted); committing = false; _update_property(); return true

func _cancel(message := "") -> void:
	draft.clear(); _update_property(); _message(message)

func _message(value: String) -> void:
	status.text = value; status.visible = not value.is_empty()

func flush_for_scene(root: Node) -> bool:
	if draft.is_empty(): return true
	var node: Variant = draft.node.get_ref()
	if not is_instance_valid(node) or (node != root and not root.is_ancestor_of(node)): _cancel(); return true
	return _commit()
