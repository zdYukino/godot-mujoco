@tool
extends "res://author_gui_probe.gd"
## Read-only observer. Requests may scroll, capture owned Windows, or quit.
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
const DetailObserver = preload("res://actuator_authoring_gui_probe.gd")
var _detail := DetailObserver.new()

func encode(value: Variant) -> Variant:
	if value is Transform3D: return {"origin":encode(value.origin), "basis":[encode(value.basis.x),encode(value.basis.y),encode(value.basis.z)]}
	if value is Vector3: return [value.x,value.y,value.z]
	if value is Color: return [value.r,value.g,value.b,value.a]
	if value is Dictionary:
		var result := {}
		for key in value: result[str(key)] = encode(value[key])
		return result
	if value is Array:
		var result := []
		for item in value: result.append(encode(item))
		return result
	return value

func item_path(item: TreeItem) -> Array:
	var result := []
	while item:
		if not item.get_text(0).is_empty(): result.push_front(item.get_text(0))
		item = item.get_parent()
	return result

func tree_items(tree: Tree, item: TreeItem, output: Array) -> void:
	if not item: return
	var area := tree.get_item_area_rect(item); area.position += tree.get_screen_transform().origin
	var buttons := []
	for index in item.get_button_count(0):
		var button_area := tree.get_item_area_rect(item,0,index); button_area.position += tree.get_screen_transform().origin
		buttons.append({"index":index,"id":item.get_button_id(0,index),"tooltip":item.get_button_tooltip_text(0,index),"rect":[button_area.position.x,button_area.position.y,button_area.size.x,button_area.size.y]})
	output.append({"text":item.get_text(0), "path":item_path(item), "selected":item.is_selected(0), "rect":[area.position.x,area.position.y,area.size.x,area.size.y], "tree_rect":rect(tree),"buttons":buttons})
	for child in item.get_children(): tree_items(tree, child, output)

func scroll_path(node: Node, desired: Array) -> bool:
	if node is Tree and node.is_visible_in_tree():
		var queue := [node.get_root()]
		while not queue.is_empty():
			var item: TreeItem = queue.pop_back()
			if not item: continue
			var path := item_path(item)
			if path.size() >= desired.size() and path.slice(path.size()-desired.size()) == desired:
				var parent := item.get_parent()
				while parent: parent.collapsed = false; parent = parent.get_parent()
				for frame in 2: await plugin.get_tree().process_frame
				node.scroll_to_item(item, true)
				for frame in 2: await plugin.get_tree().process_frame
				return true
			queue.append_array(item.get_children())
	for child in node.get_children():
		if await scroll_path(child, desired): return true
	return false

func gizmo_plugin() -> Variant:
	for property in plugin.get_property_list():
		if property.name == "actuator_gizmo": return plugin.get("actuator_gizmo")
	return null

func tick() -> void:
	if busy or not is_instance_valid(plugin): return
	elapsed += plugin.get_process_delta_time()
	if elapsed < .15: return
	elapsed = 0; busy = true
	var request := folder.path_join("request.json")
	if FileAccess.file_exists(request):
		var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(request)); DirAccess.remove_absolute(request)
		if value is Dictionary:
			if value.get("quit", false): plugin.get_tree().process_frame.disconnect(tick); plugin.get_tree().quit(); return
			if value.has("boundary"): print("GMJ_ACTUATOR_GUI_BOUNDARY ",str(value.boundary))
			if value.has("scroll_path"): await scroll_path(EditorInterface.get_base_control(), value.scroll_path)
			if value.has("scroll_control"):
				var matches := EditorInterface.get_inspector().find_children(str(value.scroll_control), "Control", true, false)
				if not matches.is_empty(): EditorInterface.get_inspector().ensure_control_visible(matches[0])
			if value.has("capture"): capture_windows(plugin.get_tree().root, str(value.capture))
			completed_request = str(value.get("id", ""))
	var data := {"completed_request":completed_request, "models":[], "collections":[], "forms":[], "rows":[], "controls":[], "fields":{}, "windows":[],"popups":[], "selected":[], "history":{},"occluder":{},"foregrounds":{}}
	controls(EditorInterface.get_base_control(), data.controls, data.rows, data.fields)
	var focus: Control = plugin.get_viewport().gui_get_focus_owner()
	data.focus = {"class":focus.get_class(), "path":str(focus.get_path())} if is_instance_valid(focus) else {}
	data.inspector_rect = rect(EditorInterface.get_inspector())
	for window in visible_windows(plugin.get_tree().root):
		var focused: Control = window.gui_get_focus_owner()
		data.windows.append({"id":window.get_window_id(), "native":DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE,window.get_window_id()), "position":[window.position.x,window.position.y], "size":[window.size.x,window.size.y], "focus":window.has_focus(), "focus_owner":{"class":focused.get_class(),"path":str(focused.get_path())} if is_instance_valid(focused) else {}})
		if window is PopupMenu:
			var items := []
			for index in window.item_count: items.append({"index":index,"id":window.get_item_id(index),"text":window.get_item_text(index),"disabled":window.is_item_disabled(index),"separator":window.is_item_separator(index)})
			data.popups.append({"native":DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE,window.get_window_id()),"focused":window.get_focused_item(),"items":items})
	var scene := EditorInterface.get_edited_scene_root()
	var gizmos: Variant = gizmo_plugin()
	data.marker_api_available = is_instance_valid(gizmos)
	var viewport := EditorInterface.get_editor_viewport_3d(0)
	var camera := viewport.get_camera_3d()
	var offset: Vector2 = viewport.get_parent().get_screen_transform().origin
	data.viewport = {"origin":[offset.x,offset.y], "size":[viewport.size.x,viewport.size.y], "camera":encode(camera.global_transform) if camera else {}}
	for node in EditorInterface.get_selection().get_selected_nodes(): data.selected.append(str(node.get_path()))
	if scene:
		for label in ["OpaqueForeground","TransparentForeground","BackfaceForeground","OverlayForeground","NextPassForeground","CutoutForeground","AlphaOneForeground"]:
			var occluder := scene.get_node_or_null(label) as MeshInstance3D
			if not occluder: continue
			var material := occluder.get_active_material(0) as StandardMaterial3D
			var observed := {"visible":occluder.visible,"transform":encode(occluder.global_transform),"size":encode(occluder.mesh.get_aabb().size),"path":str(occluder.get_path()),"material":{"transparency":material.transparency,"cull_mode":material.cull_mode,"alpha":material.albedo_color.a,"overlay_transparency":occluder.material_overlay.transparency if occluder.material_overlay is BaseMaterial3D else -1,"next_pass_transparency":material.next_pass.transparency if material.next_pass is BaseMaterial3D else -1}}
			data.foregrounds[label] = observed
			if label == "OpaqueForeground": data.occluder = observed
		var timeline: UndoRedo = plugin.get_undo_redo().get_history_undo_redo(plugin.get_undo_redo().get_object_history_id(scene))
		if timeline: data.history = {"version":timeline.get_version(), "count":timeline.get_history_count(), "action":timeline.get_current_action()}
		for node in plugin.all_nodes(scene):
			if node is MjModelInstance and node.design:
				var manager: Variant = node.author_scene
				var host: Node3D = node.author_document_host()
				var stage: Dictionary = node.author_scope_snapshot()
				data.models.append({"name":str(node.name), "path":str(node.get_path()), "id":node.get_instance_id(), "instance":node.design_instance_id, "host":str(host.name), "host_transform":encode(host.global_transform), "transform":encode(node.global_transform), "ready":plugin.author_model_ready(node), "pending":node.author_command_pending, "error":node.design.validation_error, "digest":Artifact.digest(node.design.author_snapshot()), "compiler_requests":manager.compiler.serial if manager and manager.compiler else 0, "candidate_requests":node._author_candidate_serial, "actuators":stage.get("actuators", []), "physical":stage.get("entities", []).filter(func(item): return item.kind in ["body","joint","geom"])})
			if node is Collection:
				var model: Node = node.collection_model()
				var property_usage := {}
				for property in node.get_property_list(): property_usage[str(property.name)] = int(property.usage)
				var snapshot: Dictionary = gizmos.snapshot(node) if is_instance_valid(gizmos) else {"visible":false,"records":[]}
				var points := []
				for record in snapshot.get("records", []):
					var world_pose: Transform3D = node.global_transform * record.local_transform
					# Use an interior cone point outside the fixture body, rather than
					# a shaft midpoint that an honest depth-tested body may hide.
					var point := world_pose * Vector3(0,record.size.z * .4,0)
					var screen: Vector2 = camera.unproject_position(point) + offset
					points.append({"source_id":record.source_id, "name":record.native_name, "point":[screen.x,screen.y],"world":encode(point), "behind":camera.is_position_behind(point)})
				data.collections.append({"id":node.get_instance_id(), "name":str(node.name), "path":str(node.get_path()), "model":str(model.name) if model else "", "model_id":model.get_instance_id() if model else 0, "selected_id":node.selected_id, "children":node.get_child_count(true),"property_usage":property_usage, "transform":encode(node.global_transform), "snapshot":encode(snapshot), "points":points})
	for form in EditorInterface.get_inspector().find_children("ActuatorsEditor", "", true, false):
		if form.get_script(): data.forms.append(_detail.form_state(form))
	var output := FileAccess.open(folder.path_join("state.tmp"), FileAccess.WRITE)
	output.store_string(JSON.stringify(encode(data), "", false, true)); output.close()
	DirAccess.rename_absolute(folder.path_join("state.tmp"), folder.path_join("state.json"))
	busy = false
