extends SceneTree
const Builder=preload("res://addons/godot_mujoco/model/author_builder.gd")
const World=preload("res://addons/godot_mujoco/model/runtime_world.gd")
const Author=preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge=preload("res://addons/godot_mujoco/model/author_merge.gd")
func _initialize(): call_deferred("run")
func run():
 var f=FileAccess.open("res://fixture.xml",FileAccess.WRITE)
 f.store_string('<mujoco><compiler angle="radian"/><option timestep=".002"/><worldbody><body name="arm" pos="0 0 1"><joint name="hinge" axis="0 1 0" damping="1" range="-1 1"/><geom name="arm_geom" type="box" size=".1 .1 .3" mass="1"/></body></worldbody><actuator><position name="drive" joint="hinge" kp="20"/></actuator></mujoco>');f.close()
 var doc:RefCounted=ClassDB.instantiate("MjEditorDocument")
 assert(doc.import_file("res://fixture.xml"))
 var package=await Builder.save_document(doc,"res://models","typed");assert(package.error.is_empty())
 var model=load(package.path)
 var world=World.new();world.name="Environment";world.start_paused=true
 var document: Resource=Author.from_xml("<mujoco><worldbody/></mujoco>").design
 for n in 2:
  var candidate: Dictionary=Merge.resolve(Merge.plan(document,model,{"group_id":"first" if n==0 else "second","label":"First" if n==0 else "Second","placement":Transform3D(Basis.IDENTITY,Vector3(n*2.0,0,0))}))
  if not candidate.get("ready",false): printerr(candidate.get("error","Canonical example source is not ready")); world.free(); quit(1); return
  assert(document.restore_author(candidate.after).is_empty())
 assert(world.configure_author_document(document).is_empty())
 var box=RigidBody3D.new();box.name="Box";box.position=Vector3(4,2,0)
 var shape=CollisionShape3D.new();shape.shape=BoxShape3D.new();shape.shape.size=Vector3.ONE*.4;box.add_child(shape)
 world.add_child(box);box.owner=world;shape.owner=world
 var floor=StaticBody3D.new();floor.name="Floor";shape=CollisionShape3D.new();shape.shape=WorldBoundaryShape3D.new();floor.add_child(shape);world.add_child(floor);floor.owner=world;shape.owner=world
 assert((await preload("res://addons/godot_mujoco/model/scene_builder.gd").prepare_tree(world)).is_empty())
 var scene=PackedScene.new();assert(scene.pack(world)==OK);assert(ResourceSaver.save(scene,"res://Environment.tscn")==OK);world.free()
 assert(doc.edit({"op":"set","kind":"body","name":"arm","values":{"mass":2.0}}))
 package=await Builder.save_document(doc,"res://models","edited");assert(package.error.is_empty())
 f=FileAccess.open("res://edited.txt",FileAccess.WRITE);f.store_string(package.path);f.close()
 print("TYPED_PREPARE_PASS");quit()
