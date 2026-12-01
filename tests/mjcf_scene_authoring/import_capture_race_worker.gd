extends "res://addons/godot_mujoco/model/compile_worker.gd"
## Fault timing only: every parse/copy/manifest/native/result path remains the
## production worker. The normal configurable worker_script seam admits this.
const FIRST := "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 3 2\nf 1 2 4\nf 1 4 3\nf 2 3 4\n"
const SECOND := "v 0 0 0\nv 2 0 0\nv 0 1 0\nv 0 0 1\nf 1 3 2\nf 1 2 4\nf 1 4 3\nf 2 3 4\n"
var swapped := false

func bytes_digest(buffer: PackedByteArray) -> String:
	var digest := super.bytes_digest(buffer)
	if not swapped and buffer == FIRST.to_utf8_buffer():
		swapped = true
		var path: String = str(request.source).get_base_dir().path_join("shared.obj")
		var stream := FileAccess.open(path, FileAccess.WRITE)
		stream.store_buffer(SECOND.to_utf8_buffer()); stream.close()
	return digest
