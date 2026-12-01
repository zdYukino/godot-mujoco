extends SceneTree
## Read PackedScene state without instantiating game scripts or changing scene
## content. Emit a minimal author/binding patch for canonicalize_examples.py.
const Source = preload("canonical_example_source.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Collision = preload("res://addons/godot_mujoco/model/collision_settings.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2: printerr("Expected output JSON and scene paths"); quit(2); return
	var result := {"error":"", "scenes":[]}
	for path in args.slice(1):
		var scene := _scene(str(path))
		if not str(scene.get("error", "")).is_empty():
			result.error = scene.error
			break
		result.scenes.append(scene)
	var file := FileAccess.open(args[0], FileAccess.WRITE)
	if not file: printerr("Cannot write example conversion manifest"); quit(2); return
	file.store_string(JSON.stringify(result, "\t")); file.close()
	if not str(result.error).is_empty(): printerr(result.error); quit(1); return
	print("CANONICAL_EXAMPLES_MANIFEST ", JSON.stringify({"scenes":result.scenes.size()}))
	quit(0)

func _scene(path: String) -> Dictionary:
	var packed := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if not packed: return {"error":"Cannot load example " + path}
	var state := packed.get_state()
	var properties := []
	var paths := []
	var worlds := []
	for index in state.get_node_count():
		var values := {}
		for property_index in state.get_node_property_count(index): values[str(state.get_node_property_name(index, property_index))] = state.get_node_property_value(index, property_index)
		properties.append(values)
		paths.append(str(state.get_node_path(index)).trim_prefix("./"))
		if values.get("world_design") is Author: worlds.append(index)
	var result := {"error":"", "path":path, "source_sha256":FileAccess.get_sha256(path), "worlds":[]}
	for world_index in worlds:
		var world_path: String = paths[world_index]
		if properties[world_index].get("canonical_authoring", false):
			var checked := _verify_canonical(world_index, paths, properties, worlds)
			if not str(checked.get("error", "")).is_empty(): return {"error":path + ": " + str(checked.error)}
			result.worlds.append(checked)
			continue
		var instances := []
		for index in properties.size():
			if not properties[index].get("design") is Author or _world_for(str(paths[index]), paths, worlds) != world_index: continue
			var relative: String = paths[index]
			var pose := _world_local_pose(index, world_index, paths, properties)
			instances.append({"design":properties[index].design, "path":relative, "label":str(state.get_node_name(index)), "pose":pose})
		var converted := Source.compose(properties[world_index].world_design, instances)
		if not str(converted.get("error", "")).is_empty(): return {"error":path + ": " + str(converted.error)}
		var design: Resource = converted.design
		var document: RefCounted = ClassDB.instantiate("MjEditorDocument")
		if not document.compile_author(design.worker_xml(Collision.world_values(design.tree)), design.native_initial_pose(), design.native_mesh_options(), design.native_initial_controls()): return {"error":path + ": " + document.get_error()}
		var counts := _counts(document.inspect().entities)
		var expected := {"body":0, "geom":0, "joint":0, "actuator":0}
		for instance in instances:
			if not document.compile_author(instance.design.worker_xml(Collision.world_values(design.tree)), instance.design.native_initial_pose(), instance.design.native_mesh_options(), instance.design.native_initial_controls()): return {"error":path + ": original Model " + str(instance.path) + ": " + document.get_error()}
			var original := _counts(document.inspect().entities)
			for kind in expected: expected[kind] += original[kind]
		if counts != expected: return {"error":path + ": native entity inventory changed during conversion: " + str(counts) + " != " + str(expected)}
		var serialized := {}
		for key in ["format_version", "document_id", "tree", "initial_pose", "initial_controls", "dependencies", "provenance", "groups", "mesh_options", "revision"]:
			serialized[key] = var_to_str(design.get(key))
		result.worlds.append({"path":world_path, "already_canonical":false, "properties":serialized, "bindings":converted.bindings, "fork_proof":converted.fork_proof, "counts":counts, "instance_count":instances.size(), "xml_sha256":design.xml().sha256_text()})
	return result

func _verify_canonical(world_index: int, paths: Array, properties: Array, worlds: Array) -> Dictionary:
	var source: Resource = properties[world_index].world_design
	var restored := Author.new()
	var error := restored.restore_author(source.author_snapshot())
	if not error.is_empty(): return {"error":error}
	var members := {}
	var projected := 0
	for index in properties.size():
		if _world_for(str(paths[index]), paths, worlds) != world_index: continue
		if properties[index].get("design") is Author: return {"error":"A canonical example still contains an independent Model source"}
		var group_id: String = str(properties[index].get("group_id", ""))
		if group_id.is_empty(): continue
		if not source.groups.has(group_id) or members.has(group_id): return {"error":"Missing or duplicate example Model group"}
		if not source.group_pose(group_id).is_equal_approx(_world_local_pose(index, world_index, paths, properties)): return {"error":"Example Model placement changed"}
		members[group_id] = true
		var stage: Dictionary = source.scope_snapshot(group_id)
		for child in properties.size():
			if not str(paths[child]).begins_with(str(paths[index]) + "/"): continue
			var identity: String = str(properties[child].get("entity_id", ""))
			if identity.is_empty(): continue
			if not stage.by_id.has(identity): return {"error":"Example author node escaped its Model scope: " + str(paths[child])}
			projected += 1
	if members.size() != source.groups.size(): return {"error":"Canonical example group has no actual Model view"}
	var document: RefCounted = ClassDB.instantiate("MjEditorDocument")
	if not document.compile_author(source.worker_xml(Collision.world_values(source.tree)), source.native_initial_pose(), source.native_mesh_options(), source.native_initial_controls()): return {"error":document.get_error()}
	return {"error":"", "path":str(paths[world_index]), "already_canonical":true, "instance_count":members.size(), "projected_nodes":projected, "counts":_counts(document.inspect().entities), "xml_sha256":source.xml().sha256_text()}

func _counts(entities: Array) -> Dictionary:
	var result := {"body":0, "geom":0, "joint":0, "actuator":0}
	for entity in entities:
		if result.has(str(entity.kind)) and not (entity.kind == "body" and entity.name == "world"): result[str(entity.kind)] += 1
	return result

func _world_for(path: String, paths: Array, worlds: Array) -> int:
	var result := -1
	var length := -1
	for index in worlds:
		var candidate: String = paths[index]
		if (candidate == "." or path.begins_with(candidate + "/")) and candidate.length() > length:
			result = int(index); length = candidate.length()
	return result

func _world_local_pose(index: int, world: int, paths: Array, properties: Array) -> Transform3D:
	var path: String = paths[index]
	var result := Transform3D.IDENTITY
	while path != str(paths[world]):
		var node_index := paths.find(path)
		if node_index < 0: break
		result = _local_pose(properties[node_index]) * result
		path = "." if not path.contains("/") else path.get_base_dir()
	return result

func _local_pose(properties: Dictionary) -> Transform3D:
	var result := Transform3D.IDENTITY
	for key in properties:
		var value: Variant = properties[key]
		match key:
			"transform": if value is Transform3D: result = value
			"position": if value is Vector3: result.origin = value
			"rotation": if value is Vector3: result.basis = Basis.from_euler(value)
			"rotation_degrees": if value is Vector3: result.basis = Basis.from_euler(value * PI / 180.0)
			"quaternion": if value is Quaternion: result.basis = Basis(value)
			"scale": if value is Vector3: result.basis = result.basis.orthonormalized().scaled_local(value)
	return result
