@tool
extends RefCounted
## Accepted preview decorations and ephemeral picking data. Never owns source,
## native compilation, physics, or an independently authored actuator pose.
const Fields = preload("actuator_fields.gd")
const Decorations = preload("../viewer/native_decoration.gd")
const Occlusion = preload("mesh_occlusion.gd")
var _occlusion_owner := get_instance_id()
var _collection: WeakRef
var _generation := ""
var _model_id := 0
var _instance_id := ""
var _entries: Array[Dictionary] = []
var _relative := Transform3D.IDENTITY
var _resources := Decorations.new()
var _faces: Dictionary = {}

static func bind_source(payload: Dictionary, design: Resource) -> Dictionary:
	var result := payload.duplicate(true)
	var by_name := {}
	var stage: Dictionary = design.entity_snapshot()
	for source in stage.get("actuators", []):
		if Fields.editable(design, source, stage): by_name[str(source.attrs.get("name", ""))] = source
	var records: Array = []
	for native in result.get("records", []):
		var source: Dictionary = by_name.get(str(native.get("native_name", "")), {})
		if source.is_empty(): continue
		var record: Dictionary = native.duplicate(true)
		record["source_id"] = str(source.id)
		record["source_family"] = str(source.tag)
		record["source_target"] = str(source.attrs.get("joint", ""))
		records.append(record)
	result["records"] = records
	return result

static func record_valid(value: Variant) -> bool:
	if not value is Dictionary: return false
	if not value.get("transform") is Transform3D or not value.transform.is_finite(): return false
	if not value.get("size") is Vector3 or not value.size.is_finite(): return false
	if not value.get("color") is Color: return false
	for component in [value.color.r, value.color.g, value.color.b, value.color.a]:
		if not is_finite(component): return false
	for key in ["type", "objtype", "objid", "category", "segid", "scene_index", "transmission_type", "target_joint_type", "control_address", "control_count", "output_address", "output_count", "activation_address", "activation_count"]:
		if not value.get(key) is int: return false
	if value.objtype != 19 or value.category != 4 or value.objid < 0: return false
	if not value.get("model_geom") is bool or value.model_geom: return false
	if not value.get("supported_joint") is bool or not value.supported_joint: return false
	if value.type not in [100, 101]: return false
	if value.control_count != 1 or value.output_count != 1: return false
	for key in ["native_name", "source_id", "source_family", "source_target", "target_joint", "label"]:
		if not value.get(key) is String: return false
	if value.source_id.is_empty(): return false
	return _numbers(value.get("native_position"), 3) and _numbers(value.get("native_matrix"), 9)

static func payload_valid(value: Variant) -> bool:
	if not value is Dictionary or value.get("error") != "": return false
	if value.get("coordinates") != "godot" or value.get("coordinate_space") != "host_local": return false
	if not value.get("records") is Array or not value.records.all(record_valid): return false
	for key in ["nactuator", "nu", "nout"]:
		if not value.get(key) is int or value[key] < 0: return false
	for record in value.records:
		if record.objid >= value.nactuator or record.control_address < 0 or record.control_address + record.control_count > value.nu: return false
		if record.output_address < 0 or record.output_address + record.output_count > value.nout: return false
	var options: Variant = value.get("options")
	if not options is Dictionary or not options.get("actuator") is bool or not options.get("activation") is bool: return false
	if options.get("category_mask") != 4 or not options.get("groups") is Array or options.groups.size() != 6: return false
	if not options.groups.all(func(flag): return flag is bool): return false
	var scales: Variant = value.get("scales")
	if not scales is Dictionary: return false
	for key in ["meansize", "actuatorlength", "actuatorwidth"]:
		if typeof(scales.get(key)) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(scales[key]): return false
	for key in ["actuator", "actuatornegative", "actuatorpositive"]:
		if not _numbers(scales.get(key), 4): return false
	var state: Variant = value.get("state")
	if not state is Dictionary or state.get("phase") != "accepted_preview_no_forward": return false
	if typeof(state.get("time")) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(state.time): return false
	for key in ["qpos", "qvel", "ctrl", "act"]:
		if not _numbers(state.get(key)): return false
	return state.ctrl.size() == value.nu

static func _numbers(value: Variant, count := -1) -> bool:
	if not value is Array or (count >= 0 and value.size() != count): return false
	for number in value:
		if typeof(number) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(number): return false
	return true

static func _qualified(model: Node) -> bool:
	if not is_instance_valid(model) or model.is_queued_for_deletion() or not model.is_inside_tree() or not model.get("design") or not model.get("author_scene"): return false
	var manager: RefCounted = model.author_scene
	if Engine.is_editor_hint() and manager.verification_state != "ready": return false
	return not manager.last_valid.is_empty() and model.design.matches_author_snapshot(manager.last_valid) and model.design.validated_context == model.compilation_signature() and model.design.validation_error.is_empty()

static func _key(model: Node) -> String:
	if not _qualified(model): return ""
	return "%d:%d:%s:%s" % [model.get_instance_id(), model.design.get_instance_id(), model.design_instance_id, model.author_scene.compile_token]

func clear() -> void:
	Occlusion.release(_occlusion_owner)
	_collection = null; _generation = ""; _model_id = 0; _instance_id = ""
	_entries.clear(); _faces.clear(); _resources.clear()

func prepare(collection: Node3D) -> bool:
	if not is_instance_valid(collection) or not collection is MjActuators3D or collection.is_queued_for_deletion() or not collection.is_inside_tree() or collection._retiring or collection.has_meta("_mj_actuators_retiring"):
		clear(); return false
	var model: Node = collection.collection_model()
	var generation := _key(model)
	if generation.is_empty(): clear(); return false
	var document_host: Node3D = model.author_document_host()
	if not is_instance_valid(document_host) or document_host.is_queued_for_deletion() or not document_host.is_inside_tree(): clear(); return false
	# Canonical previews are World-local; legacy previews are Model-local.
	# The native serializer already converted axes. Only placement is applied here.
	var relative := collection.global_transform.affine_inverse() * document_host.global_transform
	if _generation == generation and _collection and _collection.get_ref() == collection and _relative == relative: return true
	clear()
	var payload: Dictionary = model.design.cached_actuator_markers
	if not payload_valid(payload): return false
	_collection = weakref(collection); _generation = generation
	_model_id = model.get_instance_id(); _instance_id = model.design_instance_id; _relative = relative
	var grouped := {}
	for native in payload.records:
		if not grouped.has(native.source_id): grouped[native.source_id] = []
		grouped[native.source_id].append(native)
	# Stable source order breaks equal-depth ties; list order is never durable ID.
	for source in Fields.scope_snapshot(model).get("actuators", []):
		for native in grouped.get(str(source.id), []):
			if native.native_name != str(source.attrs.get("name", "")): continue
			var record: Dictionary = native.duplicate(true)
			record["local_transform"] = relative * record.transform
			record["hit_id"] = _entries.size() + 1
			var parts: Array[Dictionary] = _resources.parts(record)
			_entries.append({"record":record, "parts":parts, "bounds":_bounds(record.local_transform, parts)})
	return true

func _current() -> bool:
	var collection: Variant = _collection.get_ref() if _collection else null
	if not is_instance_valid(collection) or not collection is MjActuators3D or collection.is_queued_for_deletion() or not collection.is_inside_tree() or collection._retiring or collection.has_meta("_mj_actuators_retiring"):
		clear(); return false
	if _generation != _key(collection.collection_model()): clear(); return false
	return true

func snapshot() -> Dictionary:
	if not _current(): return {}
	var collection: Node3D = _collection.get_ref()
	var records: Array = []
	for entry in _entries:
		var record: Dictionary = entry.record.duplicate(true)
		record["world_transform"] = collection.global_transform * record.local_transform
		records.append(record)
	return {"generation":_generation, "model_id":_model_id, "instance_id":_instance_id, "records":records}

func entries() -> Array[Dictionary]:
	if not _current(): return []
	return _entries.duplicate(true)

func material(color: Color) -> StandardMaterial3D:
	return _resources.material(color)

static func _bounds(pose: Transform3D, parts: Array[Dictionary]) -> AABB:
	var bounds := AABB()
	var started := false
	for part in parts:
		var next: AABB = (pose * part.transform) * part.mesh.get_aabb()
		bounds = bounds.merge(next) if started else next
		started = true
	return bounds

func pick(camera: Camera3D, position: Vector2, expected_generation := "") -> Dictionary:
	if not _current() or not is_instance_valid(camera): return {}
	if not expected_generation.is_empty() and expected_generation != _generation: return {}
	var collection: Node3D = _collection.get_ref()
	var origin := camera.project_ray_origin(position)
	var direction := camera.project_ray_normal(position).normalized()
	var forward := -camera.global_basis.z.normalized()
	var inverse := collection.global_transform.affine_inverse()
	var local_origin := inverse * origin
	var local_direction := (inverse.basis * direction).normalized()
	var nearest := INF
	var selected := {}
	for entry in _entries:
		var bounds: AABB = entry.bounds
		if bounds.intersects_ray(local_origin, local_direction) == null: continue
		for part in entry.parts:
			var mesh: Mesh = part.mesh
			if not _faces.has(mesh): _faces[mesh] = mesh.get_faces()
			var faces: PackedVector3Array = _faces[mesh]
			var pose: Transform3D = entry.record.local_transform * part.transform
			for vertex in range(0, faces.size(), 3):
				var hit: Variant = Geometry3D.ray_intersects_triangle(local_origin, local_direction, pose * faces[vertex], pose * faces[vertex + 1], pose * faces[vertex + 2])
				if hit == null: continue
				var world_hit: Vector3 = collection.global_transform * hit
				var depth := (world_hit - camera.global_position).dot(forward)
				if depth < camera.near or depth > camera.far: continue
				var distance: float = (world_hit - origin).dot(direction)
				if distance > 0 and distance < nearest:
					nearest = distance
					selected = {"source_id":entry.record.source_id, "hit_id":entry.record.hit_id, "generation":_generation, "model_id":_model_id, "distance":distance}
	if not selected.is_empty() and Occlusion.blocked(camera, origin, direction, nearest, self): return {}
	return selected

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE: Occlusion.release(_occlusion_owner)
