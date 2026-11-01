@tool
extends VBoxContainer
## Owns only the selected live detail; it never calls source setters or Undo.
const Protocol = preload("res://addons/godot_mujoco/model/actuator_live_protocol.gd")
var plugin: EditorPlugin
var target_picker: OptionButton
var value_edit: LineEdit
var control_slider: HSlider
var apply_button: Button
var confirmed_label: Label
var status_label: Label
var confirmed_value: Variant = null
var last_result: Dictionary = {}
var read_request := 0
var write_request := 0
var generation := 0
var reads_sent := 0
var writes_sent := 0
var _model: WeakRef
var _observed_design: WeakRef
var _source_id := ""
var _source_token := ""
var _source_ready := false
var _supported := false
var _debugger: EditorDebuggerPlugin
var _target := ""
var _explicit_target := false
var _identity: Dictionary = {}
var _target_keys: Array = []
var _requests := {}
var _queued_value: Variant = null
var _write_version := 0
var _next_read := 0
var _closed := false
var _updating := false
var _dragging := false

func _init() -> void:
	name = "ActuatorLiveDetails"
	var heading := Label.new(); heading.text = "运行调试"; add_child(heading)
	target_picker = OptionButton.new(); target_picker.name = "ActuatorLiveTarget"; target_picker.clip_text = true; add_child(target_picker)
	target_picker.item_selected.connect(_choose_target)
	var row := HBoxContainer.new(); add_child(row)
	value_edit = LineEdit.new(); value_edit.name = "ActuatorLiveValue"; value_edit.placeholder_text = "临时控制值"; value_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL; row.add_child(value_edit)
	apply_button = Button.new(); apply_button.name = "ActuatorLiveApply"; apply_button.text = "应用"; row.add_child(apply_button)
	apply_button.pressed.connect(_submit)
	value_edit.text_submitted.connect(func(_text): _submit())
	control_slider = HSlider.new(); control_slider.name = "ActuatorLiveSlider"; control_slider.visible = false; add_child(control_slider)
	control_slider.drag_started.connect(func(): _dragging = true)
	control_slider.drag_ended.connect(func(_changed): _dragging = false)
	control_slider.value_changed.connect(func(value):
		if _updating or not control_slider.editable or not _update_targets(): return
		value_edit.text = JSON.stringify(value, "", false, true)
		_write_version += 1; _queued_value = value; _send_write())
	confirmed_label = Label.new(); confirmed_label.name = "ActuatorLiveConfirmed"; add_child(confirmed_label)
	status_label = Label.new(); status_label.name = "ActuatorLiveStatus"; status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; add_child(status_label)
	visibility_changed.connect(_visibility_changed)
	_disable("运行场景后可调试当前实例。")

func configure(owner_plugin: EditorPlugin, model: Node, identity: String, entry: Dictionary, pending: bool) -> void:
	if _closed: return
	var previous: Variant = _model.get_ref() if _model else null
	if previous != model or identity != _source_id: retire()
	plugin = owner_plugin
	_model = weakref(model) if is_instance_valid(model) else null
	_source_id = identity
	_supported = entry.get("editable", false)
	_source_ready = not pending and not entry.get("effective", {}).is_empty()
	visible = not identity.is_empty()
	if plugin and is_instance_valid(plugin.author_debugger) and _debugger != plugin.author_debugger:
		_disconnect_debugger()
		_debugger = plugin.author_debugger
	_update_targets()

func _visibility_changed() -> void:
	if not is_visible_in_tree(): retire(); _listen(false)
	set_process(not _closed and is_visible_in_tree())

func _exit_tree() -> void:
	shutdown()

func shutdown() -> void:
	if _closed: return
	_closed = true
	set_process(false)
	retire()
	_disconnect_debugger()
	_model = null; _source_id = ""; _source_ready = false
	_disable("调试详情已关闭。")

func _disconnect_debugger() -> void:
	_listen(false)
	_debugger = null

func _listen(active: bool) -> void:
	if is_instance_valid(_debugger):
		if active:
			if not _debugger.actuator_result.is_connected(_result): _debugger.actuator_result.connect(_result)
			if not _debugger.instances_changed.is_connected(_instances_changed): _debugger.instances_changed.connect(_instances_changed)
		else:
			if _debugger.actuator_result.is_connected(_result): _debugger.actuator_result.disconnect(_result)
			if _debugger.instances_changed.is_connected(_instances_changed): _debugger.instances_changed.disconnect(_instances_changed)

func retire() -> void:
	generation += 1
	if is_instance_valid(_debugger):
		for request in _requests: _debugger.retire_actuator_request(request)
	_requests.clear(); read_request = 0; write_request = 0
	_listen(false)
	_unwatch_source()
	_queued_value = null; confirmed_value = null; last_result = {}
	_dragging = false
	_identity = {}; _next_read = 0
	if is_instance_valid(confirmed_label): confirmed_label.text = "已确认：—"
	if is_instance_valid(value_edit): value_edit.text = ""
	if is_instance_valid(control_slider): control_slider.hide()

func _disable(reason: String) -> void:
	_listen(false)
	value_edit.editable = false; apply_button.disabled = true
	control_slider.editable = false
	status_label.text = reason

func _watch_source(design: Resource) -> void:
	if _observed_design and _observed_design.get_ref() == design: return
	_unwatch_source()
	_observed_design = weakref(design)
	design.design_changed.connect(_source_changed)

func _unwatch_source() -> void:
	var design: Variant = _observed_design.get_ref() if _observed_design else null
	if is_instance_valid(design) and design.design_changed.is_connected(_source_changed): design.design_changed.disconnect(_source_changed)
	_observed_design = null

func _source_changed() -> void:
	if _closed: return
	retire(); _source_ready = false
	_disable("等待当前设计验证并同步。")

func _instances_changed() -> void:
	if not _closed and is_visible_in_tree(): _update_targets()

func _choose_target(index: int) -> void:
	if _updating: return
	retire()
	_target = str(target_picker.get_item_metadata(index))
	_explicit_target = not _target.is_empty()
	_update_targets()

func _update_targets() -> bool:
	if _closed or not is_visible_in_tree(): return false
	var model: Variant = _model.get_ref() if _model else null
	if not is_instance_valid(model) or model.is_queued_for_deletion() or not model.is_inside_tree() or not is_instance_valid(_debugger):
		retire(); _disable("运行场景后可调试当前实例。"); return false
	var targets: Dictionary = _debugger.actuator_targets(model)
	var keys: Array = targets.keys(); keys.sort()
	if keys != _target_keys:
		if keys.size() > 1 and not _explicit_target: _target = ""
		_target_keys = keys.duplicate()
		_updating = true; target_picker.clear()
		target_picker.add_item("选择运行实例" if keys.size() > 1 else "当前运行实例" if keys.size() == 1 else "没有运行实例")
		target_picker.set_item_metadata(0, "")
		for key in keys:
			target_picker.add_item(str(targets[key].label) + " · " + str(key).get_slice(":", 0))
			target_picker.set_item_metadata(target_picker.item_count - 1, key)
		_updating = false
	if not keys.has(_target):
		retire(); _target = keys[0] if keys.size() == 1 else ""
		_explicit_target = false
	target_picker.visible = keys.size() > 1
	for index in target_picker.item_count:
		if str(target_picker.get_item_metadata(index)) == _target: target_picker.select(index)
	if _target.is_empty():
		_disable("请选择要调试的运行实例。" if keys.size() > 1 else "运行场景后可调试当前实例。"); return false
	if not _supported or not _source_ready or not plugin.author_model_ready(model):
		retire(); _disable("等待当前设计验证完成。" if _supported else "此类型或传动暂不支持运行调试。"); return false
	var source: Dictionary = model.actuator_source_descriptor()
	var binding: Dictionary = targets[_target].get("actuator_binding", {})
	var identity: Dictionary = binding.get("identity", {})
	if not binding.get("ready", false) or source.get("token", "").is_empty() or source.token != identity.get("source_token", ""):
		retire(); _disable(str(binding.get("error", "")) if not str(binding.get("error", "")).is_empty() else "运行实例与当前设计不一致，等待同步。"); return false
	var record: Dictionary = binding.get("actuators", {}).get(_source_id, {})
	if not record.get("supported", false): retire(); _disable("当前运行实例没有此可调试执行器。"); return false
	if identity != _identity or source.token != _source_token:
		retire(); _identity = identity.duplicate(true); _source_token = source.token
	value_edit.editable = true; apply_button.disabled = false
	control_slider.editable = true
	_listen(true)
	_watch_source(model.design)
	if status_label.text.is_empty() or last_result.is_empty(): status_label.text = "临时值仅作用于此运行实例。"
	return true

func _process(_delta: float) -> void:
	if Time.get_ticks_msec() < _next_read or not is_visible_in_tree(): return
	var ready := _update_targets()
	_next_read = Time.get_ticks_msec() + 100
	if not ready or read_request != 0 or write_request != 0: return
	read_request = _debugger.send_actuator(_target, "read", _source_id)
	if read_request != 0:
		reads_sent += 1
		_requests[read_request] = {"generation":generation, "kind":"read", "version":_write_version}

func _submit() -> void:
	if not _update_targets(): return
	var text := value_edit.text.strip_edges()
	if not text.is_valid_float() or not is_finite(text.to_float()): status_label.text = "请输入有限数值。"; return
	_write_version += 1
	_queued_value = text.to_float()
	# An earlier read may still complete, but cannot replace this newer draft/ack.
	_send_write()

func _send_write() -> void:
	if write_request != 0 or _queued_value == null: return
	var control: float = _queued_value
	_queued_value = null
	write_request = _debugger.send_actuator(_target, "write", _source_id, control)
	if write_request == 0: status_label.text = "运行实例已变化，请等待刷新。"; return
	writes_sent += 1
	_requests[write_request] = {"generation":generation, "kind":"write", "version":_write_version}
	status_label.text = "等待运行实例确认…"

func _result(result: Dictionary) -> void:
	var pending: Dictionary = _requests.get(result.request, {})
	if pending.is_empty(): return
	_requests.erase(result.request)
	if result.request == read_request: read_request = 0
	if result.request == write_request: write_request = 0
	if _closed or not is_visible_in_tree() or pending.generation != generation or result.target.key != _target or result.actuator_id != _source_id: return
	# Public source aliases need no signal/revision bump. Recheck the current
	# shared readiness/source gate before displaying an asynchronous reply.
	if not _update_targets() or pending.generation != generation: return
	if result.value_valid and (pending.kind == "write" or pending.version == _write_version):
		confirmed_value = result.value
		confirmed_label.text = "已确认：" + JSON.stringify(float(result.value), "", false, true)
		if not value_edit.has_focus() and not _dragging and _queued_value == null: value_edit.text = JSON.stringify(float(result.value), "", false, true)
		if not _dragging and result.get("ctrl_limited", false) and result.get("ctrl_range", []).size() == 2 and result.ctrl_range[0] < result.ctrl_range[1]:
			_updating = true
			control_slider.min_value = result.ctrl_range[0]; control_slider.max_value = result.ctrl_range[1]
			control_slider.step = 0.0; control_slider.set_value_no_signal(float(result.value)); control_slider.show()
			_updating = false
		elif not _dragging: control_slider.hide()
	if pending.kind == "write" or not result.success:
		last_result = result.duplicate(true)
		status_label.text = "已应用，仅当前运行实例有效。" if result.success else str(result.error)
	if pending.kind == "write" and _queued_value != null and _update_targets(): _send_write()
