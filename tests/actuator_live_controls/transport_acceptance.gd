extends "res://runtime_acceptance.gd"
## Focused final transport derivative; it does not repeat the native lifecycle
## matrix whose source/native/UI bytes are independently pinned to v2.
var transport_evidence := []

func values_only(value: Variant) -> bool:
	if value is Dictionary:
		for key in value:
			if typeof(key) not in [TYPE_STRING, TYPE_STRING_NAME] or not values_only(value[key]): return false
		return true
	if value is Array: return value.all(values_only)
	return typeof(value) in [TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING]

func refused(envelope: Variant, label: String) -> Dictionary:
	var a: Dictionary = first.state()
	var b: Dictionary = second.state()
	var response: Dictionary = Bridge.actuator_reply(envelope)
	check(values_only(response) and response.get("id") is String, label + " has a values-only exact String outer World identity")
	check(not response.result.get("success", true) and not response.result.get("error", "").is_empty() and not response.result.get("value_valid", true), label + " returns one explicit refusal without a fabricated current value")
	check(first.state() == a and second.state() == b, label + " preserves both actual instance states")
	transport_evidence.append({"case":label,"reply":response.duplicate(true)})
	return response

func run() -> void:
	world = load("res://GuiAuthor.tscn").instantiate()
	root.add_child(world)
	if not check(await ready(), "focused transport fixture reaches actual committed native readiness"):
		await cleanup()
		return
	first = world.get_node("First")
	second = world.get_node("Second")
	var foreign := Resource.new()
	var request := packet(first, "motor_h", "write", .22)
	var envelope := {"id":world.author_live_id,"access":request}
	var current: Dictionary = Bridge.actuator_reply(envelope)
	check(current.result.get("success", false) and current.result.value == .22 and values_only(current), "production reply resolver executes a current-world checked control")
	check(absf(scalar(second) - Fixtures.INITIAL.motor_h) <= 1e-12, "reply resolver preserves independent same-name neighbor")
	var missing := envelope.duplicate(true)
	missing.id = "removed-runtime-world"
	var missing_response := refused(missing, "removed World")
	check(missing_response.result.request == request.request and missing_response.result.target == request.target and missing_response.id == "removed-runtime-world", "removed-World refusal retains the precise outstanding requested route")
	for invalid in [null, 42, true, foreign, [], {}, ""]:
		var malformed := envelope.duplicate(true)
		malformed.id = invalid
		var response := refused(malformed, "malformed outer World type " + str(typeof(invalid)))
		check(response.id == "", "malformed outer identity cannot be echoed into debugger IPC")
	for invalid in [null, 42, foreign, [], "packet"]:
		refused(invalid, "malformed complete transport " + str(typeof(invalid)))
	var missing_payload := {"id":world.author_live_id,"access":foreign}
	refused(missing_payload, "Object request payload")
	for key in ["request", "op", "actuator_id", "target"]:
		var malformed := envelope.duplicate(true)
		malformed.access[key] = foreign
		refused(malformed, "Object required request field " + key)
	for key in ["world", "instance", "key", "source_token", "state_generation"]:
		var malformed := envelope.duplicate(true)
		malformed.access.target[key] = foreign
		refused(malformed, "Object required target field " + key)
	var extra := envelope.duplicate(true)
	extra.extra_object = foreign
	extra.access.extra_object = foreign
	extra.access.target.extra_object = foreign
	var safe: Dictionary = Bridge.actuator_reply(extra)
	check(safe.result.get("success", false) and values_only(safe) and not safe.result.target.has("extra_object"), "unknown Object extras are projected away on the normal production receiver route")
	var original_token: String = safe.result.target.source_token
	extra.access.target.source_token = "mutated-after-reply"
	check(safe.result.target.source_token == original_token and safe.result.actual.source_token == original_token, "response snapshot owns both native/requested identities independently")
	var native_request := packet(first, "motor_h", "write", 1000000.0)
	native_request.extra_object = foreign
	native_request.target.extra_object = foreign
	var before_native: Dictionary = first.state()
	var native: Dictionary = PhysicsServer3D.call("scene_actuator_access", first.space, first.model_rid, native_request)
	check(not native.get("success", true) and values_only(native) and not native.target.has("extra_object") and first.state() == before_native, "direct native out-of-range echo also drops unknown Object fields atomically")
	for key in ["source_token", "state_generation"]:
		native_request = packet(first, "motor_h", "write", .21)
		native_request.target[key] = foreign
		native = PhysicsServer3D.call("scene_actuator_access", first.space, first.model_rid, native_request)
		check(not native.get("success", true) and values_only(native) and first.state() == before_native, "native direct malformed Object identity returns only typed values " + key)
	var registered: Variant = Bridge.worlds[world.author_live_id]
	Bridge.worlds.erase(world.author_live_id)
	refused(envelope, "detached actual World")
	Bridge.worlds[world.author_live_id] = registered
	check(Bridge.actuator_reply(envelope).result.get("success", false), "current registered World can be reacquired after rejected detached route")
	evidence.append({"transport_cases":transport_evidence})
	await cleanup()

func finish() -> void:
	FileAccess.open("res://transport-results.json", FileAccess.WRITE).store_string(JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures,"evidence":evidence}, "  "))
	print("ACTUATOR_LIVE_TRANSPORT_RESULT ", JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures}))
	quit(0 if failures.is_empty() else 1)
