@tool
extends RefCounted
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Attachment = preload("res://authoring_manual.gd")

const SOURCE_XML := '<mujoco model="canonical_authoring"><compiler angle="radian"/><option gravity="0 0 0"/><asset><texture name="pattern" type="2d" file="res://fixtures/base/checker.png"/><material name="surface" texture="pattern"/></asset><worldbody><body name="root" pos="0 0 1"><joint name="hinge" range="-1 1" damping=".2"/><geom name="root_shape" type="box" size=".15 .1 .2" material="surface"/><body name="child" pos="0 0 .5"><joint name="slide" type="slide" range="-.2 .2"/><geom name="child_shape" type="sphere" size=".1"/></body><body name="sibling" pos=".5 0 0"><geom name="sibling_shape" type="sphere" size=".1"/></body></body></worldbody><actuator><position name="drive" joint="hinge" kp="5" kv=".2"/><velocity name="speed" joint="slide" kv="2"/></actuator><sensor><jointpos name="angle" joint="hinge"/><actuatorpos name="drive_position" actuator="drive"/></sensor></mujoco>'

static func named(design: Resource, kind: String, label: String) -> Dictionary:
	for item in design.entities():
		if item.kind == kind and item.name == label: return item
	return {}

static func first(stage: Dictionary, kind: String, suffix := "") -> Dictionary:
	for item in stage.get("entities", []):
		if item.kind == kind and (suffix.is_empty() or item.name.begins_with(suffix)): return item
	return {}

static func source(document_id: String) -> Resource:
	var result: Resource = Author.from_xml(SOURCE_XML).design
	result.document_id = document_id
	result.dependencies["res://fixtures/base/checker.png"] = FileAccess.get_sha256("res://fixtures/base/checker.png")
	result.initial_pose[named(result, "joint", "hinge").id] = [.12]
	result.initial_pose[named(result, "joint", "slide").id] = [.04]
	for actuator in result.actuators():
		if actuator.attrs.name == "drive" and document_id.ends_with("group_b"):
			Xml.find(result.tree, actuator.id).attrs.kp = "9"
		result.initial_controls[actuator.id] = (.3 if document_id.ends_with("group_b") else .1) if actuator.attrs.name == "drive" else .2
	return result

static func document(label := "world_a") -> Dictionary:
	var design: Resource = Author.from_xml("<mujoco><worldbody/></mujoco>").design
	design.document_id = label
	for entry in [
		{"id":"group_a", "name":"GroupA", "pose":Transform3D(Basis.IDENTITY, Vector3(-1, 0, 0))},
		{"id":"group_b", "name":"GroupB", "pose":Transform3D(Basis(Vector3.UP, .35), Vector3(2, .5, -.25))}
	]:
		var candidate: Dictionary = Merge.resolve(Merge.plan(design, source(label + "_" + entry.id),
			{"group_id":entry.id, "label":entry.name, "placement":entry.pose}))
		if not candidate.error.is_empty() or not candidate.get("ready", false): return candidate
		var error: String = design.restore_author(candidate.after)
		if not error.is_empty(): return {"error":error}
	return {"error":"", "design":design}

static func canonical_world(label := "WorldA", two_groups := true) -> Dictionary:
	var result := document(label.to_snake_case())
	if not result.error.is_empty(): return result
	var world := World.new()
	world.name = label
	var error: String = world.configure_author_document(result.design)
	if not error.is_empty():
		world.free()
		return {"error":error}
	if not two_groups:
		var removal: Dictionary = world.author_command_candidate("", {"op":"delete_group", "group_id":"group_b"})
		if not removal.get("error", "").is_empty():
			world.free()
			return removal
		world.restore_author_snapshot(removal.after)
	return {"error":"", "world":world}

static func scene() -> Dictionary:
	var root := Node3D.new()
	root.name = "CanonicalAuthor"
	var first_world := canonical_world()
	if not first_world.error.is_empty():
		root.free()
		return first_world
	var other_world := canonical_world("WorldB", false)
	if not other_world.error.is_empty():
		first_world.world.free(); root.free()
		return other_world
	root.add_child(first_world.world)
	root.add_child(other_world.world)
	var manual: Node3D = Attachment.new()
	manual.name = "ManualAttachment"
	manual.position = Vector3(.2, .3, -.4)
	manual.set("payload", "scene-only state retained through native history")
	var body: Dictionary = first(first_world.world.author_scope_snapshot("group_a"), "body", "root")
	first_world.world.author_scene.nodes[body.id].add_child(manual)
	own(root, root)
	return {"error":"", "root":root, "world":first_world.world, "other":other_world.world}

static func own(parent: Node, root: Node) -> void:
	for child in parent.get_children():
		child.owner = root
		own(child, root)

static func valid_snapshot(snapshot: Dictionary) -> String:
	return Author.new().restore_author(snapshot)
