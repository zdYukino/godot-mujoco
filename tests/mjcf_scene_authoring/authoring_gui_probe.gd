@tool
extends "res://author_gui_probe.gd"
## Observe the real editor. Requests are limited to scrolling, capture and quit.
const F = preload("res://authoring_fixtures.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
var previous_observation_usec := 0

func run(editor: EditorPlugin) -> void:
	plugin = editor
	var scene_path := "res://CanonicalAuthor.tscn"
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--probe-dir="): folder = argument.trim_prefix("--probe-dir=")
		if argument.begins_with("--authoring-scene="): scene_path = argument.trim_prefix("--authoring-scene=")
	DirAccess.make_dir_recursive_absolute(folder)
	for frame in 30: await plugin.get_tree().process_frame
	EditorInterface.open_scene_from_path(scene_path)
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
	output.append({"text":item.get_text(0), "path":item_path(item), "selected":item.is_selected(0),
		"rect":[area.position.x, area.position.y, area.size.x, area.size.y], "tree_rect":rect(tree)})
	for child in item.get_children(): tree_items(tree, child, output)

func path_matches(path: Array, desired: Array) -> bool:
	return path.size() >= desired.size() and path.slice(path.size() - desired.size()) == desired

func scroll_path(node: Node, desired: Array) -> bool:
	if node is Tree and node.is_visible_in_tree():
		var items := [node.get_root()]
		while not items.is_empty():
			var item: TreeItem = items.pop_back()
			if not item: continue
			if path_matches(item_path(item), desired):
				var parent := item.get_parent()
				while parent:
					parent.collapsed = false
					parent = parent.get_parent()
				for frame in 2: await plugin.get_tree().process_frame
				node.scroll_to_item(item, true)
				for frame in 2: await plugin.get_tree().process_frame
				return true
			items.append_array(item.get_children())
	for child in node.get_children():
		if await scroll_path(child, desired): return true
	return false

func choices(control: OptionButton) -> Array:
	var result := []
	if not is_instance_valid(control): return result
	for index in control.item_count:
		result.append({"name":control.get_item_text(index), "id":control.get_item_metadata(index)})
	return result

func observed_button(control: Control) -> Dictionary:
	return {"name":str(control.name), "rect":rect(control), "visible":control.is_visible_in_tree()}

func transform_values(value: Transform3D) -> Array:
	return [value.basis.x.x,value.basis.x.y,value.basis.x.z,value.basis.y.x,value.basis.y.y,value.basis.y.z,
		value.basis.z.x,value.basis.z.y,value.basis.z.z,value.origin.x,value.origin.y,value.origin.z]

func tick() -> void:
	if busy or not is_instance_valid(plugin): return
	elapsed += plugin.get_process_delta_time()
	if elapsed < .15: return
	elapsed = 0.0
	busy = true
	var observation_started := Time.get_ticks_usec()
	var request := folder.path_join("request.json")
	if FileAccess.file_exists(request):
		var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(request))
		DirAccess.remove_absolute(request)
		if value is Dictionary:
			if value.get("quit", false):
				plugin.get_tree().process_frame.disconnect(tick)
				plugin.get_tree().quit()
				return
			if value.has("scroll_path"): await scroll_path(EditorInterface.get_base_control(), value.scroll_path)
			if value.has("scroll_property"):
				for property in EditorInterface.get_inspector().find_children("*", "EditorProperty", true, false):
					if str(property.get_edited_property()) == str(value.scroll_property):
						EditorInterface.get_inspector().ensure_control_visible(property)
			if value.has("scroll_control"):
				var matches := EditorInterface.get_inspector().find_children(str(value.scroll_control), "Control", true, false)
				if not matches.is_empty(): EditorInterface.get_inspector().ensure_control_visible(matches[0])
			if value.has("capture"): capture_windows(plugin.get_tree().root, str(value.capture))
			completed_request = str(value.get("id", ""))
	var data := {"completed_request":completed_request, "worlds":[], "groups":[], "forms":[],
		"rows":[], "fields":{}, "controls":[], "windows":[], "dialogs":[], "panel_buttons":[], "history":{},
		"observation_started_usec":observation_started, "previous_observation_usec":previous_observation_usec}
	controls(EditorInterface.get_base_control(), data.controls, data.rows, data.fields)
	var controls_completed := Time.get_ticks_usec()
	var focused: Control = EditorInterface.get_base_control().get_viewport().gui_get_focus_owner()
	data.focus = {"class":focused.get_class(), "path":str(focused.get_path())} if is_instance_valid(focused) else {}
	data.inspector_rect = rect(EditorInterface.get_inspector())
	for window in visible_windows(plugin.get_tree().root):
		var window_focus: Control = window.gui_get_focus_owner()
		data.windows.append({"id":window.get_window_id(),
			"native":DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE, window.get_window_id()),
			"focus":window.has_focus(),
			"focus_owner":{"class":window_focus.get_class(), "path":str(window_focus.get_path())} if is_instance_valid(window_focus) else {},
			"position":[window.position.x,window.position.y], "size":[window.size.x,window.size.y]})
	var root := EditorInterface.get_edited_scene_root()
	if root:
		data.scene_root_instance = root.get_instance_id()
		var timeline: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(root))
		if timeline:
			var actions := []
			for index in timeline.get_history_count(): actions.append(timeline.get_action_name(index))
			data.history = {"version":timeline.get_version(), "count":timeline.get_history_count(), "undo":timeline.has_undo(),
				"redo":timeline.has_redo(), "current":timeline.get_current_action(), "actions":actions}
		for node in plugin.all_nodes(root):
			if node is World and node.canonical_authoring and node.world_design:
				var manager: Variant = node.author_scene
				data.worlds.append({"name":str(node.name), "document":node.world_design.document_id,
					"resource":node.world_design.get_instance_id(), "ready":plugin.author_model_ready(node),
					"pending":node.author_command_pending, "error":node.last_error,
					"manager":manager.get_instance_id() if manager else 0,
					"compiler_requests":manager.compiler.serial if manager and manager.compiler else 0,
					"snapshot":node.world_design.author_snapshot()})
			if node is Model and not node.group_id.is_empty() and node.design:
				var document_host: Node = node.author_document_host()
				if not is_instance_valid(document_host) or document_host.author_group_view(node.group_id) != node or node.is_queued_for_deletion(): continue
				var stage: Dictionary = node.author_scope_snapshot()
				var entities := []
				for item in stage.entities:
					var view: Variant = node.author_scene.nodes.get(item.id) if node.author_scene else null
					entities.append({"id":item.id, "name":item.name, "kind":item.kind, "attrs":item.attrs,
						"node":str(view.name) if is_instance_valid(view) else ""})
					if is_instance_valid(view):
						entities[-1].world_pose = transform_values(document_host.global_transform.affine_inverse() * view.global_transform)
					if item.kind == "geom" and is_instance_valid(view):
						var visual: Variant = view.get_node_or_null("_Visual")
						if visual is MeshInstance3D:
							entities[-1].visual = {"node":visual.get_instance_id(),
								"mesh":visual.mesh.get_instance_id() if visual.mesh else 0,
								"material":visual.material_override.get_instance_id() if visual.material_override else 0}
				data.groups.append({"world":str(node.author_document_host().name), "name":str(node.name),
					"group_id":node.group_id, "document":node.design.document_id, "resource":node.design.get_instance_id(),
					"node_instance":node.get_instance_id(), "instance":node.design_instance_id,
					"pose":var_to_str(node.transform), "source_group":node.design.group(node.group_id),
					"manager":node.author_scene.get_instance_id() if node.author_scene else 0,
					"entities":entities, "actuators":stage.actuators, "joint_ids":stage.entities.filter(func(item): return item.kind == "joint").map(func(item): return item.id)})
				var manual_nodes: Array = node.find_children("ManualAttachment", "Node3D", true, false)
				var manual: Node3D = manual_nodes[0] if not manual_nodes.is_empty() else null
				data.groups[-1].manual_count = manual_nodes.size()
				data.groups[-1].manual = {"node":manual.get_instance_id(), "pose":transform_values(manual.transform),
					"script":manual.get_script().resource_path, "payload":manual.get("payload"),
					"owner":manual.owner.get_instance_id() if manual.owner else 0,
					"owner_name":str(manual.owner.name) if manual.owner else ""} if is_instance_valid(manual) else {}
	var source_completed := Time.get_ticks_usec()
	for form in EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false):
		if not form.get_script(): continue
		var collection: Variant = form.collection
		if not is_instance_valid(collection) or not collection.has_method("collection_model"): continue
		var model: Node = collection.collection_model()
		if not is_instance_valid(model): continue
		data.forms.append({"group_id":model.group_id, "world":str(model.author_document_host().name),
			"selected_id":collection.selected_id, "joint_choices":choices(form.joint_picker),
			"new_joint_choices":choices(form._new_joint), "new_visible":form._new_form.is_visible_in_tree(),
			"add_button":observed_button(form.add_button)})
	var selected := []
	for node in EditorInterface.get_selection().get_selected_nodes(): selected.append(str(node.name))
	data.selected = selected
	var inspected: Object = EditorInterface.get_inspector().get_edited_object()
	data.inspected = {"name":str(inspected.name) if inspected is Node else "",
		"id":str(inspected.entity_id) if inspected is Node and inspected.has_method("author_kind") else ""}
	var target: Variant = plugin.panel.document_target
	data.panel_target = str(target.name) if is_instance_valid(target) else ""
	for button in plugin.panel.find_children("*", "Button", true, false):
		data.panel_buttons.append({"text":button.text, "rect":rect(button), "visible":button.is_visible_in_tree()})
	for dialog in plugin.get_tree().root.find_children("*", "EditorFileDialog", true, false):
		if dialog.visible: data.dialogs.append({"title":dialog.title, "directory":dialog.current_dir,
			"cancel":rect(dialog.get_cancel_button()), "ok":rect(dialog.get_ok_button())})
	data.confirmations = []
	for dialog in plugin.get_tree().root.find_children("*", "ConfirmationDialog", true, false):
		if dialog.visible and not dialog is EditorFileDialog:
			data.confirmations.append({"title":dialog.title, "ok":rect(dialog.get_ok_button()), "cancel":rect(dialog.get_cancel_button())})
	var output := FileAccess.open(folder.path_join("state.tmp"), FileAccess.WRITE)
	var inspection_completed := Time.get_ticks_usec()
	var serialized := JSON.stringify(data)
	var serialization_completed := Time.get_ticks_usec()
	output.store_string(serialized)
	output.close()
	DirAccess.rename_absolute(folder.path_join("state.tmp"), folder.path_join("state.json"))
	previous_observation_usec = Time.get_ticks_usec() - observation_started
	var timing_path := folder.path_join("observation-timings.jsonl")
	var timing := FileAccess.open(timing_path, FileAccess.READ_WRITE if FileAccess.file_exists(timing_path) else FileAccess.WRITE)
	timing.seek_end()
	timing.store_line(JSON.stringify({"started_usec":observation_started, "total_usec":previous_observation_usec,
		"controls_usec":controls_completed - observation_started, "source_usec":source_completed - controls_completed,
		"inspection_usec":inspection_completed - source_completed, "serialization_usec":serialization_completed - inspection_completed,
		"write_usec":Time.get_ticks_usec() - serialization_completed, "characters":serialized.length(), "history":data.history}))
	timing.close()
	busy = false
