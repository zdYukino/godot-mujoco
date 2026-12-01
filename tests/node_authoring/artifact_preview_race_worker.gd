extends "res://addons/godot_mujoco/model/compile_worker.gd"
## Retire a generated mesh after both production cache passes, before the real
## worker verifies published preview hashes. The pinned source stays untouched.
var cache_passes := 0

func cache_visual_meshes(geometry: Array) -> String:
	var error := super.cache_visual_meshes(geometry)
	if not error.is_empty(): return error
	cache_passes += 1
	if cache_passes == 2 and not repaired_preview_paths.is_empty():
		if DirAccess.remove_absolute(repaired_preview_paths[0]) != OK:
			return "Failed to remove generated preview for the publication race"
	return ""
