@tool
extends "res://editor_acceptance.gd"

func run(editor: EditorPlugin) -> void:
	plugin = editor
	var mode := "rename"
	var report := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--race-case="): mode = arg.trim_prefix("--race-case=")
		if arg.begins_with("--race-report="): report = arg.trim_prefix("--race-report=")
	var root := Node3D.new(); root.name = "ActuatorNativeRace"
	var model := Model.new(); model.name = "Model"; model.design = F.design()
	root.add_child(model); model.owner = root
	var packed := PackedScene.new(); packed.pack(root)
	var path := "res://ActuatorRace_%s_%d.tscn" % [mode, OS.get_process_id()]
	check(ResourceSaver.save(packed, path) == OK, "prepare isolated native race scene")
	root.free(); EditorInterface.open_scene_from_path(path)
	await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == path, "native race scene opens")
	var edited := EditorInterface.get_edited_scene_root()
	model = edited.get_node("Model")
	await settle(model)
	var trace := await native_candidate_race(model, edited, mode)
	var failed := checks.filter(func(item): return not item.passed).size()
	var result := {"checks":checks, "failed":failed, "trace":trace}
	if not report.is_empty():
		var stream := FileAccess.open(report, FileAccess.WRITE)
		stream.store_string(JSON.stringify(result, "\t")); stream.close()
	print("ACTUATOR_RACE_RESULT ", JSON.stringify({"checks":checks, "failed":failed, "mode":mode, "source_synced":trace.source_synced, "immediate":trace.immediate, "after_native":trace.after_native, "candidate_status":trace.candidate.get("status"), "candidate_error":trace.candidate.get("error")}))
	plugin.get_tree().quit(1 if failed else 0)
