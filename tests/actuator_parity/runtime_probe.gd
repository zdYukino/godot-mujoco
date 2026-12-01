extends SceneTree
## Paused committed-world display checks. No integration/trajectory claim.
const Builder = preload("res://addons/godot_mujoco/model/author_builder.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const SceneBuilder = preload("res://addons/godot_mujoco/model/scene_builder.gd")
const Decorations = preload("res://addons/godot_mujoco/viewer/native_decoration.gd")
var checks: Array[Dictionary] = []
var world: Node3D
var viewer: CanvasLayer
var extras: CanvasLayer
var folder := ""
var _source := ""
var _resources := Decorations.new()
var _expected_flags: Dictionary = {}
var _expected_group_two := true
var _expected_visual: Dictionary = {}
var _frame_history := {}

func remember_frame(packet: Dictionary) -> void:
	if not packet.has("revision") or not packet.has("frame_id"): return
	var key := str(packet.revision) + ":" + str(packet.frame_id)
	_frame_history[key] = packet.duplicate(true)
	# Native display N may coexist with queued CPU frame N+1. Keep the actual
	# frozen packets independently; a later live inspection cannot stand in.
	while _frame_history.size() > 64: _frame_history.erase(_frame_history.keys()[0])

func presented_packet() -> Dictionary:
	var session: Node = viewer._session
	if session.frames_retiring or session.presented_layout != session.layout_generation: return {}
	var key := str(session.presented_revision) + ":" + str(session.presented_frame_id)
	return _frame_history.get(key,{})

func matches_boundary(packet: Dictionary, models: Array) -> bool:
	if not packet.has("inspect"): return false
	for flag in _expected_flags:
		if packet.settings.vis[int(flag)] != _expected_flags[flag]: return false
	if packet.settings.groups.actuator[2] != _expected_group_two: return false
	for name in _expected_visual:
		var fields: Array = packet.settings.visual.filter(func(item): return item.name == name)
		if fields.size() != 1 or fields[0].values != _expected_visual[name]: return false
	var controls := {}
	var positions := {}
	for model in models:
		for label in model.state.controls: controls[model.prefix + label] = model.state.controls[label]
		for label in model.state.joints: positions[model.prefix + label] = model.state.joints[label].qpos[0]
	var visible_controls: Array = packet.inspect.controls
	if visible_controls.size() != (16 if _expected_group_two else 14): return false
	for row in visible_controls:
		if not controls.has(row.name) or controls[row.name] != row.value: return false
	if packet.inspect.joints.size() != positions.size(): return false
	for row in packet.inspect.joints:
		if not positions.has(row.name) or positions[row.name] != row.value: return false
	return true

func check(ok: bool, label: String) -> bool:
	checks.append({"name":label, "passed":ok})
	if not ok: print("FAIL ", label)
	return ok

func wait_for(condition: Callable, label: String, seconds := 20.0) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < end:
		if condition.call(): return true
		await process_frame
	return check(false, label)

func encode(value: Variant) -> Variant:
	if value is Transform3D: return {"origin":encode(value.origin), "basis":[encode(value.basis.x),encode(value.basis.y),encode(value.basis.z)]}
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

func issue(action: String, arguments: Dictionary = {}, target: Node = null) -> bool:
	if not target: target = viewer
	var id: int = target.execute(action, arguments)
	if not check(id > 0, "queue real viewer command " + action): return false
	if not await wait_for(func(): return not target.action_result(id).is_empty(), "real viewer command completes " + action): return false
	var result: Dictionary = target.action_result(id)
	return check(result.get("success", false), "accepted viewer command " + action + " " + str(result.get("error", "")))

func visual(name: String, values: Array) -> void:
	await issue("visual",{"name":name,"values":values})
	# These mjVisual fields are native float32, so require their exact stored
	# representation rather than accepting a queued old value within a tolerance.
	_expected_visual[name] = Array(PackedFloat32Array(values))

func palette(opaque: bool) -> void:
	await visual("rgba.actuator",[.2,.4,.6,1.0 if opaque else .35])
	await visual("rgba.actuatornegative",[.8,.1,.2,1.0 if opaque else .25])
	await visual("rgba.actuatorpositive",[.1,.8,.2,1.0 if opaque else .75])

func frame_ready() -> bool:
	return not viewer._session.frame.is_empty() and not viewer._session.frame.get("pending",false) and not viewer._session.frames_retiring

func capture(label: String, expected_count: int) -> bool:
	# Freeze the complete intended paused boundary before waiting. A queued old
	# frame may have a higher ID than the current one; values/settings must agree.
	var boundary_info: Dictionary = world.info()
	var models := []
	for node in world.get_children():
		if not node is Model: continue
		var object: Dictionary = boundary_info.objects.filter(func(item): return item.rid == node.model_rid)[0]
		models.append({"name":str(node.name), "prefix":object.prefix, "source":_source, "state":node.state()})
	var previous_id: int = viewer._session.presented_frame_id
	if not await wait_for(func():
		var shown := presented_packet()
		return frame_ready() and not shown.is_empty() and shown.frame_id > previous_id and matches_boundary(shown,models) and shown.actuator_markers.size() == expected_count,
		"actual newer value/settings-matched presented frame is available: " + label):
		var failure := FileAccess.open(folder.path_join(label + "-timeout.json"),FileAccess.WRITE)
		failure.store_string(JSON.stringify(encode({"label":label,"expected_count":expected_count,"previous_presented_frame":previous_id,"expected_flags":_expected_flags,"expected_group_two":_expected_group_two,"expected_visual":_expected_visual,"boundary_models":models,"viewer":viewer.read_state(),"last_presented_packet":presented_packet(),"native_last_snapshot":world.native_view.last_snapshot if is_instance_valid(world.native_view) else {},"native_latest":world.native_view.latest if is_instance_valid(world.native_view) else {}}),"\t",false,true)); failure.close()
		return false
	var packet: Dictionary = presented_packet().duplicate(true)
	check(packet.actuator_markers.size() == expected_count, "runtime explicit flags produce exact marker count: " + label)
	check(packet.actuator_marker_space == "physics_global" and packet.actuator_marker_coordinates == "godot" and packet.actuator_marker_category_mask == 7, "runtime marker coordinates/category are explicit: " + label)
	check(packet.decorations.all(func(record): return record.get("objtype",-1) != 19), "native actuator records are absent from legacy per-decoration pool: " + label)
	var info: Dictionary = world.info()
	check(info.warning_count == 0 and packet.paused and packet.time == 0.0, "paused reset phase has no integration or native warnings: " + label)
	var unchanged := true
	for node in world.get_children():
		if not node is Model: continue
		var before: Dictionary = models.filter(func(item): return item.name == str(node.name))[0].state
		unchanged = unchanged and node.state() == before
	check(unchanged, "complete committed paused boundary is unchanged while matching presentation: " + label)
	var directory := folder.path_join(label)
	DirAccess.make_dir_recursive_absolute(directory)
	for key in ["scene_geoms","scene_visual","scene_stat"]:
		var bytes := FileAccess.open(directory.path_join(key + ".bin"),FileAccess.WRITE)
		bytes.store_buffer(packet[key]); bytes.close()
	var part_states := []
	var drawer: RefCounted = viewer._session._actuator_drawer
	for slot in drawer._slots:
		var mesh: Mesh = slot.mesh
		var material: StandardMaterial3D = slot.material
		part_states.append({"mesh":mesh.get_class(), "material_color":encode(material.albedo_color), "transparency":material.transparency})
	check(drawer.resource_count() == (0 if world.native_view_active else 2 * expected_count), "one aggregate Godot draw or native backend owns marker presentation: " + label)
	var output := FileAccess.open(directory.path_join("capture.json"),FileAccess.WRITE)
	output.store_string(JSON.stringify(encode({"label":label,"packet":packet,"catalog":viewer._session.catalog,"world_info":info,"models":models,"boundary_state_unchanged":unchanged,"expected_flags":_expected_flags,"expected_group_two":_expected_group_two,"expected_visual":_expected_visual,"state_authority":{"qpos":"matching frozen frame inspection","visible_ctrl":"matching frozen frame inspection","hidden_ctrl_qvel_act":"complete committed paused boundary, verified unchanged; no integration or other producer"},"native_active":world.native_view_active,"parts":part_states,"actual_generation":{"space":packet.space,"revision":packet.revision,"frame_id":packet.frame_id,"time":packet.time,"presented_revision":viewer._session.presented_revision,"presented_frame_id":viewer._session.presented_frame_id}}),"\t",false,true)); output.close()
	if DisplayServer.get_name() != "headless":
		await process_frame
		var picture := root.get_texture().get_image()
		check(picture.save_png(directory.path_join("actual-window.png")) == OK, "capture owned actual runtime Window: " + label)
	return true

func _initialize() -> void: call_deferred("run")

func run() -> void:
	Engine.max_fps = 90
	root.size = Vector2i(1024,768)
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--capture-dir="): folder = argument.trim_prefix("--capture-dir=")
	DirAccess.make_dir_recursive_absolute(folder)
	_source = FileAccess.get_file_as_string("res://fixtures/matrix.xml")
	var document := MjEditorDocument.new()
	if not check(document.compile_author(_source), "compile runtime fixture source"): finish(); return
	var package: Dictionary = await Builder.save_document(document,"res://runtime_models","visual")
	if not check(package.get("error", "").is_empty(), "prepare actual runtime author resource: " + str(package.get("error",""))): finish(); return
	var design: Resource = package.design
	for source in design.actuators(): design.initial_controls[source.id] = -.8
	world = World.new(); world.name = "RuntimeWorld"; world.start_paused = true
	world.world_design = design.fork()
	world.transform = Transform3D(Basis.from_euler(Vector3(.13,-.2,.08)),Vector3(.2,.1,-.3))
	for index in 2:
		var model := Model.new(); model.name = "RuntimeA" if index == 0 else "RuntimeB"
		model.design = design.fork()
		model.transform = Transform3D(Basis.from_euler(Vector3(.07,.3 * index,-.09)),Vector3(index * 2.8,0,0))
		world.add_child(model); model.owner = world
	var camera := Camera3D.new(); camera.name = "Camera3D"; camera.position = Vector3(2,2.2,5)
	world.add_child(camera); camera.owner = world; camera.rotation_degrees = Vector3(-16,10,0)
	var game := SceneBuilder.with_runtime_ui(world,"ActuatorRuntimeVisual")
	viewer = game.get_node("RuntimeViewer"); extras = game.get_node("GodotExtras")
	viewer.restore_preferences = false; extras.restore_preferences = false
	root.add_child(game); current_scene = game
	if not await wait_for(func(): return world.author_started and world.command_request == 0, "one authoritative committed runtime world", 90): finish(); return
	if not await wait_for(func(): return frame_ready() and not viewer._session.catalog.is_empty(), "actual frozen scene and catalog",30): finish(); return
	viewer._session.frame_changed.connect(remember_frame)
	remember_frame(viewer._session.frame)
	var baseline: Dictionary = world.info()
	var authored_before := {}
	for model in world.get_children():
		if model is Model: authored_before[str(model.name)] = model.design.author_snapshot()
	var catalog: Dictionary = viewer._session.catalog
	var actuator: Dictionary = catalog.vis.filter(func(item): return item.name == "Actuator")[0]
	var activation: Dictionary = catalog.vis.filter(func(item): return item.name == "Activation")[0]
	var joint: Dictionary = catalog.vis.filter(func(item): return item.name == "Joint")[0]
	_expected_flags = {actuator.id:false,activation.id:false,joint.id:false}
	check(not actuator.value and not activation.value, "native default actuator and activation visibility remains off")
	check(actuator.supported and activation.supported, "Godot catalog consistently supports actuator and activation decorations")
	if not await capture("godot_default_off",0): finish(); return
	await issue("save_mjb",{"path":folder.path_join("actual-world.mjb")})
	await palette(false)
	await issue("vis",{"id":actuator.id,"value":true})
	_expected_flags[actuator.id] = true
	if not await capture("godot_negative",16): finish(); return
	for model in world.get_children():
		if model is Model:
			for source in model.design.actuators(): check(model.set_control(source.attrs.name,.8), "set explicit existing runtime control by name")
	if not await capture("godot_positive",16): finish(); return
	await palette(true)
	if not await capture("godot_opaque",16): finish(); return
	await palette(false)
	await issue("vis",{"id":activation.id,"value":true})
	_expected_flags[activation.id] = true
	if not await capture("godot_activation",16): finish(); return
	await issue("vis",{"id":joint.id,"value":true})
	_expected_flags[joint.id] = true
	if not await capture("godot_other_diagnostics",16): finish(); return
	check(not viewer._session.frame.decorations.is_empty() and viewer._session._diagnostics.pool.size() == viewer._session.frame.decorations.size(), "other native diagnostics retain their own pool without actuator nodes")
	await issue("group",{"name":"actuator","id":2,"value":false})
	_expected_group_two = false
	if not await capture("godot_group_hidden",14): finish(); return
	await issue("group",{"name":"actuator","id":2,"value":true})
	_expected_group_two = true
	var length: Array = catalog.visual.filter(func(item): return item.name == "scale.actuatorlength")[0].values
	var width: Array = catalog.visual.filter(func(item): return item.name == "scale.actuatorwidth")[0].values
	await visual("scale.actuatorlength",[.00000007]); await visual("scale.actuatorwidth",[.000000004])
	if not await capture("godot_tiny",16): finish(); return
	await visual("scale.actuatorlength",[0.0]); await visual("scale.actuatorwidth",[0.0])
	if not await capture("godot_zero_dimensions",16): finish(); return
	await visual("scale.actuatorlength",length); await visual("scale.actuatorwidth",width)
	if DisplayServer.get_name() != "headless":
		await issue("renderer",{"native":true},extras)
		check(await wait_for(func(): return world.native_view_active, "actual native backend is active"), "native backend transition really presents")
		if not await capture("native_explicit_on",16): finish(); return
		await visual("scale.actuatorlength",[.00000007]); await visual("scale.actuatorwidth",[.000000004])
		if not await capture("native_tiny",16): finish(); return
		await visual("scale.actuatorlength",[0.0]); await visual("scale.actuatorwidth",[0.0])
		if not await capture("native_zero_dimensions",16): finish(); return
		await visual("scale.actuatorlength",length); await visual("scale.actuatorwidth",width)
		await issue("vis",{"id":actuator.id,"value":false})
		_expected_flags[actuator.id] = false
		if not await capture("native_explicit_off",0): finish(); return
		var last_native_presented: int = viewer._session.presented_frame_id
		await issue("renderer",{"native":false},extras)
		check(await wait_for(func(): return not world.native_view_active, "actual Godot backend restored"), "Godot backend transition really presents")
		if not await wait_for(func(): return frame_ready() and not presented_packet().is_empty() and viewer._session.last_backend == "godot" and viewer._session.presented_frame_id > last_native_presented,"restored Godot backend has a real new presented frame before further commands"): finish(); return
		await issue("vis",{"id":actuator.id,"value":true})
		_expected_flags[actuator.id] = true
		if not await capture("godot_restored",16): finish(); return
	var session: Node = viewer._session
	session.begin_frame_retirement()
	check(session._actuator_drawer.resource_count() == 0, "layout retirement synchronously releases aggregate marker RIDs")
	await wait_for(func(): return frame_ready(), "new layout frame resumes")
	session.release_display_frames()
	check(session._actuator_drawer.resource_count() == 0, "explicit display-frame release synchronously releases aggregate marker RIDs")
	var after: Dictionary = world.info()
	check([after.nbody,after.njnt,after.ngeom,after.nu] == [baseline.nbody,baseline.njnt,baseline.ngeom,baseline.nu], "runtime visibility/renderers do not alter physical inventory")
	check(after.time == 0.0 and after.warning_count == 0, "all runtime visual probes preserve paused time and zero warnings")
	for model in world.get_children():
		if model is Model: check(model.design.author_snapshot() == authored_before[str(model.name)], "runtime controls/visibility do not write author source: " + str(model.name))
	if not await wait_for(func(): return frame_ready() and session._actuator_drawer.resource_count() == 32, "new actual frame repopulates aggregate before world-loss test"):
		finish(); return
	var retiring_drawer: RefCounted = session._actuator_drawer
	check(retiring_drawer.resource_count() > 0, "actual world-loss test starts with live marker RIDs")
	game.queue_free()
	for frame in 5: await process_frame
	check(retiring_drawer.resource_count() == 0, "real committed world/session exit releases all retained aggregate marker RIDs")
	finish()

func finish() -> void:
	_resources.clear()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_VISUAL_RUNTIME_RESULT ",JSON.stringify({"checks":checks,"failed":failed,"native_graphical":DisplayServer.get_name() != "headless"}))
	quit(1 if failed else 0)
