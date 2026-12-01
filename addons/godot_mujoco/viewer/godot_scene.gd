extends Node3D
## Convert official abstract diagnostic geoms; authored surfaces keep their materials.
## MuJoCo 3.16 classic/render_gl3.c shape conventions; see src/viewer/UPSTREAM.md.
var pool: Array[Node3D] = []
const Decorations = preload("native_decoration.gd")
var _resources := Decorations.new()
var meshes: Dictionary = _resources.meshes
func primitive(kind: int, dimensions: Vector3) -> Mesh:
	return _resources.primitive(kind, dimensions)
func apply(frame: Dictionary, world: Node3D) -> void:
	visible=not world.native_view_active
	if not visible: return
	var geoms: Array=frame.get("decorations",[])
	while pool.size()<geoms.size():
		var root := Node3D.new(); add_child(root)
		var surface := MeshInstance3D.new(); root.add_child(surface)
		var material := StandardMaterial3D.new(); material.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED; material.no_depth_test=false
		material.cull_mode=BaseMaterial3D.CULL_DISABLED
		surface.material_override=material
		var label := Label3D.new(); label.billboard=BaseMaterial3D.BILLBOARD_ENABLED; label.font_size=24; label.pixel_size=.002; root.add_child(label)
		for unused in 2:
			var head := MeshInstance3D.new(); head.material_override=material; root.add_child(head)
		pool.append(root)
	for i in pool.size():
		var root := pool[i]; root.visible=i<geoms.size()
		if not root.visible: continue
		var data: Dictionary=geoms[i]; root.global_transform=data.transform
		var surface: MeshInstance3D=root.get_child(0); var label: Label3D=root.get_child(1)
		var parts: Array[Dictionary] = _resources.parts(data)
		for index in 3:
			var part_node: MeshInstance3D = root.get_child(0 if index == 0 else index + 1)
			part_node.visible = index < parts.size()
			if index < parts.size():
				part_node.mesh = parts[index].mesh
				part_node.transform = parts[index].transform
		_resources.configure_material(surface.material_override, data.color)
		label.text=data.label; label.modulate=data.color; label.visible=not label.text.is_empty()
