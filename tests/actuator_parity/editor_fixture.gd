@tool
extends RefCounted
## Fixture construction only. GUI acceptance starts after the saved scene opens.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")

static func source(empty := false) -> Resource:
	var xml := FileAccess.get_file_as_string("res://fixtures/zero.xml" if empty else "res://fixtures/matrix.xml")
	if not empty: xml = xml.replace('actuatorlength=".7" actuatorwidth=".04"', 'actuatorlength="3.5" actuatorwidth=".12"')
	var design: Resource = Author.from_xml(xml).design
	for joint in design.entities():
		if joint.kind == "joint": design.initial_pose[joint.id] = [.07]
	for index in design.actuators().size():
		var actuator: Dictionary = design.actuators()[index]
		design.initial_controls[actuator.id] = -.8 if index % 2 else .8
	return design

static func own(parent: Node, scene: Node) -> void:
	for child in parent.get_children():
		child.owner = scene
		own(child, scene)

static func add_occluder(scene: Node3D, nested: Node3D, world: Node3D, model: Node3D) -> String:
	var xml := FileAccess.get_file_as_string("res://fixtures/matrix.xml").replace('actuatorlength=".7" actuatorwidth=".04"', 'actuatorlength="3.5" actuatorwidth=".12"')
	var pose := {}; var controls := {}
	for joint in model.design.entities():
		if joint.kind == "joint": pose[joint.attrs.name] = [.07]
	for index in model.design.actuators().size():
		controls[model.design.actuators()[index].attrs.name] = -.8 if index % 2 else .8
	var document := MjEditorDocument.new()
	if not document.compile_author(xml,pose,{},controls): return document.get_error()
	var records: Array = document.actuator_markers().records.filter(func(record): return record.native_name == "velocity_h")
	if records.size() != 1: return "occlusion fixture requires one exact native velocity_h marker"
	var record: Dictionary = records[0]
	var point: Vector3 = nested.transform * world.transform * model.transform * record.transform * Vector3(0,record.size.z*.4,0)
	var wall := MeshInstance3D.new(); wall.name = "OpaqueForeground"
	var box := BoxMesh.new(); box.size = Vector3(.8,.8,.05)
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(.25,.3,.36,1)
	box.material = material; wall.mesh = box
	wall.position = point + Vector3(0,0,.65)
	wall.visible = false
	scene.add_child(wall)
	for kind in ["TransparentForeground","BackfaceForeground","OverlayForeground","NextPassForeground","CutoutForeground","AlphaOneForeground"]:
		var test_wall := MeshInstance3D.new(); test_wall.name = kind
		var test_material := material.duplicate() as StandardMaterial3D
		if kind != "BackfaceForeground":
			var test_box := BoxMesh.new(); test_box.size = box.size
			test_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			test_material.albedo_color.a = .2
			if kind == "OverlayForeground": test_wall.material_overlay = material.duplicate()
			elif kind == "NextPassForeground": test_material.next_pass = material.duplicate()
			elif kind == "CutoutForeground":
				test_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
				test_material.albedo_color.a = 1
			elif kind == "AlphaOneForeground": test_material.albedo_color.a = 1
			test_box.material = test_material; test_wall.mesh = test_box
		else:
			var quad := QuadMesh.new(); quad.size = Vector2(.8,.8)
			quad.material = test_material; test_wall.mesh = quad
			test_wall.rotation.y = PI
		test_wall.position = wall.position
		test_wall.visible = false
		scene.add_child(test_wall)
	return ""

static func build(include_canonical := true) -> Dictionary:
	var scene := Node3D.new(); scene.name = "GuiAuthor"
	var nested := Node3D.new(); nested.name = "NestedFrame"
	nested.transform = Transform3D(Basis.from_euler(Vector3(.13,-.21,.09)), Vector3(.2,.3,-.1))
	scene.add_child(nested)
	var world := World.new(); world.name = "LegacyWorld"
	world.transform = Transform3D(Basis.from_euler(Vector3(-.14,.3,.08)), Vector3(-1,.2,0))
	world.world_design = source().fork()
	nested.add_child(world)
	var shared_source: Resource = source()
	for index in 3:
		var model := Model.new(); model.name = ["VisualA", "VisualB", "ZeroModel"][index]
		model.design = source(true) if index == 2 else shared_source if index == 0 else shared_source.fork()
		model.transform = Transform3D(Basis.from_euler(Vector3(.11,.17 * index,-.08)), Vector3(index * 2.6,0,.15 * index))
		world.add_child(model)
		model.ensure_actuators()
		if index == 0:
			var occlusion_error := add_occluder(scene,nested,world,model)
			if not occlusion_error.is_empty(): scene.free(); return {"error":occlusion_error}
	if not include_canonical:
		own(scene, scene)
		return {"error":"", "root":scene}
	var canonical: Resource = Author.from_xml("<mujoco><worldbody/></mujoco>").design
	for index in 3:
		var options := {"group_id":["canonical_a","canonical_b","canonical_zero"][index],
			"label":["CanonicalA","CanonicalB","CanonicalZero"][index],
			"placement":Transform3D(Basis.from_euler(Vector3(.07,.25 * index,.12)), Vector3(index * 2.6,0,0))}
		var candidate_source: Resource = source(true) if index == 2 else shared_source.fork()
		var candidate: Dictionary = Merge.resolve(Merge.plan(canonical, candidate_source, options))
		if not candidate.get("error", "").is_empty() or not candidate.get("ready", false):
			scene.free(); return {"error":"canonical fixture merge: " + str(candidate.get("error", candidate))}
		var error: String = canonical.restore_author(candidate.after)
		if not error.is_empty(): scene.free(); return {"error":error}
	var host := World.new(); host.name = "CanonicalWorld"
	host.transform = Transform3D(Basis.from_euler(Vector3(.16,-.24,-.11)), Vector3(-1,.4,-3.2))
	nested.add_child(host)
	var configured: String = host.configure_author_document(canonical)
	if not configured.is_empty(): scene.free(); return {"error":configured}
	own(scene, scene)
	return {"error":"", "root":scene}

func run(plugin: EditorPlugin) -> void:
	var result := build()
	var ok: bool = result.error.is_empty()
	if ok:
		var packed := PackedScene.new()
		ok = packed.pack(result.root) == OK and ResourceSaver.save(packed, "res://GuiAuthor.tscn") == OK
		result.root.free()
	print("ACTUATOR_VISUAL_FIXTURE_RESULT ", JSON.stringify({"checks":[{"name":"prepare transformed legacy/canonical/duplicate/zero fixture", "passed":ok}], "failed":0 if ok else 1, "error":result.error}))
	plugin.get_tree().quit(0 if ok else 1)
