@tool
extends RefCounted
## One immutable source-derived stage for native scene settings, never Godot illumination.
const Xml = preload("author_xml.gd")
const Schema = preload("author_merge_schema.gd")
const Merge = preload("author_merge.gd")
const FILE_FIELDS = ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"]
const LIGHT_DEFAULTS = {
	"type":"spot", "mode":"fixed", "active":"true", "castshadow":"true",
	"pos":"0 0 0", "dir":"0 0 -1", "ambient":"0 0 0", "diffuse":".7 .7 .7", "specular":".3 .3 .3",
	"attenuation":"1 0 0", "cutoff":"45", "exponent":"10"
}
const HEADLIGHT_DEFAULTS = {"active":"1", "ambient":".1 .1 .1", "diffuse":".4 .4 .4", "specular":".5 .5 .5"}
const SKY_DEFAULTS = {"type":"skybox", "builtin":"none", "rgb1":".8 .8 .8", "rgb2":".5 .5 .5", "width":"0", "height":"0", "mark":"none", "markrgb":"0 0 0", "random":".01", "gridsize":"1 1", "gridlayout":"", "hflip":"false", "vflip":"false"}
const RGB_FIELDS = ["ambient", "diffuse", "specular", "rgb1", "rgb2", "markrgb"]
static var _cache: Dictionary = {}

static func snapshot(design: Resource) -> Dictionary:
	if not is_instance_valid(design): return Schema.frozen({"epoch":-1, "document_id":"", "sky":{}, "headlight":{}, "lights":[], "lights_by_id":{}, "body_light_ids":[], "typed_names":{}, "file_references":{}, "parents":{}})
	# entity_snapshot observes direct tree aliases and same-revision restores.
	var source: Dictionary = design.entity_snapshot()
	var identity := design.get_instance_id()
	var cached: Dictionary = _cache.get(identity, {})
	if cached.get("resource") is WeakRef and cached.resource.get_ref() == design and cached.get("epoch", -1) == source.epoch and cached.get("document_id", "") == design.document_id and cached.get("groups", {}) == design.groups:
		return cached.stage
	for key in _cache.keys():
		if _cache[key].resource.get_ref() == null: _cache.erase(key)
	var stage := _build(design, source.epoch)
	Schema.freeze(stage)
	_cache[identity] = {"resource":weakref(design), "epoch":source.epoch, "document_id":design.document_id, "groups":design.groups.duplicate(true), "stage":stage}
	return stage

static func light(design: Resource, identity: String) -> Dictionary:
	return snapshot(design).lights_by_id.get(identity, {}).duplicate(true)

static func sky(design: Resource) -> Dictionary:
	return snapshot(design).sky.duplicate(true)

static func headlight(design: Resource) -> Dictionary:
	return snapshot(design).headlight.duplicate(true)

static func _build(design: Resource, epoch: int) -> Dictionary:
	var stage := {"epoch":epoch, "document_id":design.document_id, "sky":{}, "headlight":{}, "lights":[], "lights_by_id":{}, "body_light_ids":[], "typed_names":{}, "file_references":{}, "parents":{}}
	var groups := {}
	for identity in design.groups:
		for member in design.groups[identity].get("entity_ids", []): groups[member] = identity
	for object in Schema.objects(design.tree):
		var name: String = str(object.element.attrs.get("name", ""))
		if not name.is_empty(): stage.typed_names[object.kind + ":" + name] = object.element.id
	_index(design.tree, "", stage)
	var classes := {"main":{}}
	var main := {}
	for block in design.tree.get("children", []):
		if block.tag != "default": continue
		var resolved := _classes(block, main, classes)
		if str(block.get("attrs", {}).get("class", "main")) == "main": main = resolved
	_world_lights(design, Xml.section(design.tree, "worldbody"), Transform3D.IDENTITY, [], false, true, "", "main", classes, groups, stage)
	var skies: Array = []
	var local_headlight := {}; var headlight_ids: Array = []
	for block in design.tree.get("children", []):
		if block.tag == "asset":
			for item in block.get("children", []):
				if item.tag == "texture" and item.get("attrs", {}).get("type", "2d") == "skybox": skies.append(item)
		if block.tag == "visual":
			for item in block.get("children", []):
				if item.tag == "headlight":
					local_headlight.merge(item.attrs, true); headlight_ids.append(item.id)
	var head_attrs: Dictionary = HEADLIGHT_DEFAULTS.duplicate(true); head_attrs.merge(local_headlight, true)
	stage.headlight = {"id":str(headlight_ids.back()) if not headlight_ids.is_empty() else "", "source_ids":headlight_ids, "attrs":head_attrs, "local_attrs":local_headlight.duplicate(true), "fields":_fields(head_attrs, local_headlight, HEADLIGHT_DEFAULTS)}
	if not skies.is_empty():
		var item: Dictionary = skies[0]
		var attrs: Dictionary = SKY_DEFAULTS.duplicate(true); attrs.merge(item.attrs, true)
		var mode := "procedural" if attrs.builtin != "none" else "file" if not str(attrs.get("file", "")).is_empty() else "faces"
		var error := Merge.source_mode_error(design.tree)
		stage.sky = {"id":str(item.id), "name":str(item.attrs.get("name", "")), "attrs":attrs, "local_attrs":item.attrs.duplicate(true), "fields":_fields(attrs, item.attrs, SKY_DEFAULTS), "source_mode":mode, "editable":error.is_empty(), "unsupported_reason":error, "extra_ids":[]}
		for index in range(1, skies.size()): stage.sky.extra_ids.append(skies[index].id)
	return stage

static func _index(node: Dictionary, parent: String, stage: Dictionary) -> void:
	if not node.has("id"): return
	stage.parents[node.id] = parent
	for key in FILE_FIELDS:
		var path: String = str(node.get("attrs", {}).get(key, ""))
		if path.is_empty(): continue
		if not stage.file_references.has(path): stage.file_references[path] = []
		stage.file_references[path].append({"id":str(node.id), "attribute":key})
	for child in node.get("children", []):
		if child.has("id"): _index(child, str(node.id), stage)

static func merge_light_attrs(inherited: Dictionary, local: Dictionary) -> Dictionary:
	var values := inherited.duplicate(true)
	if local.has("type") and not local.has("directional"): values.erase("directional")
	if local.has("directional") and not local.has("type"): values.erase("type")
	values.merge(local, true)
	return values

static func _classes(block: Dictionary, inherited: Dictionary, classes: Dictionary) -> Dictionary:
	var values := inherited.duplicate(true)
	for item in block.get("children", []):
		if item.tag == "light": values = merge_light_attrs(values, item.attrs)
	classes[str(block.get("attrs", {}).get("class", "main"))] = values
	for item in block.get("children", []):
		if item.tag == "default": _classes(item, values, classes)
	return values

static func _world_lights(design: Resource, item: Dictionary, frame: Transform3D, frames: Array, body: bool, rigid: bool, parent: String, inherited_class: String, classes: Dictionary, groups: Dictionary, stage: Dictionary) -> void:
	if item.is_empty(): return
	var next_frame := frame
	var next_frames := frames
	var next_rigid := rigid
	var attrs: Dictionary = item.get("attrs", {})
	if item.tag == "frame":
		next_rigid = rigid and _frame_valid(attrs)
		if next_rigid: next_frame = frame * design.source_pose(attrs)
		next_frames = frames.duplicate(); next_frames.append(item.id)
	var inside_body: bool = body or item.tag == "body"
	var next_class: String = str(attrs.get("childclass", inherited_class))
	if item.tag == "light":
		if body: stage.body_light_ids.append(str(item.id))
		else:
			var inherited: Dictionary = classes.get(str(attrs.get("class", inherited_class)), {}).duplicate(true)
			var effective := merge_light_attrs(LIGHT_DEFAULTS, inherited)
			effective = merge_light_attrs(effective, attrs)
			var type: String = str(effective.get("type", "directional" if effective.get("directional", "false") == "true" else "spot"))
			var source_pos := vector(effective.get("pos", ""))
			var source_dir := vector(effective.get("dir", ""))
			var valid_direction := source_dir.is_finite() and source_dir.length_squared() > 1e-20
			var pose_ready := rigid and source_pos.is_finite() and valid_direction
			var reason := ""
			if type not in ["spot", "directional"]: reason = "当前原生 Phong 编辑仅支持 spot / directional；保留源定义，可显式删除。"
			elif effective.get("mode", "fixed") != "fixed": reason = "跟踪 / 目标模式保留源定义，此阶段只编辑 World 固定灯光。"
			elif attrs.has("type") and attrs.has("directional"): reason = "type 与旧 directional 不能同时指定。"
			elif not pose_ready: reason = "源帧或光照方向无法表示为有限刚性姿态。"
			var position := frame * Xml.mj_vector(source_pos) if pose_ready else Vector3.ZERO
			var direction := (frame.basis * Xml.mj_vector(source_dir)).normalized() if pose_ready else Vector3.FORWARD
			var record := {"id":str(item.id), "name":str(attrs.get("name", "")), "source_parent_id":parent, "frame_ids":frames.duplicate(), "frame_transform":frame, "document_transform":Transform3D(direction_basis(direction), position), "attrs":effective, "local_attrs":attrs.duplicate(true), "fields":_fields(effective, attrs, LIGHT_DEFAULTS, inherited), "group_id":str(groups.get(item.id, "")), "type":type, "editable":reason.is_empty(), "pose_editable":reason.is_empty() and pose_ready, "unsupported_reason":reason, "pose_ready":pose_ready}
			stage.lights.append(record); stage.lights_by_id[item.id] = record
	for child in item.get("children", []):
		if child.has("id"): _world_lights(design, child, next_frame, next_frames, inside_body, next_rigid, str(item.get("id", "")), next_class, classes, groups, stage)

static func _frame_valid(attrs: Dictionary) -> bool:
	if attrs.has("scale") or attrs.has("scaling") or attrs.has("massscale"): return false
	for key in ["pos", "quat", "euler", "axisangle", "xyaxes", "zaxis"]:
		if not attrs.has(key): continue
		var numbers := Xml.numbers(str(attrs[key]))
		var size: int = {"pos":3, "quat":4, "euler":3, "axisangle":4, "xyaxes":6, "zaxis":3}[key]
		if numbers.size() != size: return false
		for value in numbers:
			if not is_finite(value): return false
		if key == "quat" and numbers[0]*numbers[0]+numbers[1]*numbers[1]+numbers[2]*numbers[2]+numbers[3]*numbers[3] < 1e-20: return false
		if key in ["axisangle", "zaxis"] and Vector3(numbers[0],numbers[1],numbers[2]).length_squared() < 1e-20: return false
		if key == "xyaxes" and Vector3(numbers[0],numbers[1],numbers[2]).cross(Vector3(numbers[3],numbers[4],numbers[5])).length_squared() < 1e-20: return false
	return true

static func vector(raw: Variant) -> Vector3:
	var values := Xml.numbers(str(raw))
	if values.size() != 3: return Vector3(INF, INF, INF)
	return Vector3(values[0], values[1], values[2])

static func direction_basis(direction: Vector3) -> Basis:
	if not direction.is_finite() or direction.length_squared() < 1e-20: return Basis.IDENTITY
	var axis := direction.normalized()
	var up := Vector3.UP if absf(axis.dot(Vector3.UP)) < .999 else Vector3.FORWARD
	return Basis.looking_at(axis, up)

static func light_type(attrs: Dictionary) -> String:
	return str(attrs.get("type", "directional" if attrs.get("directional", "false") == "true" else "spot"))

static func value(key: String, raw: Variant) -> Variant:
	if raw == null: return null
	if key == "active" and str(raw) in ["0", "1"]: return str(raw) == "1"
	if key in ["active", "castshadow", "directional", "hflip", "vflip"]:
		return str(raw) == "true" if str(raw) in ["true", "false"] else null
	if key in RGB_FIELDS:
		var values := Xml.numbers(str(raw))
		return Color(values[0], values[1], values[2], 1) if values.size() == 3 else null
	if key in ["pos", "dir", "attenuation"]:
		var values := Xml.numbers(str(raw))
		return Vector3(values[0], values[1], values[2]) if values.size() == 3 else null
	if key == "gridsize":
		var values := Xml.numbers(str(raw))
		return Vector2i(int(values[0]), int(values[1])) if values.size() == 2 else null
	if key in ["cutoff", "exponent", "random"]: return float(raw) if str(raw).is_valid_float() else null
	if key in ["width", "height"]: return int(raw) if str(raw).is_valid_int() else null
	return str(raw)

static func _fields(attrs: Dictionary, local: Dictionary, _defaults: Dictionary, inherited: Dictionary = {}) -> Dictionary:
	var result := {}
	for key in attrs:
		var converted: Variant = value(str(key), attrs[key])
		result[key] = {"local":local.has(key), "raw":local.get(key), "value":converted, "ready":converted != null, "origin":"local" if local.has(key) else "inherited" if inherited.has(key) else "builtin"}
	return result
