extends SceneTree
## Default-OFF lease, real production commands, and test-owned frozen CPU frames.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
var checks: Array[Dictionary] = []
var world: Node3D
var game: Node
var folder := ""
var mode := "small"
var lease := 0
var sequence := 0
var io_request := 1000
var completed := []
var exit_with_lease := false

func _initialize() -> void: call_deferred("run")
func check(ok: bool, label: String) -> bool:
	checks.append({"name":label,"passed":ok})
	if not ok: printerr("FAIL ",label)
	return ok
func wait_for(predicate: Callable, seconds := 30.0) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < until:
		if predicate.call(): return true
		await process_frame
	return false
func encode(value: Variant) -> Variant:
	if value is Transform3D: return {"origin":encode(value.origin),"basis":[encode(value.basis.x),encode(value.basis.y),encode(value.basis.z)]}
	if value is Vector3: return [value.x,value.y,value.z]
	if value is Color: return [value.r,value.g,value.b,value.a]
	if value is Dictionary:
		var result := {}
		for key in value:
			if value[key] is PackedByteArray or value[key] is RID: continue
			result[str(key)] = encode(value[key])
		return result
	if value is Array:
		var result := []
		for item in value: result.append(encode(item))
		return result
	if value is PackedFloat64Array or value is PackedFloat32Array or value is PackedInt32Array: return Array(value)
	return value
func save_json(path: String, value: Variant) -> void:
	var file := FileAccess.open(path,FileAccess.WRITE)
	file.store_string(JSON.stringify(encode(value),"\t",false,true)); file.close()
func call_bridge(action: String, payload := {}) -> Dictionary:
	return PhysicsServer3D.call("scene_test_actuator_parity",world.space,action,payload)
func owned(action: String, payload := {}) -> Dictionary:
	payload.token = lease
	return call_bridge(action,payload)
func release() -> void:
	if lease and is_instance_valid(world): owned("release")
	lease = 0
func acquire(timeout_ms := 10000) -> bool:
	var result := call_bridge("acquire",{"timeout_ms":timeout_ms})
	if not check(result.get("success",false),"acquire bounded numerical lease: " + str(result.get("error",""))): return false
	lease = result.token
	return true
func command(name: String, steps := 0) -> bool:
	var queued := owned("queue",{"command":name,"steps":steps})
	if not check(queued.get("success",false),"queue production " + name + ": " + str(queued.get("error",""))): return false
	var id: int = queued.request
	var result := {}
	if not check(await wait_for(func():
		result.merge(PhysicsServer3D.call("scene_world_command_result",id),true)
		return not result.is_empty(),10),"production command completes " + name): return false
	return check(result.get("success",false),"production terminal success " + name + ": " + str(result.get("error","")))
func ready() -> bool:
	return await wait_for(func(): return world.author_started and world.command_request == 0 and world.info().get("compile_status") == "ready" and not world.views_pending,90)
func setup_viewer() -> bool:
	# Native frame slots are explicitly retired by this isolated test; no display ACK.
	var result := call_bridge("frame")
	if not check(result.get("success",false) and result.packet.has("frame_id"),"bootstrap actual viewer frame"): return false
	var packet: Dictionary = result.packet
	var actuator: Array = packet.catalog.vis.filter(func(item): return item.name == "Actuator")
	if not check(actuator.size() == 1,"native actuator visibility flag exists"): return false
	sequence += 1
	var request: int = PhysicsServer3D.call("scene_viewer_request",world.space,packet.revision,packet.frame_id,sequence,{"action":"vis","id":actuator[0].id,"value":true})
	var reply := {}
	if not check(request > 0 and await wait_for(func():
		reply.merge(PhysicsServer3D.call("scene_world_command_result",request),true)
		return not reply.is_empty(),10),"real viewer visibility queue completes"): return false
	return check(reply.get("success",false),"native viewer enables actuator visibility")
func build_small() -> bool:
	var design: Resource = Author.from_xml('<mujoco><compiler angle="radian"/><option gravity="0 0 0" timestep=".002"/><worldbody/></mujoco>').design
	for index in 2:
		var source: Resource = Author.from_xml(FileAccess.get_file_as_string("res://dynamics%d.xml" % index)).design
		for actuator in source.actuators(): source.initial_controls[actuator.id] = 0.0
		var candidate: Dictionary = Merge.resolve(Merge.plan(design,source,{"label":"DriveA" if index == 0 else "DriveB","placement":Transform3D(Basis(Vector3.UP,.3*index),Vector3(index*3,0,0))}))
		if not check(candidate.error.is_empty(),"compose independent scalar group"): return false
		if not check(design.restore_author(candidate.after).is_empty(),"publish canonical scalar source"): return false
	world = World.new(); world.name = "DynamicsWorld"; world.start_paused = true
	world.transform = Transform3D(Basis(Vector3.UP,.17),Vector3(.2,.1,-.3))
	if not check(world.configure_author_document(design).is_empty(),"configure one canonical scalar World"): return false
	game = world; root.add_child(game); current_scene = game
	return check(await ready(),"two canonical scalar groups commit")
func build_g1() -> bool:
	var packed: PackedScene = load("res://G1.tscn")
	if not check(packed != null,"load actual original canonical G1"): return false
	game = packed.instantiate()
	world = game.get_node("Runtime")
	# Quiesce only interactive presentation. All physical children/source/layout stay.
	for name in ["RuntimeViewer","GodotExtras"]:
		var ui: Node = game.get_node_or_null(name)
		if ui: game.remove_child(ui); ui.free()
	world.start_paused = true
	world.native_view_experimental = false; world.native_view_direct_experimental = false
	root.add_child(game); current_scene = game
	return check(await ready(),"actual original G1/floor/heightfields reach canonical commit: " + str(world.last_error))
func source_capture() -> Dictionary:
	var groups := []
	for model in world.author_group_views():
		groups.append({"name":str(model.name),"group_id":model.group_id,"instance_id":model.design_instance_id,"descriptor":model.runtime_group_descriptor(),"state":model.state()})
	return {"source_xml":world.world_design.worker_xml(),"author":world.world_design.author_snapshot(),"groups":groups,"initial_pose":world.world_design.initial_pose.duplicate(true),"initial_controls":world.world_design.initial_controls.duplicate(true),"world_transform":world.global_transform,"world_info":world.info()}
func writes_for_case(scenario: Dictionary) -> Array:
	var writes := []
	for model in world.author_group_views():
		var binding: Dictionary = model.committed_actuator_binding()
		for identity in binding.actuators:
			var record: Dictionary = binding.actuators[identity]
			var value: float = world.world_design.initial_controls.get(identity,0.0)
			if scenario.has("control"):
				value = float(scenario.control) * (-1.0 if str(model.name) == "DriveB" else 1.0)
			elif scenario.has("values"): value = float(scenario.values.get(identity,value))
			io_request += 1
			writes.append({"model":model.model_rid,"request":{"schema":1,"request":io_request,"op":"write","actuator_id":identity,"value":value,"target":binding.identity.duplicate(true)}})
	return writes
func execute_case(scenario: Dictionary, source: Dictionary) -> bool:
	if not acquire(): return false
	if not await command("reset_initial"): release(); return false
	var writes := writes_for_case(scenario)
	var controls := owned("controls",{"writes":writes,"zero_steps":scenario.steps == 0})
	if not check(controls.get("success",false),"checked canonical source-ID input: " + str(controls.get("error",""))): release(); return false
	if scenario.steps > 0 and not await command("step",int(scenario.steps)): release(); return false
	var directory := folder.path_join(str(scenario.name))
	DirAccess.make_dir_recursive_absolute(directory)
	var capture := owned("capture",{"model_path":directory.path_join("actual.mjb")})
	lease = 0
	if not check(capture.get("success",false),"freeze terminal/native display: " + str(capture.get("error",""))): return false
	check(capture.released and not call_bridge("status").active,"completed capture releases native lease")
	for key in ["scene_geoms","scene_visual","scene_stat"]:
		var file := FileAccess.open(directory.path_join(key + ".bin"),FileAccess.WRITE)
		file.store_buffer(capture.packet[key]); file.close()
	capture.merge(source)
	capture.scenario = scenario
	capture.checked_inputs = controls.responses
	capture.label = scenario.name
	save_json(directory.path_join("capture.json"),capture)
	completed.append(scenario.name)
	return true
func g1_cases() -> Array:
	var cases := [{"name":"g1_reset_N0","steps":0}]
	var combined := {}
	var index := 0
	for record in world.world_design.actuators():
		var initial: float = world.world_design.initial_controls.get(record.id,0.0)
		var limits := str(record.attrs.ctrlrange).split_floats(" ")
		for sign in [-1,1]:
			var delta := minf(.02,maxf(0.0,(limits[1]-initial) if sign > 0 else (initial-limits[0])))
			var values := {record.id:initial+sign*delta}
			cases.append({"name":"g1_"+str(record.attrs.name)+("_positive" if sign > 0 else "_negative"),"steps":25,"values":values,"actuator_id":record.id,"delta":sign*delta})
		var direction := 1 if index % 2 == 0 else -1
		combined[record.id] = clampf(initial+.02*direction,limits[0],limits[1]); index += 1
	cases.append({"name":"g1_combined_N100","steps":100,"values":combined})
	cases.append({"name":"g1_initial_N500","steps":500})
	return cases
func io_rejections() -> void:
	var model: Node = world.author_group_views()[0]
	var binding: Dictionary = model.committed_actuator_binding()
	var identity: String = binding.actuators.keys()[0]
	var target: Dictionary = binding.identity.duplicate(true)
	model.ensure_live_id()
	target.merge({"key":"dynamics-negative-control","world":world.author_live_id,"instance":model.live_id})
	io_request += 1
	var positive: Dictionary = model.live_actuator_request({"schema":1,"request":io_request,"op":"read","actuator_id":identity,"target":target})
	check(positive.get("success",false) and positive.get("value_valid",false),"negative IO probes start from a valid current transport/native identity")
	var before: Dictionary = model.state()
	for value in [-.50001,.50001,NAN,INF]:
		io_request += 1
		var response: Dictionary = model.live_actuator_request({"schema":1,"request":io_request,"op":"write","actuator_id":identity,"target":target,"value":value})
		var reason: String = response.get("error","")
		check(not response.get("success",false) and reason == ("Control is outside the committed range" if is_finite(value) else "Control must be a finite number") and model.state() == before,"invalid/out-of-range checked control reaches the expected boundary and preserves state: " + reason)
	for wrong in ["missing",identity]:
		var expected := target.duplicate(true)
		if wrong == identity: expected.state_generation += 1
		io_request += 1
		var response: Dictionary = model.live_actuator_request({"schema":1,"request":io_request,"op":"write","actuator_id":wrong,"target":expected,"value":0.0})
		var reason: String = response.get("error","")
		check(not response.get("success",false) and reason == ("Source actuator was removed" if wrong == "missing" else "Stale target state_generation") and model.state() == before,"missing/stale checked control reaches the expected native boundary and preserves state: " + reason)
func lease_checks() -> void:
	if not acquire(): return
	var previous := lease
	release()
	check(not call_bridge("status").active,"explicit release retires lease")
	if not acquire(): return
	check(not call_bridge("release",{"token":previous}).success and call_bridge("status").active,"stale token cannot release a newer lease")
	var rejected := owned("queue",{"command":"step","steps":1})
	check(not rejected.success and not call_bridge("status").active,"failed owned operation releases lease")
	lease = 0
	if not acquire(1): return
	var queued := owned("queue",{"command":"reset_initial"})
	# No frame yield: let only the short monotonic deadline expire before physics.
	OS.delay_msec(3)
	var terminal := {}
	if queued.get("success",false):
		await wait_for(func():
			terminal.merge(PhysicsServer3D.call("scene_world_command_result",int(queued.request)),true)
			return not terminal.is_empty(),5)
	check(not call_bridge("status").active and not terminal.get("success",true),"expired queued command cannot mutate the world")
	lease = 0
	if not acquire(): return
	var id: int = PhysicsServer3D.call("scene_request_world_command",world.space,"reset_initial",0)
	await wait_for(func(): return not PhysicsServer3D.call("scene_world_command_result",id).is_empty(),5)
	check(not call_bridge("status").active,"independent reset revokes lease")
	lease = 0
	if not acquire(): return
	var model: Node = world.author_group_views()[0]
	check(model.set_control("motor_hinge",.1),"independent control mutation reaches actual group")
	check(not call_bridge("status").active,"undeclared integration-state mutation revokes lease")
	lease = 0
func finish() -> void:
	if not exit_with_lease: release()
	if is_instance_valid(game):
		var old_space: RID = world.space
		game.queue_free(); await process_frame; await process_frame
		var status: Dictionary = PhysicsServer3D.call("scene_test_actuator_parity",old_space,"status",{})
		check(not status.get("active",false),"world exit releases lease even if World3D space survives")
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_DYNAMICS_RESULT ",JSON.stringify({"checks":checks,"failed":failed,"completed":completed,"mode":mode,"graphical_acceptance":false}))
	quit(1 if failed else 0)
func run() -> void:
	Engine.max_fps = 90
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--capture-dir="): folder = argument.trim_prefix("--capture-dir=")
		if argument.begins_with("--mode="): mode = argument.trim_prefix("--mode=")
	DirAccess.make_dir_recursive_absolute(folder)
	if not check(PhysicsServer3D.has_method("scene_test_actuator_parity"),"private GMJ_ACTUATOR_PARITY=ON native is loaded"): await finish(); return
	var built := false
	if mode == "g1": built = await build_g1()
	else: built = await build_small()
	if not built: await finish(); return
	if is_instance_valid(world._view_session): world._view_session.set_process(false)
	if not await setup_viewer(): await finish(); return
	var source := source_capture()
	if mode != "g1": io_rejections()
	var cases: Array = g1_cases() if mode == "g1" else JSON.parse_string(FileAccess.get_file_as_string("res://dynamics-cases.json"))
	if mode == "lease": cases = []
	for scenario in cases:
		if not await execute_case(scenario,source): await finish(); return
	check(world.world_design.matches_author_snapshot(source.author),"numeric reset/control/steps retain actual author source")
	if mode in ["smoke","lease"]: await lease_checks()
	# Leave an active lease deliberately; the real World exit must retire it.
	if mode in ["smoke","lease"]: exit_with_lease = acquire()
	await finish()
