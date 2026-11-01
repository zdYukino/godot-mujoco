extends SceneTree
const F = preload("res://fixtures.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Commands = preload("res://addons/godot_mujoco/model/author_commands.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
var checks: Array[Dictionary] = []

func check(ok: bool, label: String) -> void:
	checks.append({"name":label, "passed":ok})
	if not ok: print("FAIL ", label)

func apply(source: Resource, command: Dictionary) -> Dictionary:
	var before: Dictionary = source.author_snapshot()
	var result: Dictionary = Commands.execute(source, command)
	check(source.author_snapshot() == before, "pure candidate leaves source unchanged: " + str(command.op))
	check(result.get("error", "").is_empty() and result.has("after"), "candidate accepted: " + str(command))
	if result.has("after"): check(source.restore_author(result.after).is_empty(), "candidate snapshot restores")
	return result

func reject(source: Resource, command: Dictionary, label: String) -> void:
	var before: Dictionary = source.author_snapshot()
	var result: Dictionary = Commands.execute(source, command)
	check(not result.get("error", "").is_empty() and source.author_snapshot() == before, label)

func queries() -> void:
	var source := F.design()
	var stage: Dictionary = source.entity_snapshot()
	var inherited: Dictionary = F.actuator(source, "inherited")
	check(stage.actuators.size() == 12 and stage.actuators_by_id.size() == 12, "all source records have a separate stable-ID roster")
	check(stage.entities.size() == 9 and not stage.entities.any(func(item): return item.kind == "actuator"), "actuators never masquerade as physical entities")
	check(stage.is_read_only() and stage.actuators.is_read_only() and stage.actuators_by_id[inherited.id].attrs.is_read_only(), "actuator read stage is deeply immutable")
	var public: Array = source.actuators()
	public[0].attrs.name = "corrupted"; public.clear()
	var one: Dictionary = source.actuator(inherited.id)
	one.attrs["kp"] = "999"
	check(F.actuator(source, "motor_h").attrs.name == "motor_h" and not source.actuator(inherited.id).attrs.has("kp"), "public roster and record mutation cannot alter source")
	var missing: Dictionary = source.actuator("unknown")
	missing["name"] = "caller data"
	check(source.actuator("unknown").is_empty(), "unknown source ID returns independently owned empty data")
	var revision: int = source.revision
	Xml.find(source.tree, inherited.id).attrs.name = "alias_name"
	Xml.find(source.tree, inherited.id).attrs.joint = "slide"
	var current: Dictionary = source.entity_snapshot()
	check(source.revision == revision and current.epoch != stage.epoch and source.actuator(inherited.id).attrs.name == "alias_name", "same-revision mutable alias refreshes roster")
	check(stage.actuators_by_id[inherited.id].attrs.name == "inherited" and stage.actuators_by_id[inherited.id].attrs.joint == "hinge", "old actuator stage survives later alias mutations")
	var hinge: Dictionary = F.entity(source, "hinge")
	var slide: Dictionary = F.entity(source, "slide")
	check(source.joint_actuators(hinge.id).size() == 8 and source.joint_actuators(slide.id).size() == 4, "alias retarget refreshes compatibility relationships")
	var branch: Dictionary = source.author_snapshot()
	Xml.find(branch.tree, inherited.id).attrs.name = "restored_branch"
	check(source.restore_author(branch).is_empty() and source.revision == revision and source.actuator(inherited.id).attrs.name == "restored_branch", "same-revision source replacement refreshes actuator index")
	var invalid: Dictionary = branch.duplicate(true)
	Xml.find(invalid.tree, inherited.id).id = F.actuator(source, "motor_h").id
	check(not source.restore_author(invalid).is_empty() and source.author_snapshot() == branch, "duplicate source IDs fail without replacing accepted source")

func commands() -> void:
	var source := F.design()
	var hinge: Dictionary = F.entity(source, "hinge")
	var slide: Dictionary = F.entity(source, "slide")
	var motor: Dictionary = F.actuator(source, "motor_h")
	source.initial_controls[motor.id] = .25
	var before: Dictionary = source.author_snapshot()
	apply(source, {"op":"update_actuator", "id":motor.id, "name":"renamed_motor"})
	check(source.actuator(motor.id).attrs.name == "renamed_motor" and source.initial_controls[motor.id] == .25, "rename keeps source identity and initial control")
	check(Xml.section(source.tree, "sensor").children[0].attrs.actuator == "renamed_motor", "rename updates typed actuator references")
	apply(source, {"op":"update_actuator", "id":motor.id, "joint_id":slide.id})
	check(source.actuator(motor.id).attrs.joint == "slide", "rebind uses a current source joint ID")
	reject(source, {"op":"update_actuator", "id":motor.id, "type":"position"}, "type change requires an explicit replacement initial value")
	reject(source, {"op":"update_actuator", "id":motor.id, "type":"position", "initial_control":null}, "type change cannot remove and reinterpret the initial control")
	apply(source, {"op":"update_actuator", "id":motor.id, "type":"position", "initial_control":.1, "values":{"kp":2.0, "kv":.3}})
	check(source.actuator(motor.id).tag == "position" and source.initial_controls[motor.id] == .1, "conversion commits new family and control meaning together")
	var renamed: Dictionary = source.author_snapshot()
	check(source.restore_author(before).is_empty() and source.actuator(motor.id).tag == "motor", "Undo snapshot restores original shortcut and references")
	check(source.restore_author(renamed).is_empty() and source.actuator(motor.id).tag == "position", "Redo snapshot restores converted source")
	for kind in ["motor", "position", "velocity"]:
		for target in [hinge.id, slide.id]:
			var added := apply(source, {"op":"add_actuator", "type":kind, "joint_id":target, "initial_control":0.0})
			if not added.has("selected"): continue
			check(not source.actuator(added.selected).is_empty() and source.initial_controls.has(added.selected), "create supported family/target: " + kind + ":" + target)
			apply(source, {"op":"delete_actuator", "id":added.selected})
			check(source.actuator(added.selected).is_empty() and not source.initial_controls.has(added.selected), "delete retires source record and saved initial control")
	for target in ["missing", F.entity(source, "ball").id, F.entity(source, "hinge_shape").id]:
		reject(source, {"op":"add_actuator", "type":"motor", "joint_id":target}, "unknown, nonscalar or nonjoint target rejected: " + target)
	reject(source, {"op":"update_actuator", "id":motor.id, "name":"position_h"}, "duplicate actuator names rejected")
	reject(source, {"op":"add_actuator", "type":"motor", "joint_id":hinge.id, "name":"position_h"}, "explicit duplicate add name rejected")
	reject(source, {"op":"update_actuator", "id":"missing", "values":{"gear":2}}, "unknown actuator identity rejected")
	reject(source, {"op":"update_actuator", "id":motor.id, "initial_control":NAN}, "nonfinite initial control rejected")
	reject(source, {"op":"update_actuator", "id":motor.id, "values":{"ctrllimited":"maybe"}}, "invalid source limit state rejected")
	reject(source, {"op":"update_actuator", "id":motor.id, "values":{"ctrllimited":"true", "ctrlrange":[1, -1]}}, "reversed enabled range rejected atomically")
	reject(source, {"op":"update_actuator", "id":motor.id, "values":{"forcelimited":"true", "forcerange":[1, 1]}}, "degenerate enabled force range rejected atomically")
	reject(source, {"op":"update_actuator", "id":F.actuator(source, "filtered").id, "type":"velocity", "initial_control":0.0}, "hidden timeconst prevents lossy family conversion")
	reject(source, {"op":"update_actuator", "id":F.actuator(source, "explicit_ratio").id, "values":{"kv":.5}}, "explicit retained damping ratio conflicts atomically with kv")
	var filtered: Dictionary = F.actuator(source, "filtered")
	apply(source, {"op":"update_actuator", "id":filtered.id, "values":{"gear":-4.5, "kp":5}})
	check(Xml.numbers(source.actuator(filtered.id).attrs.gear) == PackedFloat64Array([-4.5,4,5,6,7,8]) and source.actuator(filtered.id).attrs.timeconst == ".02" and source.actuator(filtered.id).attrs.group == "2" and source.actuator(filtered.id).attrs.damping == ".1", "scalar gear edit preserves trailing gear and retained common/family attributes")
	apply(source, {"op":"update_actuator", "id":filtered.id, "values":{"kp":null}, "initial_control":null})
	check(not source.actuator(filtered.id).attrs.has("kp") and not source.initial_controls.has(filtered.id), "null removes local override without materializing a default")
	var legacy: Dictionary = F.actuator(source, "legacy")
	apply(source, {"op":"actuator", "id":hinge.id, "actuator_id":legacy.id, "values":{"kp":7.0}})
	check(source.actuator(legacy.id).tag == "intvelocity" and float(source.actuator(legacy.id).attrs.kp) == 7.0, "legacy intvelocity gain API remains available")
	var unchanged: Dictionary = source.author_snapshot()
	var deletion: Dictionary = Commands.execute(source, {"op":"delete_actuator", "id":motor.id})
	check(deletion.get("confirmation_required", false) and not deletion.get("impacts", []).is_empty() and source.author_snapshot() == unchanged, "dependent deletion waits for explicit confirmation and cancellation is inert")
	apply(source, {"op":"delete_actuator", "id":motor.id, "confirmed":true})
	check(not source.initial_controls.has(motor.id) and Xml.section(source.tree, "sensor").children.is_empty(), "confirmed actuator deletion cleans typed dependents and initial controls")
	var target_rename := apply(source, {"op":"rename", "id":hinge.id, "name":"renamed_hinge"})
	check(target_rename.has("after") and source.joint_actuators(hinge.id).all(func(item): return item.attrs.joint == "renamed_hinge"), "joint rename preserves actuator relationships")

func fixture_scene() -> void:
	var scene_root := Node3D.new(); scene_root.name = "GuiAuthor"
	var model := Model.new(); model.name = "Model"; model.design = F.design(F.GUI_XML)
	scene_root.add_child(model); model.owner = scene_root
	var collection: Node3D = model.ensure_actuators()
	check(collection is Collection and collection.owner == scene_root and collection.get_child_count() == 0, "offline preparation creates only one collection projection")
	var packed := PackedScene.new()
	check(packed.pack(scene_root) == OK and ResourceSaver.save(packed, "res://GuiAuthor.tscn") == OK, "prepare isolated graphical acceptance scene")
	scene_root.free()

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	queries(); commands(); fixture_scene()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_SOURCE_RESULT ", JSON.stringify({"checks":checks, "failed":failed}))
	quit(1 if failed else 0)
