extends SceneTree
## Read the saved canonical scene without instantiating its gameplay scripts.
## Compile its source once, and exercise preparation only on private robot data.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Actuation = preload("res://g1_actuation.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const URDF := "res://assets/robots/unitree_g1/g1_29dof_mode_18/g1_29dof_mode_18.urdf"
var checks: Array[Dictionary] = []

func check(value: bool, message: String) -> bool:
	checks.append({"name":message, "passed":value})
	if not value: printerr("G1_STRUCTURE_FAIL ", message)
	return value

func encode(value: Variant) -> Variant:
	if value is Transform3D:
		return {"origin":encode(value.origin), "basis":[encode(value.basis.x), encode(value.basis.y), encode(value.basis.z)]}
	if value is Vector3: return [value.x, value.y, value.z]
	if value is Dictionary:
		var result := {}
		for key in value: result[str(key)] = encode(value[key])
		return result
	if value is Array or value is PackedFloat64Array or value is PackedFloat32Array:
		var result := []
		for item in value: result.append(encode(item))
		return result
	return value

func finite(value: Variant) -> bool:
	if value is float: return is_finite(value)
	if value is Dictionary:
		for item in value.values():
			if not finite(item): return false
	if value is Array:
		for item in value:
			if not finite(item): return false
	return true

func saved_source() -> Dictionary:
	var packed: PackedScene = load("res://G1.tscn")
	if not check(packed != null, "actual saved G1 scene loads"): return {}
	var state := packed.get_state()
	var design: Resource
	var worlds := []
	var models := []
	var collections := {}
	for index in state.get_node_count():
		var properties := {}
		for field in state.get_node_property_count(index):
			properties[str(state.get_node_property_name(index, field))] = state.get_node_property_value(index, field)
		var path := str(state.get_node_path(index))
		var script: Variant = properties.get("script")
		if not script is Script: continue
		if script.resource_path.ends_with("/runtime_world.gd"):
			worlds.append(path)
			check(properties.get("canonical_authoring", false), "saved World explicitly uses canonical authoring")
			design = properties.get("world_design")
		if script.resource_path.ends_with("/model_instance.gd"):
			models.append({"path":path, "name":str(state.get_node_name(index)), "group_id":properties.get("group_id", ""),
				"instance_id":properties.get("design_instance_id", "")})
			check(not properties.has("design"), "Model stores no independent design: " + path)
		if script.resource_path.ends_with("/actuators_node.gd"):
			var parent := path.get_base_dir()
			collections[parent] = int(collections.get(parent, 0)) + 1
	check(worlds.size() == 1 and design != null, "one saved World source authority")
	if design == null: return {}
	check(models.size() == design.groups.size() and models.size() == 2, "saved floor and G1 group views are preserved")
	check(collections.size() == models.size(), "one aggregate parent per Model")
	for model in models:
		check(collections.get(model.path, 0) == 1, "one saved actuator collection: " + model.path)
		check(design.groups.has(model.group_id) and not model.instance_id.is_empty(), "saved Model group and instance identity: " + model.path)
	return {"design":design, "groups":models, "node_count":state.get_node_count()}

func helper_checks() -> void:
	var document: RefCounted = ClassDB.instantiate("MjEditorDocument")
	if not check(document.import_g1(URDF, true, true), "actual pinned free-base relaxed G1 import: " + str(document.get_error())): return
	var native: Array = document.inspect().entities
	var converted: Dictionary = Author.from_native_document(document)
	if not check(converted.error.is_empty(), "private imported robot converts to author data"): return
	var robot: Resource = converted.design
	check(robot.groups.is_empty() and robot.actuators().is_empty(), "helper receives a private robot before canonical merge")
	var initial: Dictionary = robot.author_snapshot()
	var joint: Dictionary
	for item in robot.entities():
		if item.kind == "joint" and item.name == "left_hip_pitch_joint": joint = item
	if not check(not joint.is_empty(), "private robot has expected posture target"): return
	robot.initial_pose[joint.id] = [0.125]
	var posed: Dictionary = robot.author_snapshot()
	if not check(Actuation.add_position_drives(robot, native, URDF).is_empty(), "private helper creates 29 position drives"): return
	check(robot.actuators().size() == 29 and robot.initial_controls.size() == 29, "helper creates 29 distinct records and saved targets")
	var generated: Dictionary = robot.author_snapshot()
	var physical: Dictionary = generated.duplicate(true)
	physical.tree.children = physical.tree.children.filter(func(item): return item.tag != "actuator")
	physical.initial_controls = posed.initial_controls.duplicate(true)
	physical.revision = posed.revision
	check(physical == posed, "helper preserves every other source/pose/dependency/provenance field")
	var identity := Actuation.source_id("left_hip_pitch_joint_position")
	check(robot.initial_controls.get(identity) == 0.125, "new initial target follows actual nonzero authored posture")
	check(Actuation.add_position_drives(robot, native, URDF).is_empty() and robot.author_snapshot() == generated, "repeat helper preserves IDs/values/revision exactly")
	# An existing tuned drive and saved target are source authority on reapplication.
	Xml.find(robot.tree, identity).attrs.kp = "12"
	robot.initial_controls[identity] = 0.02
	var tuned: Dictionary = robot.author_snapshot()
	check(Actuation.add_position_drives(robot, native, URDF).is_empty() and robot.author_snapshot() == tuned, "repeat preparation retains existing tuning and saved control")
	var conflicting := Author.new()
	check(conflicting.restore_author(initial).is_empty(), "private conflict fixture restores")
	Xml.section(conflicting.tree, "actuator", true).children.append({"id":Xml.uuid(), "tag":"motor", "attrs":{
		"name":"left_hip_pitch_joint_position", "joint":"left_hip_pitch_joint"}, "children":[]})
	var before: Dictionary = conflicting.author_snapshot()
	check(not Actuation.add_position_drives(conflicting, native, URDF).is_empty() and conflicting.author_snapshot() == before, "conflicting family/name refuses atomically")
	var collision := Author.new()
	check(collision.restore_author(initial).is_empty(), "private ID collision fixture restores")
	Xml.section(collision.tree, "worldbody").id = identity
	before = collision.author_snapshot()
	check(not Actuation.add_position_drives(collision, native, URDF).is_empty() and collision.author_snapshot() == before, "source-ID collision refuses atomically")
	var malformed := Author.new()
	check(malformed.restore_author(initial).is_empty(), "private native-identity fixture restores")
	var duplicate: Array = native.duplicate(true)
	for item in native:
		if item.kind == "joint" and item.properties.type == "hinge":
			duplicate.append(item.duplicate(true)); break
	before = malformed.author_snapshot()
	check(not Actuation.add_position_drives(malformed, duplicate, URDF).is_empty() and malformed.author_snapshot() == before, "duplicate native joint refuses atomically")
	DirAccess.make_dir_recursive_absolute("res://tampered")
	var tampered := "res://tampered/" + URDF.get_file()
	var file := FileAccess.open(tampered, FileAccess.WRITE)
	file.store_string(FileAccess.get_file_as_string(URDF) + "\n")
	file.close()
	check(not Actuation.add_position_drives(malformed, native, tampered).is_empty() and malformed.author_snapshot() == before, "changed URDF bytes refuse before source mutation")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var output := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture-dir="): output = arg.trim_prefix("--capture-dir=")
	if not check(not output.is_empty(), "explicit private capture output"): quit(1); return
	DirAccess.make_dir_recursive_absolute(output)
	var saved := saved_source()
	if saved.is_empty(): quit(1); return
	var design: Resource = saved.design
	var before: Dictionary = design.author_snapshot()
	var document: RefCounted = ClassDB.instantiate("MjEditorDocument")
	var xml: String = design.worker_xml()
	if not check(document.compile_author(xml, design.native_initial_pose(), design.native_mesh_options(), design.native_initial_controls()), "current canonical World source compiles: " + str(document.get_error())):
		quit(1); return
	var native: Dictionary = document.inspect()
	var snapshot: Dictionary = document.snapshot()
	var scalar := 0
	var free := 0
	for item in native.entities:
		if item.kind == "joint":
			if item.properties.type == "free": free += 1
			if item.properties.type == "hinge": scalar += 1
	check(scalar == 29 and free == 1, "current source retains 29 hinges and one free base")
	check(design.actuators().size() == 29 and design.initial_controls.size() == 29, "current source retains 29 drives and saved targets")
	check(snapshot.state.qpos.size() == 36 and snapshot.state.qvel.size() == 35 and snapshot.state.ctrl.size() == 29 and snapshot.state.act.is_empty(), "current source native state dimensions")
	check(finite(encode(native)) and finite(encode(snapshot.state)), "native source/state observations are finite")
	check(design.author_snapshot() == before, "native source qualification does not mutate saved author data")
	check(document.save_compiled(output.path_join("source.mjb")), "save actual-source native structural model")
	helper_checks()
	var capture := {"source_xml":xml, "author":before, "groups":saved.groups, "node_count":saved.node_count,
		"initial_pose":design.native_initial_pose(), "initial_controls":design.native_initial_controls(), "native":native, "snapshot":snapshot,
		"checks":checks, "scope":"source_structure_and_private_preparation", "full_acceptance":false}
	var file := FileAccess.open(output.path_join("capture.json"), FileAccess.WRITE)
	file.store_string(JSON.stringify(encode(capture), "\t", false, true)); file.close()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("G1_ACTUATOR_STRUCTURE_RESULT ", JSON.stringify({"checks":checks.size(), "failed":failed, "full_acceptance":false}))
	quit(1 if failed else 0)
