extends SceneTree
## Focused canonical runtime smoke. Native image/GUI acceptance is user-owned.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Layout = preload("res://addons/godot_mujoco/model/world_layout.gd")
const Presets = preload("res://addons/mujoco_editor/control_presets.gd")
var checks := 0
var failures := []
var world: Node3D

func _initialize() -> void: call_deferred("run")
func check(value: bool, label: String) -> bool:
	checks += 1
	if not value: failures.append(label); printerr("FAIL ", label)
	return value
func wait_for(predicate: Callable, seconds := 30.0) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < until:
		if predicate.call(): return true
		await process_frame
	return false
func ready() -> bool:
	return await wait_for(func(): return world.author_started and world.command_request == 0 and world.info().get("compile_status") == "ready" and not world.views_pending)
func merge(design: Resource, source: Resource, label: String, placement: Transform3D) -> void:
	var candidate := Merge.resolve(Merge.plan(design, source, {"label":label, "placement":placement}))
	if check(candidate.error.is_empty(), "source merge " + label): check(design.restore_author(candidate.after).is_empty(), "restore merged " + label)
func finish() -> void:
	print("MJCF_NATIVE_RESULT ", JSON.stringify({"checks":checks, "failed":failures.size(), "failures":failures}))
	quit(0 if failures.is_empty() else 1)

func run() -> void:
	var legacy := World.new()
	check(legacy.author_group_views().is_empty(), "legacy World returns an explicitly typed empty group view list")
	legacy.free()
	if not check(PhysicsServer3D.has_method("scene_stage_author_document"), "current native canonical entry is loaded"): finish(); return
	var design: Resource = Author.from_xml('<mujoco><compiler angle="radian"/><asset><texture name="sky" type="skybox" builtin="gradient" rgb1=".1 .2 .3" rgb2=".3 .4 .5" width="16" height="96"/></asset><visual><headlight active="0"/></visual><worldbody><geom name="g0" type="plane" size="0 0 .1"/><light name="world_light" directional="true" dir="0 0 -1"/></worldbody></mujoco>').design
	var source: Resource = Author.from_xml('<mujoco><compiler angle="radian"/><worldbody><body name="rig" pos="0 0 1"><freejoint name="root_free"/><geom name="base" type="sphere" size=".1" mass="1"/><body name="arm" pos="0 0 .3"><joint name="joint" type="hinge" axis="0 1 0" range="-1 1" damping=".1"/><geom name="ball" type="sphere" size=".1" mass="1"/></body></body><light name="lamp" directional="true" dir="0 0 -1"/></worldbody><actuator><position name="joint_position" joint="joint" kp="10" kv="1"/></actuator></mujoco>').design
	for entity in source.entities():
		if entity.kind == "joint" and entity.name == "root_free": source.initial_pose[entity.id] = [0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0]
	merge(design, source, "First", Transform3D(Basis.IDENTITY, Vector3(1, 0, 0)))
	var absent: Resource = source.fork(); absent.initial_pose.clear()
	merge(design, absent, "Second", Transform3D(Basis.IDENTITY, Vector3(-1, 0, 0)))
	world = World.new(); world.name = "World"; world.start_paused = true
	check(world.configure_author_document(design).is_empty(), "configure one canonical World")
	world.transform = Transform3D(Basis(Vector3.UP, .3), Vector3(3, 0, 2))
	var obstacle := RigidBody3D.new(); obstacle.name = "OrdinaryBody"; obstacle.position = Vector3(0, 3, 4)
	var shape := CollisionShape3D.new(); shape.shape = BoxShape3D.new(); obstacle.add_child(shape); world.add_child(obstacle)
	root.add_child(world)
	if not check(await ready(), "two groups and ordinary body reach one native commit: " + str(world.info())):
		world.queue_free(); await process_frame; finish(); return
	check(world.info().ngeom == 6, "canonical geoms appear once plus ordinary physics")
	check(world.info().nlight == 3 and world.info().ntex == 1 and not world.info().headlight_active, "one authored sky and all distinct lights retain native initial appearance")
	var first: Node = world.get_node("First"); var second: Node = world.get_node("Second")
	check(first.model_rid.is_valid() and second.model_rid.is_valid() and first.model_rid != second.model_rid, "groups publish independent committed handles")
	check(first.state().joints.has("joint") and second.state().joints.has("joint"), "group state retains original joint aliases")
	check(first.state().controls.size() == 1 and second.state().controls.size() == 1, "group controls exclude foreign actuators")
	check(first.set_control("joint_position", .3) and second.set_control("joint_position", -.2), "same local actuator names resolve independently")
	check(is_equal_approx(first.state().controls.joint_position, .3) and is_equal_approx(second.state().controls.joint_position, -.2), "scalar controls keep each group's value")
	var source_before: Dictionary = world.world_design.author_snapshot()
	var binding: Dictionary = first.committed_actuator_binding()
	check(binding.ready and binding.identity.group_id == first.group_id and binding.actuators.size() == 1, "checked actuator binding has exact canonical scope")
	var actuator_id: String = binding.actuators.keys()[0]
	var request := {"schema":1, "request":1, "op":"write", "actuator_id":actuator_id, "value":.42, "target":binding.identity.duplicate(true)}
	request.target.merge({"key":"native-smoke", "world":world.author_live_id, "instance":first.live_id})
	var response: Dictionary = first.live_actuator_request(request)
	check(response.success and response.value_valid and is_equal_approx(response.value, .42), "source-ID checked write addresses the canonical group")
	check(is_equal_approx(second.state().controls.joint_position, -.2), "checked write preserves the other group")
	check(world.world_design.matches_author_snapshot(source_before), "runtime writes do not modify maintained source")
	var document: RefCounted = ClassDB.instantiate("MjEditorDocument")
	check(document.compile_author(design.worker_xml(), design.native_initial_pose(), design.native_mesh_options(), design.native_initial_controls()), "private complete source compiles for scoped preset")
	var preset := Presets.capture(document, first.runtime_group_descriptor())
	check(not preset.has("error") and preset.drives.size() == 1 and preset.drives.has("joint_position"), "preset capture contains only the selected group's local actuator")
	if not preset.has("error"):
		preset.drives.joint_position.kp = 11.0; preset.drives.joint_position.control = .42
		check(first.request_control_preset(preset, first.state().property_revision), "canonical scoped preset is accepted")
		check(await wait_for(func(): return first.edit_request == 0), "canonical scoped preset completes")
		check(first.last_preset_result.get("success", false) and is_equal_approx(first.state().actuator_parameters.joint_position.gain, 11), "scoped preset changes the selected native drive")
		check(is_equal_approx(second.state().actuator_parameters.joint_position.gain, 10) and is_equal_approx(second.state().controls.joint_position, -.2), "scoped preset preserves the other native group")
	document = null
	var expected_first: Vector3 = Xml.source_vector(world.global_transform * Xml.mj_vector(Vector3(1, 0, 1)))
	var expected_second: Vector3 = Xml.source_vector(world.global_transform * Xml.mj_vector(Vector3(-1, 0, 1)))
	var q1: PackedFloat64Array = first.state().joints.root_free.qpos; var q2: PackedFloat64Array = second.state().joints.root_free.qpos
	check(Vector3(q1[0], q1[1], q1[2]).distance_to(expected_first) < .00001, "explicit free pose receives group and World placement once")
	check(Vector3(q2[0], q2[1], q2[2]).distance_to(expected_second) < .00001, "absent free override uses World-placed canonical qpos0")
	var original_handle: RID = first.model_rid
	var old_property: int = first.state().property_revision
	var layout := Layout.capture(world)
	check(not layout.models[0].has("author") and layout.has("world_author"), "live layout carries one author source")
	world.editor_connected = true
	Xml.section(Xml.section(layout.world_author.tree, "visual"), "headlight").attrs.active = "1"
	layout.world_author.revision += 1
	world.stage_editor_layout(layout)
	check(first.model_rid == original_handle and first.state().controls.joint_position == .42, "staging retains committed handle and controls")
	check(await ready(), "appearance live candidate commits and waits paused")
	check(first.model_rid == original_handle and first.state().property_revision == old_property, "appearance update keeps group handle and property revision")
	check(is_equal_approx(first.state().controls.joint_position, .42) and is_equal_approx(second.state().controls.joint_position, -.2), "appearance commit preserves compatible live controls")
	check(world.info().headlight_active and is_equal_approx(first.state().actuator_parameters.joint_position.gain, 11), "headlight source update preserves the temporary scoped drive")
	check(world.info().paused and world.manual_resume_required, "live update requires manual continue")
	var valid_revision: int = world.info().revision
	var invalid := Layout.capture(world)
	for element in Xml.walk(invalid.world_author.tree):
		if element.tag == "geom" and element.attrs.get("type") == "sphere": element.attrs.size = "-1"; break
	invalid.world_author.revision += 1
	world.stage_editor_layout(invalid)
	check(await wait_for(func(): return world.info().get("compile_status") == "failed"), "invalid native candidate reports failure")
	check(world.info().revision == valid_revision and first.model_rid == original_handle and is_equal_approx(first.state().controls.joint_position, .42), "failed candidate retains committed native world, handles and controls")
	world.queue_free(); await process_frame; await process_frame
	world = World.new(); world.name = "WorldOnly"; world.start_paused = true
	var minimal: Resource = Author.from_xml('<mujoco><worldbody><geom name="floor" type="plane" size="0 0 .1"/><light name="fixed" directional="true"/><body name="multi_body" pos="2 0 1"><joint name="multi_joint"/><geom type="sphere" size=".1"/></body></worldbody><actuator><pid name="multi" joint="multi_joint" kp="1" kv=".1" input="pos vel"/><motor name="neighbor" joint="multi_joint"/></actuator></mujoco>').design
	check(world.configure_author_document(minimal).is_empty(), "canonical empty-group World is explicit")
	root.add_child(world)
	check(await ready(), "World-only source composes without Model handles")
	check(world.info().nactuator == 2 and world.info().nu == 3, "native record count differs from control count in a legal PID fixture")
	check(PhysicsServer3D.call("scene_set_actuator", world.space, world.canonical_document_rid, "neighbor", .25), "scalar neighbor resolves its explicit control address after a multi-input record")
	var multi_state: Dictionary = PhysicsServer3D.call("scene_state", world.space, world.canonical_document_rid)
	check(multi_state.controls.multi.size() == 2 and is_equal_approx(multi_state.controls.neighbor, .25), "multi-input snapshots and neighboring scalar remain separate")
	check(not PhysicsServer3D.call("scene_set_actuator", world.space, world.canonical_document_rid, "multi", .1), "scalar API refuses a multi-input record")
	world.editor_connected = true
	var multi_layout := Layout.capture(world); multi_layout.world_author.revision += 1
	world.stage_editor_layout(multi_layout)
	check(await ready(), "multi-input source survives canonical snapshot and live replacement")
	check(is_equal_approx(PhysicsServer3D.call("scene_state", world.space, world.canonical_document_rid).controls.neighbor, .25), "latest-control transfer preserves the addressed scalar neighbor")
	var hit: Dictionary = world.get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(0, 2, 0), Vector3(0, -2, 0)))
	check(hit.get("collider_id") == world.get_instance_id(), "world-body geom query belongs to the World")
	world.queue_free(); await process_frame; await process_frame
	await inherited_coordinates_and_drives()
	await discarded_visual_bindings()
	finish()

func inherited_coordinates_and_drives() -> void:
	var design: Resource = Author.from_xml('<mujoco><worldbody/></mujoco>').design
	var source: Resource = Author.from_xml('<mujoco><compiler angle="radian"/><option gravity="0 0 0"/><default><joint axis="0 1 0" damping=".1"/><position kp="10" kv="1"/></default><worldbody><body name="link" pos="0 0 1"><joint name="hinge" range="-1 1"/><geom type="sphere" size=".1" mass="1"/></body></worldbody><actuator><position name="drive" joint="hinge"/></actuator></mujoco>').design
	for actuator in source.actuators(): source.initial_controls[actuator.id] = .1
	merge(design, source, "Defaults", Transform3D.IDENTITY)
	world = World.new(); world.name = "InheritedFields"; world.start_paused = true
	check(world.configure_author_document(design).is_empty(), "configure inherited-physics canonical fixture")
	root.add_child(world)
	if not check(await ready(), "inherited-physics fixture reaches its committed world"):
		world.queue_free(); await process_frame; await process_frame; return
	var model: Node = world.get_node("Defaults")
	var document: RefCounted = ClassDB.instantiate("MjEditorDocument")
	check(document.compile_author(design.worker_xml(), design.native_initial_pose(), design.native_mesh_options(), design.native_initial_controls()), "compile inherited source for a temporary scoped drive")
	var preset := Presets.capture(document, model.runtime_group_descriptor())
	check(not preset.has("error"), "capture inherited-physics scoped preset")
	if not preset.has("error"):
		preset.drives.drive.kp = 11.0; preset.drives.drive.control = .4
		check(model.request_control_preset(preset, model.state().property_revision), "temporary gain applies over inherited source default")
		check(await wait_for(func(): return model.edit_request == 0) and model.last_preset_result.get("success", false), "temporary inherited gain completes")
	document = null
	world.editor_connected = true
	var layout := Layout.capture(world)
	for element in Xml.walk(layout.world_author.tree):
		if element.tag == "joint" and element.attrs.has("axis") and Xml.parent(layout.world_author.tree, element.id).tag == "default": element.attrs.axis = "1 0 0"
	layout.world_author.revision += 1
	world.stage_editor_layout(layout)
	var staged: Dictionary = PhysicsServer3D.call("scene_async_snapshot", world.space)
	check(staged.get("reset", {}).get("joints", {}).has("hinge"), "inherited joint axis change resets that coordinate")
	check(await ready() and is_equal_approx(model.state().controls.drive, .1), "inherited coordinate change restores authored control instead of the held target")
	layout = Layout.capture(world)
	for element in Xml.walk(layout.world_author.tree):
		if element.tag == "position" and element.attrs.has("kp") and Xml.parent(layout.world_author.tree, element.id).tag == "default": element.attrs.kp = "12"
	layout.world_author.revision += 1
	world.stage_editor_layout(layout)
	staged = PhysicsServer3D.call("scene_async_snapshot", world.space)
	check(staged.get("reset", {}).get("actuators", {}).has("drive"), "inherited gain change retires the old compatible-drive override")
	check(await ready() and is_equal_approx(model.state().actuator_parameters.drive.gain, 12), "new inherited source gain is not masked by an older temporary preset")
	check(model.set_control("drive", .65), "hold a scalar target before source joint rename")
	layout = Layout.capture(world)
	for element in Xml.walk(layout.world_author.tree):
		if element.tag == "joint" and element.attrs.get("name") == "hinge": element.attrs.name = "hinge_renamed"
		if element.tag == "position" and element.attrs.get("joint") == "hinge": element.attrs.joint = "hinge_renamed"
	layout.world_author.revision += 1
	world.stage_editor_layout(layout)
	staged = PhysicsServer3D.call("scene_async_snapshot", world.space)
	check(not staged.get("reset", {}).get("joints", {}).has("hinge_renamed") and not staged.get("reset", {}).get("actuators", {}).has("drive"), "typed target IDs keep rename-only joints and drives compatible")
	check(await ready() and is_equal_approx(model.state().controls.drive, .65), "joint rename preserves the held control and original group alias")
	layout = Layout.capture(world)
	for element in Xml.walk(layout.world_author.tree):
		if element.tag == "body" and element.attrs.get("name") == "link": element.attrs.gravcomp = ".2"
	layout.world_author.revision += 1
	world.stage_editor_layout(layout)
	staged = PhysicsServer3D.call("scene_async_snapshot", world.space)
	check(not staged.get("reset", {}).get("joints", {}).has("hinge_renamed"), "ancestor non-coordinate physics changes do not reset a descendant pose")
	check(await ready() and is_equal_approx(model.state().controls.drive, .65), "ancestor non-pose update retains compatible control state")
	world.queue_free(); await process_frame; await process_frame

func discarded_visual_bindings() -> void:
	var design: Resource = Author.from_xml('<mujoco><compiler discardvisual="true"/><worldbody/></mujoco>').design
	var source: Resource = Author.from_xml('<mujoco><compiler discardvisual="true"/><worldbody><geom name="visual_only" type="sphere" size=".1" contype="0" conaffinity="0"/><geom name="referenced" type="sphere" size=".1" pos="1 0 0" contype="0" conaffinity="0"/><geom name="fluid" type="sphere" size=".1" pos="2 0 0" contype="0" conaffinity="0" fluidshape="ellipsoid"/><body name="rig" pos="0 0 1"><freejoint name="free"/><geom name="physical" type="sphere" size=".1" mass="1"/></body></worldbody><sensor><framepos name="position" objtype="geom" objname="referenced"/></sensor></mujoco>').design
	merge(design, source, "Discarded", Transform3D.IDENTITY)
	world = World.new(); world.name = "DiscardedVisuals"; world.start_paused = true
	check(world.configure_author_document(design).is_empty(), "configure standard discardvisual canonical source")
	root.add_child(world)
	if not check(await ready(), "compiler-discarded visual geoms do not invalidate group/native bindings"):
		world.queue_free(); await process_frame; await process_frame; return
	check(world.info().ngeom == 3, "native compiler drops only the unreferenced zero-mask nonfluid geom")
	var model: Node = world.get_node("Discarded")
	check(model.state().geoms.size() == 3, "committed group query contains only actual compiled geoms")
	var input: Dictionary = world._canonical_runtime.source(world, world.world_design)
	var optional := {}
	for item in input.entities:
		if item.kind == "geom": optional[item.name] = item.runtime_optional
	check(optional.get("visual_only", false) and not optional.get("referenced", true) and not optional.get("fluid", true) and not optional.get("physical", true), "optional membership follows collision, fluid and typed-reference retention rules")
	var source_before: Dictionary = world.world_design.author_snapshot()
	for missing_kind in ["geom", "body"]:
		var revision: int = world.info().revision
		var definition: Dictionary = world._canonical_runtime.definition(world, world.world_design, {model.group_id:model}, world.global_transform)
		definition.entities.append({"id":"missing_" + missing_kind, "kind":missing_kind, "name":"missing_" + missing_kind, "attrs":{"contype":"1", "conaffinity":"0"}, "runtime_optional":true})
		var admission: Dictionary = PhysicsServer3D.call("scene_stage_author_document", world.space, definition)
		check(admission.get("success", false), "missing-member candidate reaches private qualification: " + missing_kind)
		check(await wait_for(func(): return world.info().get("compile_status") == "failed"), "arbitrary missing member still rejects native publication: " + missing_kind)
		check(world.info().revision == revision and str(world.info().last_error).contains("missing_" + missing_kind) and world.world_design.matches_author_snapshot(source_before), "missing member keeps committed model/source intact: " + missing_kind)
		if missing_kind == "geom":
			world.editor_connected = true
			world.stage_editor_layout(Layout.capture(world))
			check(await ready(), "valid source recovers after a required-geom rejection")
	world.queue_free(); await process_frame; await process_frame
