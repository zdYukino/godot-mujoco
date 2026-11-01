extends Node
## This test observer never writes actuator controls. Actual GUI controls must
## reach native code through the production debugger route.
var world: Node
var folder := ""
var elapsed := 0.0
var sequence := 0
var commands := {}
var pending := {}

func _ready() -> void:
	if Engine.is_editor_hint(): return
	world = get_parent()
	folder = OS.get_environment("GMJ_ACTUATOR_LIVE_CHANNEL")
	if folder.is_empty():
		set_process(false)
		return
	DirAccess.make_dir_recursive_absolute(folder)
	world.command_finished.connect(completed)
	set_process(true)

func completed(result: Dictionary) -> void:
	if pending.is_empty() or int(result.get("request", -1)) != int(pending.get("request", -2)): return
	var reply: Dictionary = result.duplicate(true)
	reply["sequence"] = pending.sequence
	reply["operation"] = pending.operation
	commands[str(pending.sequence)] = reply
	pending.clear()

func receive_command() -> void:
	var path := folder.path_join("game-request.json")
	if not FileAccess.file_exists(path) or not pending.is_empty(): return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	DirAccess.remove_absolute(path)
	if not value is Dictionary: return
	var operation: String = str(value.get("operation", ""))
	var accepted := false
	match operation:
		"step": accepted = world.step_simulation(int(value.get("count", 1)))
		"pause": accepted = world.request_pause(true)
		"resume": accepted = world.request_pause(false)
		"capture": accepted = world.capture_snapshot()
		"reset": accepted = world.reset_simulation()
		"reset_initial": accepted = world.reset_initial()
		"restore_snapshot": accepted = world.restore_snapshot()
	if accepted:
		pending = {"request":world.command_request,"sequence":value.get("sequence", 0),"operation":operation}
	else:
		commands[str(value.get("sequence", 0))] = {"success":false,"error":"test auxiliary simulation operation refused","operation":operation}

func _process(delta: float) -> void:
	elapsed += delta
	if elapsed < .05: return
	elapsed = 0
	receive_command()
	sequence += 1
	var models := []
	for label in ["First", "Second"]:
		var model: Node = world.get_node_or_null(label)
		if not model: continue
		models.append({"name":label,"live_id":model.live_id,"instance_id":model.design_instance_id,"binding":model.committed_actuator_binding(),"state":model.state(),"edit_request":model.edit_request,"author":model.design.author_snapshot()})
	var value := {"pid":OS.get_process_id(),"sequence":sequence,"world_id":world.author_live_id,"connected":world.editor_connected,"ready":world.author_started,"info":world.info(),"models":models,"commands":commands.duplicate(true),"pending":pending.duplicate(true)}
	var output := FileAccess.open(folder.path_join("game-state.tmp"), FileAccess.WRITE)
	output.store_string(JSON.stringify(value, "", false, true))
	output.close()
	DirAccess.rename_absolute(folder.path_join("game-state.tmp"), folder.path_join("game-state.json"))
