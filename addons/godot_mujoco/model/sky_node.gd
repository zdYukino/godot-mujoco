@tool
@icon("res://addons/godot_mujoco/icons/mj_sky.svg")
class_name MjSky3D
extends MjSceneAuthor3D

func scene_author_kind() -> String:
	return "sky"

func _get_property_list() -> Array[Dictionary]:
	var record := scene_item()
	if record.is_empty(): return []
	var readonly: bool = not record.editable
	var fields: Array[Dictionary] = [field("name",TYPE_STRING,PROPERTY_HINT_NONE,"",readonly),field("source_mode",TYPE_STRING,PROPERTY_HINT_NONE,"",true)]
	if readonly: fields.append(field("unsupported_reason",TYPE_STRING,PROPERTY_HINT_MULTILINE_TEXT,"",true)); return fields
	if record.source_mode == "procedural":
		fields.append_array([field("builtin",TYPE_STRING,PROPERTY_HINT_ENUM,"gradient,checker,flat"),field("rgb1",TYPE_COLOR,PROPERTY_HINT_COLOR_NO_ALPHA),field("rgb2",TYPE_COLOR,PROPERTY_HINT_COLOR_NO_ALPHA),field("width",TYPE_INT,PROPERTY_HINT_RANGE,"1,8192,1,or_greater"),field("height",TYPE_INT,PROPERTY_HINT_RANGE,"1,8192,1,or_greater"),field("mark",TYPE_STRING,PROPERTY_HINT_ENUM,"none,edge,cross,random"),field("markrgb",TYPE_COLOR,PROPERTY_HINT_COLOR_NO_ALPHA),field("random",TYPE_FLOAT,PROPERTY_HINT_RANGE,"0,1,.001")])
	else:
		fields.append_array([field("hflip",TYPE_BOOL),field("vflip",TYPE_BOOL)])
		for key in SceneFields.FILE_FIELDS:
			if record.local_attrs.has(key): fields.append(field(key,TYPE_STRING,PROPERTY_HINT_FILE,"*.png,*.ktx",true))
		if record.local_attrs.has("gridsize"): fields.append(field("gridsize",TYPE_VECTOR2I,PROPERTY_HINT_NONE,"",true))
		if record.local_attrs.has("gridlayout"): fields.append(field("gridlayout",TYPE_STRING,PROPERTY_HINT_NONE,"",true))
	return fields

func _get(property_name: StringName) -> Variant:
	var key := str(property_name).trim_prefix("mjcf/")
	if key == str(property_name): return null
	var record := scene_item()
	if record.is_empty(): return null
	if key in ["name","source_mode","unsupported_reason"]: return record.get(key)
	return record.fields.get(key,{}).get("value")

func _set(property_name: StringName, value: Variant) -> bool:
	var key := str(property_name).trim_prefix("mjcf/")
	if key == str(property_name): return false
	var record := scene_item()
	if record.is_empty() or not record.editable or key in SceneFields.FILE_FIELDS + ["gridsize","gridlayout","source_mode"]: return false
	var command := {"op":"scene_set_sky","id":scene_id,"values":{key:value}}
	if key == "name": command = {"op":"scene_rename_sky","id":scene_id,"name":value}
	return submit_scene_command(command)
