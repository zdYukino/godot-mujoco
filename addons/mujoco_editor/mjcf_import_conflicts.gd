@tool
extends ConfirmationDialog
## Value-only per-attribute decisions. Source/history/files belong to the controller.
signal choices_submitted(choices: Dictionary, amendments: Dictionary)
signal cancelled
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var choice_controls: Dictionary = {}
var clear_controls: Dictionary = {}
var operation: Dictionary = {}
var busy := false
var _closed := true
var _native_error := ""
var _rows := GridContainer.new()
var _corrections := VBoxContainer.new()
var _feedback := Label.new()

func _init() -> void:
	name = "MjcfImportConflicts"
	title = "合并 MJCF 场景配置"
	min_size = Vector2i(850, 480)
	dialog_hide_on_ok = false
	get_ok_button().name = "ApplyImportChoices"
	get_ok_button().text = "验证并合并"
	get_cancel_button().name = "CancelImportChoices"
	get_cancel_button().text = "取消导入"
	var box := VBoxContainer.new()
	add_child(box)
	var note := Label.new()
	note.text = "每个不同的属性分别选择覆盖或丢弃；丢弃只保留当前属性。其他实体仍会叠加导入。"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(note)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(820, 300)
	box.add_child(scroll)
	var contents := VBoxContainer.new()
	contents.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(contents)
	_rows.columns = 4
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	contents.add_child(_rows)
	contents.add_child(_corrections)
	_feedback.name = "ImportConflictFeedback"
	_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_feedback.add_theme_color_override("font_color", Color(1, .55, .35))
	box.add_child(_feedback)
	confirmed.connect(_submit)
	canceled.connect(_cancel)
	close_requested.connect(_cancel)

func present(value: Dictionary) -> void:
	operation = value.duplicate(true)
	_closed = false; busy = false; _native_error = ""
	choice_controls.clear(); clear_controls.clear()
	for child in _rows.get_children(): child.free()
	for child in _corrections.get_children(): child.free()
	for header in ["属性", "当前值", "导入值", "此属性的选择"]:
		_rows.add_child(_label(header))
	for conflict in operation.get("conflicts", []):
		var path: String = str(conflict.path)
		_rows.add_child(_label(path))
		_rows.add_child(_value(str(conflict.current)))
		_rows.add_child(_value(str(conflict.incoming)))
		var choice := OptionButton.new()
		choice.name = "Choice_" + path.sha256_text().left(12)
		choice.set_meta("mjcf_conflict_path", path)
		choice.add_item("请选择", 0); choice.add_item("覆盖", 1); choice.add_item("丢弃", 2)
		choice.item_selected.connect(func(_index): _changed())
		choice_controls[path] = choice
		_rows.add_child(choice)
	var sky := _sky_attributes(operation.get("after", {}).get("tree", {}))
	for conflict in operation.get("conflicts", []):
		if str(conflict.path).begins_with("asset/skybox/@"):
			sky[str(conflict.path).trim_prefix("asset/skybox/@")] = conflict.current
	if not sky.is_empty():
		_corrections.add_child(_label("天空来源修正：只有明确勾选的属性会被移除。"))
		_corrections.add_child(_label("程序天空、单文件和分面来源不能相互掩盖；未出现在冲突中的保留属性也可在此明确清除。"))
		for field in Merge.SKY_SOURCE_FIELDS:
			if not sky.has(field): continue
			var path: String = "asset/skybox/@" + str(field)
			var clear := CheckBox.new()
			clear.name = "Clear_" + str(field)
			clear.set_meta("mjcf_amendment_path", path)
			clear.text = "明确移除 " + path
			clear.toggled.connect(func(_pressed): _changed())
			clear_controls[path] = clear
			_corrections.add_child(clear)
	_refresh()
	if is_inside_tree(): popup_centered_ratio(.8)

func choices_snapshot() -> Dictionary:
	var result := {}
	for path in choice_controls:
		var selected: int = choice_controls[path].get_selected_id()
		if selected in [1, 2]: result[path] = "overwrite" if selected == 1 else "discard"
	return result

func amendments_snapshot() -> Dictionary:
	var result := {}
	for path in clear_controls:
		if clear_controls[path].button_pressed: result[path] = null
	return result

func set_busy(value: bool) -> void:
	busy = value
	for control in choice_controls.values(): control.disabled = value
	for control in clear_controls.values(): control.disabled = value
	_refresh()

func set_validation_error(message: String) -> void:
	_native_error = message
	set_busy(false)

func close_without_cancel() -> void:
	_closed = true
	hide()
	queue_free()

func _changed() -> void:
	_native_error = ""
	_refresh()

func _refresh() -> void:
	if operation.is_empty(): return
	var choices := choices_snapshot()
	var amendments := amendments_snapshot()
	var resolved := Merge.resolve(operation, choices, amendments)
	var message: String = str(resolved.get("error", ""))
	if choices.size() < operation.get("conflicts", []).size(): message = "请为每个不同的属性选择覆盖或丢弃。"
	if not _native_error.is_empty(): message = _native_error
	if busy: message = "正在验证完整合并结果；可取消本次导入。"
	_feedback.text = message
	get_ok_button().disabled = busy or not resolved.get("ready", false)
	var sky := _sky_attributes(operation.get("after", {}).get("tree", {}))
	for conflict in operation.get("conflicts", []):
		if not str(conflict.path).begins_with("asset/skybox/@"): continue
		var field: String = str(conflict.path).trim_prefix("asset/skybox/@")
		sky[field] = conflict.incoming if choices.get(conflict.path) == "overwrite" else conflict.current
	for path in clear_controls:
		var field: String = str(path).trim_prefix("asset/skybox/@")
		clear_controls[path].text = ("将移除 " if amendments.has(path) else "明确移除 ") + str(path) + "  （选择后的值：" + str(sky.get(field, "未设置")) + "）"

func _submit() -> void:
	if _closed or busy or get_ok_button().disabled: return
	var choices := choices_snapshot()
	var amendments := amendments_snapshot()
	set_busy(true)
	choices_submitted.emit(choices, amendments)

func _cancel() -> void:
	if _closed: return
	_closed = true
	hide()
	cancelled.emit()

func _exit_tree() -> void:
	if not _closed:
		_closed = true
		cancelled.emit()

func _label(text: String) -> Label:
	var result := Label.new()
	result.text = text
	result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	result.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	result.custom_minimum_size.x = 170
	return result

func _value(text: String) -> TextEdit:
	var result := TextEdit.new()
	result.text = text
	result.editable = false
	result.custom_minimum_size = Vector2(190, 58)
	result.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return result

func _sky_attributes(tree: Dictionary) -> Dictionary:
	for child in Xml.section(tree, "asset").get("children", []):
		if child.tag == "texture" and child.get("attrs", {}).get("type") == "skybox": return child.attrs.duplicate(true)
	return {}
