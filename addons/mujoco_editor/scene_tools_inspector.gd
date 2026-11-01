@tool
extends VBoxContainer
const Fields = preload("res://addons/godot_mujoco/model/scene_fields.gd")
var plugin: EditorPlugin
var host_ref: WeakRef
var status := Label.new()

func bind(target: Node) -> void:
	var host: Variant = target.author_document_host() if target.has_method("author_document_host") else null
	if not is_instance_valid(host) or not host.get("canonical_authoring") or not host.world_design: return
	host_ref = weakref(host)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; status.add_theme_color_override("font_color",Color(1,.4,.35)); status.hide(); add_child(status)
	if target.has_method("scene_author_kind"):
		var note := Label.new(); note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		note.text = "MJCF 场景配置 · 只影响 MuJoCo 原生渲染。pos / dir 使用 MJCF 源坐标，视口姿态使用 Godot 坐标。cutoff 始终为度。"; add_child(note)
		var record: Dictionary = target.scene_item()
		if record.is_empty(): return
		if target.scene_author_kind() == "light":
			if record.editable: _button("复制此灯光",func(): host.apply_scene_command({"op":"scene_duplicate_light","id":target.scene_id},true))
			_button("删除此灯光",func(): host.apply_scene_command({"op":"scene_delete_light","id":target.scene_id},true))
		else:
			var sky := preload("scene_sky_inspector.gd").new(); sky.plugin = plugin; sky.bind(target); add_child(sky)
			_button("移除天空盒配置",func(): host.apply_scene_command({"op":"scene_remove_sky","id":target.scene_id},true))
		return
	var stage := Fields.snapshot(host.world_design)
	var add_sky := _button("添加 Sky",func(): host.apply_scene_command({"op":"scene_set_sky","values":{}},true))
	add_sky.disabled = not stage.sky.is_empty()
	var row := HBoxContainer.new(); add_child(row)
	var type := OptionButton.new(); type.add_item("directional"); type.add_item("spot"); row.add_child(type)
	var light := Button.new(); light.text = "添加 Light"; row.add_child(light)
	light.pressed.connect(func(): host.apply_scene_command({"op":"scene_add_light","type":type.get_item_text(type.selected)},true))

func _button(label: String, action: Callable) -> Button:
	var button := Button.new(); button.text = label; button.pressed.connect(func():
		if is_instance_valid(self): action.call())
	add_child(button); return button

func _process(_delta: float) -> void:
	var host: Variant = host_ref.get_ref() if host_ref else null
	var error: String = str(host.last_error) if is_instance_valid(host) else ""
	if status.text != error: status.text = error; status.visible = not error.is_empty()
