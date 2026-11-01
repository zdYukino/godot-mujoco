@tool
extends RefCounted
## Source merge surface checked against MuJoCo 3.16.0 src/xml/mjcf.schema.
## Keep typed references here, separate from heuristic subtree duplication.
const Xml = preload("author_xml.gd")
const FILE_FIELDS = ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"]
const UNIQUE_SECTIONS = ["option", "visual", "statistic", "size"]
const ADDITIVE_SECTIONS = ["asset", "worldbody", "actuator", "sensor", "tendon", "equality", "contact", "custom"]
const CLASS_TAGS = ["mesh", "material", "joint", "geom", "site", "camera", "light", "pair"]
const REFERENCES = {
	"class":"default", "childclass":"default", "material":"material", "texture":"texture", "mesh":"mesh", "hfield":"hfield",
	"body":"body", "body1":"body", "body2":"body", "target":"body", "targetbody":"body", "subtree1":"body", "subtree2":"body",
	"joint":"joint", "joint1":"joint", "joint2":"joint", "jointinparent":"joint",
	"geom":"geom", "geom1":"geom", "geom2":"geom", "site":"site", "site1":"site", "site2":"site", "sidesite":"site", "refsite":"site", "cranksite":"site", "slidersite":"site",
	"tendon":"tendon", "tendon1":"tendon", "tendon2":"tendon", "actuator":"actuator", "camera":"camera"
}
const COMPILER_DEFAULTS = {
	"autolimits":"true", "boundmass":"0", "boundinertia":"0", "settotalmass":"-1", "balanceinertia":"false", "strippath":"false",
	"coordinate":"local", "angle":"degree", "fitaabb":"false", "eulerseq":"xyz", "meshdir":"", "texturedir":"", "assetdir":"",
	"discardvisual":"false", "usethread":"true", "fusestatic":"false", "inertiafromgeom":"auto", "inertiagrouprange":"0 5",
	"saveinertial":"false", "savecompiled":"true", "savecanonical":"true", "alignfree":"false", "conflict":"warning"
}

static func frozen(value: Dictionary) -> Dictionary:
	freeze(value)
	return value

static func freeze(value: Variant) -> void:
	if value is Dictionary:
		for child in value.values(): freeze(child)
		value.make_read_only()
	elif value is Array:
		for child in value: freeze(child)
		value.make_read_only()

static func allocate(desired: String, used: Dictionary) -> String:
	var result := desired
	var index := 2
	while used.has(result):
		result = desired + "_" + str(index)
		index += 1
	used[result] = true
	return result

static func element(tag: String, seed: String, used: Dictionary) -> Dictionary:
	return {"tag":tag, "attrs":{}, "children":[], "id":allocate(seed.sha256_text().left(32), used)}

static func section(tree: Dictionary, tag: String, used: Dictionary) -> Dictionary:
	var found := Xml.section(tree, tag)
	if not found.is_empty(): return found
	found = element(tag, str(tree.id) + ":" + tag, used)
	tree.children.append(found)
	return found

static func object_kind(element_value: Dictionary, parent_tag: String, in_default := false) -> String:
	if in_default or element_value.tag == "default": return ""
	# Tendon path entries refer to objects; they do not declare new joints,
	# sites or geoms despite using the same XML tags as body children.
	if parent_tag in ["fixed", "spatial"]: return ""
	if parent_tag in ["actuator", "sensor", "equality"]: return parent_tag
	if parent_tag == "tendon": return "tendon"
	if parent_tag == "custom": return str(element_value.tag)
	if element_value.tag == "freejoint": return "joint"
	if element_value.tag in ["body", "joint", "geom", "site", "camera", "light", "frame", "mesh", "material", "texture", "hfield", "pair", "exclude"]: return str(element_value.tag)
	return ""

static func objects(tree: Dictionary, parent_tag := "", in_default := false) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var kind := object_kind(tree, parent_tag, in_default)
	if not kind.is_empty(): result.append({"element":tree, "kind":kind})
	for child in tree.get("children", []):
		if not str(child.tag).begins_with("#"): result.append_array(objects(child, tree.tag, in_default or tree.tag == "default"))
	return result

static func references(tree: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for item in Xml.walk(tree):
		# Visual color/scale fields use object-like labels for numeric values.
		# None of their attributes declares a typed object reference.
		if item.tag in ["rgba", "scale"]: continue
		var attrs: Dictionary = item.get("attrs", {})
		for key in attrs:
			if item.tag == "default" and key == "class": continue
			var kind: String = REFERENCES.get(key, "")
			if key in ["objname", "name1", "name2"]: kind = attrs.get("objtype", "")
			if key == "refname": kind = attrs.get("reftype", "")
			if kind == "xbody": kind = "body"
			if not kind.is_empty() and not str(attrs[key]).is_empty(): result.append({"element":item, "key":key, "kind":kind, "name":str(attrs[key])})
	return result

static func equal_value(left: String, right: String) -> bool:
	if left == right: return true
	var a := Xml.numbers(left)
	var b := Xml.numbers(right)
	# Equivalent explicit numeric spellings pass; no arbitrary numerical tolerance.
	return not a.is_empty() and a == b

static func compiler(tree: Dictionary) -> Dictionary:
	var result := {}
	for child in tree.get("children", []):
		if child.tag == "compiler":
			result.merge(child.get("attrs", {}), true)
			for nested in child.get("children", []):
				if not str(nested.tag).begins_with("#"): result["/" + str(nested.tag)] = Xml.write(nested)
	return result

static func supported(tree: Dictionary) -> String:
	for child in tree.get("children", []):
		if not str(child.tag).begins_with("#") and child.tag not in ADDITIVE_SECTIONS + UNIQUE_SECTIONS + ["compiler", "default", "extension", "keyframe", "deformable"]:
			return "Canonical merge has no source-preserving rule for section <" + str(child.tag) + ">"
	for item in Xml.walk(tree):
		if item.tag in ["key", "flex", "flexcomp", "skin", "plugin", "composite", "attach", "replicate", "model", "include"]:
			return "Canonical merge does not support <" + str(item.tag) + ">; retain the source and expand or remove this unsupported composition input"
		var attrs: Dictionary = item.get("attrs", {})
		if item.tag == "size":
			for key in ["nuserdata", "nkey"]:
				if attrs.has(key) and str(attrs[key]).to_int() != 0: return "Canonical merge does not support global " + key
		if item.tag == "body" and attrs.get("mocap", "false") == "true": return "Canonical merge does not support mocap source bodies"
		if item.tag == "hfield" and not str(attrs.get("file", "")).is_empty(): return "Heightfield file import remains unsupported; use the generated inline height contract"
	return ""

static func validate_references(tree: Dictionary) -> String:
	var names := {"body:world":true, "default:main":true}
	for object in objects(tree):
		var label: String = object.element.attrs.get("name", "")
		if label.is_empty(): continue
		var key: String = object.kind + ":" + label
		if names.has(key): return "Duplicate canonical object name: " + key
		names[key] = true
	for item in Xml.walk(tree):
		if item.tag == "default" and not str(item.attrs.get("class", "")).is_empty():
			var key: String = "default:" + str(item.attrs.class)
			if item.attrs.class == "main": continue
			if names.has(key): return "Duplicate canonical default class: " + str(item.attrs.class)
			names[key] = true
	for reference in references(tree):
		if not names.has(reference.kind + ":" + reference.name): return "Unresolved " + reference.kind + " reference '" + reference.name + "' in <" + str(reference.element.tag) + ">/@" + str(reference.key)
	return ""
