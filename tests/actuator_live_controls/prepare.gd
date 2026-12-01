extends SceneTree
const Fixtures = preload("res://fixtures.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Model = preload("res://addons/godot_mujoco/model/model_instance.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Builder = preload("res://addons/godot_mujoco/model/scene_builder.gd")

func _initialize() -> void: call_deferred("run")

func run() -> void:
	var world := World.new()
	world.name = "GuiAuthor"
	world.start_paused = true
	world.world_design = Author.from_xml(Fixtures.WORLD_XML).design
	var shared: Resource = Fixtures.design()
	for label in ["First", "Second"]:
		var model := Model.new()
		model.name = label
		model.design = shared
		model.position.x = 0.0 if label == "First" else 3.0
		world.add_child(model)
		model.owner = world
	var camera := Camera3D.new()
	camera.name = "Camera3D"
	camera.position = Vector3(2.5, 2.5, 7)
	camera.rotation_degrees = Vector3(-12, 0, 0)
	camera.current = true
	world.add_child(camera)
	camera.owner = world
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-50, -20, 0)
	world.add_child(light)
	light.owner = world
	var observer := Node.new()
	observer.name = "RuntimeObserver"
	observer.set_script(load("res://runtime_observer.gd"))
	world.add_child(observer)
	observer.owner = world
	var error: String = await Builder.prepare_tree(world)
	if not error.is_empty():
		printerr("LIVE_PREPARE_FAIL ", error)
		world.free()
		quit(1)
		return
	var packed := PackedScene.new()
	var packed_ok := packed.pack(world) == OK
	var saved_ok := packed_ok and ResourceSaver.save(packed, "res://GuiAuthor.tscn") == OK
	world.free()
	if not saved_ok:
		printerr("LIVE_PREPARE_FAIL cannot save original two-instance fixture")
		quit(1)
		return
	print("ACTUATOR_LIVE_PREPARE_RESULT ", JSON.stringify({"checks":2,"failed":0,"scene":"res://GuiAuthor.tscn"}))
	quit()
