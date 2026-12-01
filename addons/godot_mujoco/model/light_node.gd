@tool
@icon("res://addons/godot_mujoco/icons/mj_light.svg")
class_name MjLight3D
extends MjSceneAuthor3D

func scene_author_kind() -> String:
	return "light"

func _get_property_list() -> Array[Dictionary]:
	var record := scene_item()
	if record.is_empty(): return []
	var readonly: bool = not record.editable
	var fields: Array[Dictionary] = [field("name",TYPE_STRING,PROPERTY_HINT_NONE,"",readonly),field("type",TYPE_STRING,PROPERTY_HINT_ENUM,"directional,spot" if not readonly else str(record.type),readonly),field("mode",TYPE_STRING,PROPERTY_HINT_NONE,"",true)]
	if readonly:
		fields.append(field("unsupported_reason",TYPE_STRING,PROPERTY_HINT_MULTILINE_TEXT,"",true)); return fields
	fields.append_array([field("active",TYPE_BOOL),field("castshadow",TYPE_BOOL),field("ambient",TYPE_COLOR,PROPERTY_HINT_COLOR_NO_ALPHA),field("diffuse",TYPE_COLOR,PROPERTY_HINT_COLOR_NO_ALPHA),field("specular",TYPE_COLOR,PROPERTY_HINT_COLOR_NO_ALPHA),field("pos",TYPE_VECTOR3),field("dir",TYPE_VECTOR3)])
	if record.type == "spot":
		fields.append_array([field("attenuation",TYPE_VECTOR3),field("cutoff",TYPE_FLOAT,PROPERTY_HINT_RANGE,"0,90,.1,suffix:°"),field("exponent",TYPE_FLOAT,PROPERTY_HINT_RANGE,"0,128,.1,or_greater")])
	return fields

func _get(property_name: StringName) -> Variant:
	var key := str(property_name).trim_prefix("mjcf/")
	if key == str(property_name): return null
	var record := scene_item()
	if record.is_empty(): return null
	if key in ["name","type","unsupported_reason"]: return record.get(key)
	if key == "mode": return str(record.attrs.get("mode","fixed"))
	return record.fields.get(key,{}).get("value")

func _set(property_name: StringName, value: Variant) -> bool:
	var key := str(property_name).trim_prefix("mjcf/")
	if key == str(property_name): return false
	var record := scene_item()
	if record.is_empty() or not record.editable: return false
	var command := {"op":"scene_set_light","id":scene_id,"values":{key:value}}
	if key == "name": command = {"op":"scene_rename_light","id":scene_id,"name":value}
	return submit_scene_command(command)
