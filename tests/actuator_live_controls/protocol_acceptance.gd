extends SceneTree
const Protocol = preload("res://addons/godot_mujoco/model/actuator_live_protocol.gd")
const Fixtures = preload("res://fixtures.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var checks := 0
var failures: Array[String] = []

func _initialize() -> void: call_deferred("run")

func check(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures.append(label)
		printerr("FAIL ", label)

func identity() -> Dictionary:
	return {"instance_id":"saved-instance-a","document_id":"source-document","group_id":"","source_token":"qualified-source-token","property_revision":0,"world_revision":2,"mapping_generation":3,"state_generation":5,"object_id":17,"space_id":19,"world":"runtime-world-a","instance":"runtime-instance-a","key":"session:world/instance"}

func request() -> Dictionary:
	return {"schema":1,"request":7,"op":"write","target":identity(),"actuator_id":"xml-actuator-23","value":.25}

func rejected(value: Variant, label: String) -> void:
	var result: Dictionary = Protocol.normalize_request(value)
	check(not result.get("error", "").is_empty() and not result.has("value"), label)

func result_rejected(value: Variant, label: String) -> void:
	var result: Dictionary = Protocol.normalize_result(value)
	check(not result.get("error", "").is_empty() and not result.has("value"), label)

func values_only(value: Variant) -> bool:
	if value is Dictionary:
		for key in value:
			if typeof(key) not in [TYPE_STRING, TYPE_STRING_NAME] or not values_only(value[key]): return false
		return true
	if value is Array:
		return value.all(values_only)
	return typeof(value) in [TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING]

func run() -> void:
	var value := request()
	value.extra = {"unowned":"request metadata"}
	value.target.extra = ["caller field"]
	var accepted: Dictionary = Protocol.normalize_request(value)
	check(accepted.error.is_empty() and accepted.value.value == .25, "finite completed control normalizes without changing its value")
	check(not accepted.value.has("extra") and not accepted.value.target.has("extra"), "transport normalization removes unowned request and target metadata")
	value.target.source_token = "caller-mutated"
	check(accepted.value.target.source_token == "qualified-source-token", "normalized request owns its target independently")
	value = request()
	value.op = "read"
	value.value = NAN
	accepted = Protocol.normalize_request(value)
	check(accepted.error.is_empty() and not accepted.value.has("value"), "read cannot become an accidental control write")
	for invalid in [null, false, 2, "packet", [], [request()]]:
		rejected(invalid, "reject non-object request " + str(typeof(invalid)))
	for pair in [["schema",0],["schema",1.0],["schema",true],["request",0],["request",1.5],["request",true],["op","control"],["op",null],["actuator_id",""],["actuator_id",false],["target",[]],["target",null]]:
		value = request()
		value[pair[0]] = pair[1]
		rejected(value, "reject invalid envelope " + str(pair))
	for key in ["property_revision", "world_revision", "mapping_generation", "state_generation", "object_id", "space_id"]:
		for invalid in [null, "1", 1.0, true, -1]:
			value = request()
			value.target[key] = invalid
			rejected(value, "reject non-integer or negative target " + key + ":" + str(invalid))
	for key in ["mapping_generation", "state_generation", "object_id", "space_id"]:
		value = request()
		value.target[key] = 0
		rejected(value, "zero cannot identify a live generation/address: " + key)
	for key in ["instance_id", "document_id", "source_token", "world", "instance", "key"]:
		for invalid in ["", 1, null]:
			value = request()
			value.target[key] = invalid
			rejected(value, "reject missing live source/route identity " + key + ":" + str(invalid))
	for invalid in [NAN, INF, -INF, null, false, "0.2", [], {}]:
		value = request()
		value.value = invalid
		rejected(value, "write refuses a nonfinite or nonnumeric value " + str(typeof(invalid)) + ":" + str(invalid))
	value = request()
	value.value = 1
	accepted = Protocol.normalize_request(value)
	check(accepted.error.is_empty() and typeof(accepted.value.value) == TYPE_FLOAT, "integer scalar values have one numeric transport form")
	var native_identity := identity()
	for key in ["world", "instance", "key"]: native_identity.erase(key)
	var reply := request()
	reply.merge({"success":true,"error":"","actual":native_identity,"value_valid":true,"value":.25})
	var normalized: Dictionary = Protocol.normalize_result(reply)
	check(normalized.error.is_empty() and normalized.value.value == .25, "acknowledgement preserves the actual confirmed native value")
	reply.actual.source_token = "mutated-after-result"
	reply.target.instance = "mutated-after-result"
	check(normalized.value.actual.source_token == "qualified-source-token" and normalized.value.target.instance == "runtime-instance-a", "result owns requested and actual identities independently")
	var base: Dictionary = normalized.value.duplicate(true)
	for pair in [["schema",2],["request",0],["op","control"],["success",1],["value_valid",1],["error",null],["actual",[]],["value",NAN],["value",INF],["value",".25"],["value_valid",false],["error","failed"]]:
		var invalid: Dictionary = base.duplicate(true)
		invalid[pair[0]] = pair[1]
		result_rejected(invalid, "reject malformed or unconfirmed success " + str(pair))
	for invalid_actual in [{}, {"source_token":"incomplete"}]:
		var invalid: Dictionary = base.duplicate(true)
		invalid.actual = invalid_actual
		result_rejected(invalid, "confirmed success requires complete actual native identity")
	var rejected_reply: Dictionary = Protocol.rejected(request(), "Target stopped")
	normalized = Protocol.normalize_result(rejected_reply)
	check(normalized.error.is_empty() and not normalized.value.success and not normalized.value.value_valid and normalized.value.actual.is_empty(), "unavailable target has an explicit failure without a fabricated current value")
	rejected_reply.error = ""
	result_rejected(rejected_reply, "failure requires a visible nonempty refusal reason")
	value = request()
	var actual := native_identity.duplicate(true)
	var failure: Dictionary = Protocol.rejected(value, "Stale source", actual)
	value.target.source_token = "changed"
	actual.source_token = "changed"
	check(failure.target.source_token == "qualified-source-token" and failure.actual.source_token != "changed", "rejection snapshot keeps requested and actual certificates distinct")
	var foreign := Resource.new()
	for key in ["request", "op", "actuator_id", "target"]:
		var malformed := request()
		malformed[key] = foreign
		var safe: Dictionary = Protocol.rejected(malformed, "Malformed request")
		check(values_only(safe) and not safe.success and not safe.value_valid, "rejection projects Object-valued malformed required field " + key)
	for key in ["world", "instance", "key", "source_token", "state_generation"]:
		var malformed := request()
		malformed.target[key] = foreign
		var safe: Dictionary = Protocol.rejected(malformed, "Malformed target")
		check(values_only(safe) and safe.target.is_empty(), "rejection cannot retain Object-valued target " + key)
	var extra := request()
	extra.extra_object = foreign
	extra.target.extra_object = foreign
	var actual_extra := native_identity.duplicate(true)
	actual_extra.extra_object = foreign
	var safe: Dictionary = Protocol.rejected(extra, "Explicit refusal", actual_extra)
	check(values_only(safe) and not safe.target.has("extra_object") and not safe.actual.has("extra_object"), "negative transport drops unknown Object fields from requested and actual identity")
	extra.target.source_token = "changed-after-refusal"
	actual_extra.source_token = "changed-after-refusal"
	check(safe.target.source_token == "qualified-source-token" and safe.actual.source_token != "changed-after-refusal", "projected refusal owns its value-only identities after caller mutation")
	var malformed_reply := base.duplicate(true)
	malformed_reply.extra_object = foreign
	malformed_reply.target.extra_object = foreign
	normalized = Protocol.normalize_result(malformed_reply)
	check(normalized.error.is_empty() and values_only(normalized.value) and not normalized.value.has("extra_object"), "successful result normalization drops unknown Object extras without retaining references")

	var source: Resource = Fixtures.design()
	var before: Dictionary = source.author_snapshot()
	var context := {"world":"fixture", "dependency":{"path":"source.xml","sha256":"abc"}}
	var xml: String = source.worker_xml()
	var metadata: Dictionary = Protocol.source_metadata(source, context, "saved-instance-a", xml)
	check(metadata.token == Protocol.source_metadata(source, context, "saved-instance-a", xml).token, "identical staged XML/source/context has stable source token")
	check(metadata.roster.size() == 7 and metadata.roster.all(func(entry): return not entry.id.is_empty() and not entry.target_id.is_empty()), "source certificate retains all source IDs and target IDs including unsupported records")
	check(metadata.token != Protocol.source_metadata(source, context, "saved-instance-b", xml).token, "two saved instance identities cannot share a source certificate")
	check(metadata.token != Protocol.source_metadata(source, context, "saved-instance-a", xml + "\n").token, "source certificate covers the exact actual staged XML bytes")
	context.dependency.sha256 = "new-bytes"
	check(metadata.token != Protocol.source_metadata(source, context, "saved-instance-a", xml).token, "same source revision with changed dependency context changes its certificate")
	context.dependency.sha256 = "abc"
	var actuator := Fixtures.actuator(source, "motor_h")
	source.initial_controls[actuator.id] = .3
	check(source.revision == before.revision and metadata.token != Protocol.source_metadata(source, context, "saved-instance-a", xml).token, "same revision cannot hide changed saved initial controls")
	source.restore_author(before)
	var record: Dictionary = Xml.find(source.tree, actuator.id)
	record.attrs.name = "renamed-without-touch"
	check(source.revision == before.revision and metadata.token != Protocol.source_metadata(source, context, "saved-instance-a", xml).token, "same-revision raw source alias cannot retain an old certificate")
	source.restore_author(before)
	check(source.author_snapshot() == before, "protocol/source metadata reads leave the saved design unchanged")
	print("ACTUATOR_LIVE_PROTOCOL_RESULT ", JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures}))
	quit(0 if failures.is_empty() else 1)
