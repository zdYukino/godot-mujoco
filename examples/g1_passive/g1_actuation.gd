extends RefCounted
## Preparation only. Runtime controls belong to the selected live instance.
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const JOINT_COUNT := 29

static func source_id(label: String) -> String:
	return ("unitree-g1-29:" + label).sha256_text().left(32)

static func add_position_drives(design: Resource, native_entities: Array, urdf: String) -> String:
	var source := _source_efforts(urdf)
	if not source.error.is_empty(): return source.error
	var joints := {}
	for entity in native_entities:
		if entity.kind != "joint" or entity.properties.type not in ["hinge", "slide"]: continue
		if joints.has(entity.name): return "Duplicate native G1 joint: " + str(entity.name)
		joints[entity.name] = entity.properties
	if joints.size() != JOINT_COUNT: return "Expected 29 native scalar G1 joints"
	var candidate: Dictionary = design.author_snapshot()
	var used_ids := {}
	for element in Xml.walk(candidate.tree): used_ids[element.id] = true
	var section := {}
	for child in candidate.tree.children:
		if child.tag != "actuator": continue
		if not section.is_empty(): return "Expected a single G1 actuator section"
		section = child
	var existing := {}
	for record in section.get("children", []):
		if str(record.tag).begins_with("#"): continue
		var label: String = record.attrs.get("name", "")
		var joint: String = record.attrs.get("joint", "")
		if existing.has(label) or not source.efforts.has(joint) or label != joint + "_position" or record.tag != "position":
			return "Conflicting G1 actuator: " + label
		existing[label] = record
	var additions: Array[Dictionary] = []
	var world := Xml.section(candidate.tree, "worldbody")
	var seen := {}
	for element in Xml.walk(world):
		if element.tag != "joint" or element.attrs.get("type", "hinge") not in ["hinge", "slide"]: continue
		var joint: String = element.attrs.get("name", "")
		if seen.has(joint) or not source.efforts.has(joint) or not joints.has(joint):
			return "Unexpected or duplicate G1 joint: " + joint
		seen[joint] = true
		var properties: Dictionary = joints[joint]
		var bounds: Array = Array(properties.range)
		var initial: Array = Array(candidate.initial_pose.get(element.id, properties.qpos))
		if not properties.limited or bounds.size() != 2 or not is_finite(bounds[0]) or not is_finite(bounds[1]) or bounds[0] >= bounds[1]:
			return "Missing native G1 joint bounds: " + joint
		if initial.size() != 1 or not is_finite(initial[0]) or initial[0] < bounds[0] or initial[0] > bounds[1]:
			return "Invalid initial G1 joint position: " + joint
		var label := joint + "_position"
		# Reapplying preparation retains existing IDs, tuning and saved controls.
		if existing.has(label): continue
		var identity := source_id(label)
		if used_ids.has(identity): return "G1 actuator source ID collision: " + label
		used_ids[identity] = true
		var effort: float = source.efforts[joint]
		additions.append({"id":identity, "tag":"position", "attrs":{
			"name":label, "joint":joint, "gear":"1", "kp":"10", "kv":"5",
			"ctrllimited":"true", "ctrlrange":Xml.numeric_text(bounds),
			"forcelimited":"true", "forcerange":Xml.numeric_text([-effort, effort])}, "children":[]})
		candidate.initial_controls[identity] = float(initial[0]) # gear[0] * q_initial
	if seen.size() != JOINT_COUNT: return "Expected 29 authored scalar G1 joints"
	if additions.is_empty(): return ""
	if section.is_empty():
		var identity := source_id("actuator-section")
		if used_ids.has(identity): return "G1 actuator section source ID collision"
		section = {"id":identity, "tag":"actuator", "attrs":{}, "children":[]}
		candidate.tree.children.append(section)
	section.children.append_array(additions)
	candidate.revision += 1
	return design.restore_author(candidate)

static func _source_efforts(urdf: String) -> Dictionary:
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://upstream-manifest.json"))
	if not manifest is Dictionary: return {"error":"Missing pinned G1 source manifest"}
	var expected := ""
	for file in manifest.get("files", []):
		if file.path == urdf.get_file(): expected = file.sha256
	if expected.is_empty() or FileAccess.get_sha256(urdf) != expected:
		return {"error":"G1 URDF differs from its pinned source manifest"}
	var parser := XMLParser.new()
	if parser.open(urdf) != OK: return {"error":"Cannot read G1 URDF"}
	var efforts := {}
	var joint := ""
	while true:
		var status := parser.read()
		if status == ERR_FILE_EOF: break
		if status != OK: return {"error":"Invalid G1 URDF"}
		if parser.get_node_type() == XMLParser.NODE_ELEMENT:
			if parser.get_node_name() == "joint":
				joint = parser.get_named_attribute_value_safe("name") if parser.get_named_attribute_value_safe("type") == "revolute" else ""
			elif parser.get_node_name() == "limit" and not joint.is_empty():
				var text := parser.get_named_attribute_value_safe("effort")
				if not text.is_valid_float() or not is_finite(text.to_float()) or text.to_float() <= 0 or efforts.has(joint):
					return {"error":"Invalid G1 URDF effort: " + joint}
				efforts[joint] = text.to_float()
		elif parser.get_node_type() == XMLParser.NODE_ELEMENT_END and parser.get_node_name() == "joint":
			joint = ""
	if efforts.size() != JOINT_COUNT: return {"error":"Expected 29 pinned G1 effort limits"}
	return {"error":"", "efforts":efforts}
