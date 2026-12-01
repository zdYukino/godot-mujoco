@tool
extends RefCounted
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const FILE_FIELDS := ["file", "fileright", "fileleft", "fileup", "filedown", "filefront", "fileback"]

static func source(label := "world", document_id := "scene_source") -> Dictionary:
	var result: Dictionary = Author.from_xml(FileAccess.get_file_as_string("res://fixtures/scene/" + label + ".xml"))
	if not result.error.is_empty(): return result
	result.design.document_id = document_id
	for element in Xml.walk(result.design.tree):
		for key in FILE_FIELDS:
			if not element.attrs.has(key): continue
			var path: String = element.attrs[key]
			if not path.begins_with("res://"): path = "res://fixtures/scene/" + path
			element.attrs[key] = path
			result.design.dependencies[path] = FileAccess.get_sha256(path)
	result.design.provenance = {"fixture":"scene/" + label, "source":"readonly/" + label + ".xml"}
	return result

static func named(design: Resource, tag: String, name: String) -> Dictionary:
	for element in Xml.walk(design.tree):
		if element.tag == tag and element.attrs.get("name", "") == name: return element
	return {}

static func restored(snapshot: Dictionary) -> Dictionary:
	var design := Author.new()
	var error := design.restore_author(snapshot)
	return {"error":error, "design":design}

static func document(label := "scene_document", imported := true) -> Dictionary:
	var design: Resource = Author.from_xml("<mujoco><worldbody/></mujoco>").design
	design.document_id = label
	if not imported: return {"error":"", "design":design}
	var incoming := source("world", label + "_original")
	if not incoming.error.is_empty(): return incoming
	var result: Dictionary = Merge.resolve(Merge.plan(design, incoming.design,
		{"group_id":"scene_import", "label":"ImportedLights",
		"placement":Transform3D(Basis(Vector3.UP, .4), Vector3(1.5, .3, -.8))}))
	if not result.error.is_empty(): return result
	var error: String = design.restore_author(result.after)
	return {"error":error, "design":design, "merge":result}

static func world(label := "WorldA", imported := true) -> Dictionary:
	var result := document(label.to_snake_case(), imported)
	if not result.error.is_empty(): return result
	var host := World.new()
	host.name = label
	var error: String = host.configure_author_document(result.design)
	if not error.is_empty(): host.free(); return {"error":error}
	return {"error":"", "world":host}

static func own(parent: Node, root: Node) -> void:
	for child in parent.get_children():
		child.owner = root
		own(child, root)

static func scene() -> Dictionary:
	var first := world()
	if not first.error.is_empty(): return first
	var second := world("WorldB", false)
	if not second.error.is_empty(): first.world.free(); return second
	var root := Node3D.new()
	root.name = "SceneAuthor"
	var placement := Node3D.new()
	placement.name = "Placement"
	placement.transform = Transform3D(Basis(Vector3.UP, -.25), Vector3(-2, .6, 1))
	root.add_child(placement)
	placement.add_child(first.world)
	first.world.transform = Transform3D(Basis(Vector3.FORWARD, .15), Vector3(.3, -.2, .4))
	root.add_child(second.world)
	second.world.position = Vector3(3, 0, 0)
	var sun := DirectionalLight3D.new()
	sun.name = "ExistingGodotSun"
	sun.light_color = Color(.7, .5, .3)
	sun.light_energy = .37
	sun.shadow_enabled = true
	root.add_child(sun)
	var spot := SpotLight3D.new()
	spot.name = "ExistingGodotSpot"
	spot.light_color = Color(.2, .6, .9)
	spot.light_energy = .23
	spot.spot_angle = 24
	root.add_child(spot)
	var environment := WorldEnvironment.new()
	environment.name = "ExistingGodotEnvironment"
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_SKY
	environment.environment.sky = Sky.new()
	environment.environment.sky.sky_material = ProceduralSkyMaterial.new()
	environment.environment.ambient_light_color = Color(.13, .21, .34)
	environment.environment.ambient_light_energy = .28
	root.add_child(environment)
	own(root, root)
	return {"error":"", "root":root, "world":first.world, "other":second.world,
		"godot_sun":sun, "godot_spot":spot, "godot_environment":environment}
