extends "res://runtime_acceptance.gd"
## Necessary F6 regression: certificate and every staged input must describe
## the same frozen version, including after callers mutate nested Dictionaries.

func source(snapshot: Dictionary, prefix: String) -> Dictionary:
	for item in snapshot.get("sources", []):
		if item.get("prefix", "") == prefix: return item
	return {}

func run() -> void:
	world = load("res://GuiAuthor.tscn").instantiate()
	root.add_child(world)
	if not check(await ready(), "ownership fixture reaches committed native readiness"):
		await cleanup()
		return
	first = world.get_node("First")
	second = world.get_node("Second")
	var author_before: Dictionary = first.design.author_snapshot()
	var native_before: Dictionary = first.state()
	var neighbor_before: Dictionary = second.state()
	var binding_before: Dictionary = first.committed_actuator_binding()
	var definition: Dictionary = first.author_definition()
	var expected: Dictionary = definition.duplicate(true)
	var prefix := "import_" + str(first.model_rid.get_id()) + "_"
	var admitted: RID = PhysicsServer3D.call("scene_stage_author_model", world.space, first.model_rid, definition)
	check(admitted == first.model_rid, "stage actual complete definition with its matching source certificate")
	# No yield occurs between admission and these mutations. The native async
	# snapshot has not observed/compiled the candidate yet.
	definition.initial["hinge"] = [.73]
	definition.initial_controls["motor_h"] = .67
	definition.mesh_options["caller-only-mesh"] = {"octree_maxdepth":7}
	definition.pose.origin.x += 90.0
	for entity in definition.entities:
		if entity.kind == "joint" and entity.name == "hinge": entity.attrs.axis = "1 0 0"
	definition.actuator_source.token = "caller-corrupted-token"
	definition.actuator_source.roster[0].name = "caller-corrupted-name"
	var staged: Dictionary = PhysicsServer3D.call("scene_async_snapshot", world.space)
	var staged_source := source(staged, prefix)
	check(not staged_source.is_empty() and not staged.has("error"), "actual async snapshot exists for the admitted source")
	check(staged_source.get("initial", {}) == expected.initial, "post-stage initial-pose mutation cannot enter the native candidate")
	check(staged_source.get("initial_controls", {}) == expected.initial_controls, "post-stage control mutation cannot enter the native candidate")
	check(staged_source.get("mesh_options", {}) == expected.mesh_options, "post-stage mesh-option mutation cannot enter the native candidate")
	check(staged_source.get("pose") == expected.pose and staged_source.get("xml") == expected.xml, "post-stage placement/XML remain the exact certificate input")
	check(not staged.get("reset", {}).has(prefix + "hinge"), "post-stage entity attrs cannot fabricate an axis migration/reset")
	check(first.state() == native_before and second.state() == neighbor_before, "snapshot preparation changes no current native instance state")
	var first_snapshot := staged.duplicate(true)
	# Mutate the outgoing transport object as well. Native retained source and
	# the independently returned next snapshot must stay at the admitted version.
	staged_source.initial["hinge"] = [.81]
	staged_source.initial_controls["motor_h"] = -.83
	staged_source.mesh_options["transport-only-mesh"] = {"octree_maxdepth":8}
	staged_source.pose.origin.x -= 80.0
	staged_source.runtime_drives["transport-only-drive"] = {"control":.9}
	staged.aliases[prefix + "hinge"] = "transport-only-alias"
	staged.reset[prefix + "hinge"] = true
	var repeated: Dictionary = PhysicsServer3D.call("scene_async_snapshot", world.space)
	var repeated_source := source(repeated, prefix)
	check(repeated_source.get("initial", {}) == expected.initial and repeated_source.get("initial_controls", {}) == expected.initial_controls, "mutating returned state/control containers cannot alter native staged inputs")
	check(repeated_source.get("mesh_options", {}) == expected.mesh_options and repeated_source.get("runtime_drives", {}).is_empty(), "mutating returned option/drive containers cannot alter native staged inputs")
	check(repeated_source.get("pose") == expected.pose and repeated_source.get("xml") == expected.xml, "independent outgoing snapshot retains admitted placement/XML")
	check(repeated.get("aliases", {}) == first_snapshot.get("aliases", {}) and repeated.get("reset", {}) == first_snapshot.get("reset", {}), "transport mutation cannot corrupt native migration/reset maps")
	check(first.state() == native_before and second.state() == neighbor_before and first.design.author_snapshot() == author_before, "outgoing mutation never writes current physics or saved source")
	check(await ready(), "normal isolated compiler commits the retained original staged version")
	var committed: Dictionary = first.committed_actuator_binding()
	check(committed.ready and committed.identity.source_token == binding_before.identity.source_token and committed.actuators == binding_before.actuators, "successful native commit preserves the original certificate and source roster")
	check(committed.identity.mapping_generation > binding_before.identity.mapping_generation, "actual model publication still advances its mapping generation")
	await command("reset_initial")
	var reset: Dictionary = first.state()
	check(absf(float(reset.controls.motor_h) - Fixtures.INITIAL.motor_h) <= 1e-12 and absf(float(reset.joints.hinge.qpos[0])) <= 1e-12, "reset_initial uses admitted original control/pose rather than either caller mutation")
	check(reset.joints.hinge.axis.is_equal_approx(native_before.joints.hinge.axis), "actual native joint axis stays at admitted source semantics")
	check(first.design.author_snapshot() == author_before and second.design.author_snapshot() == author_before, "native ownership checks preserve both saved designs")
	evidence.append({"original_source_token":binding_before.identity.source_token,"committed_source_token":committed.identity.source_token,"original_staged_source":source(first_snapshot, prefix),"independent_staged_source":repeated_source,"before":binding_before.identity,"after":committed.identity})
	await cleanup()

func finish() -> void:
	FileAccess.open("res://ownership-results.json", FileAccess.WRITE).store_string(JSON.stringify(report_value({"checks":checks,"failed":failures.size(),"failures":failures,"evidence":evidence}), "  ", false, true))
	print("ACTUATOR_LIVE_OWNERSHIP_RESULT ", JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures}))
	quit(0 if failures.is_empty() else 1)
