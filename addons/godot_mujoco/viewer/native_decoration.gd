@tool
extends RefCounted
## Resource-only mjvGeom adapter. Native local Z is Godot local Y after the
## shared native coordinate conversion. Sizes themselves remain native triples.
## MuJoCo 3.16 classic/render_gl3.c conventions; see src/viewer/UPSTREAM.md.
var meshes: Dictionary = {}
var materials: Dictionary = {}

func primitive(kind: int, dimensions: Vector3) -> Mesh:
	var key := "%d:" % kind + var_to_bytes(dimensions).hex_encode()
	if meshes.has(key): return meshes[key]
	var mesh: Mesh
	if kind in [103, 108]:
		var vertices := PackedVector3Array([Vector3.ZERO, Vector3(0, dimensions.z, 0)]) if kind == 103 else PackedVector3Array([Vector3.ZERO, Vector3(dimensions.x, 0, 0), Vector3(0, 0, -dimensions.y)])
		var arrays := []; arrays.resize(Mesh.ARRAY_MAX); arrays[Mesh.ARRAY_VERTEX] = vertices
		var shape := ArrayMesh.new(); shape.add_surface_from_arrays(Mesh.PRIMITIVE_LINES if kind == 103 else Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh = shape
	elif kind == 104:
		var vertices := PackedVector3Array()
		var corners: Array[Vector3] = []
		for x in [-1, 1]:
			for y in [-1, 1]:
				for z in [-1, 1]: corners.append(Vector3(x * dimensions.x, y * dimensions.z, z * dimensions.y))
		for a in 8:
			for bit in [1, 2, 4]:
				var b: int = a ^ bit
				if a < b: vertices.append(corners[a]); vertices.append(corners[b])
		var arrays := []; arrays.resize(Mesh.ARRAY_MAX); arrays[Mesh.ARRAY_VERTEX] = vertices
		var wire := ArrayMesh.new(); wire.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)
		mesh = wire
	else:
		match kind:
			2, 4:
				var sphere := SphereMesh.new(); sphere.radius = maxf(.0001, dimensions.x); sphere.height = 2 * sphere.radius; mesh = sphere
			3:
				var capsule := CapsuleMesh.new(); capsule.radius = maxf(.0001, dimensions.x); capsule.height = maxf(2 * capsule.radius, 2 * (dimensions.z + dimensions.x)); mesh = capsule
			5, 100, 101, 102:
				var cylinder := CylinderMesh.new(); cylinder.top_radius = maxf(.0002, dimensions.x); cylinder.bottom_radius = cylinder.top_radius; cylinder.height = maxf(.0001, 2 * dimensions.z); mesh = cylinder
			200:
				var cone := CylinderMesh.new(); cone.top_radius = 0; cone.bottom_radius = maxf(.0002, dimensions.x); cone.height = maxf(.0001, dimensions.z); mesh = cone
			6:
				var box := BoxMesh.new(); box.size = Vector3(dimensions.x, dimensions.z, dimensions.y) * 2; mesh = box
			_:
				return null
	if meshes.size() >= 512: meshes.clear()
	meshes[key] = mesh
	return mesh

func parts(record: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if record.get("model_geom", false): return result
	var kind: int = record.get("type", -1)
	var dimensions: Vector3 = record.get("size", Vector3.ZERO)
	if not dimensions.is_finite(): return result
	if kind in [100, 101, 102]:
		# Unit meshes avoid PrimitiveMesh minimum dimensions. Zero/tiny native
		# sizes stay zero/tiny instead of acquiring an invented visible radius.
		var double_arrow := kind == 102
		var shaft := _arrow_shaft(double_arrow)
		var shaft_scale := Vector3(dimensions.x, dimensions.z * (2. / 3 if double_arrow else 1. / 3), dimensions.y)
		result.append({"mesh":shaft, "transform":Transform3D(Basis.from_scale(shaft_scale), Vector3(0, 0 if double_arrow else dimensions.z / 6, 0))})
		var head := primitive(200, Vector3(1, 0, 1))
		var width := 1. if kind == 101 else 1.75
		var head_scale := Vector3(width * dimensions.x, dimensions.z / 6, width * dimensions.y)
		for index in (2 if double_arrow else 1):
			# An exact half turn preserves zero extents; sin(PI) at float32
			# precision would manufacture a thin wedge on a degenerate arrow.
			var rotation := Basis.from_scale(Vector3(-1, -1, 1)) if index == 1 else Basis.IDENTITY
			result.append({"mesh":head, "transform":Transform3D(rotation * Basis.from_scale(head_scale), Vector3(0, dimensions.z * 5. / 12 * (1 if index == 0 else -1), 0))})
		return result
	var shape := primitive(kind, dimensions)
	if not shape: return result
	var scale := Vector3.ONE
	if kind == 4 and dimensions.x > 0: scale = Vector3(1, dimensions.z / dimensions.x, dimensions.y / dimensions.x)
	result.append({"mesh":shape, "transform":Transform3D(Basis.from_scale(scale), Vector3.ZERO)})
	return result

func _arrow_shaft(open_ends: bool) -> Mesh:
	var key := "arrow_shaft:%s" % open_ends
	if meshes.has(key): return meshes[key]
	var mesh := CylinderMesh.new()
	mesh.top_radius = 1; mesh.bottom_radius = 1; mesh.height = 1
	mesh.cap_top = not open_ends; mesh.cap_bottom = not open_ends
	if meshes.size() >= 512: meshes.clear()
	meshes[key] = mesh
	return mesh

static func configure_material(value: StandardMaterial3D, color: Color) -> void:
	value.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	value.no_depth_test = false
	value.cull_mode = BaseMaterial3D.CULL_DISABLED
	value.albedo_color = color
	value.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA if color.a < 1. else BaseMaterial3D.TRANSPARENCY_DISABLED

func material(color: Color, billboard := false) -> StandardMaterial3D:
	# Display strings round components and can alias nearby native colors.
	var key := var_to_bytes([color, billboard]).hex_encode()
	if materials.has(key): return materials[key]
	var value := StandardMaterial3D.new()
	configure_material(value, color)
	if billboard: value.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	if materials.size() >= 256: materials.clear()
	materials[key] = value
	return value

func label_mesh(text: String) -> Mesh:
	var key := "label:" + text
	if meshes.has(key): return meshes[key]
	var value := TextMesh.new()
	value.text = text; value.font_size = 24; value.pixel_size = .002
	if meshes.size() >= 512: meshes.clear()
	meshes[key] = value
	return value

func clear() -> void:
	meshes.clear()
	materials.clear()
