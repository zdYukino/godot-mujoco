@tool
extends RefCounted
## Source family/explicitness stays separate from accepted native effective values.
const Xml = preload("author_xml.gd")
const TYPES := ["motor", "position", "velocity"]
const COMMON_FIELDS := ["gear", "ctrllimited", "ctrlrange", "forcelimited", "forcerange"]
const FAMILY_FIELDS := {"motor":[], "position":["kp", "kv"], "velocity":["kv"], "intvelocity":["kp", "kv"]}
const EXCLUSIVE_FIELDS := {"motor":[], "position":["kp", "kv", "dampratio", "timeconst", "inheritrange"], "velocity":["kv"]}

static func scope_snapshot(model: Node) -> Dictionary:
	if is_instance_valid(model) and model.get("design"):
		var stage: Dictionary = model.author_scope_snapshot() if model.has_method("author_scope_snapshot") else model.design.entity_snapshot()
		if not stage.is_empty(): return stage
	# An invalid/removed group must stay empty, rather than letting optional
	# snapshot parameters fall back to the complete document.
	var empty := {"epoch":-1, "entities":[], "by_id":{}, "actuators":[], "actuators_by_id":{}, "actuators_by_joint":{}, "names":{}, "geom_by_name":{}}
	for value in empty.values():
		if value is Array or value is Dictionary: value.make_read_only()
	empty.make_read_only()
	return empty

static func source_record(design: Resource, identity: String, snapshot: Dictionary = {}) -> Dictionary:
	var stage: Dictionary = snapshot if not snapshot.is_empty() else design.entity_snapshot()
	return stage.get("actuators_by_id", {}).get(identity, {}).duplicate(true)

static func targets(design: Resource, snapshot: Dictionary = {}) -> Array[Dictionary]:
	var stage: Dictionary = snapshot if not snapshot.is_empty() else design.entity_snapshot()
	var result: Array[Dictionary] = []
	for item in stage.entities:
		if item.kind == "joint" and item.attrs.get("type", "hinge") in ["hinge", "slide"]:
			result.append({"id":item.id, "name":item.name, "type":item.attrs.get("type", "hinge")})
	return result

static func editable(design: Resource, record: Dictionary, snapshot: Dictionary = {}) -> bool:
	if record.get("tag") not in TYPES: return false
	var attrs: Dictionary = record.get("attrs", {})
	if not attrs.has("joint"): return false
	for key in ["jointinparent", "tendon", "site", "body", "cranksite", "slidersite", "refsite"]:
		if attrs.has(key): return false
	for target in targets(design, snapshot):
		if target.name == attrs.joint: return true
	return false

static func native_index(model: Node) -> Dictionary:
	var result := {}
	if not model or not model.get("design") or not model.get("author_scene"): return result
	var manager: RefCounted = model.author_scene
	if Engine.is_editor_hint() and manager.verification_state != "ready": return result
	if manager.last_valid.is_empty() or not model.design.matches_author_snapshot(manager.last_valid): return result
	if model.design.validated_context != model.compilation_signature() or not model.design.validation_error.is_empty(): return result
	var names := {}
	for record in scope_snapshot(model).get("actuators", []): names[str(record.attrs.get("name", ""))] = true
	for entity in model.design.cached_entities:
		if entity.get("kind") == "actuator" and names.has(entity.name): result[entity.name] = entity.properties.duplicate(true)
	return result

static func detail(model: Node, identity: String, snapshot: Dictionary = {}, accepted: Dictionary = {}) -> Dictionary:
	if not model or not model.get("design"): return {}
	var design: Resource = model.design
	var stage: Dictionary = snapshot if not snapshot.is_empty() else scope_snapshot(model)
	var record := source_record(design, identity, stage)
	if record.is_empty(): return {}
	var attrs: Dictionary = record.attrs
	var effective: Dictionary = accepted.get(str(attrs.get("name", "")), {}).duplicate(true)
	var result := {"id":identity, "name":attrs.get("name", ""), "type":record.tag, "joint":attrs.get("joint", ""), "source":record, "editable":editable(design, record, stage), "effective":effective, "fields":{}, "initial_defined":design.initial_controls.has(identity), "initial_control":design.initial_controls.get(identity, effective.get("control")), "unit":control_unit(record.tag, effective.get("target_joint_type", ""))}
	for key in COMMON_FIELDS + FAMILY_FIELDS.get(record.tag, []):
		var value: Variant = null
		if attrs.has(key):
			if key in ["ctrllimited", "forcelimited"]: value = str(attrs[key])
			else:
				var numbers := Xml.numbers(str(attrs[key]))
				if not numbers.is_empty(): value = numbers[0] if key in ["kp", "kv", "gear"] else Array(numbers)
		elif not effective.is_empty():
			match key:
				"gear": value = effective.gear[0] if not effective.get("gear", []).is_empty() else null
				"ctrllimited": value = effective.get("ctrl_limited")
				"forcelimited": value = effective.get("force_limited")
				"ctrlrange": value = effective.get("ctrl_range")
				"forcerange": value = effective.get("force_range")
				"kp": value = effective.get("gain_parameters", [null])[0]
				"kv": value = -float(effective.bias_parameters[2]) if effective.get("bias_parameters", []).size() > 2 else null
		result.fields[key] = {"local":attrs.has(key), "value":value, "raw":attrs.get(key), "ready":value != null}
	return result

static func control_unit(kind: String, joint_type: String) -> String:
	if kind == "motor": return "执行器力 / 力矩（经 gear 传动）"
	if kind not in ["position", "velocity", "intvelocity"]: return "MJCF 定义的控制量（单位未指定）"
	var length := "gear × rad" if joint_type == "hinge" else "gear × m" if joint_type == "slide" else "执行器传动坐标"
	return length + "/s" if kind in ["velocity", "intvelocity"] else length

static func numeric_value(value: Variant, count: int) -> Dictionary:
	var values: PackedFloat64Array
	if typeof(value) in [TYPE_INT, TYPE_FLOAT]: values = PackedFloat64Array([float(value)])
	elif value is String: values = Xml.numbers(value)
	elif value is Array or value is PackedFloat64Array:
		values = PackedFloat64Array()
		for item in value:
			if typeof(item) not in [TYPE_INT, TYPE_FLOAT]: return {"error":"Use finite numeric values"}
			values.append(float(item))
	else: return {"error":"Use finite numeric values"}
	if values.size() != count: return {"error":"Expected %d numeric value(s)" % count}
	for number in values:
		if not is_finite(number): return {"error":"Use finite numeric values"}
	return {"error":"", "values":values}

static func apply(design: Resource, record: Dictionary, command: Dictionary) -> String:
	var attrs: Dictionary = record.attrs
	var kind: String = record.tag
	var legacy: bool = command.get("legacy", false) and kind == "intvelocity"
	if not editable(design, record) and not legacy: return "This actuator type/transmission is preserved but not editable in this phase"
	if command.has("type") and str(command.type) != kind:
		var replacement := str(command.type)
		if replacement not in TYPES: return "Choose motor, position or velocity"
		if not command.has("initial_control") or command.initial_control == null: return "Type changes require an explicit finite new initial control in the new units"
		var replacement_initial := numeric_value(command.initial_control, 1)
		if not replacement_initial.error.is_empty(): return "Type changes require an explicit finite new initial control in the new units"
		for key in EXCLUSIVE_FIELDS.get(kind, []):
			if key not in FAMILY_FIELDS.get(kind, []) and attrs.has(key): return "Type change would discard retained MJCF attribute: " + key
		for key in EXCLUSIVE_FIELDS.get(kind, []):
			if key not in EXCLUSIVE_FIELDS.get(replacement, []): attrs.erase(key)
		# A textual kv does not retain the same role across shortcut families.
		for key in FAMILY_FIELDS.get(kind, []): attrs.erase(key)
		record.tag = replacement; kind = replacement
	if command.has("joint_id"):
		var target: Dictionary = design.entity(str(command.joint_id))
		if target.get("kind") != "joint" or target.attrs.get("type", "hinge") not in ["hinge", "slide"]: return "Choose a hinge or slide joint in this model"
		attrs.joint = target.name
	var values: Variant = command.get("values", {})
	if not values is Dictionary: return "Actuator fields must be a Dictionary"
	for field in values:
		if field not in COMMON_FIELDS + FAMILY_FIELDS.get(kind, []): return "Unsupported actuator edit: " + str(field)
		var value: Variant = values[field]
		if value == null:
			attrs.erase(field); continue
		if field in ["ctrllimited", "forcelimited"]:
			var text := str(value).to_lower()
			if text not in ["false", "true", "auto"]: return "Limits must be inherited, false, true or auto"
			attrs[field] = text; continue
		var parsed := numeric_value(value, 2 if field in ["ctrlrange", "forcerange"] else 1)
		if not parsed.error.is_empty(): return str(field) + ": " + str(parsed.error)
		if field == "kv" and kind in ["position", "intvelocity"] and parsed.values[0] < 0: return "Position kv must be nonnegative"
		if field == "gear":
			var gear := Xml.numbers(str(attrs.get("gear", "1")))
			if not attrs.has("gear"):
				if command.has("effective_gear"):
					var inherited := numeric_value(command.effective_gear, 6)
					if not inherited.error.is_empty(): return "Invalid qualified inherited gear"
					gear = inherited.values
				else:
					for block in Xml.walk(Xml.section(design.tree, "default")):
						if block.get("attrs", {}).has("gear"): return "Wait for qualified effective gear before overriding inherited gear"
			if gear.is_empty() or gear.size() > 6: return "Invalid retained gear vector"
			gear[0] = parsed.values[0]; attrs.gear = Xml.numeric_text(gear)
		else: attrs[field] = Xml.numeric_text(parsed.values)
	if kind == "position" and attrs.has("kv") and attrs.has("dampratio"): return "Retained dampratio conflicts with explicit kv; remove the source conflict before editing"
	for pair in [["ctrllimited", "ctrlrange"], ["forcelimited", "forcerange"]]:
		if attrs.get(pair[0], "auto") == "true" and attrs.has(pair[1]):
			var range_values := Xml.numbers(str(attrs[pair[1]]))
			if range_values.size() != 2 or range_values[0] >= range_values[1]: return "Enabled ranges need strictly increasing endpoints"
	if command.has("initial_control"):
		if command.initial_control == null: design.initial_controls.erase(record.id)
		else:
			var parsed := numeric_value(command.initial_control, 1)
			if not parsed.error.is_empty(): return "Initial control must be finite"
			design.initial_controls[record.id] = parsed.values[0]
	return ""
