@tool
extends VBoxContainer
## Explicit complete source proposals; file selection alone never writes MJCF.
const Fields = preload("res://addons/godot_mujoco/model/scene_fields.gd")
var target: WeakRef
var target_script: WeakRef
var target_id := ""
var plugin: EditorPlugin
var mode := OptionButton.new()
var inputs := VBoxContainer.new()
var status := Label.new()
var clears := Label.new()
var editors := {}
var before: Dictionary = {}
var host_ref: WeakRef
var source_ref: WeakRef
var apply_button := Button.new()
var cancel_button := Button.new()

func bind(node: Node) -> void:
	target = weakref(node)
	target_script = weakref(node.get_script()); target_id = str(node.scene_id)
	var host: Variant = node.author_document_host()
	if not is_instance_valid(host) or not host.world_design: return
	host_ref = weakref(host); source_ref = weakref(host.world_design); before = host.world_design.author_snapshot()
	var title := Label.new(); title.text = "天空盒源 · 批量替换"; add_child(title)
	for label in ["程序纹理","单个 PNG / KTX 文件","PNG / KTX 图集","六面 PNG / KTX 文件"]: mode.add_item(label)
	add_child(mode); add_child(inputs)
	var record: Dictionary = node.scene_item()
	mode.select(0 if record.get("source_mode") == "procedural" else 3 if record.get("source_mode") == "faces" else 2 if record.get("local_attrs",{}).has("gridlayout") else 1)
	mode.item_selected.connect(func(_index): _build_inputs())
	clears.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; add_child(clears)
	var buttons := HBoxContainer.new(); add_child(buttons)
	apply_button.text = "验证并应用整组源设置"; apply_button.pressed.connect(_apply); buttons.add_child(apply_button)
	cancel_button.text = "取消验证"; cancel_button.pressed.connect(func():
		var current: Variant = host_ref.get_ref()
		if is_instance_valid(current): current.cancel_scene_asset_operation())
	buttons.add_child(cancel_button)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; add_child(status)
	var note := Label.new(); note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.text = "只影响 MuJoCo 原生渲染。KTX 保留原始文件，当前固定 MuJoCo 3.16 若无法作为 RGB 天空盒读取会明确拒绝。文件写入工程后随 MJCF 保存与导出。"; add_child(note)
	_build_inputs()

func _build_inputs() -> void:
	for child in inputs.get_children(): inputs.remove_child(child); child.queue_free()
	editors.clear()
	var node: Variant = target.get_ref()
	if not is_instance_valid(node) or node.get_script() != target_script.get_ref() or not node.has_method("scene_item"): return
	var attrs: Dictionary = node.scene_item().get("local_attrs",{})
	if mode.selected == 0:
		var builtin := OptionButton.new()
		for item in ["gradient","checker","flat"]: builtin.add_item(item)
		builtin.select(maxi(0,["gradient","checker","flat"].find(str(attrs.get("builtin","gradient")))))
		inputs.add_child(builtin); editors.builtin = builtin
		_text("width",str(attrs.get("width","256"))); _text("height",str(attrs.get("height","256")))
		_text("rgb1",str(attrs.get("rgb1",".3 .5 .7"))); _text("rgb2",str(attrs.get("rgb2",".02 .02 .03")))
	elif mode.selected in [1,2]:
		_file("file",str(attrs.get("file","")))
		if mode.selected == 2: _text("gridsize",str(attrs.get("gridsize","3 4"))); _text("gridlayout",str(attrs.get("gridlayout",".U..LFRB.D..")))
	else:
		for key in Fields.FILE_FIELDS.slice(1): _file(key,str(attrs.get(key,"")))
	clears.text = "应用时显式清除：" + ", ".join(_clear_fields()) + "。未列出的天空盒属性保持原值。"

func _text(key: String, value: String) -> void:
	var row := HBoxContainer.new(); var label := Label.new(); label.text = key; row.add_child(label)
	var edit := LineEdit.new(); edit.text = value; edit.name = "SkyDraft_" + key; edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL; row.add_child(edit)
	inputs.add_child(row); editors[key] = edit

func _file(key: String, value: String) -> void:
	_text(key,value)
	var edit: LineEdit = editors[key]; var row := edit.get_parent()
	var browse := Button.new(); browse.text = "选择…"; row.add_child(browse)
	browse.pressed.connect(func():
		var dialog := EditorFileDialog.new(); dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE; dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
		dialog.filters = PackedStringArray(["*.png,*.ktx ; Sky PNG / KTX"])
		add_child(dialog); dialog.file_selected.connect(func(path):
			if is_instance_valid(edit): edit.text = path)
		dialog.popup_centered_ratio(.75); dialog.popup_hide.connect(dialog.queue_free))

func _clear_fields() -> Array:
	var result: Array = Fields.FILE_FIELDS.duplicate()
	result.append_array(["builtin","gridsize","gridlayout"])
	return result

func _apply() -> void:
	var node: Variant = target.get_ref(); var host: Variant = host_ref.get_ref()
	if not is_instance_valid(node) or node.get_script() != target_script.get_ref() or not node.has_method("author_document_host") or str(node.scene_id) != target_id or not is_instance_valid(host) or node.author_document_host() != host or source_ref.get_ref() != host.world_design or not host.world_design.matches_author_snapshot(before):
		status.text = "草稿已过期：重新选择 Sky 后再替换源。"; return
	var values := {}; var files := {}
	for key in editors:
		if key == "builtin": values[key] = editors[key].get_item_text(editors[key].selected)
		elif key in Fields.FILE_FIELDS:
			var path: String = editors[key].text.strip_edges()
			if not path.is_empty(): files[key] = path
		else: values[key] = editors[key].text
	var command := {"op":"scene_set_sky","id":str(node.scene_id),"values":values,"explicit_clears":_clear_fields()}
	var result: Dictionary = host.replace_scene_sky_source(node,command,files)
	status.text = str(result.error) if not str(result.get("error", "")).is_empty() else "正在后台验证完整天空盒源；成功后写入一个历史操作。"
	if result.get("pending",false):
		apply_button.disabled = true
		host.scene_asset_finished.connect(_finished,CONNECT_ONE_SHOT)

func _finished(result: Dictionary) -> void:
	apply_button.disabled = false
	status.text = "已应用天空盒源。" if result.get("success",false) else str(result.get("error","验证失败"))
	var host: Variant = host_ref.get_ref()
	if result.get("success",false) and is_instance_valid(host): before = host.world_design.author_snapshot()
