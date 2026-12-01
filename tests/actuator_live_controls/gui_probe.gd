@tool
extends "res://author_gui_probe.gd"
## Read-only observations plus scroll, screenshot and orderly test shutdown.
const DetailObserver = preload("res://actuator_authoring_gui_probe.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
var detail_observer := DetailObserver.new()

func run(editor: EditorPlugin) -> void:
	plugin = editor
	for unused in 30: await plugin.get_tree().process_frame
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--probe-dir="): folder = arg.trim_prefix("--probe-dir=")
	DirAccess.make_dir_recursive_absolute(folder)
	EditorInterface.open_scene_from_path("res://GuiAuthor.tscn")
	plugin.reveal_scope(0)
	EditorInterface.set_main_screen_editor("3D")
	plugin.get_tree().process_frame.connect(tick)

func item_path(item: TreeItem) -> Array:
	var result := []
	while item:
		if not item.get_text(0).is_empty(): result.push_front(item.get_text(0))
		item = item.get_parent()
	return result

func tree_items(tree: Tree, item: TreeItem, output: Array) -> void:
	if not item: return
	var area := tree.get_item_area_rect(item)
	area.position += tree.get_screen_transform().origin
	output.append({"text":item.get_text(0),"path":item_path(item),"selected":item.is_selected(0),"rect":[area.position.x,area.position.y,area.size.x,area.size.y],"tree_rect":rect(tree)})
	for child in item.get_children(): tree_items(tree, child, output)

func scroll_path(node: Node, desired: Array) -> bool:
	if node is Tree and node.is_visible_in_tree():
		var queue := [node.get_root()]
		while not queue.is_empty():
			var item: TreeItem = queue.pop_back()
			if not item: continue
			var path := item_path(item)
			if path.size() >= desired.size() and path.slice(path.size() - desired.size()) == desired:
				var parent := item.get_parent()
				while parent:
					parent.collapsed = false
					parent = parent.get_parent()
				for unused in 2: await plugin.get_tree().process_frame
				node.scroll_to_item(item, true)
				for unused in 2: await plugin.get_tree().process_frame
				return true
			queue.append_array(item.get_children())
	for child in node.get_children():
		if await scroll_path(child, desired): return true
	return false

func live_state(view: Node) -> Dictionary:
	var result := {"instance":view.get_instance_id(),"visible":view.is_visible_in_tree(),"processing":view.is_processing(),"source_id":view.get("_source_id"),"target":view.get("_target"),"identity":view.get("_identity"),"generation":view.generation,"reads_sent":view.reads_sent,"writes_sent":view.writes_sent,"read_request":view.read_request,"write_request":view.write_request,"confirmed_value":view.confirmed_value,"last_result":view.last_result.duplicate(true),"controls":{}}
	for key in ["target_picker", "value_edit", "control_slider", "apply_button", "confirmed_label", "status_label"]:
		var control: Control = view.get(key)
		result.controls[key] = detail_observer.field_state(control)
		if control is Label: result.controls[key].text = control.text
		if control is Range: result.controls[key].merge({"value":control.value,"min":control.min_value,"max":control.max_value,"step":control.step})
	return result

func tick() -> void:
	if busy or not is_instance_valid(plugin): return
	elapsed += plugin.get_process_delta_time()
	if elapsed < .1: return
	elapsed = 0
	busy = true
	var request := folder.path_join("request.json")
	if FileAccess.file_exists(request):
		var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(request))
		DirAccess.remove_absolute(request)
		if value is Dictionary:
			if value.get("quit", false):
				EditorInterface.stop_playing_scene()
				for unused in 10: await plugin.get_tree().process_frame
				plugin.get_tree().process_frame.disconnect(tick)
				plugin.get_tree().quit()
				return
			if value.has("scroll_path"): await scroll_path(EditorInterface.get_base_control(), value.scroll_path)
			if value.has("scroll_control"):
				var matches := EditorInterface.get_inspector().find_children(str(value.scroll_control), "Control", true, false)
				if not matches.is_empty(): EditorInterface.get_inspector().ensure_control_visible(matches[0])
			if value.has("capture"): capture_windows(plugin.get_tree().root, str(value.capture))
			completed_request = str(value.get("id", ""))
	var data := {"completed_request":completed_request,"rows":[],"controls":[],"fields":{},"forms":[],"collections":[],"models":[],"selected":[],"windows":[],"history":{},"playing":EditorInterface.is_playing_scene(),"debugger_worlds":plugin.author_debugger.worlds.duplicate(true),"runtime_targets":plugin.author_debugger.runtime_targets(),"actuator_requests":plugin.author_debugger.actuator_requests.duplicate(true),"editor_physics_setting":ProjectSettings.get_setting("physics/3d/physics_engine", "default"),"editor_checked_native_api":PhysicsServer3D.has_method("scene_actuator_access")}
	controls(EditorInterface.get_base_control(), data.controls, data.rows, data.fields)
	for window in visible_windows(plugin.get_tree().root):
		var focused: Control = window.gui_get_focus_owner()
		var hovered: Control = window.gui_get_hovered_control()
		data.windows.append({"id":window.get_window_id(),"native":DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE, window.get_window_id()),"position":[window.position.x,window.position.y],"size":[window.size.x,window.size.y],"focus_owner":str(focused.get_path()) if is_instance_valid(focused) else "","hovered":str(hovered.get_path()) if is_instance_valid(hovered) else ""})
	for node in EditorInterface.get_selection().get_selected_nodes(): data.selected.append(str(node.get_path()))
	for form in EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false):
		var observed: Dictionary = detail_observer.form_state(form)
		observed.live = live_state(form.live_section)
		data.forms.append(observed)
	var scene := EditorInterface.get_edited_scene_root()
	if scene:
		var history: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(scene))
		if history: data.history = {"version":history.get_version(),"count":history.get_history_count(),"action":history.get_current_action()}
		for node in plugin.all_nodes(scene):
			if node is MjModelInstance and node.design:
				var manager: Variant = node.author_scene
				data.models.append({"name":str(node.name),"instance_id":node.design_instance_id,"ready":plugin.author_model_ready(node),"pending":node.author_command_pending,"error":node.design.validation_error,"source_digest":Artifact.digest(node.design.author_snapshot()),"initial_controls":node.design.initial_controls.duplicate(true),"compiler_requests":manager.compiler.serial if manager and manager.compiler else 0,"candidate_requests":node._author_candidate_serial,"actuators":node.author_scope_snapshot().get("actuators", [])})
			if node is Collection:
				var model: Node = node.collection_model()
				data.collections.append({"path":str(node.get_path()),"model":str(model.name) if model else "","selected_id":node.selected_id})
	var output := FileAccess.open(folder.path_join("state.tmp"), FileAccess.WRITE)
	output.store_string(JSON.stringify(data, "", false, true))
	output.close()
	DirAccess.rename_absolute(folder.path_join("state.tmp"), folder.path_join("state.json"))
	busy = false
