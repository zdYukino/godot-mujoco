@tool
extends VBoxContainer
## Compact source-ID editor; scalar live controls attach to live_section in C.
const Actuators = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const Fields = preload("res://addons/godot_mujoco/model/actuator_fields.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const LiveDetails = preload("actuator_live_details.gd")
var plugin: EditorPlugin
var collection: Node3D
var search_box: LineEdit
var actuator_list: ItemList
var add_button: Button
var delete_button: Button
var fields := {}
var type_picker: OptionButton
var joint_picker: OptionButton
var advanced_toggle: Button
var live_section: VBoxContainer
var status: Label
var _details: VBoxContainer
var _advanced: VBoxContainer
var _initial_type: LineEdit
var _convert: Button
var _type_form: VBoxContainer
var _type_preview: Label
var _new_form: VBoxContainer
var _new_type: OptionButton
var _new_joint: OptionButton
var _new_name: LineEdit
var _new_initial: LineEdit
var _create: Button
var _unit: Label
var _provenance := {}
var _resets := {}
var _read_only := false
var _updating := false
var _roster_key := ""
var _layout_key := ""
var _joint_key := ""
var _bound_id := ""
var _bound_type := ""
var _poll_at := 0
var _model_ref: WeakRef
var _pending_selection := ""
var _pending_was_add := false
var _pending_request := ""
var _retiring := false

func bind(node: Node3D) -> void:
	collection = node
	name = "ActuatorsEditor"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build()
	collection.selection_changed.connect(_selected)
	collection.collection_changed.connect(_refresh)
	collection.projection_retiring.connect(_projection_retiring)
	var model: Node = collection.collection_model()
	if model:
		_model_ref = weakref(model)
		model.author_command_finished.connect(_command_finished)
	_refresh()

func _exit_tree() -> void:
	_retiring = true
	_disconnect_view()

func _disconnect_view() -> void:
	if is_instance_valid(live_section): live_section.shutdown()
	if is_instance_valid(collection) and collection is Actuators:
		if collection.projection_retiring.is_connected(_projection_retiring): collection.projection_retiring.disconnect(_projection_retiring)
		if collection.selection_changed.is_connected(_selected): collection.selection_changed.disconnect(_selected)
		if collection.collection_changed.is_connected(_refresh): collection.collection_changed.disconnect(_refresh)
	var model: Variant = _model_ref.get_ref() if _model_ref else null
	if is_instance_valid(model) and model.has_signal("author_command_finished") and model.author_command_finished.is_connected(_command_finished): model.author_command_finished.disconnect(_command_finished)
	_model_ref = null
	_pending_was_add = false
	_pending_request = ""
	_pending_selection = ""

func _collection_available() -> bool:
	return not _retiring and not is_queued_for_deletion() and is_instance_valid(collection) and collection is Actuators and not collection.is_queued_for_deletion() and not collection._retiring and not collection.has_meta(Actuators.Retirement.PENDING)

func _bound_model() -> Node:
	if not _collection_available(): return null
	var model: Variant = _model_ref.get_ref() if _model_ref else null
	if not is_instance_valid(model) or not model.has_method("apply_author_command") or model.is_queued_for_deletion() or not model.is_inside_tree(): return null
	return model if collection.collection_model() == model else null

func _process(_delta: float) -> void:
	if Time.get_ticks_msec() < _poll_at: return
	_poll_at = Time.get_ticks_msec() + 200
	_refresh()

func _build() -> void:
	var heading := Label.new(); heading.text = "执行器"; add_child(heading)
	search_box = LineEdit.new(); search_box.name = "ActuatorSearch"; search_box.placeholder_text = "搜索名称、类型或关节"
	search_box.text_changed.connect(func(_value): _roster_key = ""; _refresh())
	add_child(search_box)
	actuator_list = ItemList.new(); actuator_list.name = "ActuatorList"
	actuator_list.custom_minimum_size.y = 150; actuator_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actuator_list.item_selected.connect(func(index):
		if not _updating and _bound_model(): collection.select_actuator(str(actuator_list.get_item_metadata(index))))
	add_child(actuator_list)
	var actions := HBoxContainer.new(); add_child(actions)
	add_button = Button.new(); add_button.text = "新增"; add_button.name = "AddActuator"; actions.add_child(add_button)
	add_button.pressed.connect(func():
		if not _bound_model(): return
		_new_form.visible = not _new_form.visible; _refresh_new_targets(); _refresh())
	delete_button = Button.new(); delete_button.text = "删除选中项"; delete_button.name = "DeleteActuator"; actions.add_child(delete_button)
	delete_button.pressed.connect(func():
		if _bound_model(): _request({"op":"delete_actuator", "id":collection.selected_id}))
	_build_new_form()
	_details = VBoxContainer.new(); _details.name = "SelectedActuatorDetails"; add_child(_details)
	live_section = LiveDetails.new(); add_child(live_section)
	status = Label.new(); status.name = "ActuatorStatus"; status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; add_child(status)

func _row(parent: Control, label: String) -> HBoxContainer:
	var row := HBoxContainer.new(); parent.add_child(row)
	var caption := Label.new(); caption.text = label; caption.custom_minimum_size.x = 78; row.add_child(caption)
	return row

func _new_picker(parent: Control, label: String) -> OptionButton:
	var row := _row(parent, label)
	var picker := OptionButton.new(); picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	picker.clip_text = true; row.add_child(picker)
	return picker

func _build_new_form() -> void:
	_new_form = VBoxContainer.new(); _new_form.name = "NewActuatorForm"; _new_form.visible = false; add_child(_new_form)
	_new_type = _new_picker(_new_form, "类型"); _new_type.name = "NewActuatorType"
	for kind in Fields.TYPES: _new_type.add_item(kind)
	_new_joint = _new_picker(_new_form, "绑定关节"); _new_joint.name = "NewActuatorJoint"
	var row := _row(_new_form, "名称")
	_new_name = LineEdit.new(); _new_name.name = "NewActuatorName"; _new_name.placeholder_text = "留空自动命名"; _new_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL; row.add_child(_new_name)
	row = _row(_new_form, "初始控制")
	_new_initial = LineEdit.new(); _new_initial.name = "NewActuatorInitial"; _new_initial.text = "0"; _new_initial.size_flags_horizontal = Control.SIZE_EXPAND_FILL; row.add_child(_new_initial)
	row = HBoxContainer.new(); _new_form.add_child(row)
	_create = Button.new(); _create.name = "CreateActuator"; _create.text = "创建"; row.add_child(_create)
	_create.pressed.connect(_create_actuator)
	var cancel := Button.new(); cancel.text = "取消"; row.add_child(cancel); cancel.pressed.connect(func(): _new_form.hide())

func _refresh_new_targets() -> void:
	if not _new_form.visible: return
	var model := _bound_model()
	if not model or not model.design: return
	var selected: String = str(_new_joint.get_item_metadata(_new_joint.selected)) if _new_joint.selected >= 0 else ""
	_new_joint.clear()
	if _bound_model() != model: return
	for target in Fields.targets(model.design, Fields.scope_snapshot(model)):
		_new_joint.add_item(str(target.name) + " (" + str(target.type) + ")")
		_new_joint.set_item_metadata(_new_joint.item_count - 1, target.id)
		if target.id == selected: _new_joint.select(_new_joint.item_count - 1)
	_create.disabled = _new_joint.item_count == 0 or model.author_command_pending

func _create_actuator() -> void:
	if not _bound_model() or _new_joint.selected < 0: return
	var parsed := Fields.numeric_value(_new_initial.text, 1)
	if not parsed.error.is_empty(): status.text = parsed.error; return
	_request({"op":"add_actuator", "type":_new_type.get_item_text(_new_type.selected), "joint_id":_new_joint.get_item_metadata(_new_joint.selected), "name":_new_name.text, "initial_control":parsed.values[0]})

func _selected(_identity: String) -> void:
	if not _bound_model(): return
	live_section.retire()
	_new_form.hide()
	if not _bound_model(): return
	# A focused field retains its original source-ID binding through focus exit.
	for editor in fields.values():
		if is_instance_valid(editor) and editor.has_focus():
			editor.release_focus()
			if not _bound_model(): return
	_refresh()

func _display(value: Variant) -> String:
	if value == null: return ""
	if value is Array or value is PackedFloat64Array: return Xml.numeric_text(value)
	return JSON.stringify(float(value), "", false, true) if typeof(value) in [TYPE_FLOAT, TYPE_INT] else str(value)

func _line(key: String, label: String, parent: Control) -> void:
	var row := _row(parent, label)
	var edit := LineEdit.new(); edit.name = "Actuator_" + key; edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(edit); fields[key] = edit
	edit.text_submitted.connect(func(_value): _commit_text(key, edit))
	edit.focus_exited.connect(func(): _commit_text(key, edit))
	edit.gui_input.connect(func(event):
		if not _bound_model(): return
		if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
			edit.text = str(edit.get_meta("base_text", edit.text))
			if not _bound_model() or not is_instance_valid(edit) or edit.is_queued_for_deletion(): return
			edit.accept_event(); edit.release_focus())
	var reset := Button.new(); reset.text = "↶"; reset.tooltip_text = "恢复继承 / 默认值"; row.add_child(reset); _resets[key] = reset
	reset.pressed.connect(func(): _reset_field(key, edit))
	var note := Label.new(); note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; parent.add_child(note); _provenance[key] = note

func _limit(key: String, label: String) -> void:
	var picker := _new_picker(_advanced, label); picker.name = "Actuator_" + key
	for title in ["继承 / 未设置", "false", "true", "auto"]: picker.add_item(title)
	fields[key] = picker
	picker.item_selected.connect(func(index):
		if _updating or not _bound_model(): return
		var value: Variant = null if index == 0 else picker.get_item_text(index)
		_request({"op":"update_actuator", "id":str(picker.get_meta("source_id", "")), "values":{key:value}}))
	var note := Label.new(); note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; _advanced.add_child(note); _provenance[key] = note

func _build_details(entry: Dictionary) -> void:
	for child in _details.get_children(): _details.remove_child(child); child.queue_free()
	fields.clear(); _provenance.clear(); _resets.clear()
	_line("name", "名称", _details)
	type_picker = _new_picker(_details, "类型"); type_picker.name = "ActuatorType"
	for kind in Fields.TYPES: type_picker.add_item(kind)
	if entry.type not in Fields.TYPES: type_picker.add_item(entry.type)
	type_picker.item_selected.connect(func(_index):
		if not _updating and _bound_model():
			_type_form.visible = type_picker.get_item_text(type_picker.selected) != _bound_type
			if not _bound_model(): return
			_initial_type.text = ""
			if _bound_model(): _refresh_type_preview(); _refresh())
	_type_form = VBoxContainer.new(); _type_form.name = "ActuatorTypeConversion"; _type_form.visible = false; _details.add_child(_type_form)
	_type_preview = Label.new(); _type_preview.name = "ActuatorTypePreview"; _type_preview.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; _type_form.add_child(_type_preview)
	_initial_type = LineEdit.new(); _initial_type.name = "NewTypeInitialControl"; _initial_type.placeholder_text = "输入新类型的初始控制值"; _type_form.add_child(_initial_type)
	_convert = Button.new(); _convert.name = "ActuatorTypeApply"; _convert.text = "确认更改类型"; _type_form.add_child(_convert)
	var cancel_type := Button.new(); cancel_type.name = "ActuatorTypeCancel"; cancel_type.text = "取消更改类型"; _type_form.add_child(cancel_type)
	cancel_type.pressed.connect(func():
		if not _bound_model(): return
		type_picker.select(Fields.TYPES.find(_bound_type)); _initial_type.text = ""
		if _bound_model(): _type_form.hide(); _refresh())
	_convert.pressed.connect(func():
		if not _bound_model(): return
		var parsed := Fields.numeric_value(_initial_type.text, 1)
		if not parsed.error.is_empty(): status.text = parsed.error; return
		_request({"op":"update_actuator", "id":_bound_id, "type":type_picker.get_item_text(type_picker.selected), "initial_control":parsed.values[0]}))
	joint_picker = _new_picker(_details, "绑定关节"); joint_picker.name = "ActuatorJoint"
	joint_picker.item_selected.connect(func(index):
		if not _updating and _bound_model(): _request({"op":"update_actuator", "id":str(joint_picker.get_meta("source_id", "")), "joint_id":joint_picker.get_item_metadata(index)}))
	_line("initial_control", "初始控制", _details)
	_unit = Label.new(); _unit.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; _details.add_child(_unit)
	advanced_toggle = Button.new(); advanced_toggle.text = "高级参数"; advanced_toggle.name = "ActuatorAdvanced"; advanced_toggle.toggle_mode = true; _details.add_child(advanced_toggle)
	_advanced = VBoxContainer.new(); _advanced.name = "ActuatorAdvancedFields"; _advanced.visible = false; _details.add_child(_advanced)
	advanced_toggle.toggled.connect(func(value): _advanced.visible = value and not _type_form.visible)
	for key in Fields.FAMILY_FIELDS.get(entry.type, []): _line(key, key, _advanced)
	if entry.editable:
		_line("gear", "传动比 gear", _advanced)
		_limit("ctrllimited", "控制限制")
		_line("ctrlrange", "控制范围", _advanced)
		_limit("forcelimited", "输出力限制")
		_line("forcerange", "输出力范围", _advanced)

func _refresh() -> void:
	if _updating: return
	var model := _bound_model()
	if not _collection_available(): return
	if not model or not model.design:
		status.text = "请先为模型指定设计资源。"; add_button.disabled = true; delete_button.disabled = true; return
	_updating = true
	var stage: Dictionary = Fields.scope_snapshot(model)
	var source_host: Node = model.author_document_host() if model.has_method("author_document_host") else model
	var source_error: String = str(source_host.last_error) if is_instance_valid(source_host) else ""
	if source_error.is_empty(): source_error = str(model.last_error)
	var roster: Array = stage.actuators
	var labels := PackedStringArray([search_box.text])
	for record in roster: labels.append(str(record.id) + ":" + str(record.tag) + ":" + str(record.attrs.get("name", "")) + ":" + str(record.attrs.get("joint", "")))
	var roster_key := "\n".join(labels)
	if roster_key != _roster_key:
		_roster_key = roster_key; actuator_list.clear()
		for record in roster:
			var text := str(record.attrs.get("name", record.tag)) + "   " + str(record.tag) + " → " + str(record.attrs.get("joint", "其他传动"))
			if not search_box.text.is_empty() and not text.to_lower().contains(search_box.text.to_lower()): continue
			actuator_list.add_item(text)
			actuator_list.set_item_metadata(actuator_list.item_count - 1, record.id)
	for index in actuator_list.item_count:
		if actuator_list.get_item_metadata(index) == collection.selected_id: actuator_list.select(index)
		elif actuator_list.is_selected(index): actuator_list.deselect(index)
	if _bound_model() != model: _updating = false; return
	var entry := Fields.detail(model, collection.selected_id, stage, Fields.native_index(model))
	var pending: bool = model.author_command_pending or model.actuator_projection_pending > 0
	add_button.disabled = pending or Fields.targets(model.design, stage).is_empty()
	delete_button.disabled = pending or entry.is_empty() or not entry.get("editable", false)
	if entry.is_empty():
		live_section.configure(plugin, model, "", {}, pending)
		_details.hide()
		status.text = "正在验证修改…" if pending else source_error
		if status.text.is_empty():
			status.text = "先为模型添加 hinge / slide 关节。" if Fields.targets(model.design, stage).is_empty() else "填写新执行器后点击创建。" if _new_form.visible else "没有执行器。点击新增，选择类型和关节。" if roster.is_empty() else "选择一个执行器查看参数。"
		_updating = false; return
	_details.visible = not _new_form.visible
	live_section.configure(plugin, model, str(entry.id), entry, pending)
	live_section.visible = not _new_form.visible
	var layout_key := str(entry.type) + ":" + str(entry.editable)
	if layout_key != _layout_key:
		_layout_key = layout_key; _build_details(entry)
		if _bound_model() != model: _updating = false; return
	var changed_entry: bool = _bound_id != entry.id or _bound_type != entry.type
	_bound_id = entry.id; _bound_type = entry.type
	if changed_entry:
		type_picker.select(Fields.TYPES.find(entry.type) if entry.type in Fields.TYPES else type_picker.item_count - 1)
		_type_form.hide()
		if _bound_model() != model: _updating = false; return
	var type_draft: bool = _type_form.visible
	var compatibility: bool = entry.type == "intvelocity"
	for key in fields:
		var editor: Control = fields[key]
		editor.set_meta("source_id", entry.id)
		var local := false
		var value: Variant = null
		if key == "name": value = entry.name; local = true
		elif key == "initial_control": value = entry.initial_control; local = entry.initial_defined
		else:
			var source_field: Dictionary = entry.fields.get(key, {})
			value = source_field.get("value"); local = source_field.get("local", false)
		var enabled: bool = not pending and (entry.editable or (compatibility and key in ["kp", "kv"])) and (not type_draft or key in ["name", "initial_control"])
		if editor is LineEdit:
			editor.editable = enabled and not (key == "gear" and not local and entry.effective.is_empty())
			if changed_entry or not editor.has_focus():
				editor.text = _display(value)
				if _bound_model() != model: _updating = false; return
				editor.set_meta("base_text", editor.text)
				editor.placeholder_text = "继承值待验证" if value == null else ""
		else:
			editor.disabled = not enabled
			editor.select(0 if not local else {"false":1, "true":2, "auto":3}.get(str(entry.source.attrs.get(key)), 0))
		if _resets.has(key): _resets[key].disabled = pending or not local or not enabled or key == "name"
		if _provenance.has(key):
			_provenance[key].text = ("本地覆盖" if local else "继承 / 默认") + (" · 等待验证" if value == null else "")
			if key in ["ctrllimited", "forcelimited"] and not entry.effective.is_empty(): _provenance[key].text += " · 有效：" + str(entry.effective.get("ctrl_limited" if key == "ctrllimited" else "force_limited"))
	advanced_toggle.visible = not type_draft
	_advanced.visible = not type_draft and advanced_toggle.button_pressed
	type_picker.disabled = pending or not entry.editable; _convert.disabled = pending
	joint_picker.set_meta("source_id", entry.id)
	var joint_targets := Fields.targets(model.design, stage)
	var joint_labels := PackedStringArray()
	for target in joint_targets: joint_labels.append(str(target.id) + ":" + str(target.name) + ":" + str(target.type))
	var joint_key := "\n".join(joint_labels)
	if joint_key != _joint_key or changed_entry:
		_joint_key = joint_key; joint_picker.clear()
		for target in joint_targets:
			joint_picker.add_item(str(target.name) + " (" + str(target.type) + ")")
			joint_picker.set_item_metadata(joint_picker.item_count - 1, target.id)
	if not joint_picker.get_popup().visible:
		for index in joint_targets.size():
			if joint_targets[index].name == entry.joint: joint_picker.select(index)
	joint_picker.disabled = pending or not entry.editable
	_unit.text = ("当前控制单位：" if type_draft else "控制单位：") + str(entry.unit)
	if type_draft: _refresh_type_preview()
	if _bound_model() != model: _updating = false; return
	status.text = "正在验证修改…" if pending else source_error
	if not entry.editable and status.text.is_empty(): status.text = "保留的执行器类型 / 传动；" + ("可编辑现有兼容增益。" if compatibility else "首版仅查看。")
	if _new_form.visible: _create.disabled = pending or _new_joint.item_count == 0
	_updating = false

func _commit_text(key: String, edit: LineEdit) -> void:
	if _updating or not _bound_model() or not is_instance_valid(edit) or edit.is_queued_for_deletion() or not edit.editable: return
	if edit.text == str(edit.get_meta("base_text", edit.text)): return
	var identity := str(edit.get_meta("source_id", ""))
	var command := {"op":"update_actuator", "id":identity}
	if key == "name": command.name = edit.text
	else:
		var parsed := Fields.numeric_value(edit.text, 2 if key in ["ctrlrange", "forcerange"] else 1)
		if not parsed.error.is_empty(): status.text = parsed.error; return
		if key == "initial_control": command.initial_control = parsed.values[0]
		else:
			command.values = {key:Array(parsed.values) if key in ["ctrlrange", "forcerange"] else parsed.values[0]}
			var model: Node = collection.collection_model()
			if Fields.source_record(model.design, identity, Fields.scope_snapshot(model)).get("tag") == "intvelocity": command.legacy = true
	var result := _request(command)
	if not _bound_model() or not is_instance_valid(edit) or edit.is_queued_for_deletion(): return
	if result.get("pending", false) and str(result.get("error", "")).is_empty():
		edit.set_meta("submitted_request", result.get("request", ""))
		edit.set_meta("submitted_text", edit.text)
		edit.set_meta("submitted_id", identity)
		edit.set_meta("draft_base_text", edit.get_meta("base_text", ""))

func _reset_field(key: String, edit: LineEdit) -> void:
	if not _bound_model() or not is_instance_valid(edit) or edit.is_queued_for_deletion(): return
	var command := {"op":"update_actuator", "id":str(edit.get_meta("source_id", ""))}
	if key == "initial_control": command.initial_control = null
	else: command.values = {key:null}
	var model: Node = collection.collection_model()
	if model and Fields.source_record(model.design, str(command.id), Fields.scope_snapshot(model)).get("tag") == "intvelocity": command.legacy = true
	_request(command)

func _request(command: Dictionary) -> Dictionary:
	var model := _bound_model()
	if _updating or not model: return {"error":"Actuator view is unavailable"}
	var selection_before: String = collection.selected_id
	var result: Dictionary = collection.request_command(command)
	if _bound_model() != model: return result
	if result.get("pending", false) and str(result.get("error", "")).is_empty():
		_pending_request = str(result.get("request", ""))
		_pending_selection = selection_before
		_pending_was_add = command.get("op") == "add_actuator"
	if not str(result.get("error", "")).is_empty():
		status.text = str(result.error)
	_refresh()
	return result

func _command_finished(result: Dictionary) -> void:
	var model := _bound_model()
	if not model: return
	if _pending_request.is_empty() or str(result.get("request", "")) != _pending_request: return
	_pending_request = ""
	for editor in fields.values():
		if not is_instance_valid(editor) or not editor is LineEdit or editor.is_queued_for_deletion() or editor.get_meta("submitted_request", "") != result.get("request", "-"): continue
		if editor.get_meta("source_id", "") == editor.get_meta("submitted_id", "") and editor.text == editor.get_meta("submitted_text", ""):
			if not result.get("success", false): editor.text = str(editor.get_meta("draft_base_text", ""))
			if _bound_model() != model or not is_instance_valid(editor) or editor.is_queued_for_deletion(): return
			editor.set_meta("base_text", editor.text)
		editor.remove_meta("submitted_request")
	var was_add := _pending_was_add
	_pending_was_add = false
	if result.get("success", false) and was_add:
		_new_form.hide()
		if _bound_model() != model: return
		_new_name.text = ""
		if _bound_model() != model: return
		if collection.selected_id == _pending_selection and not str(result.get("selected", "")).is_empty(): collection.select_actuator(str(result.selected))
		if _bound_model() != model: return
	_refresh()

func _refresh_type_preview() -> void:
	var model := _bound_model()
	if not model or type_picker.selected < 0: return
	if not model or not model.design: return
	var stage := Fields.scope_snapshot(model)
	var record: Dictionary = Fields.source_record(model.design, _bound_id, stage)
	var target_type := ""
	for target in Fields.targets(model.design, stage):
		if target.name == record.get("attrs", {}).get("joint", ""): target_type = str(target.type)
	var kind := type_picker.get_item_text(type_picker.selected)
	var gains: Array = Fields.FAMILY_FIELDS.get(kind, [])
	_type_preview.text = "控制单位：" + Fields.control_unit(kind, target_type) + "\n" + ("增益字段：" + ", ".join(gains) + "（按新类型及默认类解析）" if not gains.is_empty() else "无伺服增益") + "\n现有共享限制范围保留，按新类型单位解释。"

func _projection_retiring(_replacement: Node3D) -> void:
	if _retiring: return
	# Guard and detach before focus loss can run a completed-field callback.
	_retiring = true
	_disconnect_view()
	set_process(false)
	var viewport := get_viewport()
	var focused: Control = viewport.gui_get_focus_owner() if viewport else null
	if is_instance_valid(focused) and (focused == self or is_ancestor_of(focused)): focused.release_focus()
	if not is_instance_valid(self) or is_queued_for_deletion(): return
	hide()
	if not is_instance_valid(self) or is_queued_for_deletion(): return
	# Do not free the history-owned Node. The Inspector control can retire normally.
	queue_free()
