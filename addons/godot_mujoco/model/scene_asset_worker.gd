extends "compile_worker.gd"
## Operation-owned copies followed by the ordinary pinned native compile gate.
const SceneCommands = preload("scene_commands.gd")
const SceneFields = preload("scene_fields.gd")

func compile_request() -> Dictionary:
	var before: Variant = request.get("author",{})
	var source := Author.new()
	var error: String = source.restore_author(before)
	if not error.is_empty(): return {"success":false,"error":error}
	var command: Variant = request.get("scene_command",{})
	var directory: String = str(request.get("asset_directory",""))
	if not command is Dictionary or command.get("op") != "scene_set_sky" or not command.get("values",{}) is Dictionary or directory != "res://mujoco_assets/scene/" + directory.get_file() or directory.get_file().length() != 32 or not directory.get_file().is_valid_hex_number(false): return {"success":false,"error":"Invalid scene asset operation"}
	command = command.duplicate(true)
	var files: Variant = request.get("files",{})
	if not files is Dictionary: return {"success":false,"error":"Invalid scene file selection"}
	command.dependencies = {}; var observations := {}; var destinations := {}
	if not files.is_empty():
		if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory)) != OK: return {"success":false,"error":"Cannot create private sky asset directory"}
		var marker := FileAccess.open(directory.path_join(".scene-operation"),FileAccess.WRITE)
		if not marker: return {"success":false,"error":"Cannot mark the owned sky asset directory"}
		marker.store_string(directory.get_file()); marker.close()
	for raw_key in files:
		var key: String = str(raw_key)
		if key not in SceneFields.FILE_FIELDS: return {"success":false,"error":"Unknown sky file field"}
		var path: String = str(files[raw_key])
		if path.is_empty() or not FileAccess.file_exists(path): return {"success":false,"error":"Sky image does not exist: " + path}
		if path.get_extension().to_lower() not in ["png","ktx"]: return {"success":false,"error":"Sky input must be standard PNG or KTX: " + path}
		var hash: String = str(observations.get(path,""))
		if hash.is_empty():
			hash = FileAccess.get_sha256(path)
			if hash.is_empty(): return {"success":false,"error":"Cannot hash sky input: " + path}
			observations[path] = hash
		elif FileAccess.get_sha256(path) != hash:
			return {"success":false,"error":"Sky input changed between repeated face references: " + path}
		var target: String = directory.path_join(hash + "." + path.get_extension().to_lower())
		if not destinations.has(target):
			if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory)) != OK: return {"success":false,"error":"Cannot create private sky asset directory"}
			if DirAccess.copy_absolute(ProjectSettings.globalize_path(path),ProjectSettings.globalize_path(target)) != OK or FileAccess.get_sha256(target) != hash or FileAccess.get_sha256(path) != hash: return {"success":false,"error":"Sky input changed while copying: " + path}
			destinations[target] = hash
		command.values[key] = target; command.dependencies[target] = hash
	var transaction: Dictionary = SceneCommands.execute(source,command)
	if not str(transaction.get("error","")).is_empty(): return {"success":false,"error":transaction.error}
	for path in observations:
		if FileAccess.get_sha256(path) != observations[path]: return {"success":false,"error":"Sky input changed before validation: " + str(path)}
	request.author = transaction.after; request.op = "verify_or_compile"
	var result: Dictionary = super.compile_request()
	if not result.get("success",false):
		for path in observations:
			if str(path).get_extension().to_lower() == "ktx":
				result.error = "Pinned MuJoCo 3.16 cannot load this KTX as a three-channel sky cube. " + str(result.get("error","Native sky validation failed")); break
		return result
	for path in observations:
		if FileAccess.get_sha256(path) != observations[path]: return {"success":false,"error":"Sky input changed during native validation: " + str(path)}
	for path in destinations:
		if FileAccess.get_sha256(path) != destinations[path]: return {"success":false,"error":"Copied sky image changed during native validation"}
	result.scene_transaction = transaction
	result.scene_command = command
	result.scene_files = destinations
	return result
