@tool
extends VBoxContainer
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Service = preload("res://addons/godot_mujoco/model/compile_service.gd")
const ImportTransaction = preload("mjcf_import_transaction.gd")
var plugin: EditorPlugin
var model: Node
var document_target: Node
var selected_id := ""
var status: Label
var importer: Node
var canonical_importer: Node
var show_visuals := true
var show_collisions := false
var runtime_targets: OptionButton
var runtime_status: Label
var runtime_target_key := ""
var preset_service: Node
var preset_path := ""
var preset_target: WeakRef
var preset_revision := -1

func button(label: String, callback: Callable) -> Button:
	var result := Button.new()
	result.text = label
	result.pressed.connect(callback)
	add_child(result)
	return result

func _ready() -> void:
	button("载入 MJCF", import_dialog)
	button("导出 MJCF 与依赖", export_dialog)
	var help := Label.new()
	help.text = "场景树中选部件，Inspector 修改参数，操作轴移动/旋转。Ctrl+D 复制，Ctrl+S 保存。运行中修改会自动暂停，编译成功后手动继续。"
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(help)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(status)
	button("新增 body", func(): add_entity("body"))
	for shape in ["box", "sphere", "cylinder", "capsule", "ellipsoid", "plane"]:
		button("新增 " + shape, add_entity.bind("geom", shape))
	button("导入 mesh 几何", mesh_dialog)
	var add_joint := button("新增 joint", add_entity.bind("joint", "free"))
	add_joint.tooltip_text = "默认创建 free joint；选中后可在 Inspector 的 Mjcf → Type 中切换关节类型。"
	button("复制选中部件", func(): command({"op":"duplicate"}))
	button("删除选中部件", func(): command({"op":"delete"}))
	button("取消后台编译", func():
		if canonical_importer and canonical_importer.pending():
			canonical_importer.cancel()
			return
		if is_instance_valid(document_target) and document_target.author_scene:
			document_target.author_scene.cancel_compile()
			if plugin.author_debugger: plugin.author_debugger.cancel_model(document_target))
	button("恢复上次有效设计", restore_valid)
	importer = Service.new()
	add_child(importer)
	importer.completed.connect(import_finished)
	importer.status_changed.connect(func(message): status.text = message)
	canonical_importer = ImportTransaction.new()
	canonical_importer.plugin = plugin
	add_child(canonical_importer)
	canonical_importer.status_changed.connect(func(message): status.text = message)
	canonical_importer.completed.connect(canonical_import_finished)
	var separator := HSeparator.new(); add_child(separator)
	button("导出当前设计控制预设", save_preset_dialog)
	runtime_targets = OptionButton.new(); runtime_targets.fit_to_longest_item = false; add_child(runtime_targets)
	runtime_targets.item_selected.connect(func(index):
		runtime_target_key = runtime_targets.get_item_metadata(index); refresh_runtime_targets())
	runtime_status = Label.new(); runtime_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; add_child(runtime_status)
	button("应用整份运行预设", runtime_preset_dialog)
	button("取消待提交运行预设", func(): plugin.author_debugger.send_preset(runtime_target_key,"cancel_preset",{}))
	preset_service = Service.new(); add_child(preset_service)
	preset_service.completed.connect(preset_captured)
	plugin.author_debugger.instances_changed.connect(refresh_runtime_targets)
	refresh_runtime_targets()
	refresh()

func select(node: Node) -> void:
	selected_id = ""
	model = null
	document_target = plugin.author_document_host(node) if is_instance_valid(node) else null
	if node and node.has_method("author_kind"):
		var owner_model: Node = node.author_model()
		if owner_model is Model: model = owner_model
		selected_id = node.entity_id
	elif node is Model: model = node
	refresh()

func refresh() -> void:
	if not status: return
	if not is_instance_valid(document_target):
		document_target = null
		if not is_instance_valid(model): model = null
		status.text = "选择 World、模型或 body / geom / joint；也可直接载入 MJCF。"
	elif not document_target.design:
		status.text = "请选择或导入当前 MJCF 作者设计。"
	else:
		status.text = "%s · 设计版本 %d\n%s" % [document_target.name, document_target.design.revision, document_target.author_scene.compiled_status if document_target.author_scene else "初始化"]
		if not document_target.last_error.is_empty(): status.text += "\n" + document_target.last_error

func import_dialog() -> void:
	var scene := EditorInterface.get_edited_scene_root()
	if not scene is Node3D:
		status.text = "请先打开或新建一个 3D 场景。"
		return
	var target: Node = _selected_import_world()
	var parent: Node = _new_import_parent(scene) if not target else null
	var capture := {"scene":weakref(scene), "target":weakref(target) if target else null, "parent":weakref(parent) if parent else null,
		"script":target.get_script() if target else parent.get_script(), "canonical":bool(target.canonical_authoring) if target else false}
	var dialog := EditorFileDialog.new()
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	dialog.filters = PackedStringArray(["*.xml ; MJCF"])
	add_child(dialog)
	dialog.file_selected.connect(func(path):
		var original: Variant = capture.target.get_ref() if capture.target else capture.parent.get_ref()
		if EditorInterface.get_edited_scene_root() != capture.scene.get_ref() or not is_instance_valid(original) or original.get_script() != capture.script:
			status.text = "原先的导入位置已关闭或改变，请重新选择后导入。"
		elif capture.target and (not capture.canonical or not original.get("canonical_authoring")):
			status.text = "此 World 尚未采用统一 MJCF，请在新的 3D 场景导入。"
		else: import_file(path, capture.target, capture.parent)
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	dialog.popup_centered_ratio(.65)

func _selected_import_world() -> Node:
	var selected := EditorInterface.get_selection().get_selected_nodes()
	var target: Node = selected[0] if selected.size() == 1 else null
	while target and not target is World: target = target.get_parent()
	return target

func _new_import_parent(root: Node) -> Node:
	var selected := EditorInterface.get_selection().get_selected_nodes()
	var parent: Node = selected[0] if selected.size() == 1 and selected[0] is Node3D else root
	while parent and (parent is Model or parent.has_method("author_kind")): parent = parent.get_parent()
	return parent if parent is Node3D else root

func import_file(path: String, pinned: WeakRef = null, fresh_parent: WeakRef = null) -> void:
	var root := EditorInterface.get_edited_scene_root()
	if not root is Node3D:
		status.text = "请先打开或新建一个 3D 场景。"
		return
	if path.get_extension().to_lower() != "xml":
		status.text = "仅支持 MJCF XML，请重新导入源文件。"
		return
	var parent: Node = pinned.get_ref() if pinned else (_selected_import_world() if not fresh_parent else null)
	if pinned and (not is_instance_valid(parent) or not parent.get("canonical_authoring")):
		status.text = "原先选择的 World 已关闭或改变，请重新选择后导入。"
		return
	if parent and parent.canonical_authoring:
		var result: Dictionary = canonical_importer.begin(path, parent)
		if not result.get("accepted", false): status.text = result.error
		return
	if parent:
		status.text = "此 World 尚未采用统一 MJCF，请在新的 3D 场景导入。"
		return
	var target: Variant = fresh_parent.get_ref() if fresh_parent else _new_import_parent(root)
	if not is_instance_valid(target):
		status.text = "原先的导入位置已关闭，请重新选择后导入。"
		return
	var result: Dictionary = canonical_importer.begin_new(path, target)
	if not result.get("accepted", false): status.text = result.error

func canonical_import_finished(result: Dictionary) -> void:
	if not result.get("success", false):
		status.text = str(result.get("error", "导入已取消"))
		return
	status.text = "MJCF 已载入新的 World，可撤销整次导入。" if result.get("new_world", false) else "MJCF 已合并到当前 World，可撤销整次导入。"
	if not result.get("new_world", false): return
	var target: Variant = instance_from_id(int(result.get("world_object_id", 0)))
	var scene := EditorInterface.get_edited_scene_root()
	if not is_instance_valid(target) or not target is World or not is_instance_valid(scene) or not scene.is_ancestor_of(target) or not target.canonical_authoring: return
	var source: Variant = target.world_design
	if not is_instance_valid(source) or not source is Author or source.document_id != result.target_document_id: return
	var group: Node = target.author_group_view(str(result.group_id))
	if not is_instance_valid(group): return
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(group)
	select(group)
	status.text = "MJCF 已载入新的 World，可撤销整次导入。"

func import_finished(result: Dictionary) -> void:
	# Retained for callers consuming worker publications; ordinary file imports
	# use the pinned transaction above, including their first World.
	if not result.get("success", false) or not result.has("author"): status.text = result.get("error", "导入失败"); return
	var design := Author.new()
	var error: String = design.restore_author(result.author)
	if not error.is_empty(): status.text = error; return
	error = preload("res://addons/godot_mujoco/model/author_builder.gd").apply_result(design, result)
	if not error.is_empty(): status.text = error; return
	create_model(design)

func create_model(_design: Resource) -> void:
	status.text = "请通过“载入 MJCF”创建 World，以完成源文件与依赖验证。"

func parent_identity() -> String:
	if not model or selected_id.is_empty(): return ""
	var item: Dictionary = model.design.entity(selected_id)
	return selected_id if item.get("kind") == "body" else str(item.get("parent_id", ""))

func add_entity(kind: String, type := "") -> void:
	if not model or not model.design: status.text = "请先选择一个节点化 MJCF 模型。"; return
	var operation := {"op":"add_" + kind, "id":parent_identity()}
	if not type.is_empty(): operation.type = type
	var result: Dictionary = model.apply_author_command(operation)
	if not result.get("error", "").is_empty(): status.text = result.error
	elif kind == "joint" and result.has("selected") and model.author_scene:
		var joint: Node = model.author_scene.nodes.get(result.selected)
		if joint:
			EditorInterface.get_selection().clear()
			EditorInterface.get_selection().add_node(joint)

func command(value: Dictionary) -> void:
	if not model or not model.design or selected_id.is_empty(): return
	value.id = selected_id
	var result: Dictionary = model.apply_author_command(value)
	if not result.get("error", "").is_empty(): status.text = result.error

func restore_valid() -> void:
	if not is_instance_valid(document_target) or not document_target.author_scene or document_target.author_scene.last_valid.is_empty(): return
	var result := {"before":document_target.design.author_snapshot(), "after":document_target.author_scene.last_valid}
	plugin.record_author_command(document_target, {"op":"restore"}, result)

func mesh_dialog() -> void:
	if not model or not model.design: return
	var dialog := EditorFileDialog.new()
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	dialog.filters = PackedStringArray(["*.obj,*.stl ; MuJoCo mesh"])
	add_child(dialog)
	dialog.file_selected.connect(func(path):
		plugin.add_mesh_asset(model, parent_identity(), path)
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	dialog.popup_centered_ratio(.65)

func export_dialog() -> void:
	if not is_instance_valid(document_target) or not document_target.design: return
	var target := weakref(document_target)
	var dialog := EditorFileDialog.new()
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	add_child(dialog)
	dialog.dir_selected.connect(func(path):
		var current: Variant = target.get_ref()
		status.text = plugin.export_author(current, path) if is_instance_valid(current) else "导出目标已关闭，请重新选择。"
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	dialog.popup_centered_ratio(.65)

func update_overlay_visibility() -> void:
	pass # ViewControls owns render visibility; it never edits physical design.

func shutdown() -> void:
	if canonical_importer: canonical_importer.cancel("", "导入面板已关闭")
	if importer: importer.cancel()
	if preset_service: preset_service.cancel()
	if plugin.author_debugger.instances_changed.is_connected(refresh_runtime_targets): plugin.author_debugger.instances_changed.disconnect(refresh_runtime_targets)

func refresh_runtime_targets() -> void:
	if not runtime_targets: return
	var targets: Dictionary = plugin.author_debugger.runtime_targets()
	runtime_targets.clear()
	for key in targets:
		runtime_targets.add_item(str(targets[key].label))
		runtime_targets.set_item_metadata(runtime_targets.item_count-1,key)
		if key == runtime_target_key: runtime_targets.select(runtime_targets.item_count-1)
	if not targets.has(runtime_target_key): runtime_target_key = str(targets.keys()[0]) if not targets.is_empty() else ""
	if runtime_target_key.is_empty(): runtime_status.text = "F5 运行后可选择实例应用控制预设。"; return
	var value: Dictionary = targets[runtime_target_key]
	var outcome: Dictionary = value.get("preset", {})
	runtime_status.text = "revision %d · %s" % [value.revision,"pending" if value.pending else "ready"]
	if not outcome.is_empty(): runtime_status.text += " · %s #%d" % [outcome.get("status",""),outcome.get("request",0)]
	if not value.get("error", "").is_empty(): runtime_status.text += "\n" + str(value.error)

func runtime_preset_dialog() -> void:
	var targets: Dictionary = plugin.author_debugger.runtime_targets()
	if not targets.has(runtime_target_key): return
	var key := runtime_target_key
	var revision: int = targets[key].revision
	var dialog := EditorFileDialog.new(); dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE; dialog.filters = PackedStringArray(["*.json ; 控制预设 v2"])
	add_child(dialog)
	dialog.file_selected.connect(func(path):
		var current: Dictionary = plugin.author_debugger.runtime_targets()
		var loaded: Dictionary = preload("control_presets.gd").read_file(path)
		if key != runtime_target_key or not current.has(key) or current[key].revision != revision: runtime_status.text = "运行目标或版本已变化，请重新选择预设。"
		elif not loaded.error.is_empty(): runtime_status.text = loaded.error
		elif not plugin.author_debugger.send_preset(key,"preset",{"preset":loaded.value}): runtime_status.text = "目标不可用或正在提交。"
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free); dialog.popup_centered_ratio(.65)

func save_preset_dialog() -> void:
	if not model or not model.design: return
	var host: Node = plugin.author_document_host(model)
	if host is World and host.canonical_authoring:
		var runtime_error: String = host.canonical_runtime_error()
		if not runtime_error.is_empty(): status.text = runtime_error; return
	var target := weakref(model)
	var revision: int = model.design.revision
	var dialog := EditorFileDialog.new(); dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE; dialog.filters = PackedStringArray(["*.json ; 控制预设 v2"])
	add_child(dialog)
	dialog.file_selected.connect(func(path):
		var selected: Node = target.get_ref()
		if selected and selected.design.revision == revision:
			preset_target = target; preset_revision = revision; preset_path = path
			preset_service.submit({"op":"capture_preset", "author":selected.design.author_snapshot(), "context":selected.compilation_context(), "scope":selected.runtime_group_descriptor() if selected.is_canonical_group() else {}})
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free); dialog.popup_centered_ratio(.65)

func preset_captured(result: Dictionary) -> void:
	if not result.get("success",false): status.text = result.get("error","预设导出失败"); return
	var target: Node = preset_target.get_ref() if preset_target else null
	if not target or target.design.revision != preset_revision: status.text = "设计已变化，请重新导出预设。"; return
	var file := FileAccess.open(preset_path+".tmp",FileAccess.WRITE)
	if not file: status.text = "无法写入预设"; return
	file.store_string(JSON.stringify(result.preset,"\t")); file.close()
	status.text = "控制预设已导出" if DirAccess.rename_absolute(preset_path+".tmp",preset_path)==OK else "无法保存预设"
