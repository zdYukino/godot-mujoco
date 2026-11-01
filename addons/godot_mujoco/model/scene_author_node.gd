@tool
@abstract
class_name MjSceneAuthor3D
extends Node3D
## A projection of canonical MJCF scene data; it never illuminates Godot.
const SceneFields = preload("scene_fields.gd")
@export_storage var scene_id := ""
@export_storage var scene_document_id := ""
var source_world: WeakRef
var scene_edit_error := ""
var synchronizing := false
var displayed_transform := Transform3D.IDENTITY
var _read_stage: Dictionary = {}
var _schema: Array[Dictionary] = []
var _schema_ready := false

func scene_author_kind() -> String:
	return ""

func parent_world() -> Node:
	var current := get_parent()
	while current:
		if current.has_method("author_document"): return current
		current = current.get_parent()
	return null

func author_document_host() -> Node:
	var original: Variant = source_world.get_ref() if source_world else null
	if is_instance_valid(original) and not original.is_queued_for_deletion(): return original
	var current := parent_world()
	return current if current and current.get("canonical_authoring") else null

func scene_stage() -> Dictionary:
	var host := author_document_host()
	if not host or not host.get("canonical_authoring") or not host.world_design: return {}
	if not _read_stage.is_empty() and _read_stage.get("document_id") == host.world_design.document_id: return _read_stage
	return SceneFields.snapshot(host.world_design) if host and host.get("canonical_authoring") and host.world_design else {}

func scene_item() -> Dictionary:
	var stage := scene_stage()
	if stage.is_empty(): return {}
	var record: Dictionary = stage.sky if scene_author_kind() == "sky" else stage.lights_by_id.get(scene_id, {})
	return record.duplicate(true) if str(record.get("id", "")) == scene_id else {}

func _ready() -> void:
	set_notify_local_transform(Engine.is_editor_hint())
	if Engine.is_editor_hint(): refresh_inspector_schema()

func _notification(what: int) -> void:
	if what != NOTIFICATION_LOCAL_TRANSFORM_CHANGED or synchronizing or not Engine.is_editor_hint() or transform.is_equal_approx(displayed_transform): return
	var host := author_document_host()
	if host and host.has_method("scene_node_transform_changed"): host.scene_node_transform_changed(self)

func set_display_transform(value: Transform3D) -> void:
	synchronizing = true; transform = value; displayed_transform = value; synchronizing = false

func refresh_inspector_schema(stage: Dictionary = {}) -> void:
	if not stage.is_empty(): _read_stage = stage
	var fields: Array[Dictionary] = []
	for field in get_property_list():
		if str(field.name).begins_with("mjcf/"): fields.append(field)
	var changed := _schema_ready and fields != _schema
	_schema = fields; _schema_ready = true
	if changed: notify_property_list_changed()
	update_configuration_warnings()
	update_gizmos()

func field(key: String, type: int, hint := PROPERTY_HINT_NONE, hint_string := "", readonly := false) -> Dictionary:
	return {"name":"mjcf/" + key,"type":type,"hint":hint,"hint_string":hint_string,"usage":PROPERTY_USAGE_EDITOR | (PROPERTY_USAGE_READ_ONLY if readonly else 0)}

func submit_scene_command(command: Dictionary, history := false) -> bool:
	var host := author_document_host()
	if not is_inside_tree() or not host or not host.is_inside_tree() or not host.get("canonical_authoring") or not host.has_method("apply_scene_command"): return false
	var result: Dictionary = host.apply_scene_command(command, history)
	scene_edit_error = str(result.get("error", ""))
	update_configuration_warnings()
	return str(result.get("error", "")).is_empty()

func _get_configuration_warnings() -> PackedStringArray:
	var host := author_document_host()
	if not host or not host.get("canonical_authoring"): return PackedStringArray(["将场景节点放在已启用规范 MJCF 文档的 World 下；旧工程需先显式迁移。"])
	var record := scene_item()
	if record.is_empty(): return PackedStringArray(["此节点尚未绑定 World 的 MJCF 场景配置。"])
	var reason: String = str(record.get("unsupported_reason", ""))
	if not scene_edit_error.is_empty(): reason += ("\n" if not reason.is_empty() else "") + scene_edit_error
	return PackedStringArray([reason]) if not reason.is_empty() else PackedStringArray()
