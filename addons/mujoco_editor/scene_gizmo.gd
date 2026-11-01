@tool
extends EditorNode3DGizmoPlugin
func _get_gizmo_name() -> String: return "MuJoCo scene lights"
func _has_gizmo(node: Node3D) -> bool: return node.has_method("scene_author_kind")
func _init() -> void:
	create_material("scene",Color(1,.82,.35))
	create_material("readonly",Color(.65,.65,.7))
func _redraw(gizmo: EditorNode3DGizmo) -> void:
	gizmo.clear()
	var node := gizmo.get_node_3d()
	if not is_instance_valid(node) or node.is_queued_for_deletion() or not node.has_method("scene_item") or not node.has_method("scene_author_kind"): return
	var record: Dictionary = node.scene_item()
	if record.is_empty(): return
	var lines := PackedVector3Array()
	if node.scene_author_kind() == "sky":
		for axis in [Vector3.RIGHT,Vector3.UP,Vector3.BACK]: lines.append(-axis*.13); lines.append(axis*.13)
	else:
		lines.append_array(PackedVector3Array([Vector3.ZERO,Vector3(0,0,-.6),Vector3(0,0,-.6),Vector3(.07,0,-.48),Vector3(0,0,-.6),Vector3(-.07,0,-.48)]))
		if record.type == "spot":
			var cutoff: Variant = record.fields.get("cutoff",{}).get("value")
			if cutoff is float or cutoff is int:
				var radius := minf(1.0,tan(deg_to_rad(minf(float(cutoff),80.0)))*.4)
				for index in 16:
					var a := TAU*index/16.0; var b := TAU*(index+1)/16.0
					lines.append(Vector3(cos(a)*radius,sin(a)*radius,-.4)); lines.append(Vector3(cos(b)*radius,sin(b)*radius,-.4))
	gizmo.add_lines(lines,get_material("scene" if record.get("editable",false) else "readonly",gizmo)); gizmo.add_collision_segments(lines)
