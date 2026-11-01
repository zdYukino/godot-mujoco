@tool
extends "res://author_gui_probe.gd"
## Read-only extension of node-authoring's existing rendered-control observer.
## Requests only scroll/capture, normal input events and process shutdown.
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
var key_events: Array[Dictionary] = []
var shortcut_cache: Dictionary = {}

func observed_key(event: InputEvent, origin := "focused Control.gui_input") -> void:
	if not event is InputEventKey: return
	var matches := {}
	for key in shortcut_cache:
		var shortcut: Shortcut = shortcut_cache[key]
		matches[key] = shortcut.matches_event(event)
	var focused: Control = EditorInterface.get_base_control().get_viewport().gui_get_focus_owner()
	key_events.append({"origin":origin, "text":event.as_text(), "keycode":event.keycode, "physical_keycode":event.physical_keycode, "unicode":event.unicode, "ctrl":event.ctrl_pressed, "meta":event.meta_pressed, "shift":event.shift_pressed, "pressed":event.pressed, "echo":event.echo, "focus":str(focused.get_path()) if is_instance_valid(focused) else "", "matches":matches})
	if key_events.size() > 100: key_events.pop_front()

func field_state(control: Control) -> Dictionary:
	var result := {"name":str(control.name), "rect":rect(control), "visible":control.is_visible_in_tree(), "instance":control.get_instance_id(), "focus":control.has_focus()}
	if control is LineEdit: result.merge({"text":control.text, "editable":control.editable, "placeholder":control.placeholder_text})
	if control is Button: result.merge({"text":control.text, "pressed":control.button_pressed, "disabled":control.disabled})
	if control is OptionButton:
		var items := []
		for index in control.item_count: items.append({"text":control.get_item_text(index), "metadata":control.get_item_metadata(index), "id":control.get_item_id(index)})
		var popup: PopupMenu = control.get_popup()
		result.merge({"items":items, "selected":control.selected, "popup_visible":popup.visible, "popup_focused":popup.get_focused_item(), "popup_native":DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE, popup.get_window_id()) if popup.visible and popup.get_window_id() >= 0 else 0})
	return result

func form_state(form: Node) -> Dictionary:
	var result := {"instance":form.get_instance_id(), "rect":rect(form), "fields":{}, "controls":{}}
	result.binding = {"bound_id":form.get("_bound_id"), "layout_key":form.get("_layout_key"), "joint_key":form.get("_joint_key"), "collection_selected_id":form.collection.selected_id}
	for key in form.fields: result.fields[key] = field_state(form.fields[key])
	for key in ["search_box", "actuator_list", "add_button", "delete_button", "type_picker", "joint_picker", "advanced_toggle"]:
		var control: Variant = form.get(key)
		if is_instance_valid(control) and control is Control: result.controls[key] = field_state(control)
	result.items = []
	var list: ItemList = form.actuator_list
	for index in list.item_count:
		var area: Rect2 = list.get_item_rect(index); area.position += list.get_screen_transform().origin
		result.items.append({"text":list.get_item_text(index), "id":list.get_item_metadata(index), "selected":list.is_selected(index), "rect":[area.position.x,area.position.y,area.size.x,area.size.y]})
	result.extra = []
	for control in form.find_children("*", "Control", true, false):
		if control is LineEdit or control is Button: result.extra.append(field_state(control))
	result.labels = []
	for label in form.find_children("*", "Label", true, false):
		if label.is_visible_in_tree(): result.labels.append({"name":str(label.name), "text":label.text})
	var detail: Variant = form.get("_details")
	var addition: Variant = form.get("_new_form")
	result.selected_detail_visible = is_instance_valid(detail) and detail.is_visible_in_tree()
	result.new_form_visible = is_instance_valid(addition) and addition.is_visible_in_tree()
	var advanced: Variant = form.get("_advanced")
	result.advanced_visible = is_instance_valid(advanced) and advanced.is_visible_in_tree()
	return result

func tick() -> void:
	if busy or not is_instance_valid(plugin): return
	elapsed += plugin.get_process_delta_time()
	if elapsed < .15: return
	elapsed = 0.0; busy = true
	var request := folder.path_join("request.json")
	if FileAccess.file_exists(request):
		var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(request)); DirAccess.remove_absolute(request)
		if value is Dictionary:
			if value.has("input"): await play_inputs(value.input)
			if value.get("quit", false):
				plugin.get_tree().process_frame.disconnect(tick); plugin.get_tree().quit(); return
			if value.has("scroll"): scroll_tree(EditorInterface.get_base_control(), str(value.scroll))
			if value.has("scroll_control"):
				var targets := EditorInterface.get_inspector().find_children(str(value.scroll_control), "Control", true, false)
				if not targets.is_empty(): EditorInterface.get_inspector().ensure_control_visible(targets[0])
			if value.has("capture"): capture_windows(plugin.get_tree().root, str(value.capture))
			completed_request = str(value.get("id", ""))
	var rows := []; var cs := []; var fields := {}
	controls(EditorInterface.get_base_control(), cs, rows, fields)
	var data := {"completed_request":completed_request, "rows":rows, "controls":cs, "fields":fields, "forms":[], "models":[], "collections":[], "selected":[], "history":{}, "windows":[]}
	var focused: Control = EditorInterface.get_base_control().get_viewport().gui_get_focus_owner()
	data.focus = {"class":focused.get_class(), "path":str(focused.get_path()), "name":str(focused.name)} if is_instance_valid(focused) else {}
	if shortcut_cache.is_empty():
		var shortcuts: Variant = EditorInterface.get_editor_settings().get("shortcuts")
		if shortcuts is Array:
			for entry in shortcuts:
				if entry is Dictionary and ["undo", "redo", "delete", "remove", "duplicate"].any(func(key): return str(entry.get("name", "")).contains(key)):
					var shortcut: Variant = entry.get("shortcut")
					if shortcut is Shortcut: shortcut_cache[str(entry.name)] = shortcut
		for action in ["ui_undo", "ui_redo", "ui_graph_delete", "ui_graph_duplicate"]:
			if InputMap.has_action(action):
				var shortcut := Shortcut.new()
				shortcut.events = InputMap.action_get_events(action)
				shortcut_cache["InputMap/" + action] = shortcut
	if is_instance_valid(focused) and not focused.gui_input.is_connected(observed_key): focused.gui_input.connect(observed_key)
	data.key_events = key_events.duplicate(true)
	data.shortcuts = {}
	for key in shortcut_cache: data.shortcuts[key] = shortcut_cache[key].events.map(func(event): return event.as_text())
	data.editor_shortcut_methods = EditorInterface.get_editor_settings().get_method_list().filter(func(method): return str(method.name).contains("shortcut")).map(func(method): return str(method.name))
	data.editor_builtin_overrides = {}
	for action in ["ui_undo", "ui_redo"]:
		var settings := EditorInterface.get_editor_settings()
		data.editor_builtin_overrides[action] = settings.call("get_builtin_action_override", action).map(func(event): return event.as_text()) if settings.has_method("get_builtin_action_override") else "not exposed by pinned EditorSettings"
	data.buttons = []
	for control in EditorInterface.get_base_control().find_children("*", "BaseButton", true, false):
		if control.is_visible_in_tree(): data.buttons.append({"name":str(control.name), "path":str(control.get_path()), "text":control.text if control is Button else "", "tooltip":control.tooltip_text, "disabled":control.disabled, "rect":rect(control)})
	data.inspector_rect = rect(EditorInterface.get_inspector())
	data.dialogs = []
	for dialog in plugin.get_tree().root.find_children("*", "ConfirmationDialog", true, false):
		if dialog.visible: data.dialogs.append({"title":dialog.title, "ok":rect(dialog.get_ok_button()), "cancel":rect(dialog.get_cancel_button())})
	for form in EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false): data.forms.append(form_state(form))
	data.selected_details = []
	for node in EditorInterface.get_selection().get_selected_nodes():
		data.selected.append(str(node.name))
		data.selected_details.append({"id":node.get_instance_id(), "path":str(node.get_path()), "owner_id":node.owner.get_instance_id() if node.owner else 0, "script":node.get_script().resource_path if node.get_script() else ""})
	for window in visible_windows(plugin.get_tree().root):
		var window_focus: Control = window.gui_get_focus_owner()
		data.windows.append({"id":window.get_window_id(), "native":DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE, window.get_window_id()), "name":str(window.name), "focus":window.has_focus(), "focus_owner":{"class":window_focus.get_class(), "path":str(window_focus.get_path())} if is_instance_valid(window_focus) else {}, "position":[window.position.x,window.position.y], "size":[window.size.x,window.size.y]})
		var observer := Callable(self, "observed_key").bind("Window.window_input")
		if window.has_signal("window_input") and not window.is_connected("window_input", observer): window.connect("window_input", observer)
	var edited := EditorInterface.get_edited_scene_root()
	var inspected: Object = EditorInterface.get_inspector().get_edited_object()
	data.inspected = {"name":str(inspected.name) if inspected is Node else "", "class":inspected.get_class() if is_instance_valid(inspected) else "", "script":inspected.get_script().resource_path if is_instance_valid(inspected) and inspected.get_script() else ""}
	if edited:
		data.edited = {"id":edited.get_instance_id(), "path":str(edited.get_path())}
		var history: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(edited))
		if history: data.history = {"version":history.get_version(), "action":history.get_current_action(), "count":history.get_history_count(), "undo":history.has_undo(), "redo":history.has_redo()}
		for node in plugin.all_nodes(edited):
			if node is MjModelInstance and node.design:
				var manager: Variant = node.author_scene
				data.models.append({"name":str(node.name), "document":node.design.document_id, "instance":node.design_instance_id, "revision":node.design.revision, "validated":node.design.validated_revision, "ready":plugin.author_model_ready(node), "pending":node.author_command_pending, "error":node.last_error, "validation_error":node.design.validation_error, "author_digest":Artifact.digest(node.design.author_snapshot()), "actuators":node.design.actuators(), "initial_controls":node.design.initial_controls, "compiler_requests":manager.compiler.serial if manager and manager.compiler else 0, "candidate_requests":node._author_candidate_serial, "physical":node.design.cached_entities.filter(func(item): return item.kind in ["body", "joint", "geom"])})
			if node is Collection: data.collections.append({"id":node.get_instance_id(), "owner_id":node.owner.get_instance_id() if node.owner else 0, "name":str(node.name), "selected_id":node.selected_id, "model":str(node.collection_model().name) if node.collection_model() else "", "children":node.get_child_count(), "identity_transform":node.transform.is_equal_approx(Transform3D.IDENTITY)})
	var output := FileAccess.open(folder.path_join("state.tmp"), FileAccess.WRITE)
	output.store_string(JSON.stringify(data)); output.close()
	DirAccess.rename_absolute(folder.path_join("state.tmp"), folder.path_join("state.json"))
	busy = false
