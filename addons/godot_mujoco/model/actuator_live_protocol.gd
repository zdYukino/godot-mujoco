@tool
extends RefCounted
## Value-only, shared editor/runtime envelope. Native access revalidates identity.
const Artifact = preload("editor_artifact.gd")
const SCHEMA := 1
const IDENTITY_INTS := ["property_revision", "world_revision", "mapping_generation", "state_generation", "object_id", "space_id"]
const IDENTITY_STRINGS := ["instance_id", "document_id", "group_id", "source_token"]

static func normalize_identity(value: Variant, transport := true) -> Dictionary:
	if not value is Dictionary: return {"error":"Missing actuator target identity"}
	var result := {}
	for key in IDENTITY_INTS:
		if typeof(value.get(key)) != TYPE_INT or value[key] < (0 if key in ["property_revision", "world_revision"] else 1): return {"error":"Invalid target " + key}
		result[key] = value[key]
	for key in IDENTITY_STRINGS + (["key", "world", "instance"] if transport else []):
		if not value.get(key) is String or (key != "group_id" and value[key].is_empty()): return {"error":"Invalid target " + key}
		result[key] = value[key]
	return {"error":"", "value":result}

static func normalize_request(value: Variant) -> Dictionary:
	if not value is Dictionary: return {"error":"Invalid actuator request"}
	if typeof(value.get("schema")) != TYPE_INT or value.schema != SCHEMA: return {"error":"Unsupported actuator request schema"}
	if typeof(value.get("request")) != TYPE_INT or value.request < 1: return {"error":"Invalid actuator request identity"}
	if value.get("op") not in ["read", "write"]: return {"error":"Unknown actuator operation"}
	if not value.get("actuator_id") is String or value.actuator_id.is_empty(): return {"error":"Missing source actuator identity"}
	var target := normalize_identity(value.get("target"))
	if not target.error.is_empty(): return target
	var result := {"schema":SCHEMA, "request":value.request, "op":value.op, "target":target.value, "actuator_id":value.actuator_id}
	if value.op == "write":
		if typeof(value.get("value")) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(value.value)): return {"error":"Control must be a finite number"}
		result.value = float(value.value)
	return {"error":"", "value":result}

static func rejected(request: Dictionary, error: String, actual: Dictionary = {}) -> Dictionary:
	var target := normalize_identity(request.get("target"))
	var current := normalize_identity(actual, false)
	return {"schema":SCHEMA, "request":request.get("request", 0) if typeof(request.get("request")) == TYPE_INT else 0, "op":request.get("op", "") if request.get("op") is String else "", "target":target.get("value", {}), "actuator_id":request.get("actuator_id", "") if request.get("actuator_id") is String else "", "success":false, "error":error, "actual":current.get("value", {}), "value_valid":false}

static func normalize_result(value: Variant) -> Dictionary:
	if not value is Dictionary: return {"error":"Invalid actuator result"}
	if typeof(value.get("schema")) != TYPE_INT or value.schema != SCHEMA or typeof(value.get("request")) != TYPE_INT or value.request < 1: return {"error":"Invalid actuator result identity"}
	if value.get("op") not in ["read", "write"] or not value.get("actuator_id") is String: return {"error":"Invalid actuator result operation"}
	var target := normalize_identity(value.get("target"))
	if not target.error.is_empty(): return target
	if typeof(value.get("success")) != TYPE_BOOL or typeof(value.get("value_valid")) != TYPE_BOOL or not value.get("error") is String or not value.get("actual") is Dictionary: return {"error":"Invalid actuator result outcome"}
	if value.success and (not value.value_valid or not value.error.is_empty()): return {"error":"Unconfirmed actuator success"}
	if not value.success and value.error.is_empty(): return {"error":"Actuator rejection requires a reason"}
	if value.value_valid and (typeof(value.get("value")) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(value.value))): return {"error":"Invalid confirmed control"}
	if value.value_valid:
		var actual := normalize_identity(value.actual, false)
		if not actual.error.is_empty(): return actual
		for key in IDENTITY_INTS + IDENTITY_STRINGS:
			if actual.value[key] != target.value[key]: return {"error":"Confirmed value belongs to another target generation"}
	var result := {"schema":SCHEMA, "request":value.request, "op":value.op, "target":target.value, "actuator_id":value.actuator_id, "success":value.success, "error":value.error, "value_valid":value.value_valid, "actual":{}}
	if not value.actual.is_empty():
		var actual := normalize_identity(value.actual, false)
		if not actual.error.is_empty(): return actual
		result.actual = actual.value
	if value.value_valid: result.value = float(value.value)
	for key in ["activation", "ctrl_range"]:
		if not value.has(key): continue
		if not value[key] is Array and not value[key] is PackedFloat64Array: return {"error":"Invalid result " + key}
		var numbers := []
		for number in value[key]:
			if typeof(number) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(number)): return {"error":"Invalid result " + key}
			numbers.append(float(number))
		result[key] = numbers
	if value.has("ctrl_limited"):
		if typeof(value.ctrl_limited) != TYPE_BOOL: return {"error":"Invalid control limit result"}
		result.ctrl_limited = value.ctrl_limited
	return {"error":"", "value":result}

static func source_metadata(design: Resource, context: Dictionary, instance_id: String, xml: String, scope: Dictionary = {}) -> Dictionary:
	var stage: Dictionary = design.entity_snapshot() if scope.is_empty() else scope
	var joints := {}
	for entity in stage.get("entities", []):
		if entity.kind == "joint": joints[str(entity.name)] = str(entity.id)
	var roster := []
	for record in stage.get("actuators", []):
		var target: String = str(record.attrs.get("joint", ""))
		roster.append({"id":str(record.id), "name":str(record.attrs.get("name", "")), "family":str(record.tag), "target_id":joints.get(target, ""), "target_name":target})
	var result := {"schema":SCHEMA, "instance_id":instance_id, "document_id":design.document_id, "group_id":"", "author_digest":Artifact.digest(design.author_snapshot()), "context_digest":Artifact.digest(context), "xml_sha256":xml.sha256_text(), "roster":roster}
	result.token = Artifact.digest(result)
	return result
