@tool
extends RefCounted
const Details = preload("res://addons/mujoco_editor/actuator_live_details.gd")
const Debugger = preload("res://addons/mujoco_editor/author_debugger.gd")
const Protocol = preload("res://addons/godot_mujoco/model/actuator_live_protocol.gd")
const Inspector = preload("res://addons/mujoco_editor/actuators_inspector.gd")

class DesignState:
	extends Resource
	signal design_changed

class SourceModel:
	extends Node
	var token := "current-source"
	var design := DesignState.new()
	func actuator_source_descriptor() -> Dictionary: return {"token":token}

class DebuggerTransport:
	extends EditorDebuggerPlugin
	signal actuator_result(result: Dictionary)
	signal instances_changed
	var targets := {}
	var requests := {}
	var sent := []
	var retired := []
	var serial := 0
	func actuator_targets(_model: Node) -> Dictionary: return targets.duplicate(true)
	func send_actuator(target: String, operation: String, actuator_id: String, control: Variant = null) -> int:
		if not targets.has(target): return 0
		serial += 1
		var identity: Dictionary = targets[target].actuator_binding.identity.duplicate(true)
		identity.merge({"key":target,"world":"test-world","instance":"test-instance"})
		var request := {"schema":1,"request":serial,"op":operation,"target":identity,"actuator_id":actuator_id}
		if operation == "write": request.value = control
		requests[serial] = request
		sent.append({"request":serial,"operation":operation,"value":control,"sent_ms":Time.get_ticks_msec(),"target":target})
		return serial
	func retire_actuator_request(request: int) -> void:
		requests.erase(request)
		retired.append(request)
	func reply(request: int, value: float, success := true) -> Dictionary:
		var result: Dictionary = requests[request].duplicate(true)
		result.merge({"success":success,"error":"" if success else "Native range refused","value_valid":true,"value":value,"actual":targets[result.target.key].actuator_binding.identity.duplicate(true),"ctrl_limited":true,"ctrl_range":[-1.0,1.0]}, true)
		requests.erase(request)
		actuator_result.emit(result)
		return result

class PluginOwner:
	extends EditorPlugin
	var author_debugger: EditorDebuggerPlugin
	var allow_ready := true
	func author_model_ready(_model: Node) -> bool: return allow_ready

var plugin: EditorPlugin
var checks := 0
var failures: Array[String] = []
var evidence := []

func check(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures.append(label)
		printerr("FAIL ", label)

func identity() -> Dictionary:
	return {"instance_id":"saved-instance","document_id":"source-document","group_id":"","source_token":"current-source","property_revision":0,"world_revision":2,"mapping_generation":3,"state_generation":5,"object_id":17,"space_id":19}

func target(label := "instance a") -> Dictionary:
	return {"label":label,"actuator_binding":{"ready":true,"error":"","identity":identity(),"actuators":{"source-a":{"id":"source-a","supported":true},"source-b":{"id":"source-b","supported":true}}}}

func bind(view: Control, owner_plugin: PluginOwner, model: Node, source_id := "source-a") -> void:
	view.configure(owner_plugin, model, source_id, {"editable":true,"effective":{"control":.1}}, false)
	view.set_process(false)

func submit(view: Control, value: String) -> void:
	view.value_edit.text = value
	view.value_edit.text_submitted.emit(value)

func run(editor: EditorPlugin) -> void:
	plugin = editor
	var host := VBoxContainer.new()
	host.name = "LiveDetailsTestHost"
	host.size = Vector2(400, 600)
	EditorInterface.get_base_control().add_child(host)
	var model := SourceModel.new()
	host.add_child(model)
	var debugger := DebuggerTransport.new()
	debugger.targets = {"73:world/a":target()}
	var owner_plugin := PluginOwner.new()
	owner_plugin.author_debugger = debugger
	var view := Details.new()
	host.add_child(view)
	bind(view, owner_plugin, model)
	check(view.value_edit.editable and not view.apply_button.disabled and not view.target_picker.visible, "one matching instance binds in the same selected detail without a redundant selector")
	view._process(0.0)
	var early_read: int = view.read_request
	check(early_read > 0 and view.reads_sent == 1, "selected visible detail sends one read")
	for unused in 100: view._process(0.0)
	check(view.reads_sent == 1, "one outstanding read bounds the selected subscription")
	view.value_edit.grab_focus()
	submit(view, ".2")
	var first_write: int = view.write_request
	submit(view, ".3")
	submit(view, ".4")
	check(view.writes_sent == 1 and view.write_request == first_write and debugger.requests[first_write].value == .2, "three rapid gestures keep one outstanding write and only the latest queued value")
	debugger.reply(first_write, .2)
	check(view.writes_sent == 2 and view.write_request != 0 and debugger.requests[view.write_request].value == .4, "first acknowledgement sends only the latest coalesced control")
	var latest_write: int = view.write_request
	debugger.reply(latest_write, .4)
	check(view.confirmed_value == .4 and view.write_request == 0 and view.value_edit.text == ".4", "acknowledged control is distinct from the focused draft and clears write pending")
	debugger.reply(early_read, .1)
	check(view.confirmed_value == .4 and view.value_edit.text == ".4", "read sent before a write cannot overwrite its newer acknowledgement or draft")
	check(view.last_result.success and view.last_result.request == latest_write, "detail exposes the terminal write result rather than requested text alone")
	submit(view, "not-a-number")
	check(view.writes_sent == 2 and not view.status_label.text.is_empty(), "invalid live input reports a useful refusal without a write")
	submit(view, ".9")
	debugger.reply(view.write_request, .4, false)
	check(view.confirmed_value == .4 and not view.last_result.success and view.status_label.text == "Native range refused", "native refusal shows the unchanged confirmed current control")
	debugger.targets["74:world/a"] = target("new second session")
	debugger.instances_changed.emit()
	check(view._target.is_empty() and view.target_picker.visible and not view.value_edit.editable, "a second matching session retires a previous automatic single-session choice")
	view.target_picker.select(1)
	view.target_picker.item_selected.emit(1)
	view.set_process(false)
	check(view._target == "73:world/a" and view.value_edit.editable, "only explicit choice reenables a newly ambiguous target")
	debugger.targets.erase("74:world/a")
	debugger.instances_changed.emit()

	# Measure actual send timestamps while immediate deterministic replies release
	# each read. The helper's real monotonic timer, rather than a fake clock, owns
	# the ten-hertz gate.
	view.value_edit.release_focus()
	view._next_read = 0
	var rate_start := Time.get_ticks_msec()
	var sent_start: int = debugger.sent.size()
	while Time.get_ticks_msec() - rate_start < 1100:
		view._process(0.0)
		if view.read_request != 0: debugger.reply(view.read_request, .4)
		await plugin.get_tree().process_frame
	var sends: Array = debugger.sent.slice(sent_start)
	check(sends.size() >= 5 and sends.size() <= 12, "active selected reads stay bounded at at most ten hertz plus the initial sample")
	var spacing_ok := true
	for index in range(1, sends.size()): spacing_ok = spacing_ok and sends[index].sent_ms - sends[index - 1].sent_ms >= 100
	check(spacing_ok, "every actual periodic send is at least 100ms apart")
	evidence.append({"case":"rate","duration_ms":Time.get_ticks_msec() - rate_start,"sends":sends})
	var timeout_source := Debugger.new()
	timeout_source.actuator_result.connect(view._result)
	view._next_read = 0
	view._process(0.0)
	var expiring_read: int = view.read_request
	timeout_source.actuator_requests[expiring_read] = {"session":73,"world":"test-world","request":debugger.requests[expiring_read].duplicate(true),"sent_at":Time.get_ticks_msec() - 3100}
	timeout_source.poll(0.0)
	debugger.requests.erase(expiring_read)
	check(view.read_request == 0 and view.write_request == 0 and not view.last_result.success and not view.last_result.error.is_empty() and debugger.targets.size() == 1, "real production timeout releases the connected helper read slot while its target stays advertised")
	view._next_read = 0
	view._process(0.0)
	check(view.read_request != 0 and view.read_request != expiring_read, "a later read can recover immediately after a lost reply timeout")
	debugger.reply(view.read_request, .4)
	check(view.confirmed_value == .4, "recovered read confirms native value after timeout")
	submit(view, ".25")
	var expiring_write: int = view.write_request
	submit(view, ".33")
	timeout_source.actuator_requests[expiring_write] = {"session":73,"world":"test-world","request":debugger.requests[expiring_write].duplicate(true),"sent_at":Time.get_ticks_msec() - 3100}
	timeout_source.poll(0.0)
	debugger.requests.erase(expiring_write)
	check(view.write_request != 0 and view.write_request != expiring_write and debugger.requests[view.write_request].value == .33 and timeout_source.actuator_requests.is_empty(), "real production write timeout frees its slot and sends only the latest queued replacement")
	debugger.reply(view.write_request, .33)
	check(view.write_request == 0 and view.confirmed_value == .33 and view.last_result.success, "valid latest write succeeds after timeout without a new target advertisement")
	timeout_source.actuator_result.disconnect(view._result)
	timeout_source = null

	submit(view, ".25")
	var retired_request: int = view.write_request
	var old_result: Dictionary = debugger.requests[retired_request].duplicate(true)
	old_result.merge({"success":true,"error":"","value_valid":true,"value":.25,"actual":identity()})
	bind(view, owner_plugin, model, "source-b")
	check(view.write_request == 0 and view.read_request == 0 and debugger.retired.has(retired_request) and view.confirmed_value == null, "changing selected source retires outstanding request ownership synchronously")
	debugger.actuator_result.emit(old_result)
	check(view.confirmed_value == null and view.last_result.is_empty(), "late acknowledgement cannot appear in another selected actuator detail")
	view._next_read = 0
	view._process(0.0)
	var hidden_request: int = view.read_request
	view.hide()
	var sent_before: int = debugger.sent.size()
	for unused in 50: view._process(0.0)
	check(view.read_request == 0 and view.write_request == 0 and debugger.retired.has(hidden_request) and debugger.sent.size() == sent_before and not view.is_processing(), "hidden Inspector has no pending subscription or further sends")
	view.show()
	bind(view, owner_plugin, model, "source-b")
	debugger.targets.clear()
	debugger.instances_changed.emit()
	check(not view.value_edit.editable and view.apply_button.disabled and view.confirmed_value == null and view._identity.is_empty(), "stop/disconnect clears temporary binding and disables live control")
	debugger.targets = {"73:world/a":target(),"74:world/a":target("second session")}
	view._target = ""
	view._target_keys.clear()
	bind(view, owner_plugin, model)
	check(view.target_picker.visible and view._target.is_empty() and not view.value_edit.editable, "multiple matching sessions require an explicit target choice")
	view.target_picker.select(2)
	view.target_picker.item_selected.emit(2)
	view.set_process(false)
	check(view._target == "74:world/a" and view.value_edit.editable, "compact target selector binds the explicitly chosen session")
	view._next_read = 0
	view._process(0.0)
	var stale_state: int = view.read_request
	var old_state_result: Dictionary = debugger.requests[stale_state].duplicate(true)
	old_state_result.merge({"success":true,"error":"","value_valid":true,"value":.1,"actual":identity()})
	debugger.targets[view._target].actuator_binding.identity.state_generation += 1
	debugger.instances_changed.emit()
	check(view.read_request == 0 and debugger.retired.has(stale_state), "same-revision native state replacement retires old reads before a reply")
	debugger.actuator_result.emit(old_state_result)
	check(view.confirmed_value == null, "old state generation cannot refill the temporary control UI")
	model.token = "new-pending-source"
	debugger.instances_changed.emit()
	check(not view.value_edit.editable and view._identity.is_empty(), "new source without the matching committed certificate disables live controls")
	var signals_before: int = debugger.actuator_result.get_connections().size()
	view.queue_free()
	await plugin.get_tree().process_frame
	check(debugger.actuator_result.get_connections().is_empty() and debugger.instances_changed.get_connections().is_empty() and signals_before <= 1, "retiring detail disconnects both debugger subscriptions")
	model.token = "current-source"
	debugger.targets = {"73:world/a":target()}
	var parent_form := Inspector.new()
	parent_form.plugin = owner_plugin
	host.add_child(parent_form)
	var retiring_view := Details.new()
	parent_form.add_child(retiring_view)
	parent_form.live_section = retiring_view
	bind(retiring_view, owner_plugin, model)
	submit(retiring_view, ".2")
	var closing_request: int = retiring_view.write_request
	var closing_result: Dictionary = debugger.requests[closing_request].duplicate(true)
	closing_result.merge({"success":true,"error":"","value_valid":true,"value":.2,"actual":identity()})
	var close_sent: int = debugger.sent.size()
	parent_form._projection_retiring(null)
	retiring_view.apply_button.pressed.emit()
	retiring_view.value_edit.text_submitted.emit(".8")
	retiring_view._process(0.0)
	debugger.actuator_result.emit(closing_result)
	check(retiring_view._closed and retiring_view.read_request == 0 and retiring_view.write_request == 0 and not retiring_view.is_processing(), "parent projection retirement permanently closes its live helper before focus loss")
	check(debugger.sent.size() == close_sent and debugger.requests.is_empty() and debugger.actuator_result.get_connections().is_empty() and debugger.instances_changed.get_connections().is_empty(), "queued obsolete Apply/text/result cannot reconnect or send after collection retirement")
	await plugin.get_tree().process_frame

	# Exercise the actual production capture validator with a pending request;
	# these deterministic delivery permutations are not a claimed F5 transport.
	var capture := Debugger.new()
	capture.worlds = {"73:test-world":{"id":"test-world","session":73}}
	var requested := {"schema":1,"request":901,"op":"write","target":identity(),"actuator_id":"source-a","value":.25}
	requested.target.merge({"world":"test-world","instance":"test-instance","key":"73:test-world/test-instance"})
	capture.actuator_requests[901] = {"session":73,"world":"test-world","request":requested.duplicate(true),"sent_at":Time.get_ticks_msec()}
	var good: Dictionary = requested.duplicate(true)
	good.merge({"success":true,"error":"","actual":identity(),"value_valid":true,"value":.25})
	var captured := []
	capture.actuator_result.connect(func(result): captured.append(result.duplicate(true)))
	for permutation in ["foreign-session", "foreign-world", "foreign-target", "wrong-source", "wrong-operation", "malformed-actual"]:
		var incoming: Dictionary = good.duplicate(true)
		var session := 73
		var world_id := "test-world"
		match permutation:
			"foreign-session": session = 74
			"foreign-world": world_id = "other-world"
			"foreign-target": incoming.target.instance = "other-instance"
			"wrong-source": incoming.actuator_id = "source-b"
			"wrong-operation": incoming.op = "read"
			"malformed-actual": incoming.actual = {}
		capture._capture("mujoco_author:actuator_result", [{"id":world_id,"result":incoming}], session)
		check(capture.actuator_requests.has(901) and captured.is_empty(), "production capture rejects delayed/mismatched delivery " + permutation)
	capture._capture("mujoco_author:actuator_result", [{"id":"test-world","result":good}], 73)
	check(not capture.actuator_requests.has(901) and captured.size() == 1 and captured[0].value == .25, "production capture accepts exactly the outstanding trusted-session request")
	capture._capture("mujoco_author:actuator_result", [{"id":"test-world","result":good}], 73)
	check(captured.size() == 1, "duplicate acknowledgement cannot complete twice")
	capture.worlds.clear()
	capture.actuator_requests[902] = {"session":73,"world":"test-world","request":requested.duplicate(true),"sent_at":Time.get_ticks_msec() - 3100}
	capture.actuator_requests[902].request.request = 902
	capture.poll(0.0)
	check(not capture.actuator_requests.has(902) and captured.size() == 2 and not captured[-1].success and not captured[-1].value_valid and not captured[-1].error.is_empty(), "lost reply has a bounded explicit timeout without a fabricated value")
	capture = null
	host.queue_free()
	owner_plugin.free()
	debugger = null
	await plugin.get_tree().process_frame
	var report := {"checks":checks,"failed":failures.size(),"failures":failures,"evidence":evidence}
	FileAccess.open("res://ui-results.json", FileAccess.WRITE).store_string(JSON.stringify(report, "  "))
	print("ACTUATOR_LIVE_UI_RESULT ", JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures}))
	plugin.get_tree().quit(0 if failures.is_empty() else 1)
