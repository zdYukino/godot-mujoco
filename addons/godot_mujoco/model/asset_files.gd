@tool
extends RefCounted

const IMPORT_ROOT := "res://mujoco_models/imports"
const IMPORT_OWNER := ".mjcf_import_owner.bin"
const Artifact = preload("editor_artifact.gd")

# A cancelled worker may still be exiting after OS.kill(). Keep this small
# retirement owner on the tree, independently of the panel/controller lifetime.
class ImportRetirement extends RefCounted:
	var tree: SceneTree
	var path: String
	var identity: String
	var document: String
	var process_ids: Array
	var deadline: int
	var callback: Callable
	var next_poll := 0

	func start(value_tree: SceneTree, value_path: String, value_identity: String, value_document: String, pids: Array) -> void:
		tree = value_tree; path = value_path; identity = value_identity; document = value_document; process_ids = pids
		deadline = Time.get_ticks_msec() + 30000
		callback = tick.bind(self)
		tree.process_frame.connect(callback)
		tick(self)

	func tick(_keeper: RefCounted) -> void:
		if Time.get_ticks_msec() < next_poll: return
		next_poll = Time.get_ticks_msec() + 100
		process_ids = process_ids.filter(func(pid): return load("res://addons/godot_mujoco/model/asset_files.gd").process_is_running(pid))
		if not process_ids.is_empty():
			if Time.get_ticks_msec() < deadline: return
			push_warning("MJCF import worker has not retired; its private assets were retained: " + path)
		else:
			load("res://addons/godot_mujoco/model/asset_files.gd").remove_owned_import(path, identity, document)
		if tree.process_frame.is_connected(callback): tree.process_frame.disconnect(callback)
		callback = Callable()

static func import_directory(document: String, identity: String) -> String:
	return IMPORT_ROOT.path_join(Artifact.digest(document).left(24)).path_join(identity)

static func create_import_directory(document: String, identity: String) -> Dictionary:
	if identity.is_empty() or identity != identity.validate_filename() or identity.contains(".") or identity.contains("/") or identity.contains("\\"):
		return {"error":"Invalid import operation identity"}
	var path := import_directory(document, identity)
	if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK or DirAccess.dir_exists_absolute(path): return {"error":"Cannot reserve a private import directory"}
	if DirAccess.make_dir_absolute(path) != OK: return {"error":"Cannot create a private import directory"}
	var marker := FileAccess.open(path.path_join(IMPORT_OWNER), FileAccess.WRITE)
	if not marker:
		DirAccess.remove_absolute(path)
		return {"error":"Cannot record import directory ownership"}
	marker.store_var({"operation_id":identity, "document_id":document, "directory":path})
	marker.close()
	return {"error":"", "directory":path}

static func owns_import(path: String, identity: String, document: String) -> bool:
	if path != import_directory(document, identity): return false
	var marker := FileAccess.open(path.path_join(IMPORT_OWNER), FileAccess.READ)
	if not marker: return false
	var value: Variant = marker.get_var(false)
	return value is Dictionary and value == {"operation_id":identity, "document_id":document, "directory":path}

static func remove_owned_import(path: String, identity: String, document: String) -> void:
	if owns_import(path, identity, document): remove_staging(path)

static func process_is_running(pid: int) -> bool:
	if pid <= 0: return false
	# Godot's Unix OS.kill reaps its child without updating is_process_running's
	# cache. Query process existence independently after cancellation.
	if OS.has_feature("linux"): return DirAccess.dir_exists_absolute("/proc/" + str(pid))
	if OS.has_feature("windows"): return OS.is_process_running(pid)
	if OS.has_feature("macos") or OS.get_name().ends_with("BSD"):
		var output := []
		return OS.execute("/bin/ps", PackedStringArray(["-p", str(pid), "-o", "pid="]), output) == 0 and not "".join(output).strip_edges().is_empty()
	return true # Unsupported process observation retains assets conservatively.

static func retire_import(tree: SceneTree, path: String, identity: String, document: String, process_id: int, retiring: Array = []) -> void:
	var pids := retiring.duplicate()
	if process_id > 0 and not pids.has(process_id): pids.append(process_id)
	pids = pids.filter(func(pid): return process_is_running(pid))
	if pids.is_empty():
		remove_owned_import(path, identity, document)
	elif is_instance_valid(tree):
		ImportRetirement.new().start(tree, path, identity, document, pids)

static func remove_staging(path: String) -> void:
	var directory := DirAccess.open(path)
	if directory:
		directory.include_hidden = true
		for name in directory.get_files():
			directory.remove(name)
		for name in directory.get_directories():
			remove_staging(path.path_join(name))
	DirAccess.remove_absolute(path)

static func failure(stage: String, error: String) -> Dictionary:
	remove_staging(stage)
	return {"error":error}

static func source_files(path: String, visited: Dictionary) -> String:
	if visited.has(path): return ""
	if not FileAccess.file_exists(path): return "Missing source include: " + path
	visited[path] = true
	var parser := XMLParser.new()
	if parser.open(path) != OK: return "Cannot read source XML: " + path
	while parser.read() == OK:
		if parser.get_node_type() == XMLParser.NODE_ELEMENT and parser.get_node_name() == "include":
			var file := parser.get_named_attribute_value_safe("file")
			var error := source_files(file if file.is_absolute_path() else path.get_base_dir().path_join(file).simplify_path(), visited)
			if not error.is_empty(): return error
	return ""

