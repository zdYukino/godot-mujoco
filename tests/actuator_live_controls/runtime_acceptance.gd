extends SceneTree
const Fixtures = preload("res://fixtures.gd")
const Protocol = preload("res://addons/godot_mujoco/model/actuator_live_protocol.gd")
const Bridge = preload("res://addons/godot_mujoco/model/author_live_bridge.gd")
const Layout = preload("res://addons/godot_mujoco/model/world_layout.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var checks := 0
var failures: Array[String] = []
var evidence := []
var sequence := 0
var world: Node
var first: Node
var second: Node

func _initialize() -> void: call_deferred("run")

func check(condition: bool, label: String) -> bool:
	checks += 1
	if not condition:
		failures.append(label)
		printerr("FAIL ", label)
	return condition

func wait_for(condition: Callable, seconds := 40.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < deadline:
		if condition.call(): return true
		await process_frame
	return false

func ready() -> bool:
	return await wait_for(func(): return is_instance_valid(world) and world.author_started and world.command_request == 0 and world.info().get("compile_status") == "ready" and not world.info().get("design_pending", true) and not world.views_pending)

func packet(model: Node, label := "motor_h", operation := "read", value := 0.0, binding := {}) -> Dictionary:
	var current: Dictionary = model.committed_actuator_binding() if binding.is_empty() else binding
	var target: Dictionary = current.get("identity", {}).duplicate(true)
	target.merge({"world":world.author_live_id,"instance":model.live_id,"key":"runtime-test/" + str(model.name)})
	var entry := Fixtures.by_name(current, label)
	sequence += 1
	var result := {"schema":1,"request":sequence,"op":operation,"target":target,"actuator_id":str(entry.get("id", ""))}
	if operation == "write": result.value = value
	return result

func access(model: Node, label := "motor_h", operation := "read", value := 0.0) -> Dictionary:
	return model.live_actuator_request(packet(model, label, operation, value))

func scalar(model: Node, label := "motor_h") -> float:
	var result := access(model, label)
	check(result.get("success", false) and result.get("value_valid", false), "confirmed scalar read " + str(model.name) + "/" + label)
	return float(result.get("value", NAN))

func unchanged_rejection(request: Dictionary, model: Node, label: String, direct_native := false) -> void:
	var before: Dictionary = first.state()
	var other: Dictionary = second.state()
	var result: Dictionary = PhysicsServer3D.call("scene_actuator_access", model.space, model.model_rid, request) if direct_native else model.live_actuator_request(request)
	check(not result.get("success", true) and not str(result.get("error", "")).is_empty(), label + " has explicit negative acknowledgement")
	check(first.state() == before and second.state() == other, label + " preserves both actual native instance states")
	var requested_target: Dictionary = request.target if request.get("target") is Dictionary else {}
	var routed_shape: bool = Protocol.normalize_identity(requested_target).get("error", "").is_empty() and typeof(request.get("request")) == TYPE_INT and request.get("op") is String and request.get("actuator_id") is String
	if routed_shape:
		check(result.get("request") == request.get("request") and result.get("actuator_id") == request.get("actuator_id") and result.get("target") == requested_target, label + " echoes the requested identity separately from actual")
	else:
		check(typeof(result.get("request")) == TYPE_INT and result.get("op") is String and result.get("actuator_id") is String and result.get("target") is Dictionary, label + " malformed input retains a typed negative envelope")
	evidence.append({"case":label,"request":request.duplicate(true),"result":result.duplicate(true)})

func command(operation: String, count := 1) -> Dictionary:
	var accepted: bool = world.request_command(operation, count)
	check(accepted, "queue simulation " + operation)
	if not accepted: return {}
	check(await wait_for(func(): return world.command_request == 0), "bounded simulation completion " + operation)
	var result: Dictionary = world.last_command_result.duplicate(true)
	check(result.get("success", false), "native terminal simulation success " + operation + ":" + str(result.get("error", "")))
	return result

func viewer_command(action: String, arguments := {}) -> Dictionary:
	var frame: Dictionary = PhysicsServer3D.call("scene_viewer_frame", world.space, -1, {})
	sequence += 1
	var payload: Dictionary = arguments.duplicate(true)
	payload.action = action
	var request: int = PhysicsServer3D.call("scene_viewer_request", world.space, int(frame.get("revision", -1)), int(frame.get("frame_id", -1)), sequence, payload)
	check(request > 0, "queue viewer state operation " + action)
	if request <= 0: return {}
	var output := {}
	var done := await wait_for(func():
		var result: Dictionary = PhysicsServer3D.call("scene_viewer_result", request)
		if result.is_empty(): return false
		output.merge(result)
		return true)
	check(done, "bounded viewer state completion " + action)
	return output

func generation_change(operation: String, label: String) -> void:
	var before: Dictionary = first.committed_actuator_binding()
	var stale := packet(first, "motor_h", "write", -.23, before)
	var result := await command(operation)
	if not result.get("success", false): return
	var after: Dictionary = first.committed_actuator_binding()
	check(after.identity.property_revision == before.identity.property_revision and after.identity.world_revision == before.identity.world_revision and after.identity.mapping_generation == before.identity.mapping_generation, label + " preserves native model/map revisions")
	check(after.identity.state_generation > before.identity.state_generation, label + " advances a distinct state lifetime at the same revision")
	unchanged_rejection(stale, first, label + " delayed write")
	evidence.append({"case":label,"before":before.identity,"after":after.identity,"command":result})

func run() -> void:
	if not check(PhysicsServer3D.has_method("scene_actuator_binding") and PhysicsServer3D.has_method("scene_actuator_access"), "actual runtime uses the new MuJoCo checked boundary"):
		finish()
		return
	root.size = Vector2i(1024, 768)
	world = load("res://GuiAuthor.tscn").instantiate()
	root.add_child(world)
	if not check(await ready(), "two-instance real composed world reaches committed readiness"):
		await cleanup()
		return
	first = world.get_node("First")
	second = world.get_node("Second")
	var source_before: Dictionary = first.design.author_snapshot()
	var other_source_before: Dictionary = second.design.author_snapshot()
	var initial_world: Dictionary = world.info()
	var a: Dictionary = first.committed_actuator_binding()
	var b: Dictionary = second.committed_actuator_binding()
	check(a.ready and b.ready and a.actuators.size() == 7 and b.actuators.size() == 7, "complete committed rosters preserve supported and retained source records")
	check(not first.live_id.is_empty() and not second.live_id.is_empty() and first.live_id != second.live_id, "every successful registration has a distinct nonempty live lifetime")
	check(a.identity.instance_id == first.design_instance_id and b.identity.instance_id == second.design_instance_id and a.identity.source_token != b.identity.source_token, "committed identity binds its saved instance rather than a local actuator name")
	for label in Fixtures.INITIAL:
		var entry := Fixtures.by_name(a, label)
		check(entry.get("supported", false) and entry.get("ctrlnum") == 1 and entry.get("outnum") == 1 and entry.get("ctrladr", -1) >= 0 and entry.get("outadr", -1) >= 0, "source scope and explicit native scalar addresses " + label)
		check(absf(scalar(first, label) - Fixtures.INITIAL[label]) <= 1e-12 and absf(scalar(second, label) - Fixtures.INITIAL[label]) <= 1e-12, "authored initial control applied to both actual instances " + label)
		var desired := -.21 if label.ends_with("_s") else .31
		var write := packet(first, label, "write", desired)
		var result: Dictionary = first.live_actuator_request(write)
		check(result.get("success", false) and result.get("value_valid", false) and absf(float(result.get("value", NAN)) - desired) <= 1e-12, "all three families on hinge/slide acknowledge actual write " + label)
		check(result.get("target") == write.target and result.get("actual") == a.identity and result.get("request") == write.request, "write echoes requested certificate and actual native identity " + label)
		check(absf(scalar(second, label) - Fixtures.INITIAL[label]) <= 1e-12, "same-name second instance remains independent " + label)
	check(first.design.author_snapshot() == source_before and second.design.author_snapshot() == other_source_before, "runtime reads/writes never change either saved design")
	check(first.edit_request == 0 and second.edit_request == 0 and world.info().revision == initial_world.revision, "plain controls neither latch preset pending nor rebuild the native model")
	var original_name: String = Fixtures.by_name(a, "motor_h").name
	var source_id: String = Fixtures.by_name(a, "motor_h").id
	a.actuators[source_id].name = "caller-corrupted"
	a.identity.source_token = "caller-corrupted"
	check(Fixtures.by_name(first.committed_actuator_binding(), "motor_h").name == original_name and first.committed_actuator_binding().identity.source_token != "caller-corrupted", "public binding DTO cannot corrupt committed native map or certificate")
	for field in ["property_revision", "world_revision", "mapping_generation", "state_generation", "object_id", "space_id", "instance_id", "document_id", "group_id", "source_token"]:
		var stale := packet(first, "motor_h", "write", -.23)
		stale.target[field] = stale.target[field] + 1 if typeof(stale.target[field]) == TYPE_INT else str(stale.target[field]) + "-stale"
		unchanged_rejection(stale, first, "atomic stale " + field, true)
	for field in ["world", "instance"]:
		var stale := packet(first, "motor_h", "write", -.23)
		stale.target[field] = "wrong-runtime-lifetime"
		unchanged_rejection(stale, first, "receiver route " + field)
	var cross := packet(first, "motor_h", "write", -.23)
	unchanged_rejection(cross, second, "first-instance request delivered to same-name second native object", true)
	for label in ["unknown", "retained"]:
		var invalid := packet(first, label, "write", -.23)
		if label == "unknown": invalid.actuator_id = "missing-source-id"
		unchanged_rejection(invalid, first, "native admission " + label, true)
	for invalid_value in [NAN, INF, -INF, -.999e6, .999e6, null, true, ".2", [], {}]:
		var invalid := packet(first, "motor_h", "write", .2)
		invalid.value = invalid_value
		unchanged_rejection(invalid, first, "native finite/type/range " + str(typeof(invalid_value)) + ":" + str(invalid_value), true)
	for pair in [["schema",0],["schema",true],["request",0],["request",false],["op","unchecked_control"],["op",42],["actuator_id",42],["target",null]]:
		var invalid := packet(first, "motor_h", "write", .2)
		invalid[pair[0]] = pair[1]
		unchanged_rejection(invalid, first, "native malformed envelope " + str(pair), true)
	var route := packet(first, "motor_h", "write", .22)
	var saved_first_live: String = first.live_id
	var saved_second_live: String = second.live_id
	second.live_id = first.live_id
	check(Bridge.live_models(world).is_empty(), "duplicate runtime IDs cannot enter the selected-target inventory")
	var before_ambiguous: Dictionary = first.state()
	var ambiguous: Dictionary = Bridge.actuator_access(world, route)
	check(not ambiguous.get("success", true) and not ambiguous.error.is_empty() and first.state() == before_ambiguous, "duplicate-ID receiver rejects without choosing a first matching model")
	second.live_id = saved_second_live
	first.live_id = ""
	check(Bridge.live_models(world).size() == 1 and Bridge.live_models(world)[0] == second, "empty runtime ID is excluded without hiding an unrelated valid target")
	ambiguous = Bridge.actuator_access(world, route)
	check(not ambiguous.get("success", true) and first.state() == before_ambiguous, "empty-ID receiver cannot consume an old valid control route")
	first.live_id = saved_first_live
	var foreign_view := SubViewport.new()
	foreign_view.name = "IndependentForeignWorld"
	foreign_view.own_world_3d = true
	foreign_view.size = Vector2i(128, 128)
	world.add_child(foreign_view)
	var foreign: Node = load("res://GuiAuthor.tscn").instantiate()
	foreign_view.add_child(foreign)
	check(await wait_for(func(): return foreign.author_started and foreign.info().get("compile_status") == "ready" and foreign.command_request == 0), "nested foreign SubViewport really owns an independent committed world")
	check(Bridge.live_models(world).size() == 2 and Bridge.live_models(world).all(func(node): return node.find_world() == world), "recursive target inventory excludes every model owned by a foreign nested World")
	var foreign_request := packet(foreign.get_node("First"), "motor_h", "write", .2)
	foreign_request.target.world = world.author_live_id
	ambiguous = Bridge.actuator_access(world, foreign_request)
	check(not ambiguous.get("success", true) and first.state() == before_ambiguous, "foreign nested model route cannot mutate the addressed parent world")
	foreign_view.queue_free()
	for unused in 5: await process_frame
	check(await ready(), "parent remains ready after independent nested-world teardown")

	# Bypass the script DTO intentionally to verify native admission remains
	# strict and atomic before an invalid certificate can dirty staged state.
	var definition: Dictionary = first.author_definition()
	for pair in [["schema",false],["token",[]],["xml_sha256",1],["instance_id",{}],["document_id",false],["group_id",[]],["roster",{}]]:
		var invalid: Dictionary = definition.duplicate(true)
		invalid.actuator_source[pair[0]] = pair[1]
		var stable_binding: Dictionary = first.committed_actuator_binding()
		var stable_state: Dictionary = first.state()
		var rejected_rid: RID = PhysicsServer3D.call("scene_stage_author_model", world.space, first.model_rid, invalid)
		check(not rejected_rid.is_valid() and not str(world.info().get("last_error", "")).is_empty(), "native certificate header refuses wrong type " + str(pair))
		check(first.committed_actuator_binding() == stable_binding and first.state() == stable_state, "invalid certificate leaves committed source/controls/generations intact " + str(pair))
	for key in ["id", "name", "family", "target_id", "target_name"]:
		var invalid: Dictionary = definition.duplicate(true)
		invalid.actuator_source.roster[0][key] = []
		var stable_binding: Dictionary = first.committed_actuator_binding()
		var stable_state: Dictionary = first.state()
		var rejected_rid: RID = PhysicsServer3D.call("scene_stage_author_model", world.space, first.model_rid, invalid)
		check(not rejected_rid.is_valid(), "native certificate roster refuses wrong type " + key)
		check(first.committed_actuator_binding() == stable_binding and first.state() == stable_state, "invalid roster admission preserves previous native publication " + key)

	var before_pause: Dictionary = first.committed_actuator_binding()
	await command("pause")
	check(first.committed_actuator_binding().identity == before_pause.identity, "ordinary pause keeps temporary-control binding")
	var control_before := scalar(first)
	await command("step", 5)
	check(first.committed_actuator_binding().identity == before_pause.identity and absf(scalar(first) - control_before) <= 1e-12, "exact stepping preserves current state lifetime and temporary control")
	await command("capture")
	check(first.committed_actuator_binding().identity == before_pause.identity, "capturing a checkpoint is not a state restore")
	check(access(first, "motor_h", "write", -.27).get("success", false), "change control after runtime checkpoint")
	await generation_change("reset", "runtime checkpoint reset")
	check(absf(scalar(first) - control_before) <= 1e-12, "checkpoint reset restores temporary captured control")
	check(access(first, "motor_h", "write", .43).get("success", false), "write before saved initial reset")
	await generation_change("reset_initial", "saved initial reset")
	check(absf(scalar(first) - Fixtures.INITIAL.motor_h) <= 1e-12, "reset_initial restores saved initial rather than temporary checkpoint value")
	check(access(first, "motor_h", "write", -.33).get("success", false), "write before in-place snapshot restore")
	await generation_change("restore_snapshot", "in-place snapshot restore")
	check(absf(scalar(first) - control_before) <= 1e-12, "snapshot restore returns its captured control")
	await command("step", 2)
	var before_history: Dictionary = first.committed_actuator_binding()
	var delayed := packet(first, "motor_h", "write", -.24, before_history)
	var history := await viewer_command("history_back")
	check(history.get("success", false), "actual native history restoration succeeds")
	check(first.committed_actuator_binding().identity.state_generation > before_history.identity.state_generation and first.committed_actuator_binding().identity.mapping_generation == before_history.identity.mapping_generation, "in-place history restore advances only state generation")
	unchanged_rejection(delayed, first, "history restored delayed control")
	var before_key: Dictionary = first.committed_actuator_binding()
	var key := await viewer_command("key_load", {"id":0})
	check(not key.get("success", true) and first.committed_actuator_binding().identity == before_key.identity, "unavailable composed keyframe rejects without inventing a discontinuity")

	# Adding a new native import is also a model/address publication for unchanged
	# neighbors; their per-import property revision need not change.
	var layout: Dictionary = Layout.capture(world)
	var original_layout: Dictionary = layout.duplicate(true)
	var addition: Dictionary = layout.models[0].duplicate(true)
	addition.instance_id = "test-staged-third-instance"
	addition.name = "Third"
	addition.pose.origin.x += 6.0
	layout.models.append(addition)
	var before_add: Dictionary = first.committed_actuator_binding()
	var old_request := packet(first, "motor_h", "write", -.23, before_add)
	Bridge.receive("hello", [{"id":world.author_live_id}])
	check(world.editor_connected, "runtime component harness opens the existing author handshake before layout staging")
	world.stage_editor_layout(layout)
	var staged: Node = world.get_node_or_null("Third")
	check(staged != null and not staged.live_id.is_empty(), "stage_editor_layout registration assigns a nonempty unique runtime live ID")
	unchanged_rejection(old_request, first, "pending composition blocks receiver/native race")
	check(await ready(), "staged third instance reaches real native commit")
	var after_add: Dictionary = first.committed_actuator_binding()
	check(after_add.identity.property_revision == before_add.identity.property_revision and after_add.identity.mapping_generation > before_add.identity.mapping_generation, "unmodified import retires addresses even at unchanged property revision")
	unchanged_rejection(old_request, first, "old mapping after neighboring import commit")
	check(staged.committed_actuator_binding().ready and staged.live_id != first.live_id and staged.live_id != second.live_id, "new staged target has a committed independent lifetime")
	world.stage_editor_layout(original_layout)
	check(await ready(), "remove temporary import through normal staged composition")
	first = world.get_node("First")
	second = world.get_node("Second")
	var before_rename: Dictionary = first.committed_actuator_binding()
	old_request = packet(first, "motor_h", "write", -.23, before_rename)
	layout = Layout.capture(world)
	var item: Dictionary = layout.models[0]
	var renamed: Dictionary = Xml.find(item.author.tree, source_id)
	renamed.attrs.name = "motor_h_renamed"
	world.stage_editor_layout(layout)
	var pending_binding: Dictionary = first.committed_actuator_binding()
	check(not pending_binding.ready and pending_binding.identity.source_token == before_rename.identity.source_token and Fixtures.by_name(pending_binding, "motor_h").get("id") == source_id, "pending same-revision rename cannot relabel committed source roster/token")
	unchanged_rejection(old_request, first, "pending source rename")
	check(await ready(), "same-revision renamed source commits normally")
	var renamed_binding: Dictionary = first.committed_actuator_binding()
	check(renamed_binding.identity.source_token != before_rename.identity.source_token and renamed_binding.actuators[source_id].name == "motor_h_renamed", "native commit promotes exact new source token/name for stable source ID")
	unchanged_rejection(old_request, first, "old source token after rename")
	var renamed_write: Dictionary = first.live_actuator_request(packet(first, "motor_h_renamed", "write", -.19))
	check(renamed_write.get("success", false) and absf(scalar(first, "motor_h_renamed") + .19) <= 1e-12, "stable source identity resolves only its newly committed native name")
	check(absf(scalar(second) - control_before) <= 1e-12 or absf(scalar(second) - Fixtures.INITIAL.motor_h) <= 1e-12, "same local old name in second instance remains isolated after source rename")

	var retired_request := packet(first, "motor_h_renamed", "write", .21)
	var old_live: String = first.live_id
	var old_rid: RID = first.model_rid
	first.unload_model()
	check(first.load_model(), "same Node can reload a new native model lifetime")
	check(await ready(), "reloaded model reaches native readiness")
	check(first.live_id != old_live and first.model_rid != old_rid, "reload retires runtime live ID and native object together")
	unchanged_rejection(retired_request, first, "retired live-instance control after reload")
	check(first.design.author_snapshot() == layout.models[0].author and second.design.author_snapshot() == other_source_before, "all temporary controls preserve source while explicit staged rename remains the sole author change")
	var queued_request := packet(first, "motor_h_renamed", "write", .22)
	var queued_rid: RID = first.model_rid
	var before_queued: Dictionary = PhysicsServer3D.call("scene_state", world.space, queued_rid)
	var second_before_queued: Dictionary = second.state()
	first.queue_free()
	# The Node still exists and _exit_tree has not run; native pending_free may
	# not yet know this RID. Owner queue state must fence the atomic boundary.
	var queued_result: Dictionary = PhysicsServer3D.call("scene_actuator_access", world.space, queued_rid, queued_request)
	check(not queued_result.get("success", true) and not str(queued_result.get("error", "")).is_empty(), "direct native access rejects a queued owner before deferred teardown")
	check(PhysicsServer3D.call("scene_state", world.space, queued_rid) == before_queued and second.state() == second_before_queued, "queued-owner rejection changes neither its still-live ctrl nor the neighboring instance")
	evidence.append({"case":"queued owner before exit_tree","request":queued_request,"result":queued_result})
	await cleanup()

func cleanup() -> void:
	if is_instance_valid(world):
		world.queue_free()
		for unused in 6: await process_frame
	finish()

func finish() -> void:
	var report := {"checks":checks,"failed":failures.size(),"failures":failures,"evidence":evidence,"scope_notes":["Composed runtime has no keyframes; key-load rejection is actual, successful key-load generation hook requires source review.","Native Hinge numerical rollback emits an intentional engine error; no error was suppressed or manufactured in strict-clean acceptance."]}
	FileAccess.open("res://runtime-results.json", FileAccess.WRITE).store_string(JSON.stringify(report_value(report), "  ", false, true))
	print("ACTUATOR_LIVE_RUNTIME_RESULT ", JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures}))
	quit(0 if failures.is_empty() else 1)

func report_value(value: Variant) -> Variant:
	if typeof(value) == TYPE_FLOAT and not is_finite(value): return {"type":"float","nonfinite":str(value)}
	if value is Dictionary:
		var result := {}
		for key in value: result[key] = report_value(value[key])
		return result
	if value is Array:
		var result := []
		for entry in value: result.append(report_value(entry))
		return result
	return value
