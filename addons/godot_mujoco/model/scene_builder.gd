@tool
extends RefCounted
const WorldScript = preload("runtime_world.gd")
const Author = preload("author_resource.gd")
const Merge = preload("author_merge.gd")

static func create(model: MjAuthorResource) -> Node3D:
	var world := WorldScript.new()
	world.name = "MuJoCoWorld"
	# New scenes start with one document. The input remains a read-only source;
	# the visible Model is a group view rather than another editable XML owner.
	world.canonical_authoring = true
	var empty := Author.from_xml("<mujoco><worldbody/></mujoco>")
	var resolved := Merge.resolve(Merge.plan(empty.design, model, {"label":"Model"}))
	world.last_error = str(resolved.get("error", ""))
	if not world.last_error.is_empty(): return world
	var document := Author.new()
	world.last_error = document.restore_author(resolved.after)
	if not world.last_error.is_empty(): return world
	world.last_error = world.configure_author_document(document)
	return world

static func prepare_tree(root: Node) -> String:
	if root is MjRuntimeWorld and root.canonical_authoring:
		var error: String = await root.prepare_author_document()
		if not error.is_empty(): return error
	if root is MjModelInstance:
		root.ensure_actuators()
		for attempt in 4:
			if root.actuator_projection_pending == 0: break
			await Engine.get_main_loop().process_frame
		if root.actuator_projection_pending != 0: return "Actuator projection retirement did not settle"
	if root is MjModelInstance and root.design and not root.is_canonical_group():
		var compiled := false
		if root.design_instance_id.is_empty(): root.design_instance_id = Crypto.new().generate_random_bytes(16).hex_encode()
		if root.design.validated_revision != root.design.revision or root.design.validated_context != root.compilation_signature():
			var error: String = await preload("author_builder.gd").compile_design(root.design,root.compilation_context())
			if not error.is_empty(): return error
			compiled = true
		if not root.author_scene:
			root.author_scene = preload("author_scene.gd").new()
			root.author_scene.initialize(root)
		if compiled:
			root.author_scene.apply_compiled({"entities":root.design.cached_entities,"geometry":root.design.cached_geometry,"actuator_markers":root.design.cached_actuator_markers,"collision_geometry":root.design.collision_geometry,"collision_stats":root.design.collision_stats,"context":root.design.validated_context,"snapshot":root.design.compiled_snapshot})
		var visual_error: String = root.author_scene.drain_geometry()
		if not visual_error.is_empty(): return visual_error
	for child in root.get_children():
		var error := await prepare_tree(child)
		if not error.is_empty(): return error
	return ""

static func save(model: MjAuthorResource, path: String) -> Error:
	if not path.begins_with("res://") or path.contains("..") or path.get_extension() != "tscn": return ERR_INVALID_PARAMETER
	var world := create(model)
	var prepared := await prepare_tree(world)
	if not prepared.is_empty(): world.free(); return ERR_INVALID_DATA
	var scene := PackedScene.new()
	var error := scene.pack(world)
	world.free()
	if error != OK: return error
	return ResourceSaver.save(scene,path)

static func attach_viewer(parent: Node, target: Node) -> CanvasLayer:
	var viewer := preload("../viewer/runtime_viewer.gd").new()
	viewer.name="RuntimeViewer"
	if target is MjEnvironmentHost: viewer.environment_host=target
	elif target is MjRuntimeWorld: viewer.world=target
	else:
		viewer.free(); push_error("RuntimeViewer requires an explicit World or EnvironmentHost"); return null
	parent.add_child(viewer)
	viewer.owner=parent.owner if parent.owner else parent
	return viewer

static func attach_extras(parent: Node, target: Node) -> CanvasLayer:
	var extras := preload("../viewer/godot_extras.gd").new()
	extras.name="GodotExtras"
	if target is MjEnvironmentHost: extras.environment_host=target
	elif target is MjRuntimeWorld: extras.world=target
	else:
		extras.free(); push_error("GodotExtras requires an explicit World or EnvironmentHost"); return null
	parent.add_child(extras)
	extras.owner=parent.owner if parent.owner else parent
	return extras

static func with_runtime_ui(world: Node3D, scene_name: String) -> Node3D:
	var root := Node3D.new(); root.name=scene_name
	world.name="Runtime"; root.add_child(world); world.owner=root
	attach_viewer(root,world)
	attach_extras(root,world)
	for node in world.find_children("*","Node",true,false): node.owner=root
	return root

static func playground(environment: PackedScene) -> Control:
	var root := HBoxContainer.new()
	root.name="SimulationPlayground"
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var host := preload("environment_host.gd").new()
	host.name="EnvironmentHost"
	host.environment_scene=environment
	host.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	host.size_flags_vertical=Control.SIZE_EXPAND_FILL
	host.custom_minimum_size=Vector2(640,480)
	root.add_child(host);host.owner=root
	attach_viewer(root,host)
	attach_extras(root,host)
	return root

static func save_playground(model: MjAuthorResource,path: String) -> Error:
	if not path.begins_with("res://") or path.contains("..") or path.get_extension()!="tscn": return ERR_INVALID_PARAMETER
	var world := create(model)
	world.start_paused=true
	var camera := Camera3D.new()
	camera.set_script(preload("orbit_camera.gd"))
	world.add_child(camera);camera.owner=world
	var light := DirectionalLight3D.new()
	light.rotation_degrees=Vector3(-50,-30,0)
	world.add_child(light);light.owner=world
	if not (await prepare_tree(world)).is_empty(): world.free(); return ERR_INVALID_DATA
	var environment := PackedScene.new()
	var error := environment.pack(world)
	world.free()
	if error!=OK:return error
	var root := playground(environment)
	var scene := PackedScene.new()
	error=scene.pack(root)
	root.free()
	if error!=OK:return error
	return ResourceSaver.save(scene,path)
