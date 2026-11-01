@tool
extends "res://editor_acceptance.gd"
const SHARED_XML := '<mujoco><compiler angle="radian"/><option gravity="0 0 0"/><asset><texture name="checker" type="2d" builtin="checker" width="4" height="4" rgb1=".2 .4 .6" rgb2=".6 .4 .2"/><material name="paint" texture="checker"/></asset><worldbody><body name="body"><joint name="hinge"/><geom name="plain" size=".1" pos="-1 0 0"/><geom name="painted" size=".1" pos="1 0 0" material="paint"/></body></worldbody><actuator><motor name="drive" joint="hinge"/></actuator></mujoco>'

func file_hashes(model: Node) -> Dictionary:
	var hashes := {}
	for path in model.design.editor_artifact_stamp.preview_files:
		hashes[path] = FileAccess.get_sha256(path)
	return hashes

func run(editor: EditorPlugin) -> void:
	plugin = editor
	var root := Node3D.new(); root.name = "IndependentPublication"
	var first := Model.new(); first.name = "First"; first.design = F.design(SHARED_XML)
	root.add_child(first); first.owner = root
	var packed := PackedScene.new(); packed.pack(root)
	var path := "res://IndependentPublication_%d.tscn" % OS.get_process_id()
	check(ResourceSaver.save(packed, path) == OK, "prepare minimal independent-producer fixture")
	root.free(); EditorInterface.open_scene_from_path(path)
	await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == path, "independent-producer scene opens")
	var edited := EditorInterface.get_edited_scene_root()
	first = edited.get_node("First")
	await settle_scene(edited)
	var original: Dictionary = file_hashes(first)
	check(not original.is_empty() and original == first.design.editor_artifact_stamp.preview_files, "first cold producer stamp matches actual resource bytes")
	var painted: Node = first.author_scene.nodes[F.entity(first.design, "painted").id]
	var material: StandardMaterial3D = painted.get_node("_Visual").material_override
	check(material.albedo_texture != null and material.albedo_texture.get_image() != null, "fixture exercises generated mesh, texture and image data")
	var first_source: Dictionary = first.design.author_snapshot()
	var second := Model.new(); second.name = "Second"; second.design = F.design(SHARED_XML)
	check(second.design.editor_artifact_stamp.is_empty() and second.design.cached_entities.is_empty(), "second producer starts with no reusable compiled payload or stamp")
	edited.add_child(second); second.owner = edited
	await settle_scene(edited)
	var second_files: Dictionary = file_hashes(second)
	var shared: Array = original.keys().filter(func(file): return second_files.has(file))
	check(shared.size() >= 2, "independent sources publish identical mesh and texture cache fingerprints")
	var stable := true
	for file in shared:
		stable = stable and original[file] == second_files[file] and original[file] == second.design.editor_artifact_stamp.preview_files[file] and original[file] == FileAccess.get_sha256(file)
	check(stable and first.design.author_snapshot() == first_source, "second cold native producer cannot change first producer resource bytes or stamp")
	# A valid changed actuator forces another native candidate production while
	# its geometric factory inputs stay identical to both existing resources.
	await command(first, {"op":"update_actuator", "id":F.actuator(first.design, "drive").id, "values":{"gear":2.0}})
	await settle_scene(edited)
	for file in shared: check(FileAccess.get_sha256(file) == original[file], "repeated independent production preserves exact bytes: " + file)
	var first_serial: int = first.author_scene.compiler.serial
	var second_serial: int = second.author_scene.compiler.serial
	var first_stamp: Dictionary = first.design.editor_artifact_stamp.duplicate(true)
	var second_stamp: Dictionary = second.design.editor_artifact_stamp.duplicate(true)
	var until := Time.get_ticks_msec() + 1800
	while Time.get_ticks_msec() < until: await plugin.get_tree().process_frame
	check(plugin.author_model_ready(first) and plugin.author_model_ready(second) and first.author_scene.compiler.serial == first_serial and second.author_scene.compiler.serial == second_serial, "two shared-resource models settle with zero idle compiler requests/productions")
	check(first.design.editor_artifact_stamp == first_stamp and second.design.editor_artifact_stamp == second_stamp and file_hashes(first) == original and file_hashes(second) == second_files, "shared file bytes and qualified manifests stay stable during idle")
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_PUBLICATION_RESULT ", JSON.stringify({"checks":checks, "failed":failed, "first_files":original, "second_files":second_files, "shared":shared, "compiler_serials":[first_serial, second_serial]}))
	plugin.get_tree().quit(1 if failed else 0)
