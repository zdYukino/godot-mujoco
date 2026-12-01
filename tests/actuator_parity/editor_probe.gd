@tool
extends RefCounted
## Headless API/coordinate checks supplement (never replace) actual GUI input.
const Fixture = preload("res://editor_fixture.gd")
const Collection = preload("res://addons/godot_mujoco/model/actuators_node.gd")
const Markers = preload("res://addons/godot_mujoco/model/actuator_markers.gd")
const Artifact = preload("res://addons/godot_mujoco/model/editor_artifact.gd")
var plugin: EditorPlugin
var checks: Array[Dictionary] = []

func check(ok: bool, label: String) -> bool:
	checks.append({"name":label,"passed":ok})
	if not ok: print("FAIL ",label)
	return ok

func wait_for(condition: Callable, label: String) -> bool:
	var end := Time.get_ticks_msec() + 45000
	while Time.get_ticks_msec() < end:
		if condition.call(): return true
		await plugin.get_tree().process_frame
	return check(false,label)

func run(editor: EditorPlugin) -> void:
	plugin = editor
	var legacy_only := "--legacy-only" in OS.get_cmdline_user_args()
	var fixture := Fixture.build(not legacy_only)
	if not check(fixture.error.is_empty(),"construct transformed canonical/legacy test source: " + str(fixture.error)): finish(); return
	var packed := PackedScene.new()
	check(packed.pack(fixture.root) == OK and ResourceSaver.save(packed,"res://GuiAuthor.tscn") == OK,"save isolated editor fixture")
	fixture.root.free()
	EditorInterface.open_scene_from_path("res://GuiAuthor.tscn")
	if not await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == "res://GuiAuthor.tscn","open exact transformed editor fixture"): finish(); return
	var scene := EditorInterface.get_edited_scene_root()
	var models: Array = plugin.all_nodes(scene).filter(func(node): return node is MjModelInstance)
	var expected_models := 3 if legacy_only else 6
	if not await wait_for(func(): return models.size() == expected_models and models.all(func(model): return plugin.author_model_ready(model,true)),"all requested legacy/canonical models reach full qualified readiness"): finish(); return
	for frame in 20: await plugin.get_tree().process_frame
	var versions := {}
	for model in models:
		versions[str(model.name)] = [Artifact.digest(model.design.author_snapshot()),model.author_scene.compiler.serial]
		var collection: Node3D = model.ensure_actuators()
		check(collection is Collection and collection.get_child_count(true) == 0,"one aggregate has no per-record nodes: " + str(model.name))
		var view := Markers.new()
		if not check(view.prepare(collection),"qualified portable marker payload prepares: " + str(model.name)): continue
		var snapshot: Dictionary = view.snapshot()
		var roster: Array = model.author_scope_snapshot().actuators
		check(snapshot.records.size() == roster.size(),"exact scoped source/native marker count: " + str(model.name))
		var host: Node3D = model.author_document_host()
		for record in snapshot.records:
			var source: Array = roster.filter(func(item): return item.id == record.source_id)
			check(source.size() == 1 and source[0].attrs.name == record.native_name,"current stable source/native binding: " + str(model.name) + " " + record.native_name)
			var actual: Transform3D = collection.global_transform * record.local_transform
			var expected: Transform3D = host.global_transform * record.transform
			check(actual.origin.distance_to(expected.origin) <= 1e-5 + 1e-6 * maxf(actual.origin.length(),expected.origin.length()),"exactly once transformed host placement: " + str(model.name) + " " + record.native_name)
			for axis in 3:
				check(actual.basis[axis].normalized().angle_to(expected.basis[axis].normalized()) <= 1e-4,"exactly once transformed host orientation: " + str(model.name) + " " + record.native_name + " " + str(axis))
		if not snapshot.records.is_empty():
			var record: Dictionary = snapshot.records[0]
			var pose: Transform3D = record.world_transform
			var point := pose * Vector3(0,record.size.z*.4,0)
			var camera := Camera3D.new()
			camera.near = .001
			scene.add_child(camera)
			camera.global_position = point + pose.basis.x.normalized() * .12
			camera.look_at(point,pose.basis.y.normalized())
			var screen: Vector2 = camera.unproject_position(point)
			var hit: Dictionary = view.pick(camera,screen,snapshot.generation)
			check(hit.get("source_id","") == record.source_id and hit.get("distance",0) > 0,"nearest positive ray and stable overlap tie: " + str(model.name))
			check(view.pick(camera,screen,snapshot.generation + ":obsolete").is_empty(),"obsolete generation rejects stale marker ray: " + str(model.name))
			view.clear()
			check(view.pick(camera,screen,snapshot.generation).is_empty(),"retired marker view rejects old hit identity: " + str(model.name))
			camera.free()
		view.clear()
	for model in models:
		check([Artifact.digest(model.design.author_snapshot()),model.author_scene.compiler.serial] == versions[str(model.name)],"settled marker queries and picking create no source/compiler work: " + str(model.name))
	finish()

func finish() -> void:
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_VISUAL_EDITOR_RESULT ",JSON.stringify({"checks":checks,"failed":failed,"scope":"headless API/coordinates; actual GUI separately required"}))
	plugin.get_tree().quit(1 if failed else 0)
