extends SceneTree
const Package=preload("res://addons/godot_mujoco/model/author_builder.gd")
const Builder=preload("res://addons/godot_mujoco/model/scene_builder.gd")
const Author=preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge=preload("res://addons/godot_mujoco/model/author_merge.gd")
const Actuation=preload("res://g1_actuation.gd")
func _initialize() -> void: call_deferred("run")
func run() -> void:
	var doc: RefCounted=ClassDB.instantiate("MjEditorDocument")
	var source:="res://assets/robots/unitree_g1/g1_29dof_mode_18/g1_29dof_mode_18.urdf"
	if not doc.import_g1(source,true,true): printerr(doc.get_error()); quit(1); return
	var snapshot: Dictionary=doc.snapshot(); snapshot.source=source
	# Preserve the free base, passive joint parameters and gallery gravity.
	var regex:=RegEx.new(); regex.compile('gravity="[^"]*"')
	snapshot.xml=regex.sub(snapshot.xml,'gravity="0 0 -9.81"',true)
	if not doc.restore(snapshot): printerr(doc.get_error()); quit(1); return
	var collision_names: Dictionary={}
	for entity in doc.inspect().entities:
		if entity.kind=="geom" and (entity.properties.contype!=0 or entity.properties.conaffinity!=0): collision_names[entity.name]=true
	var definitions:=Resource.new()
	var geometries: Array=[]
	for geom in doc.collision_preview(.33,65):
		if not collision_names.has(geom.name): continue
		var preview=preload("res://addons/godot_mujoco/map/collision_preview.gd").create([geom],Transform3D.IDENTITY)
		if preview.get_child_count()!=1: printerr("Missing native collision boundary ",geom.name); preview.free(); quit(1); return
		var wire: MeshInstance3D=preview.get_child(0)
		geometries.append({"name":geom.name,"kind":geom.preview_kind,"mesh":wire.mesh,"material":wire.material_override})
		preview.free()
	definitions.set_meta("geometries",geometries)
	if ResourceSaver.save(definitions,"res://g1_collision_previews.res",ResourceSaver.FLAG_COMPRESS)!=OK: quit(1); return
	definitions=load("res://g1_collision_previews.res")
	var converted: Dictionary=Author.from_native_document(doc)
	if not converted.error.is_empty(): printerr(converted.error); quit(1); return
	var robot_model: Resource=converted.design
	var actuation_error:=Actuation.add_position_drives(robot_model,doc.inspect().entities,source)
	if not actuation_error.is_empty(): printerr(actuation_error); quit(1); return
	var imported: Dictionary=await Package.run_worker({"op":"import_design","author":robot_model.author_snapshot(),"source":source,"source_sha256":FileAccess.get_sha256(source)})
	var import_error:=Package.apply_result(robot_model,imported)
	if not import_error.is_empty(): printerr(import_error); quit(1); return
	var packed: Dictionary=Package.save_design(robot_model,"res://models","passive_g1")
	if not packed.error.is_empty(): printerr(packed.error); quit(1); return
	# Keep saved provenance portable; mesh bytes remain the upstream originals.
	var project_prefix:=ProjectSettings.globalize_path("res://")
	for field in ["assets","sources"]:
		var portable: Dictionary={}
		for path in robot_model.provenance.get(field,{}): portable[str(path).replace(project_prefix,"res://")]=robot_model.provenance[field][path]
		robot_model.provenance[field]=portable
	if ResourceSaver.save(robot_model,packed.path)!=OK: quit(1); return
	var floor_doc: RefCounted=ClassDB.instantiate("MjEditorDocument")
	var xml:="<mujoco><compiler angle='radian'/><option timestep='0.002' gravity='0 0 -9.81' integrator='implicitfast' solver='Newton'><flag nativeccd='enable'/></option><worldbody><geom name='floor_geom' type='box' size='6 4 .1' pos='0 0 -.1' rgba='.25 .28 .32 1' friction='.9 .005 .0001'/></worldbody></mujoco>"
	if not floor_doc.restore({"format":1,"source":"","xml":xml,"state":{}}): printerr(floor_doc.get_error()); quit(1); return
	var floor_package: Dictionary=await Package.save_document(floor_doc,"res://models","gallery_floor")
	if not floor_package.error.is_empty(): printerr(floor_package.error); quit(1); return
	var world:=Builder.create(load(floor_package.path)); world.name="PassiveG1Gallery"
	if not world.last_error.is_empty(): printerr(world.last_error); world.free(); quit(1); return
	var robot_pose:=Transform3D(Basis.from_euler(Vector3(0,0,deg_to_rad(5.0))),Vector3(-1.8,.82,0))
	var candidate:=Merge.resolve(Merge.plan(world.world_design,robot_model,{"label":"G1_1","placement":robot_pose}))
	if not candidate.get("ready",false): printerr(candidate.get("error","Cannot compose G1 example")); world.free(); quit(1); return
	world.restore_author_snapshot(candidate.after)
	# Preserve sky/light; this second example uses a closer camera only.
	var original: Node=load("res://Main.tscn").instantiate()
	for name in ["PolyHavenSky","Sun"]:
		var node: Node=original.get_node(name).duplicate(); world.add_child(node); node.owner=world
	original.free()
	var camera=preload("res://g1_camera.gd").new(); camera.name="Camera"; camera.fov=50; camera.near=.05; camera.frame_for_count(1); world.add_child(camera); camera.owner=world
	var controls:=Node.new(); controls.name="DisplayControls"; controls.set_script(preload("res://g1_controls.gd")); controls.collision_definitions=definitions; world.add_child(controls); controls.owner=world
	assert((await preload("res://addons/godot_mujoco/model/scene_builder.gd").prepare_tree(world)).is_empty())
	var scene_root:=Builder.with_runtime_ui(world,"PassiveG1Gallery")
	var provider_paths: Array[NodePath]=[NodePath("DisplayControls")]
	scene_root.get_node("RuntimeViewer").extension_providers=provider_paths
	scene_root.get_node("GodotExtras").extension_providers=provider_paths
	var scene:=PackedScene.new(); var error:=scene.pack(scene_root)
	if error==OK: error=ResourceSaver.save(scene,"res://G1.tscn")
	scene_root.free(); print("G1_ACTUATED_BUILD ",JSON.stringify({"error":error,"robot_model":packed.path,"actuators":robot_model.actuators().size()}))
	quit(0 if error==OK else 1)
