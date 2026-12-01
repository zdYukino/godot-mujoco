extends RefCounted
const Trace = preload("author_trace.gd")
const Author = preload("author_resource.gd")
const Xml = preload("author_xml.gd")
const ActuatorLive = preload("actuator_live_protocol.gd")
static var worlds := {}
static var next_request := 0
static var receive_depth := 0

static func attach(world: Node) -> void:
	world.author_live_id = str(world.get_path()) + "#" + str(world.get_instance_id()) + "#" + Crypto.new().generate_random_bytes(8).hex_encode()
	worlds[world.author_live_id] = weakref(world)
	if EngineDebugger.is_active():
		if not EngineDebugger.has_capture("mujoco_author"): EngineDebugger.register_message_capture("mujoco_author", receive)
		publish(world)

static func detach(world: Node) -> void:
	worlds.erase(world.author_live_id)
	if EngineDebugger.is_active():
		EngineDebugger.send_message("mujoco_author:removed", [world.author_live_id])
		if worlds.is_empty() and EngineDebugger.has_capture("mujoco_author"): EngineDebugger.unregister_message_capture("mujoco_author")

static func publish(world: Node) -> void:
	if not EngineDebugger.is_active(): return
	var source: Node = world
	while source.owner: source = source.owner
	var path := str(source.get_path_to(world))
	var source_scene: String=world.get_meta("mj_saved_scene",source.scene_file_path)
	path=world.get_meta("mj_saved_world_path",path)
	EngineDebugger.send_message("mujoco_author:world", [{"id":world.author_live_id, "scene":source_scene, "path":path, "status":world.info().get("compile_status", ""), "revision":world.info().get("design_revision", 0), "source_signature":preload("world_layout.gd").signature(world.source_layout)}])

static func publish_instances(world: Node) -> void:
	if not world or not EngineDebugger.is_active(): return
	var instances := []
	for node in live_models(world):
		var outcome: Dictionary = node.last_preset_result.duplicate(true)
		outcome.erase("state")
		var binding: Dictionary = node.committed_actuator_binding()
		var revision: int = int(binding.get("identity", {}).get("property_revision", -1))
		if revision < 0: revision = int(node.state().get("property_revision", 0))
		instances.append({"id":node.live_id, "instance_id":node.design_instance_id, "label":str(node.get_path()), "revision":revision, "pending":node.edit_request!=0, "error":node.last_error, "preset":outcome, "actuator_binding":binding})
	EngineDebugger.send_message("mujoco_author:instances", [{"id":world.author_live_id, "instances":instances}])

static func live_models(world: Node) -> Array[Node]:
	var candidates: Array[Node] = []
	var counts := {}
	for node in preload("world_layout.gd").nodes(world):
		if not node is MjModelInstance or node.find_world() != world or not node.model_rid.is_valid() or node.live_id.is_empty() or node.is_queued_for_deletion(): continue
		candidates.append(node)
		counts[node.live_id] = int(counts.get(node.live_id, 0)) + 1
	var result: Array[Node] = []
	for node in candidates:
		if counts[node.live_id] == 1: result.append(node)
	return result

static func actuator_access(world: Node, request: Variant) -> Dictionary:
	var normalized := ActuatorLive.normalize_request(request)
	if not normalized.error.is_empty(): return ActuatorLive.rejected(request if request is Dictionary else {}, normalized.error)
	var value: Dictionary = normalized.value
	if value.target.world != world.author_live_id: return ActuatorLive.rejected(value, "Runtime world lifetime changed")
	for node in live_models(world):
		if node.live_id == value.target.instance: return node.live_actuator_request(value)
	return ActuatorLive.rejected(value, "Runtime model target is missing or ambiguous")

static func actuator_reply(envelope: Variant) -> Dictionary:
	# Resolve the value-only response separately from the debugger transport.
	# Even malformed envelopes must never echo arbitrary Objects into IPC.
	var value: Dictionary = envelope if envelope is Dictionary else {}
	var request: Dictionary = value.get("access", {}) if value.get("access") is Dictionary else {}
	var identity: String = value.get("id", "") if value.get("id") is String else ""
	if identity.is_empty(): return {"id":"", "result":ActuatorLive.rejected(request, "Invalid runtime world identity")}
	var reference: WeakRef = worlds.get(identity, weakref(null))
	var world: Node = reference.get_ref()
	if not is_instance_valid(world) or world.is_queued_for_deletion() or world.author_live_id != identity:
		return {"id":identity, "result":ActuatorLive.rejected(request, "Runtime world was removed")}
	return {"id":identity, "result":actuator_access(world, request)}

static func request(world: Node, _command: Dictionary) -> int:
	world.last_error="设计修改请在 Godot 编辑器执行。"
	return 0

static func receive(message: String, data: Array) -> bool:
	if data.size() != 1 or not data[0] is Dictionary: return false
	if message == "actuator":
		EngineDebugger.send_message("mujoco_author:actuator_result", [actuator_reply(data[0])])
		return true
	var value: Dictionary = data[0]
	var reference: WeakRef = worlds.get(value.get("id"), weakref(null))
	var world: Node = reference.get_ref()
	if not world: return true
	receive_depth+=1
	if Trace.enabled(): Trace.event("game_receive_before", {"depth":receive_depth,"world":world.author_live_id,"trace":value.get("_gmj_trace",{}),"message":message,"epoch":value.get("epoch",-1),"request":value.get("request",-1),"info":world.info()})
	match message:
		"preset", "cancel_preset", "control":
			for node in live_models(world):
				if node.live_id != value.get("instance", ""): continue
				if message == "preset": node.request_control_preset(value.get("preset", {}), int(value.get("revision", -1)))
				elif message == "cancel_preset": node.cancel_control_preset()
				else: node.set_control(value.get("actuator", ""), value.get("value", NAN))
		"hello":
			publish_instances(world)
			world.editor_connected = true
			world.editor_connection_changed.emit(true)
		"pause":
			world.manual_resume_required = true
			world.resume_after_capture = false
			var paused: bool=PhysicsServer3D.call("scene_pause_for_author", world.space)
			if Trace.enabled():Trace.event("game_pause_result",{"depth":receive_depth,"world":world.author_live_id,"epoch":value.epoch,"success":paused,"trace":value.get("_gmj_trace",{}),"revision":world.info().get("design_revision")})
			if paused:
				var ack={"id":world.author_live_id,"epoch":value.epoch}
				if value.has("_gmj_trace"):ack["_gmj_trace"]=value._gmj_trace
				if Trace.enabled():Trace.event("game_ack_attempt",{"depth":receive_depth,"ack":ack,"debugger_active":EngineDebugger.is_active()})
				EngineDebugger.send_message("mujoco_author:paused", [ack])
		"patch":
			world.stage_editor_layout(value.layout)
		"cancel":
			world.cancel_author_compile()
		"reply":
			world.design_request_finished.emit(value)
		"disconnect":
			world.editor_connected = false
			world.editor_connection_changed.emit(false)
		_:
			receive_depth-=1
			return false
	if Trace.enabled(): Trace.event("game_receive_after", {"depth":receive_depth,"world":world.author_live_id,"trace":value.get("_gmj_trace",{}),"message":message,"epoch":value.get("epoch",-1),"info":world.info()})
	receive_depth-=1
	return true
