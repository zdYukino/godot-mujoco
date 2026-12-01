@tool
extends RefCounted
## Pure native-scene edits. The document wrapper owns revision, roster and history.
const Xml = preload("author_xml.gd")
const Schema = preload("author_merge_schema.gd")
const Merge = preload("author_merge.gd")
const Fields = preload("scene_fields.gd")
const OPERATIONS = ["scene_add_light", "scene_set_light", "scene_light_pose", "scene_rename_light", "scene_duplicate_light", "scene_delete_light", "scene_set_sky", "scene_remove_sky", "scene_rename_sky", "scene_set_headlight"]
const LIGHT_KEYS = ["name", "type", "active", "castshadow", "ambient", "diffuse", "specular", "attenuation", "cutoff", "exponent", "pos", "dir"]
const SKY_KEYS = ["name", "builtin", "rgb1", "rgb2", "width", "height", "mark", "markrgb", "random", "file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback", "gridsize", "gridlayout", "hflip", "vflip", "colorspace"]

static func handles(command: Dictionary) -> bool:
	return str(command.get("op", "")) in OPERATIONS

static func execute(design: Resource, command: Dictionary, scope := "") -> Dictionary:
	# Dynamic loading prevents a constant preload cycle with the wrapper dispatch.
	return load("res://addons/godot_mujoco/model/author_group_commands.gd").execute(design, scope, command)

static func _apply(design: Resource, scope: String, command: Dictionary) -> Dictionary:
	var operation: String = str(command.get("op", ""))
	if operation not in OPERATIONS: return _error("Unknown native scene command")
	if scope not in ["", "@world"] and not design.groups.has(scope): return _error("This canonical group no longer exists")
	if operation in ["scene_set_sky", "scene_remove_sky", "scene_rename_sky", "scene_set_headlight"]:
		if not scope.is_empty(): return _error("Sky and headlight require full owning-World authority")
		return _sky(design, command) if operation != "scene_set_headlight" else _headlight(design, command)
	var stage: Dictionary = Fields.snapshot(design)
	if operation == "scene_add_light": return _add_light(design, scope, command, stage)
	var identity: String = str(command.get("id", ""))
	var record: Dictionary = stage.lights_by_id.get(identity, {})
	if record.is_empty(): return _error("This World light no longer exists; body lights are not edited here")
	if (scope == "@world" and not str(record.group_id).is_empty()) or (scope not in ["", "@world"] and record.group_id != scope): return _error("The light belongs to another canonical scope")
	var element := Xml.find(design.tree, identity)
	var result := {"error":"", "affected":[identity], "selected":identity, "origin_group":record.group_id}
	if operation == "scene_delete_light":
		var impacts := _users(design.tree, "light", str(element.attrs.get("name", "")), {identity:true})
		if not impacts.is_empty(): return _error("Remove the light's typed references before deleting it", impacts)
		_remove(design.tree, identity)
		result.erase("selected")
		return result
	if not record.editable: return _error(str(record.unsupported_reason))
	match operation:
		"scene_rename_light":
			var error := _rename(design.tree, element, "light", str(command.get("name", "")))
			if not error.is_empty(): return _error(error)
		"scene_duplicate_light":
			var duplicate := element.duplicate(true)
			var ids := {}; Xml.clone_ids(duplicate, ids)
			duplicate.attrs.name = _unique_name(design.tree, "light", str(element.attrs.get("name", "Light")) + "_copy")
			Xml.parent(design.tree, identity).children.append(duplicate)
			result.selected = duplicate.id; result.affected = [duplicate.id]; result.id_map = ids
		"scene_light_pose":
			var pose: Variant = command.get("document_transform")
			if not pose is Transform3D or not rigid(pose): return _error("Light pose must be a finite rigid transform without scale or reflection")
			var local: Transform3D = record.frame_transform.affine_inverse() * pose
			var position := Xml.source_vector(local.origin)
			var direction := Xml.source_vector(-local.basis.z).normalized()
			if not direction.is_finite() or direction.length_squared() < 1e-20: return _error("Light direction cannot be zero")
			var current_position := Fields.vector(str(record.attrs.get("pos", "0 0 0")))
			var current_direction := Fields.vector(str(record.attrs.get("dir", "0 0 -1"))).normalized()
			if current_position.is_equal_approx(position) and current_direction.is_equal_approx(direction):
				result.unchanged = true; return result
			element.attrs.pos = Xml.numeric_text(position)
			element.attrs.dir = Xml.numeric_text(direction)
		"scene_set_light":
			var values: Variant = command.get("values", {})
			if not values is Dictionary: return _error("Light values must be a dictionary")
			var error := _write_values(element.attrs, values, LIGHT_KEYS)
			if not error.is_empty(): return _error(error)
			if values.has("name"):
				element.attrs.name = str(record.local_attrs.get("name", ""))
				error = _rename(design.tree, element, "light", str(values.name))
				if not error.is_empty(): return _error(error)
			if values.has("type"): element.attrs.erase("directional")
			var effective: Dictionary = Fields.snapshot(design).lights_by_id[identity].attrs
			if Fields.light_type(effective) not in ["spot", "directional"]: return _error("Only directional and spot lights can be created or edited")
			var dir := Fields.vector(effective.get("dir", ""))
			if not dir.is_finite() or dir.length_squared() < 1e-20: return _error("Light direction must be finite and nonzero")
	return result

static func _add_light(design: Resource, scope: String, command: Dictionary, _stage: Dictionary) -> Dictionary:
	var type: String = str(command.get("type", "directional"))
	if type not in ["spot", "directional"]: return _error("Create a directional or spot World-fixed light")
	var pose: Variant = command.get("document_transform", Transform3D(Fields.direction_basis(Vector3.DOWN), Vector3(0, 2, 0)))
	if not pose is Transform3D or not rigid(pose): return _error("Light pose must be a finite rigid transform")
	var parent := Xml.section(design.tree, "worldbody", true)
	var frame := Transform3D.IDENTITY
	if scope not in ["", "@world"]:
		parent = Xml.find(design.tree, str(design.groups[scope].frame_id))
		frame = design.group_pose(scope)
	var local: Transform3D = frame.affine_inverse() * pose
	var label: String = str(command.get("name", ""))
	if label.is_empty(): label = _unique_name(design.tree, "light", "Light")
	var error := _name_error(design.tree, "light", label, "")
	if not error.is_empty(): return _error(error)
	var item := {"tag":"light", "id":Xml.uuid(), "attrs":{"name":label, "type":type, "mode":"fixed", "pos":Xml.numeric_text(Xml.source_vector(local.origin)), "dir":Xml.numeric_text(Xml.source_vector(-local.basis.z).normalized())}, "children":[]}
	parent.children.append(item)
	return {"error":"", "selected":item.id, "affected":[item.id], "origin_group":scope if scope != "@world" else ""}

static func _sky(design: Resource, command: Dictionary) -> Dictionary:
	var stage: Dictionary = Fields.snapshot(design)
	var record: Dictionary = stage.sky
	var operation: String = str(command.op)
	if command.has("id") and not str(command.id).is_empty() and str(record.get("id", "")) != str(command.id): return _error("The sky slot changed before this command")
	var result := {"error":"", "affected":[], "origin_group":""}
	if operation == "scene_remove_sky":
		if record.is_empty(): result.unchanged = true; return result
		var impacts := _users(design.tree, "texture", str(record.name), {str(record.id):true})
		if not impacts.is_empty(): return _error("The sky texture is still referenced; replace those references before removing it", impacts)
		_remove(design.tree, str(record.id)); result.affected = [record.id]
		_prune_dependencies(design)
		return result
	if operation == "scene_rename_sky":
		if record.is_empty(): return _error("No skybox is configured")
		var element := Xml.find(design.tree, str(record.id))
		var error := _rename(design.tree, element, "texture", str(command.get("name", "")))
		if not error.is_empty(): return _error(error)
		result.selected = record.id; result.affected = [record.id]; return result
	var values: Variant = command.get("values", {})
	var clears: Variant = command.get("explicit_clears", [])
	if not values is Dictionary or not clears is Array: return _error("Sky values and explicit clears are invalid")
	var element: Dictionary
	if record.is_empty():
		element = {"tag":"texture", "id":Xml.uuid(), "attrs":{"name":_unique_name(design.tree, "texture", "Sky"), "type":"skybox"}, "children":[]}
		if values.is_empty(): values = {"builtin":"gradient", "rgb1":".3 .5 .7", "rgb2":".02 .02 .03", "width":256, "height":256}
		Xml.section(design.tree, "asset", true).children.append(element)
	else: element = Xml.find(design.tree, str(record.id))
	var previous_name: String = str(element.attrs.get("name", ""))
	for key in clears:
		if not key is String or key not in SKY_KEYS or key == "name": return _error("Unknown sky source field to clear")
		element.attrs.erase(key)
	var error := _write_values(element.attrs, values, SKY_KEYS)
	if not error.is_empty(): return _error(error)
	if values.has("name"):
		element.attrs.name = previous_name
		error = _rename(design.tree, element, "texture", str(values.name))
		if not error.is_empty(): return _error(error)
	var dependencies: Variant = command.get("dependencies", {})
	if not dependencies is Dictionary: return _error("Sky dependencies must be a dictionary")
	for path in dependencies: design.dependencies[path] = dependencies[path]
	_prune_dependencies(design)
	error = Merge.source_mode_error(design.tree)
	if not error.is_empty(): return _error(error)
	error = design.validate_dependencies()
	if not error.is_empty(): return _error(error)
	result.selected = element.id; result.affected = [element.id]
	result.requires_native_validation = not dependencies.is_empty() or _file_values(values, clears)
	return result

static func _headlight(design: Resource, command: Dictionary) -> Dictionary:
	var values: Variant = command.get("values", {})
	if not values is Dictionary: return _error("Headlight values must be a dictionary")
	if values.is_empty(): return {"error":"", "unchanged":true}
	values = values.duplicate(true)
	if values.has("active") and str(values.active) in ["0", "1"]: values.active = str(values.active) == "1"
	var blocks: Array[Dictionary] = []
	for section in design.tree.children:
		if section.tag != "visual": continue
		for item in section.children:
			if item.tag == "headlight": blocks.append(item)
	if blocks.is_empty(): blocks.append(Xml.section(Xml.section(design.tree, "visual", true), "headlight", true))
	for key in values:
		if values[key] == null:
			for item in blocks: item.attrs.erase(key)
	var error := _write_values(blocks.back().attrs, values, Fields.HEADLIGHT_DEFAULTS.keys())
	if not error.is_empty(): return _error(error)
	# Unlike light/@active, visual/headlight/@active is an integer in MJCF.
	if values.get("active") != null: blocks.back().attrs.active = "1" if blocks.back().attrs.active == "true" else "0"
	return {"error":"", "affected":[blocks.back().id], "origin_group":""}

static func _write_values(attrs: Dictionary, values: Dictionary, allowed: Array) -> String:
	for raw_key in values:
		var key: String = str(raw_key)
		if (not raw_key is String and not raw_key is StringName) or key not in allowed: return "Unknown native scene field: " + str(key)
		var value: Variant = values[raw_key]
		if key == "name" and not value is String: return "Scene names must be nonempty strings"
		if value == null: attrs.erase(key); continue
		if key == "name": continue # Typed rename must repair references separately.
		if key in ["active", "castshadow", "hflip", "vflip"]:
			if not value is bool and str(value) not in ["true", "false"]: return "Expected a boolean for " + key
			attrs[key] = "true" if value == true or str(value) == "true" else "false"; continue
		if key in Fields.RGB_FIELDS or key in ["pos", "dir", "attenuation", "gridsize"]:
			var numbers := _numbers(value)
			var expected := 2 if key == "gridsize" else 3
			if numbers.size() != expected: return "Expected %d numeric values for %s" % [expected,key]
			for number in numbers:
				if not is_finite(number): return "Scene values must be finite"
				if key in Fields.RGB_FIELDS + ["attenuation"] and number < 0: return key + " cannot be negative"
				if key == "gridsize" and (number < 1 or number != floor(number)): return "gridsize must contain positive integers"
			if key == "dir" and Vector3(numbers[0],numbers[1],numbers[2]).length_squared() < 1e-20: return "Light direction cannot be zero"
			attrs[key] = "%d %d" % [int(numbers[0]), int(numbers[1])] if key == "gridsize" else Xml.numeric_text(numbers); continue
		if key in ["cutoff", "exponent", "random", "width", "height"]:
			var numbers := _numbers(value)
			if numbers.size() != 1 or not is_finite(numbers[0]): return "Expected a finite number for " + key
			var number: float = numbers[0]
			if number < 0 or (key == "cutoff" and number > 90) or (key == "random" and number > 1): return "Value out of native scene range: " + key
			if key in ["width", "height"] and (number < 1 or number != floor(number)): return "Texture size must be a positive integer"
			attrs[key] = str(int(number)) if key in ["width", "height"] else Xml.numeric_text([number]); continue
		if key == "type" and str(value) not in ["spot", "directional"]: return "Unsupported light type"
		if key == "builtin" and str(value) not in ["none", "gradient", "checker", "flat"]: return "Unknown procedural sky type"
		if key == "mark" and str(value) not in ["none", "edge", "cross", "random"]: return "Unknown procedural sky mark"
		if key == "colorspace" and str(value) not in ["auto", "linear", "sRGB"]: return "Unknown texture colorspace"
		attrs[key] = str(value)
	return ""

static func _numbers(value: Variant) -> PackedFloat64Array:
	if value is Vector3: return PackedFloat64Array([value.x,value.y,value.z])
	if value is Vector2 or value is Vector2i: return PackedFloat64Array([value.x,value.y])
	if value is Color: return PackedFloat64Array([value.r,value.g,value.b])
	if value is Array or value is PackedFloat64Array:
		var result := PackedFloat64Array()
		for item in value:
			if typeof(item) not in [TYPE_INT, TYPE_FLOAT]: return PackedFloat64Array()
			result.append(float(item))
		return result
	return Xml.numbers(str(value))

static func rigid(pose: Transform3D) -> bool:
	return pose.is_finite() and pose.basis.is_equal_approx(pose.basis.orthonormalized()) and pose.basis.get_scale().is_equal_approx(Vector3.ONE) and pose.basis.determinant() > 0

static func _name_error(tree: Dictionary, kind: String, label: String, identity: String) -> String:
	if label.is_empty() or label != label.strip_edges() or label.validate_node_name() != label: return "Choose a nonempty name valid in the scene tree"
	for item in Schema.objects(tree):
		if item.kind == kind and item.element.id != identity and str(item.element.attrs.get("name", "")) == label: return "Duplicate " + kind + " name: " + label
	return ""

static func _unique_name(tree: Dictionary, kind: String, desired: String) -> String:
	var used := {}
	for item in Schema.objects(tree):
		if item.kind == kind: used[str(item.element.attrs.get("name", ""))] = true
	return Schema.allocate(desired, used)

static func _rename(tree: Dictionary, element: Dictionary, kind: String, label: String) -> String:
	var error := _name_error(tree, kind, label, str(element.id))
	if not error.is_empty(): return error
	var old: String = str(element.attrs.get("name", ""))
	if not old.is_empty():
		for reference in Schema.references(tree):
			if reference.kind == kind and reference.name == old: reference.element.attrs[reference.key] = label
	element.attrs.name = label
	return ""

static func _users(tree: Dictionary, kind: String, label: String, excluded: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if label.is_empty(): return result
	var objects := {}; var parents := {}
	for item in Schema.objects(tree): objects[item.element.id] = item
	_index_parents(tree, "", parents)
	var seen := {}
	for reference in Schema.references(tree):
		if reference.kind != kind or reference.name != label or excluded.has(reference.element.id): continue
		var identity: String = str(reference.element.id)
		while not objects.has(identity) and parents.has(identity): identity = str(parents[identity])
		if seen.has(identity): continue
		seen[identity] = true
		var record: Dictionary = objects.get(identity, {"kind":reference.element.tag,"element":reference.element})
		result.append({"id":identity, "type":record.kind, "name":str(record.element.attrs.get("name", ""))})
	return result

static func _index_parents(item: Dictionary, parent: String, result: Dictionary) -> void:
	if not item.has("id"): return
	result[item.id] = parent
	for child in item.get("children", []):
		if child.has("id"): _index_parents(child, str(item.id), result)

static func _remove(tree: Dictionary, identity: String) -> void:
	var parent := Xml.parent(tree, identity)
	for index in parent.get("children", []).size():
		if parent.children[index].get("id", "") == identity:
			parent.children.remove_at(index); return

static func _prune_dependencies(design: Resource) -> void:
	var referenced := {}
	for item in Xml.walk(design.tree):
		for key in Fields.FILE_FIELDS:
			var path: String = str(item.get("attrs", {}).get(key, ""))
			if not path.is_empty(): referenced[path] = true
	for path in design.dependencies.keys():
		if not referenced.has(path): design.dependencies.erase(path)

static func _file_values(values: Dictionary, clears: Array) -> bool:
	for key in Fields.FILE_FIELDS:
		if values.has(key) or key in clears: return true
	return false

static func _error(message: String, impacts: Array = []) -> Dictionary:
	var result := {"error":message}
	if not impacts.is_empty(): result.impacts = impacts
	return result
