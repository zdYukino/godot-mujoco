@tool
extends RefCounted
## Editor depth rejection from rendered rigid meshes, never a physics query.
## TriangleMesh is the pinned engine's native BVH; no per-click vertex scan.
const MAX_MESHES := 32
static var _meshes: Dictionary = {}
static var _clock := 0
static var _builds := 0

static func stats() -> Dictionary:
	return {"meshes":_meshes.size(), "builds":_builds}

static func release(owner_id: int) -> void:
	for identity in _meshes.keys():
		var entry: Dictionary = _meshes[identity]
		entry.users.erase(owner_id)
		if entry.users.is_empty(): _retire(identity)

static func _retire(identity: int) -> void:
	if not _meshes.has(identity): return
	var entry: Dictionary = _meshes[identity]
	_meshes.erase(identity)
	var mesh: Variant = entry.mesh.get_ref()
	if is_instance_valid(mesh) and mesh.changed.is_connected(entry.callback): mesh.changed.disconnect(entry.callback)

static func _mesh_changed(identity: int) -> void:
	_retire(identity)

static func _prune() -> void:
	for identity in _meshes.keys():
		var entry: Dictionary = _meshes[identity]
		for user in entry.users.keys():
			if not is_instance_valid(entry.users[user].get_ref()): entry.users.erase(user)
		if not is_instance_valid(entry.mesh.get_ref()) or entry.users.is_empty(): _retire(identity)

static func _entry(mesh: Mesh, owner: RefCounted) -> Dictionary:
	_prune()
	_clock += 1
	var identity := mesh.get_instance_id()
	if _meshes.has(identity) and _meshes[identity].mesh.get_ref() != mesh: _retire(identity)
	if _meshes.has(identity):
		var entry: Dictionary = _meshes[identity]
		entry.used = _clock; entry.users[owner.get_instance_id()] = weakref(owner)
		return entry
	var tree := mesh.generate_triangle_mesh()
	if not tree: return {}
	var faces := tree.get_faces()
	if faces.is_empty(): return {}
	_builds += 1
	var spans: Array[int] = []
	var count := 0
	var skinned := false
	for surface in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(surface)
		var primitive: int = mesh.surface_get_primitive_type(surface) if mesh is ArrayMesh else Mesh.PRIMITIVE_TRIANGLES
		if arrays.size() == Mesh.ARRAY_MAX and arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array:
			var vertices: int = arrays[Mesh.ARRAY_INDEX].size() if arrays[Mesh.ARRAY_INDEX] is PackedInt32Array and not arrays[Mesh.ARRAY_INDEX].is_empty() else arrays[Mesh.ARRAY_VERTEX].size()
			if primitive == Mesh.PRIMITIVE_TRIANGLES: count += vertices / 3
			elif primitive == Mesh.PRIMITIVE_TRIANGLE_STRIP: count += maxi(0, vertices - 2)
			if arrays[Mesh.ARRAY_BONES] is PackedInt32Array and not arrays[Mesh.ARRAY_BONES].is_empty(): skinned = true
		spans.append(count)
	while _meshes.size() >= MAX_MESHES:
		var oldest: int = _meshes.keys()[0]
		for key in _meshes:
			if _meshes[key].used < _meshes[oldest].used: oldest = key
		_retire(oldest)
	var callback := _mesh_changed.bind(identity)
	mesh.changed.connect(callback)
	var entry := {"mesh":weakref(mesh), "tree":tree, "faces":faces, "spans":spans, "skinned":skinned, "used":_clock, "callback":callback, "users":{owner.get_instance_id():weakref(owner)}}
	_meshes[identity] = entry
	return entry

static func _policy(material: Material) -> Dictionary:
	if not material: return {"depth":true, "uncertain":false, "cull":BaseMaterial3D.CULL_BACK}
	if material is BaseMaterial3D:
		var writes_depth: bool = not material.no_depth_test and material.depth_draw_mode != BaseMaterial3D.DEPTH_DRAW_DISABLED
		var full_alpha: bool = material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA and material.blend_mode == BaseMaterial3D.BLEND_MODE_MIX and material.albedo_color.a >= 1
		var varying_alpha: bool = full_alpha and (material.albedo_texture != null or material.vertex_color_use_as_albedo or material.detail_enabled)
		# A full-alpha blend can cover the marker through transparent sorting
		# even without writing depth. Textured/vertex alpha cannot certify it.
		var depth: bool = (writes_depth and material.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and material.blend_mode == BaseMaterial3D.BLEND_MODE_MIX) or (full_alpha and not varying_alpha)
		# Cutout/hash/depth prepasses need fragment alpha, which this CPU query
		# cannot certify. Transparent depth-always passes can also hide a marker.
		var fragment_depth: bool = material.transparency in [BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.TRANSPARENCY_ALPHA_HASH, BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS] or (material.depth_draw_mode == BaseMaterial3D.DEPTH_DRAW_ALWAYS and not depth)
		var deformation: bool = material.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED or material.grow or material.proximity_fade_enabled or material.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_DISABLED
		return {"depth":depth, "uncertain":varying_alpha or (depth and deformation) or (writes_depth and fragment_depth), "cull":material.cull_mode}
	# An arbitrary shader's alpha/depth/displacement cannot be inferred from its
	# name. Yield ordinary editor selection when visibility cannot be certified.
	return {"depth":false, "uncertain":true, "cull":BaseMaterial3D.CULL_DISABLED}

static func _passes(material: Material, overlay: Material) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for index in 2:
		var current: Material = material if index == 0 else overlay
		if not current:
			if index == 0: result.append(_policy(null))
			continue
		var seen := {}
		while current:
			var identity := current.get_instance_id()
			if seen.has(identity):
				result.append({"depth":false, "uncertain":true, "cull":BaseMaterial3D.CULL_DISABLED})
				break
			seen[identity] = true
			result.append(_policy(current))
			current = current.next_pass
	return result

static func _surface(spans: Array[int], face: int) -> int:
	for surface in spans.size():
		if face < spans[surface]: return surface
	return -1

static func _deformed(instance: MeshInstance3D) -> bool:
	if instance.skin or (not instance.skeleton.is_empty() and instance.get_node_or_null(instance.skeleton) is Skeleton3D): return true
	for shape in instance.get_blend_shape_count():
		if instance.get_blend_shape_value(shape) != 0: return true
	return false

static func blocked(camera: Camera3D, origin: Vector3, direction: Vector3, distance: float, owner: RefCounted) -> bool:
	if not is_instance_valid(camera) or not camera.is_inside_tree(): return false
	var forward := -camera.global_basis.z.normalized()
	var denominator := direction.dot(forward)
	if denominator <= 0: return false
	var near_distance := maxf(0, (camera.near - (origin - camera.global_position).dot(forward)) / denominator)
	if near_distance >= distance: return false
	var begin := origin + direction * near_distance
	var end := origin + direction * distance
	var scenario := camera.get_world_3d().scenario
	for identity in RenderingServer.instances_cull_ray(begin, end, scenario):
		var instance: Variant = instance_from_id(identity)
		if not is_instance_valid(instance) or not instance is MeshInstance3D or instance.is_queued_for_deletion() or not instance.is_inside_tree() or not instance.is_visible_in_tree(): continue
		if (instance.layers & camera.cull_mask) == 0 or instance.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY: continue
		if instance.transparency > 0 and RenderingServer.get_current_rendering_method() == "forward_plus": continue
		var mesh: Mesh = instance.mesh
		if not mesh: continue
		var policies: Array[Dictionary] = []
		var opaque := false
		for surface in mesh.get_surface_count():
			var passes := _passes(instance.get_active_material(surface), instance.material_overlay)
			for policy in passes:
				if policy.uncertain: return true
				opaque = opaque or policy.depth
			policies.append({"passes":passes})
		if not opaque: continue
		if instance.visibility_range_fade_mode != GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED: return true
		if _deformed(instance): return true
		var pose: Transform3D = instance.global_transform
		if not pose.is_finite() or pose.basis.determinant() == 0: continue
		var inverse := pose.affine_inverse()
		var local_begin := inverse * begin
		var local_end := inverse * end
		if mesh.get_aabb().intersects_segment(local_begin, local_end) == null: continue
		var entry := _entry(mesh, owner)
		if entry.is_empty() or not is_instance_valid(instance) or instance.mesh != mesh: continue
		if entry.skinned: return true # Pose-dependent visibility is not a rigid-mesh certificate.
		var faces: PackedVector3Array = entry.faces
		var local_direction := (local_end - local_begin).normalized()
		# Skip transparent and culled intersections using native BVH traversal,
		# bounded by actual face count rather than scanning every triangle.
		for _hit in int(faces.size() / 3) + 1:
			var hit: Dictionary = entry.tree.intersect_segment(local_begin, local_end)
			if hit.is_empty(): break
			var position: Vector3 = hit.position
			var world_distance := ((pose * position) - origin).dot(direction)
			if world_distance >= distance: break
			var face: int = hit.get("face_index", -1)
			if face < 0 or face * 3 + 2 >= faces.size(): return true
			var surface := _surface(entry.spans, face)
			if surface < 0: return true
			var vertex := face * 3
			# Godot front faces use clockwise winding. The script-facing BVH
			# normal is flipped toward the ray, so recover the original side.
			var normal := (faces[vertex] - faces[vertex + 2]).cross(faces[vertex] - faces[vertex + 1])
			var facing := normal.dot(local_direction)
			for policy in policies[surface].passes:
				var visible: bool = policy.cull == BaseMaterial3D.CULL_DISABLED or (policy.cull == BaseMaterial3D.CULL_BACK and facing < 0) or (policy.cull == BaseMaterial3D.CULL_FRONT and facing > 0)
				if world_distance > 0 and policy.depth and visible: return true
			var remaining := (local_end - position).length()
			var step := maxf(.000001, position.length() * .000001)
			if remaining <= step: break
			local_begin = position + local_direction * step
	return false
