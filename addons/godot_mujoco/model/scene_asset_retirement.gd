@tool
extends Node
## A World may close before its killed worker exits. Cleanup outlives that World.
const Assets = preload("asset_files.gd")
var directory := ""
var processes: Array = []
var due := 0

static func retire(tree: SceneTree, path: String, pids: Array) -> void:
	if not is_instance_valid(tree) or path != "res://mujoco_assets/scene/" + path.get_file() or path.get_file().length() != 32 or not path.get_file().is_valid_hex_number(false): return
	var node: Node = load("res://addons/godot_mujoco/model/scene_asset_retirement.gd").new()
	node.directory = path; node.processes = pids.duplicate()
	tree.root.add_child(node,false,Node.INTERNAL_MODE_BACK)
	node.process_mode = Node.PROCESS_MODE_ALWAYS

func _process(_delta: float) -> void:
	if Time.get_ticks_msec() < due: return
	due = Time.get_ticks_msec() + 50
	for identity in processes:
		if int(identity) > 0 and Assets.process_is_running(int(identity)): return
	var marker := directory.path_join(".scene-operation")
	if FileAccess.file_exists(marker) and FileAccess.get_file_as_string(marker) == directory.get_file():
		var access := DirAccess.open(directory)
		if access:
			# The worker creates flat immutable files; no recursive arbitrary paths.
			for file in access.get_files(): DirAccess.remove_absolute(directory.path_join(file))
			DirAccess.remove_absolute(marker)
			DirAccess.remove_absolute(directory)
	queue_free()
