@tool
extends ConfirmationDialog
## Value-only per-attribute decisions. Source/history/files belong to the controller.
signal choices_submitted(choices: Dictionary, amendments: Dictionary)
signal cancelled
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const POPUP_FRACTION := 0.8
var choice_controls: Dictionary = {}
var clear_controls: Dictionary = {}
var operation: Dictionary = {}
var busy := false
var _closed := true
var _native_error := ""
var _scroll := ScrollContainer.new()
var _feedback_scroll := ScrollContainer.new()
var _rows := GridContainer.new()
var _corrections := VBoxContainer.new()
var _feedback := Label.new()

func _init() -> void:
	name = "MjcfImportConflicts"
	title = "合并 MJCF 场景配置"
	dialog_hide_on_ok = false
	get_ok_button().name = "ApplyImportChoices"
	get_ok_button().text = "验证并合并"
	get_cancel_button().name = "CancelImportChoices"
	get_cancel_button().text = "取消导入"
	var box := VBoxContainer.new()
	add_child(box)
	# Wrapping labels must live inside scroll bounds before the dialog computes its initial minimum.
	_scroll.name = "ImportConflictScroll"
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.follow_focus = true
	_scroll.custom_minimum_size.y = 120
	box.add_child(_scroll)
	var contents := VBoxContainer.new()
	contents.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(contents)
	contents.add_child(_label("每个不同的属性分别选择覆盖或丢弃；丢弃只保留当前属性。其他实体仍会叠加导入。"))
	_rows.columns = 4
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	contents.add_child(_rows)
	contents.add_child(_corrections)
	_feedback.name = "ImportConflictFeedback"
	_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_feedback.add_theme_color_override("font_color", Color(1, .55, .35))
	_feedback_scroll.name = "ImportConflictFeedbackScroll"
	_feedback_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_feedback_scroll.add_child(_feedback)
	box.add_child(_feedback_scroll)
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
	_scroll.scroll_horizontal = 0
	_scroll.scroll_vertical = 0
	if is_inside_tree():
		_popup_comparison()

func _popup_comparison() -> void:
	if not is_embedded():
		var work_area := DisplayServer.screen_get_usable_rect(get_parent().get_window().current_screen)
		if work_area.has_area():
			var popup_size := Vector2i(Vector2(work_area.size) * POPUP_FRACTION)
			popup(Rect2i(work_area.position + (work_area.size - popup_size) / 2, popup_size))
			return
	popup_centered_ratio(POPUP_FRACTION)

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
	_feedback_scroll.visible = not message.is_empty()
	_feedback_scroll.custom_minimum_size.y = 2 * _feedback.get_line_height()
	_feedback_scroll.scroll_vertical = 0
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
