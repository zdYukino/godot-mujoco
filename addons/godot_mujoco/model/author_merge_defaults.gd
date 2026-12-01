@tool
extends RefCounted
## Private source normalization; no native serialization replaces author XML.
const Xml = preload("author_xml.gd")
const Schema = preload("author_merge_schema.gd")

static func compiler_error(base: Dictionary, incoming: Dictionary) -> String:
	for compiler in [base, incoming]:
		if str(compiler.get("settotalmass", "-1")).to_float() > 0.0: return "compiler/@settotalmass rescales the entire merged world; remove it or author explicit body masses before merging"
		if compiler.get("fusestatic", "false") == "true": return "compiler/@fusestatic depends on all world references; disable it before canonical merging"
		for key in ["assetdir", "meshdir", "texturedir"]:
			if not str(compiler.get(key, "")).is_empty(): return "Import dependencies into the project before merging; compiler/@" + key + " must be resolved"
		if compiler.get("strippath", "false") == "true": return "Resolve compiler/@strippath during import before canonical merging"
	var keys: Array = base.keys()
	for key in incoming:
		if not keys.has(key): keys.append(key)
	for key in keys:
		if key in ["angle", "eulerseq", "assetdir", "meshdir", "texturedir", "strippath"]: continue
		var left: String = base.get(key, Schema.COMPILER_DEFAULTS.get(key, ""))
		var right: String = incoming.get(key, Schema.COMPILER_DEFAULTS.get(key, ""))
		if not Schema.equal_value(left, right): return "Incompatible compiler/@" + str(key) + ": current '" + left + "', incoming '" + right + "'; use equivalent compiler policies before merging"
	return ""

static func normalize_angles(tree: Dictionary, source: Dictionary, target: Dictionary) -> String:
	var source_angle: String = source.get("angle", "degree")
	var target_angle: String = target.get("angle", "degree")
	var sequence: String = source.get("eulerseq", "xyz")
	if source_angle not in ["degree", "radian"] or target_angle not in ["degree", "radian"]: return "compiler/@angle must be degree or radian"
	if sequence.length() != 3: return "compiler/@eulerseq must contain three x/y/z axes"
	for axis in sequence:
		if axis.to_lower() not in ["x", "y", "z"]: return "Invalid compiler/@eulerseq"
	if source_angle == target_angle and sequence == target.get("eulerseq", "xyz"): return ""
	var radians := PI / 180.0 if source_angle == "degree" else 1.0
	for item in Xml.walk(tree):
		var attrs: Dictionary = item.get("attrs", {})
		if not attrs.has("euler") and not attrs.has("axisangle"): continue
		var converted := orientation(attrs, radians, sequence)
		if not converted.error.is_empty(): return converted.error
		attrs.quat = Xml.numeric_text(converted.quat)
		attrs.erase("euler")
		attrs.erase("axisangle")
	if source_angle == target_angle: return ""
	var joint_classes := {"main":{}}
	var prototypes := {}
	var current := {}
	for child in tree.children:
		if child.tag == "default": current = _joint_defaults(child, current, joint_classes, prototypes)
	joint_classes.main = current
	var factor := PI / 180.0 if source_angle == "degree" else 180.0 / PI
	# Materialize these three fields on every real joint before converting its
	# prototype. A slide overriding a hinge default must keep its linear range.
	for child in tree.children:
		if child.tag == "worldbody": _joint_angles(child, joint_classes, "main", factor)
	for item in Xml.walk(tree):
		if not prototypes.has(item.get("id", "")): continue
		var effective: Dictionary = prototypes[item.id]
		if effective.get("type", "hinge") not in ["hinge", "ball"]: continue
		for key in ["range", "ref", "springref"]:
			if item.attrs.has(key): item.attrs[key] = _scaled(item.attrs[key], factor)
	return ""

static func _joint_defaults(node: Dictionary, inherited: Dictionary, classes: Dictionary, prototypes: Dictionary) -> Dictionary:
	var current: Dictionary = inherited.duplicate(true)
	for child in node.children:
		if child.tag == "joint":
			current.merge(child.attrs, true)
			prototypes[child.id] = current.duplicate(true)
	var label: String = node.attrs.get("class", "main")
	classes[label] = current.duplicate(true)
	for child in node.children:
		if child.tag == "default": _joint_defaults(child, current, classes, prototypes)
	return current

static func _joint_angles(node: Dictionary, classes: Dictionary, inherited: String, factor: float) -> void:
	var attrs: Dictionary = node.get("attrs", {})
	if node.tag == "joint":
		var effective: Dictionary = classes.get(attrs.get("class", inherited), {}).duplicate(true)
		effective.merge(attrs, true)
		var angular: bool = effective.get("type", "hinge") in ["hinge", "ball"]
		for key in ["range", "ref", "springref"]:
			if effective.has(key): attrs[key] = _scaled(effective[key], factor) if angular else effective[key]
	for child in node.get("children", []):
		if not str(child.tag).begins_with("#"): _joint_angles(child, classes, attrs.get("childclass", inherited), factor)

static func _scaled(text: String, factor: float) -> String:
	var values := Xml.numbers(text)
	for index in values.size(): values[index] *= factor
	return Xml.numeric_text(values)

static func orientation(attrs: Dictionary, radians: float, sequence: String) -> Dictionary:
	var count := 0
	for key in ["quat", "euler", "axisangle", "xyaxes", "zaxis"]:
		if attrs.has(key): count += 1
	if count != 1: return {"error":"Conflicting orientation attributes must be corrected before merge"}
	var result := [1.0, 0.0, 0.0, 0.0]
	if attrs.has("axisangle"):
		var values := Xml.numbers(attrs.axisangle)
		if values.size() != 4: return {"error":"Invalid axisangle during compiler normalization"}
		var length := sqrt(values[0] * values[0] + values[1] * values[1] + values[2] * values[2])
		if length < 1e-15: return {"error":"axisangle requires a nonzero axis"}
		var half := values[3] * radians * 0.5
		result = [cos(half), values[0] / length * sin(half), values[1] / length * sin(half), values[2] / length * sin(half)]
	else:
		var values := Xml.numbers(attrs.get("euler", ""))
		if values.size() != 3: return {"error":"Invalid Euler orientation during compiler normalization"}
		for index in 3:
			var axis := [cos(values[index] * radians * 0.5), 0.0, 0.0, 0.0]
			axis[{"x":1, "y":2, "z":3}[sequence[index].to_lower()]] = sin(values[index] * radians * 0.5)
			result = multiply(result, axis) if sequence[index] == sequence[index].to_lower() else multiply(axis, result)
	for value in result:
		if not is_finite(value): return {"error":"Nonfinite orientation during compiler normalization"}
	return {"error":"", "quat":result}

static func multiply(a: Array, b: Array) -> Array:
	return [a[0]*b[0]-a[1]*b[1]-a[2]*b[2]-a[3]*b[3], a[0]*b[1]+a[1]*b[0]+a[2]*b[3]-a[3]*b[2], a[0]*b[2]-a[1]*b[3]+a[2]*b[0]+a[3]*b[1], a[0]*b[3]+a[1]*b[2]-a[2]*b[1]+a[3]*b[0]]

static func isolate(tree: Dictionary, prefix: String, used_classes: Dictionary, used_ids: Dictionary) -> Dictionary:
	var mapping := {}
	var defaults: Array[Dictionary] = []
	for child in tree.children:
		if child.tag == "default": defaults.append(child)
	for node in Xml.walk(tree):
		if node.tag == "default" and not defaults.has(node):
			var old: String = node.attrs.get("class", "")
			if old.is_empty() or old == "main" or mapping.has(old): return {"error":"Missing or repeated incoming default class: " + old}
			mapping[old] = Schema.allocate(old, used_classes)
	# Each repeated root default updates main after the previous named classes
	# captured their inheritance. Nesting successive mains retains that timing.
	if defaults.is_empty(): defaults.append(Schema.element("default", prefix + ":default", used_ids))
	var root_default := Schema.element("default", prefix + ":builtin", used_ids)
	var owner := root_default
	for index in defaults.size():
		var node: Dictionary = defaults[index]
		var label := Schema.allocate(prefix + "_main" + ("_" + str(index + 1) if index > 0 else ""), used_classes)
		for nested in Xml.walk(node):
			if nested != node and nested.tag == "default": nested.attrs.class = mapping[nested.attrs.class]
		node.attrs.class = label
		owner.children.append(node)
		owner = node
		mapping.main = label
	# Explicit main/class links are rewritten before a new inherited main is set.
	for reference in Schema.references(tree):
		if reference.kind == "default" and mapping.has(reference.name): reference.element.attrs[reference.key] = mapping[reference.name]
	var rebuilt: Array = []
	var inserted := false
	for child in tree.children:
		if child.tag == "default":
			if not inserted: rebuilt.append(root_default); inserted = true
		else: rebuilt.append(child)
	if not inserted: rebuilt.append(root_default)
	tree.children = rebuilt
	for child in tree.children:
		if child.tag == "default": continue
		_assign_class(child, str(mapping.main), "")
	return {"error":"", "classes":mapping}

static func _assign_class(node: Dictionary, main: String, parent_tag: String) -> void:
	if str(node.tag).begins_with("#"): return
	if node.tag in Schema.CLASS_TAGS or parent_tag in ["actuator", "equality", "tendon"]:
		# World/body childclass already supplies physical objects' inheritance.
		# Setting class only outside that tree avoids overriding a nested body class.
		if parent_tag in ["asset", "actuator", "equality", "tendon", "contact"] and not node.attrs.has("class"): node.attrs.class = main
	if node.tag == "worldbody":
		for child in node.children:
			if child.tag in ["body", "frame"]:
				if not child.attrs.has("childclass"): child.attrs.childclass = main
			elif child.tag in Schema.CLASS_TAGS and not child.attrs.has("class"): child.attrs.class = main
	for child in node.get("children", []): _assign_class(child, main, node.tag)
