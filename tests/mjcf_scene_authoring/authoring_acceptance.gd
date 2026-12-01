extends SceneTree
const F = preload("res://authoring_fixtures.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Commands = preload("res://addons/godot_mujoco/model/author_commands.gd")
const Fields = preload("res://addons/godot_mujoco/model/actuator_fields.gd")
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")

var checks: Array[Dictionary] = []

func check(ok: bool, message: String) -> void:
	checks.append({"name":message, "passed":ok})
	if not ok: print("FAIL ", message)

func apply(world: Node, group_id: String, command: Dictionary) -> Dictionary:
	var before: Dictionary = world.author_document().author_snapshot()
	var result: Dictionary = world.author_command_candidate(group_id, command)
	check(world.author_document().matches_author_snapshot(before), "candidate is private: " + command.op)
	check(result.get("error", "").is_empty() and result.has("after"), "source command accepted: " + str(command))
	if result.has("after"):
		check(F.valid_snapshot(result.after).is_empty(), "source command retains valid complete group memberships: " + command.op)
		world.restore_author_snapshot(result.after)
		check(world.author_document().matches_author_snapshot(result.after), "whole-document command restores once: " + command.op)
	return result

func reject(world: Node, scope: String, command: Dictionary, label: String) -> void:
	var before: Dictionary = world.author_document().author_snapshot()
	var result: Dictionary = world.author_command_candidate(scope, command)
	check(not result.get("error", "").is_empty() and world.author_document().matches_author_snapshot(before), label)

func value_only(value: Variant) -> bool:
	if value is Object: return false
	if value is Dictionary:
		for key in value:
			if not value_only(value[key]): return false
	if value is Array:
		for item in value:
			if not value_only(item): return false
	return true

func source_contracts(world: Node, other: Node) -> void:
	var document: Resource = world.author_document()
	var other_before: Dictionary = other.author_document().author_snapshot()
	var first: Node = world.author_group_view("group_a")
	var second: Node = world.author_group_view("group_b")
	check(world.canonical_authoring and world.author_document_host() == world and world.author_group_views().size() == 2,
		"explicit canonical World exposes exactly two group views")
	check(first.design == document and second.design == document and first.author_document_host() == world
		and second.author_document_host() == world, "all groups resolve one World source identity")
	first.design = F.source("rejected_group_authority")
	check(first.design == document and second.design == document and world.world_design == document,
		"canonical Model design assignment cannot create a divergent writable authority")
	var a: Dictionary = first.author_scope_snapshot()
	var b: Dictionary = second.author_scope_snapshot()
	check(a.document_id == document.document_id and a.group_id == "group_a" and b.group_id == "group_b",
		"group snapshots declare document and group identities")
	check(a.is_read_only() and a.entities.is_read_only() and a.actuators_by_id.is_read_only(), "group stages are deeply immutable")
	check(a.entities.size() == 8 and b.entities.size() == 8 and a.actuators.size() == 2 and b.actuators.size() == 2,
		"entity and Actuator rosters contain one group's source content")
	var a_drive: Dictionary = a.actuators.filter(func(item): return item.tag == "position")[0]
	var b_drive: Dictionary = b.actuators.filter(func(item): return item.tag == "position")[0]
	check(document.initial_controls.size() == 4 and document.initial_controls[a_drive.id] == .1 and document.initial_controls[b_drive.id] == .3,
		"World binding retains independent ID-keyed initial controls from both imports")
	check(a.by_id.keys().all(func(identity): return not b.by_id.has(identity))
		and a.actuators_by_id.keys().all(func(identity): return not b.actuators_by_id.has(identity)),
		"physical and Actuator source scopes are disjoint")
	var a_targets := Fields.targets(document, a)
	var b_targets := Fields.targets(document, b)
	check(a_targets.size() == 2 and b_targets.size() == 2
		and a_targets.all(func(item): return a.by_id.has(item.id))
		and b_targets.all(func(item): return b.by_id.has(item.id)), "Actuator joint target choices stay within each group")
	var ca: Node = first.ensure_actuators()
	var cb: Node = second.ensure_actuators()
	check(ca is Collection and cb is Collection and ca != cb and ca.collection_model() == first and cb.collection_model() == second,
		"each group has its own derived collection bound to the shared document")
	var selected_a: String = a.actuators.filter(func(item): return item.tag == "position")[0].id
	var foreign_actuator: String = b.actuators[0].id
	ca.select_actuator(selected_a)
	ca.select_actuator(foreign_actuator)
	check(ca.selected_id == selected_a and ca.selected_detail().id == selected_a, "foreign-group selection cannot replace the local source selection")
	var hinge_a := F.first(a, "joint", "hinge")
	var hinge_b := F.first(b, "joint", "hinge")
	var body_a := F.first(a, "body", "root")
	var body_b := F.first(b, "body", "root")
	reject(world, "group_a", {"op":"set", "id":hinge_b.id, "values":{"damping":9}}, "foreign-group physical command rejects before mutation")
	reject(world, "group_a", {"op":"update_actuator", "id":foreign_actuator, "name":"forbidden_foreign_edit"}, "foreign-group Actuator command rejects")
	reject(world, "group_a", {"op":"update_actuator", "id":selected_a, "joint_id":hinge_b.id}, "foreign-group Actuator retarget rejects")
	reject(world, "group_a", {"op":"reparent", "id":body_a.id, "parent_id":body_b.id}, "cross-group reparent rejects")
	reject(world, "missing_group", {"op":"rename", "id":hinge_a.id, "name":"invalid"}, "unknown group never becomes document-wide edit permission")
	for operation in ["set_group_pose", "duplicate_group", "delete_group", "rename_group"]:
		reject(world, "group_a", {"op":operation,"group_id":"group_b","transform":Transform3D.IDENTITY,"name":"foreign"},
			"foreign explicit %s target rejects within a granted group scope" % operation)
	var scope_before: Dictionary = document.author_snapshot()
	var scoped: Dictionary = world.author_command_candidate("group_a",
		{"op":"add_actuator","type":"motor","joint_id":hinge_a.id,"name":"scoped_new","initial_control":.15,"group_id":"group_b"})
	check(scoped.get("error","").is_empty() and scoped.has("after") and scoped.has("selected") and document.matches_author_snapshot(scope_before),
		"ordinary scoped candidate cannot use an unrelated group_id field as a new authority")
	if scoped.has("after") and scoped.has("selected"):
		check(scoped.after.groups.group_a.actuator_ids.has(scoped.selected)
			and not scoped.after.groups.group_b.actuator_ids.has(scoped.selected)
			and scoped.after.groups.group_b.actuator_ids.size() == scope_before.groups.group_b.actuator_ids.size()
			and scoped.after.groups.group_b.actuator_ids.all(func(identity): return scope_before.groups.group_b.actuator_ids.has(identity))
			and scoped.after.initial_controls.get(scoped.selected) == .15
			and F.valid_snapshot(scoped.after).is_empty(),
			"ordinary add assigns source/control membership to its bound group rather than command metadata")
	var before: Dictionary = document.author_snapshot()
	apply(world, "group_a", {"op":"rename", "id":hinge_a.id, "name":"renamed_hinge"})
	check(first.author_scope_snapshot().by_id[hinge_a.id].name == "renamed_hinge"
		and document.group_source_names("group_a")[hinge_a.id] == "renamed_hinge", "rename refreshes current names through stable canonical IDs")
	check(first.author_scope_snapshot().actuators_by_joint.has("renamed_hinge")
		and second.author_scope_snapshot().by_id[hinge_b.id].name == hinge_b.name, "rename repairs local references and preserves the other group's values")
	var renamed_descriptor: Dictionary = first.runtime_group_descriptor()
	var described: Array = renamed_descriptor.get("entities", []).filter(func(item): return item.id == hinge_a.id)
	check(described.size() == 1 and described[0].name == "renamed_hinge" and described[0].local_name == "hinge",
		"runtime descriptor refreshes canonical names while preserving the imported local alias by ID")
	document.restore_author(before)
	# Mutable group metadata participates in scope caching even with unchanged XML.
	var shape_a := F.first(a, "geom", "child_shape")
	document.groups.group_a.entity_ids.erase(shape_a.id)
	check(not first.author_scope_snapshot().by_id.has(shape_a.id) and a.by_id.has(shape_a.id),
		"same-revision group membership mutation refreshes scope without changing an older stage")
	document.restore_author(before)
	var descriptor: Dictionary = second.runtime_group_descriptor()
	check(descriptor.get("group_id") == "group_b" and descriptor.get("document_id") == document.document_id
		and not descriptor.has("xml") and not descriptor.has("tree") and value_only(descriptor),
		"E-facing descriptor identifies one group without XML or live object references")
	check(descriptor.get("aliases", {}).get(hinge_b.id) == "hinge"
		and descriptor.get("entity_ids", []).all(func(identity): return document.group("group_b").entity_ids.has(identity)),
		"colliding imports retain true source-local aliases and scoped canonical entity IDs")
	check(descriptor.initial_controls.size() == 2 and descriptor.initial_controls.keys().all(func(identity): return b.actuators_by_id.has(identity)),
		"runtime descriptor initial controls remain scoped by canonical source ID")
	check(second.author_definition().get("xml", "").is_empty() and not second.model_rid.is_valid(),
		"canonical Model cannot register the full document through legacy native source registration")
	check(other.author_document().matches_author_snapshot(other_before), "source reads and rejected/accepted scoped edits leave another World unchanged")

func membership_history(world: Node) -> void:
	var document: Resource = world.author_document()
	var original: Dictionary = document.author_snapshot()
	var a: Dictionary = world.author_scope_snapshot("group_a")
	var root_a := F.first(a, "body", "root")
	var child_a := F.first(a, "body", "child")
	var sibling_a := F.first(a, "body", "sibling")
	var saved_pose := Commands.world_pose(document, child_a.id)
	var new_root := apply(world, "group_b", {"op":"add_body", "name":"new_group_root"})
	if new_root.has("selected"):
		check(document.group("group_b").root_ids.has(new_root.selected)
			and Commands.world_pose(document, new_root.selected).is_equal_approx(document.group("group_b").placement),
			"a root add belongs to the selected group and inherits its placement once")
		apply(world, "group_b", {"op":"delete", "id":new_root.selected, "confirmed":true})
	var added := apply(world, "group_a", {"op":"add_body", "id":root_a.id, "name":"new_body"})
	if added.has("selected"):
		check(world.author_scope_snapshot("group_a").by_id.has(added.selected)
			and not world.author_scope_snapshot("group_b").by_id.has(added.selected), "new body membership is assigned to its command group")
		apply(world, "group_a", {"op":"delete", "id":added.selected, "confirmed":true})
		check(not world.author_scope_snapshot("group_a").by_id.has(added.selected), "body deletion retires membership and source together")
	apply(world, "group_a", {"op":"reparent", "id":child_a.id, "parent_id":sibling_a.id})
	check(Commands.world_pose(document, child_a.id).is_equal_approx(saved_pose), "same-group reparent preserves canonical world pose")
	var duplicate := apply(world, "group_a", {"op":"duplicate", "id":root_a.id})
	check(duplicate.has("selected") and world.author_scope_snapshot("group_a").entities.size() > a.entities.size(),
		"subtree duplication expands only the owning group membership")
	check(world.author_scope_snapshot("group_a").actuators.size() == 4
		and world.author_scope_snapshot("group_b").actuators.size() == 2,
		"duplicating the complete body subtree remaps its Actuator dependents into the same group")
	world.restore_author_snapshot(original)
	check(document.matches_author_snapshot(original), "whole history restoration returns tree, state and group memberships exactly")
	var old_b: Transform3D = document.group("group_b").placement
	var moved := old_b
	moved.origin += Vector3(1, .5, -.25)
	apply(world, "", {"op":"set_group_pose", "group_id":"group_b", "transform":moved})
	check(document.group("group_b").placement.is_equal_approx(moved), "group placement is a document source transaction")
	var copied := apply(world, "", {"op":"duplicate_group", "group_id":"group_a"})
	check(document.groups.size() == 3 and world.author_group_views().size() == 3, "group duplication creates one group rather than another document authority")
	var new_groups: Array = document.groups.keys().filter(func(identity): return identity not in ["group_a", "group_b"])
	if new_groups.size() == 1:
		var copied_view: Node = world.author_group_view(str(new_groups[0]))
		var copied_descriptor: Dictionary = copied_view.runtime_group_descriptor()
		var copied_roots: Array = copied_descriptor.entities.filter(func(item): return item.kind == "body" and item.local_name == "root")
		check(copied_roots.size() == 1
			and Commands.world_pose(document, copied_roots[0].id).is_equal_approx(Commands.world_pose(document, root_a.id))
			and copied_view.author_scope_snapshot().actuators.size() == 2,
			"group duplication preserves placement once, local aliases and complete Actuator closure")
	for view in world.author_group_views():
		check(view.design == document, "all duplicated groups retain one authority")
	world.restore_author_snapshot(original)
	apply(world, "", {"op":"delete_group", "group_id":"group_b"})
	check(document.groups.size() == 1 and world.author_group_views().size() == 1
		and world.author_scope_snapshot("group_a").entities.size() == a.entities.size(), "group deletion preserves the other group's membership")
	check(document.validate_dependencies().is_empty(), "group deletion retains a valid shared-file dependency manifest")
	world.restore_author_snapshot(original)
	check(document.matches_author_snapshot(original) and world.author_group_views().size() == 2,
		"whole-operation Undo restores both original group views")

func contextual_duplicate_references() -> void:
	var source_xml := '<mujoco><visual><rgba actuator=".2 .4 .6 .35" joint=".3 .4 .5 1" camera=".5 .6 .7 1" light=".1 .2 .3 1"/></visual><worldbody><body name="reference_root"><geom size=".1"/><body name="reference_target" pos="0 0 .4"><geom size=".1"/></body><site name="reference_site" pos=".1 0 .2"/><camera name="reference_camera" mode="targetbody" target="reference_target" pos="1 1 1"/><light name="reference_light" mode="targetbody" target="reference_target" pos="1 0 1"/></body></worldbody><sensor><camprojection name="reference_projection" site="reference_site" camera="reference_camera"/></sensor></mujoco>'
	var source: Dictionary = Author.from_xml(source_xml)
	var empty: Dictionary = Author.from_xml('<mujoco><worldbody/></mujoco>')
	var candidate: Dictionary = Merge.resolve(Merge.plan(empty.design, source.design, {"group_id":"references"}))
	check(candidate.get("error", "").is_empty() and candidate.get("ready", false), "contextual reference fixture merges valid numeric colors and real typed references")
	if not candidate.get("ready", false): return
	var document := Author.new()
	check(document.restore_author(candidate.after).is_empty(), "contextual reference fixture restores canonical source")
	var host := World.new()
	check(host.configure_author_document(document).is_empty(), "contextual reference fixture uses the production World host")
	var root: Dictionary = F.first(host.author_scope_snapshot("references"), "body", "reference_root")
	var before: Dictionary = document.author_snapshot()
	var duplicate: Dictionary = host.author_command_candidate("references", {"op":"duplicate", "id":root.id})
	check(duplicate.get("error", "").is_empty() and duplicate.has("after") and document.matches_author_snapshot(before),
		"scoped body duplicate constructs a private candidate with camera/light/sensor dependents")
	if duplicate.has("after"):
		check(F.valid_snapshot(duplicate.after).is_empty(), "contextual duplicate keeps strict canonical group membership")
		var copied: Dictionary = Xml.find(duplicate.after.tree, duplicate.selected)
		var children: Array = Xml.walk(copied)
		var camera: Dictionary = children.filter(func(item): return item.tag == "camera")[0]
		var light: Dictionary = children.filter(func(item): return item.tag == "light")[0]
		var site: Dictionary = children.filter(func(item): return item.tag == "site")[0]
		var target: Dictionary = children.filter(func(item): return item.tag == "body" and item.id != copied.id)[0]
		var projections: Array = Xml.section(duplicate.after.tree, "sensor").children.filter(func(item): return item.attrs.get("camera") == camera.attrs.name)
		check(projections.size() == 1 and projections[0].attrs.site == site.attrs.name
			and camera.attrs.target == target.attrs.name and light.attrs.target == target.attrs.name,
			"ordinary scoped duplication remaps camprojection camera/site and camera/light target to copied descendants")
		check([camera.id,light.id,site.id,target.id].all(func(identity): return duplicate.after.groups.references.entity_ids.has(identity))
			and projections.size() == 1 and duplicate.after.groups.references.entity_ids.has(projections[0].id),
			"copied camera/light/site/sensor identities join only the granted canonical group")
		check(Xml.section(Xml.section(duplicate.after.tree, "visual"), "rgba").attrs
			== Xml.section(Xml.section(before.tree, "visual"), "rgba").attrs,
			"ordinary typed-reference repair leaves numeric visual colors unchanged")
		var accepted := Author.new()
		accepted.restore_author(duplicate.after)
		var file := FileAccess.open("res://evidence/scoped-reference-duplicate.xml", FileAccess.WRITE)
		file.store_string(accepted.worker_xml())
	if host.author_scene: host.author_scene.shutdown()
	host.free()

func save_fixture(root: Node, path: String) -> void:
	F.own(root, root)
	var packed := PackedScene.new()
	check(packed.pack(root) == OK and ResourceSaver.save(packed, path) == OK, "fixture packs one authority per World: " + path)
	var text := FileAccess.get_file_as_string(path)
	check(text.count("canonical_authoring = true") == 2 and text.count("\ndocument_id = ") == 2
		and not text.contains("\ndesign = "),
		"saved canonical Models store view identity without a second writable design")

func native_inputs(worlds: Array) -> void:
	var entries := []
	for world in worlds:
		var path: String = "authoring-preview-" + str(world.name) + ".xml"
		var file := FileAccess.open("res://evidence/" + path, FileAccess.WRITE)
		file.store_string(world.world_design.worker_xml())
		entries.append({"name":str(world.name), "xml":path,
			"state":{"pose":world.world_design.native_initial_pose(), "controls":world.world_design.native_initial_controls()}})
	var manifest := FileAccess.open("res://evidence/authoring-preview-inputs.json", FileAccess.WRITE)
	manifest.store_string(JSON.stringify({"worlds":entries}, "\t"))

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var result: Dictionary = F.scene()
	check(result.error.is_empty(), "two-import canonical fixture constructs: " + result.error)
	if not result.error.is_empty():
		print("MJCF_AUTHORING_SOURCE_RESULT ", JSON.stringify({"checks":checks,"failed":1}))
		quit(1); return
	source_contracts(result.world, result.other)
	membership_history(result.world)
	contextual_duplicate_references()
	native_inputs([result.world,result.other])
	save_fixture(result.root, "res://CanonicalAuthor.tscn")
	var minimal := World.new()
	check(minimal.configure_author_document().is_empty() and minimal.canonical_authoring
		and minimal.world_design.groups.is_empty() and minimal.author_group_views().is_empty(),
		"explicit canonical mode supports a minimal World with zero groups")
	minimal.free()
	result.root.free()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_AUTHORING_SOURCE_RESULT ", JSON.stringify({"checks":checks,"failed":failed}))
	quit(1 if failed else 0)
