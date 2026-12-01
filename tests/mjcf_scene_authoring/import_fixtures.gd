@tool
extends RefCounted
const F = preload("res://scene_fixtures.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Attachment = preload("res://authoring_manual.gd")

static func scene() -> Dictionary:
	var root := Node3D.new()
	root.name = "ImportAuthor"
	var first := F.source("import_base", "import_world_a")
	var second := F.source("import_base", "import_world_b")
	if not first.error.is_empty() or not second.error.is_empty():
		root.free()
		return {"error":first.error + second.error}
	var world := World.new()
	var other := World.new()
	world.name = "WorldA"
	other.name = "WorldB"
	other.position = Vector3(3, .2, -.4)
	var error: String = world.configure_author_document(first.design)
	if error.is_empty(): error = other.configure_author_document(second.design)
	if not error.is_empty():
		world.free(); other.free(); root.free()
		return {"error":error}
	var joint: Dictionary = F.named(world.author_document(), "joint", "hinge")
	var actuator: Dictionary = F.named(world.author_document(), "position", "drive")
	world.author_document().initial_pose[joint.id] = [.18]
	world.author_document().initial_controls[actuator.id] = .12
	root.add_child(world)
	root.add_child(other)
	var manual := Attachment.new()
	manual.name = "ManualImportAttachment"
	manual.position = Vector3(.3, .4, -.2)
	manual.payload = "manual source-independent import state"
	root.add_child(manual)
	F.own(root, root)
	return {"error":"", "root":root, "world":world, "other":other, "manual":manual}
