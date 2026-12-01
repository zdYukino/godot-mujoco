@tool
extends EditorPlugin
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const Actuators = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const ActuatorRetirement = preload("res://addons/godot_mujoco/model/actuators_retirement.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Terrain = preload("res://addons/godot_mujoco/model/static_heightfield.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Commands = preload("res://addons/godot_mujoco/model/author_commands.gd")
const GroupCommands = preload("res://addons/godot_mujoco/model/author_group_commands.gd")
const AuthorPanel = preload("author_panel.gd")
const Layout = preload("property_layout.gd")
var panel: Control
var map_panel: Control
var object_panel: Control
var heightfield_panel: Control
var heightfield_debugger: EditorDebuggerPlugin
var author_debugger: EditorDebuggerPlugin
var scene_gizmo: EditorNode3DGizmoPlugin
var author_gizmo: EditorNode3DGizmoPlugin
var actuator_gizmo: EditorNode3DGizmoPlugin
var _actuator_selecting := false
var scene_inspector: EditorInspectorPlugin
var view_controls: Control
var editor_dock: EditorDock
var dock: VBoxContainer
var scope: OptionButton
var pages: Array[Control] = []
var preview_roots: Array[Node3D] = []
var selected_models := {}
var syncing := false
var modal_pending := false
var scan_at := 0
var history_states := {}
var last_history_version := -1
var last_scene: Node
var author_sync_pending := false
var _projection_sync_root: WeakRef

func _enter_tree() -> void:
	if not ClassDB.class_exists("MjEditorDocument"): return
	preload("res://addons/godot_mujoco/model/collision_settings.gd").register_project_settings()
	preload("res://addons/godot_mujoco/native_view/settings.gd").register_project_settings()
	set_input_event_forwarding_always_enabled()
	EditorInterface.get_base_control().set_meta("mujoco_author_plugin", self)
	scene_gizmo = preload("scene_gizmo.gd").new(); add_node_3d_gizmo_plugin(scene_gizmo)
	author_gizmo = preload("author_gizmo.gd").new(); add_node_3d_gizmo_plugin(author_gizmo)
	actuator_gizmo = preload("actuator_gizmo.gd").new(); add_node_3d_gizmo_plugin(actuator_gizmo)
	dock = VBoxContainer.new(); dock.name = "MuJoCo"; dock.custom_minimum_size.x = 280
	scope = OptionButton.new()
	for title in ["MJCF 层级模型", "静态地图", "地形", "场景对象"]: scope.add_item(title)
	dock.add_child(scope)
	editor_dock = EditorDock.new()
	editor_dock.name = "MuJoCo"; editor_dock.title = "MuJoCo"; editor_dock.layout_key = "mujoco_author"
	editor_dock.default_slot = EditorDock.DOCK_SLOT_RIGHT_UL
	editor_dock.add_child(dock); add_dock(editor_dock)
	panel = AuthorPanel.new(); panel.plugin = self
	map_panel = preload("map_panel.gd").new(); map_panel.plugin = self
	object_panel = preload("object_panel.gd").new(); object_panel.plugin = self
	heightfield_panel = preload("heightfield_panel.gd").new(); heightfield_panel.plugin = self
	heightfield_debugger = preload("heightfield_debugger.gd").new(); add_debugger_plugin(heightfield_debugger)
	heightfield_panel.debugger = heightfield_debugger
	author_debugger = preload("author_debugger.gd").new(); author_debugger.plugin = self; add_debugger_plugin(author_debugger)
	for content in [panel, map_panel, heightfield_panel, object_panel]:
		var scroll := ScrollContainer.new()
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		scroll.add_child(content); dock.add_child(scroll); pages.append(scroll)
		Layout.fit(content)
	scope.item_selected.connect(show_scope)
	EditorInterface.get_selection().selection_changed.connect(selection_changed)
	get_undo_redo().history_changed.connect(history_changed)
	scene_changed.connect(scene_switched)
	scene_inspector = preload("scene_inspector.gd").new(); scene_inspector.plugin = self
	add_inspector_plugin(scene_inspector)
	view_controls = preload("view_controls.gd").new(); view_controls.plugin = self
	add_control_to_container(CONTAINER_SPATIAL_EDITOR_MENU, view_controls)
	show_scope(0); selection_changed()
	# A lifecycle test may disable and re-enable this plugin in the same editor.
	# Keep its runner on the editor root and launch the command-line hook once.
	var base := EditorInterface.get_base_control()
	if base.has_meta("mujoco_test_started"): return
	base.set_meta("mujoco_test_started",true)
	if "--mj-author-test" in OS.get_cmdline_user_args(): call_deferred("run_author_test")
	if "--mj-author-gui" in OS.get_cmdline_user_args(): call_deferred("run_author_gui")
	if "--mj-author-presets-test" in OS.get_cmdline_user_args(): call_deferred("run_presets_test")
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--mj-tool-test="): call_deferred("run_tool_test",argument.trim_prefix("--mj-tool-test="))
	if "--mj-live-test" in OS.get_cmdline_user_args(): call_deferred("run_live_test")

func _exit_tree() -> void:
	if scene_gizmo: remove_node_3d_gizmo_plugin(scene_gizmo); scene_gizmo = null
	if actuator_gizmo:
		actuator_gizmo.clear(); remove_node_3d_gizmo_plugin(actuator_gizmo)
		actuator_gizmo = null
	if author_gizmo: remove_node_3d_gizmo_plugin(author_gizmo)
	if is_instance_valid(view_controls):
		view_controls.shutdown(); remove_control_from_container(CONTAINER_SPATIAL_EDITOR_MENU, view_controls); view_controls.free()
	if scene_inspector: remove_inspector_plugin(scene_inspector)
	if EditorInterface.get_selection().selection_changed.is_connected(selection_changed): EditorInterface.get_selection().selection_changed.disconnect(selection_changed)
	if get_undo_redo().history_changed.is_connected(history_changed): get_undo_redo().history_changed.disconnect(history_changed)
	if scene_changed.is_connected(scene_switched): scene_changed.disconnect(scene_switched)
	for debugger in [heightfield_debugger, author_debugger]:
		if debugger:
			if debugger.has_method("shutdown"): debugger.shutdown()
			remove_debugger_plugin(debugger)
	for content in [panel, map_panel, heightfield_panel]:
		if is_instance_valid(content) and content.has_method("shutdown"): content.shutdown()
	for root in preview_roots:
		if is_instance_valid(root): root.free()
	preview_roots.clear()
	if is_instance_valid(editor_dock): remove_dock(editor_dock); editor_dock.free()
	var base := EditorInterface.get_base_control()
	if base.has_meta("mujoco_author_plugin") and base.get_meta("mujoco_author_plugin") == self: base.remove_meta("mujoco_author_plugin")

func _get_plugin_name() -> String:
	return "MuJoCo"

func show_scope(index: int) -> void:
	scope.select(index)
	for i in pages.size(): pages[i].visible = i == index

func reveal_scope(index: int) -> void:
	show_scope(index)
	if is_instance_valid(editor_dock): editor_dock.make_visible()

func selection_changed() -> void:
	if actuator_gizmo: actuator_gizmo.refresh_selection()
	if syncing: return
	var selected := EditorInterface.get_selection().get_selected_nodes()
	if selected.size() != 1:
		var targets: Array[Node] = []
		var redirect := false
		for item in selected:
			var ancestor: Node = item
			while ancestor and not ancestor.has_meta("map_specs"): ancestor = ancestor.get_parent()
			var target: Node = ancestor if ancestor else item
			redirect = redirect or target != item
			if not targets.has(target): targets.append(target)
		if redirect:
			syncing = true
			EditorInterface.get_selection().clear()
			for target in targets: EditorInterface.get_selection().add_node(target)
			syncing = false
		return
	var node: Node = selected[0] if selected.size() == 1 else null
	if node is MeshInstance3D and node.get_parent() and node.get_parent().has_method("author_kind"):
		node = node.get_parent(); syncing = true
		EditorInterface.get_selection().clear(); EditorInterface.get_selection().add_node(node); syncing = false
	panel.select(node.collection_model() if node is Actuators else node)
	if node is Model or (node is World and node.canonical_authoring) or node is Actuators or (node and (node.has_method("author_kind") or node.has_method("scene_author_kind"))):
		show_scope(0)
		if node is Actuators or node.has_method("author_kind") or node.has_method("scene_author_kind"):
			EditorInterface.inspect_object(node)
			var inspector: Node = EditorInterface.get_inspector()
			while inspector and not inspector is EditorDock: inspector=inspector.get_parent()
			if inspector: inspector.make_visible()
	elif node is Terrain: heightfield_panel.select_target(node); reveal_scope(2)
	var map_root: Node = node
	while map_root and not map_root.has_meta("map_specs"): map_root=map_root.get_parent()
	var root := EditorInterface.get_edited_scene_root()
	if map_root and root and not map_panel.scene_map_path.is_empty() and root.get_node_or_null(map_panel.scene_map_path)==map_root:
		var visual := map_root.get_node_or_null("Visual")
		if visual and (node==visual or visual.is_ancestor_of(node)):
			var path := str(visual.get_path_to(node))
			if map_panel.items.has(path): map_panel.items[path].select(0); map_panel.select_tree(); show_scope(1)
		var terrain_node: Node = node
		while terrain_node and terrain_node.get_parent() != map_root: terrain_node = terrain_node.get_parent()
		if terrain_node is Terrain and map_panel.items.has(str(terrain_node.name)):
			map_panel.items[str(terrain_node.name)].select(0); map_panel.select_tree(); show_scope(1)
	if map_root and node!=map_root: select_scene_target(map_root)

func attach_author_node(parent: Node, node: Node) -> void:
	parent.add_child(node, true)
	node.owner = EditorInterface.get_edited_scene_root()
	if node is Model and node.author_scene: node.author_scene.refresh_nodes()
	EditorInterface.mark_scene_as_unsaved()

func author_document_host(target: Node) -> Node:
	var scene_target := target
	while is_instance_valid(scene_target):
		if scene_target.has_method("scene_author_kind"): return scene_target.author_document_host()
		if scene_target is World: break
		scene_target = scene_target.get_parent()
	var node := target
	while is_instance_valid(node):
		if node is World: return node if node.canonical_authoring else null
		if node is Model: return node.author_document_host()
		node = node.get_parent()
	return null

func _canonical_host(target: Node) -> Node:
	var host := author_document_host(target)
	return host if host is World and host.canonical_authoring else null

func _history_key(target: Node) -> String:
	if target is World: return "world:" + str(target.get_path())
	var host := _canonical_host(target)
	return "world:" + str(host.get_path()) if host else str(target.design_instance_id)

func _scope_snapshot(target: Node) -> Dictionary:
	if target is World: return target.author_ungrouped_snapshot()
	return target.author_scope_snapshot()

func _scope_command(target: Node, command: Dictionary, record_history := true) -> Dictionary:
	if target is World: return target.apply_scoped_author_command("@world", command, record_history)
	return target.apply_author_command(command, record_history)

func _scope_candidate(target: Node, command: Dictionary) -> Dictionary:
	var host := _canonical_host(target)
	if host: return host.author_command_candidate("@world" if target == host else target.group_id, command)
	return Commands.execute(target.design, command)

func _projection_pending(root: Node) -> bool:
	for node in all_nodes(root):
		if (node is Model or (node is World and node.canonical_authoring)) and node.actuator_projection_pending > 0: return true
		if node is World and node.canonical_authoring and node.scene_author_pending(): return true
	return false

func record_author_command(model: Node, command: Dictionary, result: Dictionary) -> void:
	var host := author_document_host(model)
	if not host: host = model
	var references: Dictionary = host.prepare_author_history_views(command, result) if host is World and host.canonical_authoring else {}
	var history := get_undo_redo()
	history.create_action("MJCF " + str(command.get("op", "edit")), UndoRedo.MERGE_DISABLE, host)
	history.add_do_method(host, "restore_author_snapshot", result.after)
	history.add_undo_method(host, "restore_author_snapshot", result.before)
	for node in references.get("do", []):
		if is_instance_valid(node): history.add_do_reference(node)
	for node in references.get("undo", []):
		if is_instance_valid(node): history.add_undo_reference(node)
	history.commit_action()
	author_status_changed(host)

func confirm_author_command(model: Node, command: Dictionary, result: Dictionary) -> void:
	modal_pending = true
	var guard := _confirmation_guard(model)
	var dialog := ConfirmationDialog.new()
	dialog.title = "确认关联对象修改"
	var descriptions := PackedStringArray()
	for impact in result.impacts: descriptions.append(str(impact.type) + ": " + str(impact.name))
	dialog.dialog_text = "以下关联对象也将被删除，可整体撤销：\n" + "\n".join(descriptions)
	add_child(dialog)
	dialog.confirmed.connect(func():
		modal_pending = false
		var target := _confirmation_target(guard)
		if target:
			var confirmed := command.duplicate(true); confirmed.confirmed = true
			target.apply_author_command(confirmed)
		else: push_warning("MJCF 文档或模型组已变化，请重新确认关联修改。")
		dialog.queue_free())
	dialog.canceled.connect(func(): modal_pending = false; dialog.queue_free())
	dialog.popup_centered(Vector2i(520, 300))

func confirm_native_author_command(model: Node, command: Dictionary, result: Dictionary) -> void:
	modal_pending = true
	var guard := _confirmation_guard(model)
	var undo := get_undo_redo().get_history_undo_redo(get_undo_redo().get_object_history_id(model))
	var undo_version: int = undo.get_version() if undo else -1
	var dialog := ConfirmationDialog.new(); dialog.title = "删除关联对象"
	var labels := PackedStringArray()
	for impact in result.impacts: labels.append(str(impact.type) + ": " + str(impact.name))
	dialog.dialog_text = "删除节点还会删除：\n" + "\n".join(labels); add_child(dialog)
	dialog.confirmed.connect(func():
		modal_pending = false
		var target := _confirmation_target(guard)
		if target:
			var confirmed := command.duplicate(true); confirmed.confirmed = true
			_scope_command(target, confirmed, false)
		else: push_warning("MJCF 文档或模型组已变化，请重新确认删除。")
		dialog.queue_free())
	dialog.canceled.connect(func():
		modal_pending = false
		var target := _confirmation_target(guard)
		if target and undo and undo.get_version() == undo_version and undo.has_undo(): undo.undo()
		var current: Variant = guard.target.get_ref()
		if is_instance_valid(current) and current.author_scene: current.author_scene.refresh_nodes()
		dialog.queue_free())
	dialog.popup_centered(Vector2i(520, 300))

func _confirmation_guard(target: Node) -> Dictionary:
	var host := author_document_host(target)
	return {"target":weakref(target), "host":weakref(host) if host else null, "source":weakref(target.design), "before":target.design.author_snapshot(), "group":str(target.group_id) if target is Model else ""}

func _confirmation_target(guard: Dictionary) -> Node:
	var target: Variant = guard.target.get_ref()
	if not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree() or not target.design: return null
	if guard.source.get_ref() != target.design or not target.design.matches_author_snapshot(guard.before): return null
	if guard.host and guard.host.get_ref() != author_document_host(target): return null
	if target is Model and guard.group != target.group_id: return null
	return target

func author_changed(model: Node, _pause_only := false) -> void:
	if author_debugger and author_debugger.has_method("pause_model"): author_debugger.pause_model(model)

func author_compiled(model: Node, result: Dictionary) -> void:
	if author_debugger and author_debugger.has_method("apply_model"): author_debugger.apply_model(model, result)
	author_status_changed(model)

func author_status_changed(model: Node) -> void:
	if actuator_gizmo: actuator_gizmo.refresh_model(model)
	if panel and (panel.model == model or panel.document_target == author_document_host(model)): panel.refresh()

func scene_switched(root: Node) -> void:
	last_scene = root; last_history_version = -1; history_states.clear(); selected_models.clear()
	selection_changed()
	if map_panel: map_panel.clear_preview(); map_panel.reset_independent_preview(); map_panel.call_deferred("rebuild")
	if heightfield_panel: heightfield_panel._clear_preview()

func history_changed() -> void:
	var root := EditorInterface.get_edited_scene_root()
	if not root or root != last_scene: return
	var history := get_undo_redo().get_history_undo_redo(get_undo_redo().get_object_history_id(root))
	if not history or history.has_redo(): return
	# A new action after undo reuses a version number from the discarded branch.
	# Do not let that branch's cached author snapshot overwrite the new edit.
	for version in history_states.keys():
		if int(version) >= history.get_version(): history_states.erase(version)

func all_nodes(root: Node) -> Array[Node]:
	var result: Array[Node] = [root]
	for child in root.get_children(): result.append_array(all_nodes(child))
	return result

func _process(_delta: float) -> void:
	if author_debugger: author_debugger.poll(_delta)
	if syncing or modal_pending or Time.get_ticks_msec() < scan_at: return
	scan_at = Time.get_ticks_msec() + 50
	var root := EditorInterface.get_edited_scene_root()
	if not root: return
	if root != last_scene: scene_switched(root)
	if _projection_sync_root:
		var waiting: Variant = _projection_sync_root.get_ref()
		var projection_pending: bool = waiting == root and _projection_pending(root)
		if not projection_pending:
			# Consume before the bounded barrier reenters _process. A scene switch
			# also qualifies the current root instead of carrying an old global latch.
			_projection_sync_root = null
			_apply_changes()
			return
	var scene_nodes := all_nodes(root)
	var structure_changed := false
	var history := get_undo_redo().get_history_undo_redo(get_undo_redo().get_object_history_id(root))
	var version := int(history.get_version()) if history else 0
	var current_models := {}; var instance_ids := {}
	for node in scene_nodes:
		if node is World and node.world_design:
			if node.canonical_authoring and node.ensure_author_document_unique(): return
			current_models[_history_key(node)] = node
			continue
		if not node is Model or not node.design: continue
		if _canonical_host(node): continue
		if node.design_instance_id.is_empty(): node.design_instance_id = Xml.uuid()
		if instance_ids.has(node.design_instance_id):
			node.design_instance_id = Xml.uuid(); node.design = node.design.fork()
			if node.author_scene: node.author_scene.shutdown()
			node.author_scene = preload("res://addons/godot_mujoco/model/author_scene.gd").new(); node.author_scene.initialize(node)
			structure_changed = true
		instance_ids[node.design_instance_id] = true; current_models[node.design_instance_id] = node
	if structure_changed: return
	if version != last_history_version and history_states.has(version):
		syncing = true
		for key in current_models:
			if history_states[version].has(key):
				if current_models[key] is World: current_models[key].restore_world_snapshot(history_states[version][key])
				else: current_models[key].restore_author_snapshot(history_states[version][key])
		syncing = false
		store_history_state(current_models, version)
		selected_models = current_models
		return
	# Root duplicates are source group operations. Resolve those before child
	# ownership checks can mistake their copied children for foreign moves.
	for model in current_models.values():
		if model is World and model.canonical_authoring and model.reconcile_author_groups(): return
	for model in current_models.values():
		if model is World and model.canonical_authoring and model.reconcile_scene_nodes(): return
	# Native drag-and-drop can cross model roots. Reject that before reconciling
	# either source, otherwise it could look like a deletion in the old model.
	for node in scene_nodes:
		if not node.has_method("author_kind") or not node.source_model: continue
		var original: Variant = node.source_model.get_ref()
		if not is_instance_valid(original) or original.is_queued_for_deletion() or original == node.author_model() or not original.author_scene: continue
		var entity: Dictionary = original.design.entity(node.entity_id)
		if entity.is_empty(): continue
		var parent: Variant = original.author_scene.nodes.get(entity.parent_id,original)
		if not is_instance_valid(parent) or parent.is_queued_for_deletion(): parent = original
		node.reparent(parent,true)
		original.last_error = "仅支持在同一个模型内重新挂载；跨模型移动已撤回。"
		original.author_scene.refresh_nodes()
		author_status_changed(original)
		structure_changed = true
	# A repair can add/remove/reparent nodes. Reacquire traversal and author data
	# on the next bounded scan before any model's deletion reconciliation.
	if structure_changed: return
	for model in current_models.values():
		if model is World and model.canonical_authoring:
			if reconcile_nodes(model): return
			for view in model.author_group_views():
				if reconcile_nodes(view): return
		elif model is Model and reconcile_nodes(model): return
	if version != last_history_version or not history_states.has(version):
		store_history_state(current_models, version)
	selected_models = current_models

func store_history_state(models: Dictionary, version: int) -> void:
	var snapshots := {}
	for key in models:
		snapshots[key] = models[key].world_design.author_snapshot() if models[key] is World else models[key].design.author_snapshot()
	history_states[version] = snapshots; last_history_version = version

func reconcile_nodes(model: Node) -> bool:
	if not model.author_scene or model.author_scene.applying: return false
	var manager: RefCounted = model.author_scene
	var snapshot: Dictionary = _scope_snapshot(model)
	var seen := {}
	for node in all_nodes(model):
		if not node.has_method("author_kind") or node.author_model() != model: continue
		if seen.has(node.entity_id):
			var result := _scope_candidate(model, {"op":"duplicate", "id":node.entity_id})
			if not result.error.is_empty(): continue
			for descendant in all_nodes(node):
				if descendant.has_method("author_kind") and result.get("id_map", {}).has(descendant.entity_id):
					descendant.entity_id = result.id_map[descendant.entity_id]; manager.nodes[descendant.entity_id] = descendant
			model.restore_author_snapshot(result.after); return true
		seen[node.entity_id] = true
		var item: Dictionary = snapshot.by_id.get(node.entity_id, {})
		if item.is_empty(): continue
		if str(node.name) != manager.last_names.get(node.entity_id, str(node.name)):
			_scope_command(model, {"op":"rename", "id":node.entity_id, "name":str(node.name)}, false); return true
		var parent_id: String = node.get_parent().entity_id if node.get_parent().has_method("author_kind") else ""
		if parent_id != item.parent_id:
			_scope_command(model, {"op":"reparent", "id":node.entity_id, "parent_id":parent_id}, false); return true
	for item in snapshot.entities:
		if seen.has(item.id): continue
		var result := _scope_candidate(model, {"op":"delete", "id":item.id})
		if not str(result.get("error", "")).is_empty():
			model.last_error = str(result.error)
			return false
		if result.get("confirmation_required", false): confirm_native_author_command(model, {"op":"delete", "id":item.id}, result)
		else: _scope_command(model, {"op":"delete", "id":item.id, "confirmed":true}, false)
		return true
	return false

func native_edit_intents(root: Node, document_only := true) -> Array[Dictionary]:
	# Save/F5 can arrive before the next 50 ms scan, with several native edits in
	# one action. Preserve their intent across each authoritative node refresh.
	var result: Array[Dictionary] = []
	var instance_ids := {}
	var boundary := _canonical_host(root) if document_only else null
	for model in all_nodes(root):
		if boundary and _canonical_host(model) != boundary: continue
		if model is World and model.world_design:
			if selected_models.get(_history_key(model)) != model: result.append({"op":"scan"})
			if not model.canonical_authoring: continue
			if model.author_groups_have_native_intent(): result.append({"op":"scan"})
			result.append_array(model.scene_native_intents())
		elif not model is Model: continue
		if not model.design or not model.author_scene: continue
		var host := author_document_host(model)
		if not host: continue
		if selected_models.get(_history_key(model)) != host: result.append({"op":"scan"})
		var instance_key: String = ("world:" if model is World else "model:") + _history_key(model) + ":" + str(model.design_instance_id)
		if instance_ids.has(instance_key): result.append({"op":"scan"})
		instance_ids[instance_key] = true
		var snapshot: Dictionary = _scope_snapshot(model)
		var owned: Array[Node] = []
		var seen := {}
		for node in all_nodes(model):
			if node.has_method("author_kind") and node.author_model() == model:
				owned.append(node)
				seen[node.entity_id] = int(seen.get(node.entity_id, 0)) + 1
		for node in owned:
			if node.source_model and node.source_model.get_ref() != model:
				result.append({"op":"scan"}); continue
			if seen[node.entity_id] > 1:
				result.append({"op":"scan"}); continue
			var item: Dictionary = snapshot.by_id.get(node.entity_id, {})
			if item.is_empty(): continue
			var intent := {"op":"edit", "model":weakref(model), "node":weakref(node), "id":node.entity_id, "host":weakref(host), "document":weakref(model.design), "group_id":str(model.group_id) if model is Model else "@world"}
			if str(node.name) != model.author_scene.last_names.get(node.entity_id, str(node.name)): intent.name = str(node.name)
			var parent: Node = node.get_parent()
			var parent_id: String = parent.entity_id if parent.has_method("author_kind") else ""
			if parent_id != item.parent_id:
				intent.parent = weakref(parent); intent.parent_id = parent_id; intent.transform = node.transform
			if intent.has("name") or intent.has("parent"): result.append(intent)
		for item in snapshot.entities:
			if seen.has(item.id) or (not item.parent_id.is_empty() and not seen.has(item.parent_id)): continue
			var node: Variant = model.author_scene.nodes.get(item.id)
			if is_instance_valid(node) and node.is_inside_tree() and node.author_model() != model:
				result.append({"op":"scan"}) # A foreign move must be rejected globally.
			else: result.append({"op":"delete", "model":weakref(model), "id":item.id, "host":weakref(host), "document":weakref(model.design), "group_id":str(model.group_id) if model is Model else "@world"})
	return result

func restore_native_intents(intents: Array[Dictionary]) -> bool:
	var complete := true
	for intent in intents:
		if intent.op == "scene_intent":
			var world: Variant = intent.host.get_ref()
			if is_instance_valid(world) and world.has_method("restore_scene_native_intent") and not world.restore_scene_native_intent(intent): complete = false
			continue
		if intent.op == "scan": continue
		var model: Variant = intent.model.get_ref()
		if not is_instance_valid(model) or model.is_queued_for_deletion() or not model.design or not model.author_scene: continue
		if intent.has("host") and (intent.host.get_ref() != author_document_host(model) or intent.document.get_ref() != model.design or (model is Model and intent.group_id != model.group_id)): continue
		var item: Dictionary = _scope_snapshot(model).get("by_id", {}).get(intent.id, {})
		if item.is_empty(): continue
		if intent.op == "delete":
			complete = false
			var node: Variant = model.author_scene.nodes.get(intent.id)
			if is_instance_valid(node) and node.get_parent(): node.get_parent().remove_child(node)
			continue
		var node: Variant = intent.node.get_ref()
		if not is_instance_valid(node) or node.is_queued_for_deletion() or not node.has_method("author_kind") or node.entity_id != intent.id: continue
		if intent.has("name") and item.name != intent.name:
			complete = false; node.name = intent.name
		if intent.has("parent") and item.parent_id != intent.parent_id:
			complete = false
			var parent: Variant = intent.parent.get_ref()
			if not is_instance_valid(parent): continue
			var previous: bool = node.synchronizing
			node.synchronizing = true
			if node.get_parent() != parent: node.reparent(parent, false)
			node.transform = intent.transform
			node.synchronizing = previous
	return complete

func _apply_changes() -> void:
	var root := EditorInterface.get_edited_scene_root()
	if not root: return
	ActuatorRetirement.sanitize(root)
	author_sync_pending = true
	if syncing or modal_pending: return
	var intents := native_edit_intents(root, false)
	# Each pass accepts at most one structural source edit per model. Deleted
	# nodes are absent from the traversal, and one intent can need both rename
	# and reparent passes. Also allow native duplication/fork/repair scans.
	for attempt in all_nodes(root).size() + 2 * intents.size() + 2:
		restore_native_intents(intents)
		scan_at = 0
		_process(0.0)
		if modal_pending: return # A save/run never consents to dependent deletion.
		if restore_native_intents(intents) and native_edit_intents(root, false).is_empty():
			if _projection_pending(root):
				_projection_sync_root = weakref(root)
				return
			author_sync_pending = false
			_projection_sync_root = null
			break
	if author_sync_pending:
		push_warning("MuJoCo 节点改动尚未同步；请先解决结构编辑后再保存或运行。")
		return
	for model in selected_models.values():
		if is_instance_valid(model) and model is World and model.canonical_authoring: model.flush_scene_transforms()
		if is_instance_valid(model) and (model is Model or (model is World and model.canonical_authoring)) and model.author_scene: model.author_scene.flush_transforms()
	var history := get_undo_redo().get_history_undo_redo(get_undo_redo().get_object_history_id(root))
	store_history_state(selected_models, int(history.get_version()) if history else 0)
	# Capture settled native intents before a focused completed-name draft opens
	# its one normal Inspector action. Ctrl+S must also flush a valid active draft.
	if scene_inspector and not scene_inspector.flush_source_name_drafts(root):
		author_sync_pending = true
		push_warning("MJCF 名称草稿无效；请修正名称后再保存或运行。")
		return
	store_history_state(selected_models, int(history.get_version()) if history else 0)

func _build() -> bool:
	_apply_changes()
	if author_sync_pending or modal_pending: return false
	var root := EditorInterface.get_edited_scene_root()
	if not root: return true
	var checked := {}
	for node in all_nodes(root):
		if node is Model and not node.design:
			push_warning("MuJoCo 模型缺少 author design：" + str(node.name)); return false
		if node is World and not node.world_design:
			push_warning("MuJoCo 世界缺少 world_design"); return false
		if node is World and node.canonical_authoring:
			var runtime_error: String = node.canonical_runtime_error()
			if not runtime_error.is_empty(): push_warning(runtime_error); return false
		if node is Model and node.design:
			if not node.global_transform.is_finite() or not node.global_basis.orthonormalized().is_equal_approx(node.global_basis) or not node.global_basis.get_scale().is_equal_approx(Vector3.ONE) or node.global_basis.determinant() <= 0:
				push_warning("MuJoCo 模型摆放必须为刚性变换："+str(node.name)); return false
		if node is Model or (node is World and node.canonical_authoring):
			var host := author_document_host(node)
			if not host or checked.has(host.get_instance_id()): continue
			checked[host.get_instance_id()] = true
			if not author_model_ready(host, true):
				push_warning("MuJoCo 设计未通过当前版本验证：" + str(host.name)); return false
	return true

func author_model_ready(model: Node, check_files := false) -> bool:
	if author_sync_pending or modal_pending or not is_instance_valid(model): return false
	var host := author_document_host(model)
	return is_instance_valid(host) and host.design and host.author_scene and native_edit_intents(host).is_empty() and (not host is World or not host.scene_author_pending()) and host.author_scene.editor_ready(check_files)

func create_preview_root(title: String) -> Node3D:
	var root := Node3D.new(); root.name = title
	EditorInterface.get_editor_viewport_3d(0).add_child(root); preview_roots.append(root)
	return root

func frame_preview(center: Vector3, distance: float) -> bool:
	EditorInterface.set_main_screen_editor("3D")
	var viewport := EditorInterface.get_editor_viewport_3d(0)
	var surface: Control
	for child in viewport.get_parent().get_parent().get_children():
		if child.get_class()=="Control" and child.focus_mode==Control.FOCUS_ALL and not child.get_signal_connection_list("gui_input").is_empty(): surface=child; break
	if not surface: return false
	var event := InputEventKey.new(); event.keycode=KEY_F; event.pressed=true
	var shortcuts: Variant=EditorInterface.get_editor_settings().get("shortcuts")
	if shortcuts is Array:
		for entry in shortcuts:
			if entry is Dictionary and entry.get("name")=="spatial_editor/focus_aabb":
				var shortcut: Shortcut=entry.get("shortcut")
				if shortcut and not shortcut.events.is_empty() and shortcut.events[0] is InputEventKey: event=shortcut.events[0].duplicate(); event.pressed=true
	var proxy := MeshInstance3D.new(); proxy.name="MuJoCoFrameBounds"
	var mesh := BoxMesh.new(); mesh.size=Vector3.ONE*maxf(distance/(1.5*sqrt(3.0)),.01)
	proxy.mesh=mesh; proxy.visible=false; viewport.add_child(proxy); proxy.global_position=center
	var selection := EditorInterface.get_selection()
	var previous := selection.get_selected_nodes(); var blocked := selection.is_blocking_signals()
	selection.set_block_signals(true); selection.clear(); selection.add_node(proxy)
	surface.gui_input.emit(event)
	selection.clear()
	for node in previous:
		if is_instance_valid(node) and node.is_inside_tree(): selection.add_node(node)
	selection.set_block_signals(blocked); proxy.free()
	return true

func select_preview_target(path := "") -> void:
	if syncing: return
	var root := EditorInterface.get_edited_scene_root()
	var target: Node = root.get_node_or_null(map_panel.scene_map_path) if root and not path.is_empty() and not map_panel.scene_map_path.is_empty() else null
	select_scene_target(target)

func select_scene_target(target: Node) -> void:
	if syncing: return
	syncing=true
	var selection := EditorInterface.get_selection()
	selection.clear()
	if target: selection.add_node(target)
	syncing=false

func _has_main_screen() -> bool:
	return false

func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> int:
	if not _actuator_selecting and actuator_gizmo and event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed and not event.alt_pressed and not event.ctrl_pressed and not event.meta_pressed and not event.shift_pressed:
		var selected := EditorInterface.get_selection().get_selected_nodes()
		if selected.size() == 1 and selected[0] is Actuators:
			var collection: Node3D = selected[0]
			var hit: Dictionary = actuator_gizmo.pick(collection, camera, event.position)
			var model: Variant = collection.collection_model()
			if not hit.is_empty() and is_instance_valid(model) and hit.model_id == model.get_instance_id() and hit.generation == actuator_gizmo.snapshot(collection).get("generation", ""):
				_actuator_selecting = true
				collection.select_actuator(str(hit.source_id))
				_actuator_selecting = false
				return AFTER_GUI_INPUT_STOP
	if scope.selected==1 and event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT and event.pressed and not event.alt_pressed:
		map_panel.camera=camera
		if map_panel.pick(event.position): return AFTER_GUI_INPUT_STOP
	return AFTER_GUI_INPUT_PASS

func add_mesh_asset(model: Node, parent_id: String, path: String, geom_id := "") -> void:
	var service := preload("res://addons/godot_mujoco/model/compile_service.gd").new()
	add_child(service)
	var reference := weakref(model)
	var document_id: String = model.design.document_id
	var source := weakref(model.design)
	var host := author_document_host(model)
	var host_reference := weakref(host) if host else null
	var instance_id: String = model.design_instance_id
	var group_id: String = str(model.group_id) if model is Model else "@world"
	service.completed.connect(func(result):
		var target: Variant = reference.get_ref()
		if is_instance_valid(target) and not target.is_queued_for_deletion() and target.is_inside_tree() and target.design and target.design == source.get_ref() and target.design.document_id == document_id and target.design_instance_id == instance_id and (not host_reference or host_reference.get_ref() == author_document_host(target)) and (not target is Model or target.group_id == group_id):
			if result.get("success",false): finish_mesh_asset(target,parent_id,path,result,geom_id)
			else: target.last_error = result.get("error","Mesh import failed"); author_status_changed(target)
		service.queue_free())
	service.status_changed.connect(func(message):
		var target: Variant = reference.get_ref()
		if is_instance_valid(target) and panel.document_target == author_document_host(target): panel.status.text=message)
	service.submit({"op":"mesh_asset","source":path,"document_id":document_id})

func finish_mesh_asset(model: Node, parent_id: String, source_path: String, asset: Dictionary, geom_id: String) -> void:
	_apply_changes()
	if not is_instance_valid(model) or model.is_queued_for_deletion() or not model.is_inside_tree() or not model.design: return
	if author_sync_pending or modal_pending:
		model.last_error = "请先完成节点结构修改，再导入 mesh。"; author_status_changed(model); return
	var before: Dictionary = model.design.author_snapshot()
	var tree: Dictionary = model.design.tree.duplicate(true)
	var mesh_name := Commands.unique_name(tree, "mesh", source_path.get_file().get_basename().validate_filename())
	Xml.section(tree, "asset", true).children.append({"tag":"mesh", "id":Xml.uuid(), "attrs":{"name":mesh_name, "file":asset.path}, "children":[]})
	var after := before.duplicate(true); after.tree = tree; after.dependencies[asset.path] = asset.sha256
	var temp := Author.new()
	var error: String = temp.restore_author(after)
	if not error.is_empty(): model.last_error = error; author_status_changed(model); return
	var command := {"op":"add_geom", "id":parent_id, "type":"mesh", "mesh":mesh_name} if geom_id.is_empty() else {"op":"set","id":geom_id,"values":{"mesh":mesh_name}}
	var result: Dictionary = GroupCommands.execute(temp, str(model.group_id) if model is Model else "@world", command) if _canonical_host(model) else Commands.execute(temp, command)
	if result.error.is_empty(): result.before = before; record_author_command(model, {"op":"add_mesh"}, result)
	else: model.last_error = result.error; author_status_changed(model)

func export_author(target: Node, directory: String) -> String:
	_apply_changes()
	if not is_instance_valid(target): return "导出目标已关闭，请重新选择。"
	var model := author_document_host(target)
	if not is_instance_valid(model) or not model.design: return "请选择 World、模型或其作者节点。"
	if not author_model_ready(model, true): return "请先修复模型并等待后台验证完成。"
	var copy: Dictionary = model.design.tree.duplicate(true)
	preload("res://addons/godot_mujoco/model/collision_settings.gd").write_world(copy,model.compilation_context().collision_options)
	if DirAccess.make_dir_recursive_absolute(directory.path_join("assets")) != OK: return "无法创建导出目录"
	for element in Xml.walk(copy):
		for key in element.get("attrs", {}):
			if key not in ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"]: continue
			var original: String = element.attrs[key]
			var digest := FileAccess.get_sha256(original)
			if digest.is_empty(): return "无法读取导出依赖：" + original
			var name := digest + "." + original.get_extension()
			if DirAccess.copy_absolute(original, directory.path_join("assets/" + name)) != OK: return "导出依赖失败：" + original
			element.attrs[key] = "assets/" + name
	if not model.design.initial_pose.is_empty() or not model.design.initial_controls.is_empty():
		var state: Dictionary = model.design.compiled_snapshot.get("state", {})
		var values := {"name":Commands.unique_name(copy,"key","author_initial")}
		if not model.design.initial_pose.is_empty():
			if not state.has("qpos"): return "缺少当前文档的初始关节状态，请等待验证。"
			values.qpos = Xml.numeric_text(state.qpos)
		if not model.design.initial_controls.is_empty():
			if not state.has("ctrl"): return "缺少当前文档的初始控制状态，请等待验证。"
			values.ctrl = Xml.numeric_text(state.ctrl)
		var keyframes := Xml.section(copy,"keyframe",true)
		keyframes.children.append({"tag":"key","id":Xml.uuid(),"attrs":values,"children":[]})
	var file := FileAccess.open(directory.path_join("model.xml"), FileAccess.WRITE)
	if not file: return "无法保存导出的 MJCF"
	file.store_string(Xml.write(copy))
	return "已导出 model.xml 与 assets/"

func run_author_test() -> void:
	var script = load("res://editor_acceptance.gd")
	if script:
		var runner = script.new(); EditorInterface.get_base_control().set_meta("mj_author_test", runner); runner.run(self)

func execute_editor_design(world: Node, command: Dictionary) -> Dictionary:
	if not world: return {"success":false, "error":"没有匹配的编辑器场景。"}
	var operation: String = command.get("op", "")
	if operation == "duplicate_model":
		var source: Node
		for node in all_nodes(world):
			if node is Model and node.design_instance_id == command.get("instance_id", ""): source = node; break
		if not source: return {"success":false, "error":"找不到要复制的设计模型。"}
		if _canonical_host(source):
			var placement: Transform3D = source.transform
			if command.get("pose") is Transform3D: placement = world.global_transform.affine_inverse() * command.pose
			else: placement.origin.x += 2.0
			var result: Dictionary = world.apply_author_command({"op":"duplicate_group", "group_id":source.group_id, "transform":placement, "name":command.get("name", str(source.name) + "_copy")})
			if not str(result.get("error", "")).is_empty(): return {"success":false, "error":result.error}
			var view: Variant = world.author_group_view(str(result.get("group_id", "")))
			return {"success":is_instance_valid(view), "error":"" if is_instance_valid(view) else "复制的模型组尚未发布。", "instance_id":view.design_instance_id if is_instance_valid(view) else ""}
		var copy: Node3D = source.duplicate()
		copy.design = source.design.fork()
		copy.design_instance_id = Xml.uuid()
		copy.name = command.get("name", str(source.name) + "_copy")
		copy.transform = source.transform
		if command.get("pose") is Transform3D: copy.transform = source.get_parent().global_transform.affine_inverse() * command.pose
		else: copy.position.x += 2.0
		var undo := get_undo_redo()
		undo.create_action("复制模型", UndoRedo.MERGE_DISABLE, world)
		undo.add_do_method(self, "attach_author_node", source.get_parent(), copy)
		undo.add_undo_method(source.get_parent(), "remove_child", copy)
		undo.add_do_reference(copy)
		undo.commit_action()
		return {"success":true, "error":"", "instance_id":copy.design_instance_id}
	if operation == "terrain_update":
		var target := world.get_node_or_null(command.get("path", ""))
		if not target is Terrain or not target.design: return {"success":false, "error":"找不到地形设计节点。"}
		var data: Resource = target.design.duplicate(true)
		if command.get("heights") is PackedFloat32Array: data.heights = command.heights.duplicate()
		elif command.get("index") is int or command.get("index") is float:
			var index: int = int(command.index)
			if not is_finite(float(command.index)) or float(index) != float(command.index): return {"success":false, "error":"地形索引必须为整数。"}
			if index < 0 or index >= data.heights.size(): return {"success":false, "error":"地形索引超出范围。"}
			data.heights[index] += float(command.get("delta", .1))
		var error: String = data.validate()
		if not error.is_empty(): return {"success":false, "error":error}
		var undo := get_undo_redo()
		undo.create_action("编辑地形", UndoRedo.MERGE_DISABLE, target)
		undo.add_do_property(target, "design", data)
		undo.add_undo_property(target, "design", target.design)
		undo.commit_action()
		return {"success":true, "error":""}
	return {"success":false, "error":"Unsupported editor design request"}

func run_author_gui() -> void:
	var runner = load("res://gui_probe.gd").new()
	EditorInterface.get_base_control().set_meta("mj_author_gui",runner)
	runner.run(self)

func run_live_test() -> void:
	var runner = load("res://live_editor_acceptance.gd").new()
	EditorInterface.get_base_control().set_meta("mj_live_test",runner)
	runner.run(self)

func run_presets_test() -> void:
	await load("res://acceptance.gd").new().run(self)

func run_tool_test(path: String) -> void:
	var runner = load(path).new()
	EditorInterface.get_base_control().set_meta("mj_tool_test",runner)
	await runner.run(self)
