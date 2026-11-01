@tool
extends RefCounted
## Pure, source-preserving canonical MJCF import planning. Returned values are
## deeply immutable. Native qualification and the atomic history commit belong
## to the document host; neither planning nor resolving writes source or files.
const Xml = preload("author_xml.gd")
const Author = preload("author_resource.gd")
const Schema = preload("author_merge_schema.gd")
const Defaults = preload("author_merge_defaults.gd")
const SKY_SOURCE_FIELDS = ["builtin", "file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback", "gridsize", "gridlayout"]

static func plan(base: Resource, incoming: Resource, options: Dictionary = {}) -> Dictionary:
	var result := {"error":"", "ready":false, "before":base.author_snapshot(), "after":{}, "conflicts":[], "group":{}, "maps":{"ids":{}, "names":{}, "classes":{}, "dependencies":{}, "groups":{}, "references":[], "state":{}}, "dependency_changes":{"added":{}, "removed":{}, "reused":{}}, "provenance_changes":{}, "base_instance_id":base.get_instance_id(), "context":options.get("context", {}).duplicate(true), "generation":str(options.get("generation", ""))}
	var working := Author.new()
	var source := Author.new()
	var error := working.restore_author(result.before)
	if error.is_empty(): error = source.restore_author(incoming.author_snapshot())
	if not error.is_empty(): return _failure(result, error)
	for design in [working, source]:
		error = Schema.supported(design.tree)
		# Each source must own its references before names can be combined. An
		# unresolved input must not bind accidentally to the other document.
		if error.is_empty(): error = Schema.validate_references(design.tree)
		if error.is_empty(): error = design.validate_dependencies()
		if not error.is_empty(): return _failure(result, error)
	var base_aliases := {}
	var source_aliases := {}
	_consolidate(working.tree, Schema.ADDITIVE_SECTIONS + ["compiler"], base_aliases)
	_consolidate(source.tree, Schema.ADDITIVE_SECTIONS + ["compiler"], source_aliases)
	result.maps["existing_ids"] = base_aliases
	var placement: Variant = options.get("placement", Transform3D.IDENTITY)
	if not placement is Transform3D or not placement.is_finite() or not placement.basis.is_equal_approx(placement.basis.orthonormalized()) or placement.basis.determinant() < 0.0:
		return _failure(result, "Group placement must be a finite rigid Transform3D without scale or reflection")
	var current_compiler := Schema.compiler(working.tree)
	var source_compiler := Schema.compiler(source.tree)
	# A new, empty World has no inference semantics to preserve yet.
	var adopt_compiler := Schema.objects(working.tree).is_empty() and current_compiler.is_empty() and Xml.section(working.tree, "default").is_empty()
	if adopt_compiler: current_compiler = source_compiler
	error = Defaults.compiler_error(current_compiler, source_compiler)
	if not error.is_empty(): return _failure(result, error)
	error = Defaults.normalize_angles(source.tree, source_compiler, current_compiler)
	if not error.is_empty(): return _failure(result, error)
	var used_ids := {}
	for node in Xml.walk(working.tree): used_ids[node.id] = true
	var id_map: Dictionary = result.maps.ids
	for node in Xml.walk(source.tree):
		var old: String = node.id
		node.id = Schema.allocate(old, used_ids)
		id_map[old] = node.id
	for old in source_aliases: id_map[old] = id_map[source_aliases[old]]
	var group_names := {}
	for identity in working.groups: group_names[identity] = true
	# Adopt an existing single author source as a group before adding another.
	var base_group_id := ""
	if working.groups.is_empty() and not Schema.objects(working.tree).is_empty():
		base_group_id = Schema.allocate(working.document_id, group_names)
	var group_id := Schema.allocate(str(options.get("group_id", source.document_id)), group_names)
	if group_id.is_empty(): return _failure(result, "An import group needs a nonempty stable identity")
	result.maps.groups[source.document_id] = group_id
	for source_group in source.groups: result.maps.groups[source_group] = group_id
	var used_classes := {"main":true}
	var needs_base_isolation := false
	for child in working.tree.children:
		if child.tag != "default": continue
		for prototype in child.children:
			if prototype.tag != "default" and not str(prototype.tag).begins_with("#"): needs_base_isolation = true
	if needs_base_isolation:
		var isolated := Defaults.isolate(working.tree, "document_" + working.document_id.left(12), used_classes, used_ids)
		if not isolated.error.is_empty(): return _failure(result, isolated.error)
	else:
		for node in Xml.walk(working.tree):
			if node.tag == "default" and node.attrs.has("class"): used_classes[node.attrs.class] = true
	var isolated := Defaults.isolate(source.tree, "group_" + group_id.validate_node_name(), used_classes, used_ids)
	if not isolated.error.is_empty(): return _failure(result, isolated.error)
	result.maps.classes = isolated.classes
	if not base_group_id.is_empty():
		# Isolate inheritance before introducing the placement frame. The frame
		# itself then needs no childclass, retaining the source pose-edit contract.
		var base_world := Schema.section(working.tree, "worldbody", used_ids)
		var base_frame := _frame(base_world, base_group_id, Transform3D.IDENTITY, used_ids)
		working.groups[base_group_id] = _group(working, base_group_id, working.document_id, str(working.tree.attrs.get("model", "Model")), base_frame, Transform3D.IDENTITY, working.provenance)
	var used_names := {"body":{"world":true}}
	for object in Schema.objects(working.tree):
		var kind: String = object.kind
		if not used_names.has(kind): used_names[kind] = {}
		var desired: String = object.element.attrs.get("name", "")
		if not desired.is_empty():
			if used_names[kind].has(desired): return _failure(result, "Duplicate current object name: " + kind + ":" + desired)
			used_names[kind][desired] = true
	for object in Schema.objects(working.tree):
		if str(object.element.attrs.get("name", "")).is_empty(): object.element.attrs.name = Schema.allocate(object.kind + "_" + str(object.element.id).left(10), used_names[object.kind])
	var current_sky := _skies(working.tree)
	var incoming_sky := _skies(source.tree)
	if current_sky.size() > 1 or incoming_sky.size() > 1: return _failure(result, "Canonical MJCF has one skybox slot; resolve multiple source skybox textures before merging")
	for object in Schema.objects(source.tree):
		var kind: String = object.kind
		var old_name: String = object.element.attrs.get("name", "")
		if not used_names.has(kind): used_names[kind] = {}
		if not old_name.is_empty() and result.maps.names.has(kind + ":" + old_name): return _failure(result, "Duplicate incoming object name: " + kind + ":" + old_name)
		var desired := old_name if not old_name.is_empty() else kind + "_" + str(object.element.id).left(10)
		if not current_sky.is_empty() and incoming_sky.has(object.element):
			desired = current_sky[0].attrs.name
			_alias(id_map, object.element.id, current_sky[0].id)
			object.element.id = current_sky[0].id
		else: desired = Schema.allocate(desired, used_names[kind])
		if not old_name.is_empty(): result.maps.names[kind + ":" + old_name] = desired
		object.element.attrs.name = desired
	for reference in Schema.references(source.tree):
		var key: String = reference.kind + ":" + reference.name
		if result.maps.names.has(key):
			reference.element.attrs[reference.key] = result.maps.names[key]
			result.maps.references.append({"id":reference.element.id, "attribute":reference.key, "kind":reference.kind, "before":reference.name, "after":result.maps.names[key]})
	var combined_dependencies: Dictionary = working.dependencies.duplicate(true)
	for path in source.dependencies:
		var destination: String = path
		for existing in working.dependencies:
			if working.dependencies[existing] == source.dependencies[path] and str(existing).get_extension().to_lower() == str(path).get_extension().to_lower():
				destination = existing
				break
		result.maps.dependencies[path] = destination
		combined_dependencies[destination] = source.dependencies[path]
	for node in Xml.walk(source.tree):
		for key in Schema.FILE_FIELDS:
			var path: String = node.get("attrs", {}).get(key, "")
			if result.maps.dependencies.has(path): node.attrs[key] = result.maps.dependencies[path]
	# Initial dictionaries and mesh settings use the same canonical source IDs.
	for field in ["initial_pose", "initial_controls", "mesh_options"]:
		var destination: Dictionary = working.get(field)
		result.maps.state[field] = {}
		for identity in source.get(field):
			if not id_map.has(identity): return _failure(result, "Unknown incoming " + field + " identity: " + str(identity))
			destination[id_map[identity]] = source.get(field)[identity].duplicate(true) if source.get(field)[identity] is Array or source.get(field)[identity] is Dictionary else source.get(field)[identity]
			result.maps.state[field][identity] = id_map[identity]
	var source_world := Schema.section(source.tree, "worldbody", used_ids)
	var source_frame := _frame(source_world, group_id, placement, used_ids)
	if not used_names.has("frame"): used_names.frame = {}
	source_frame.attrs.name = Schema.allocate("frame_" + str(source_frame.id).left(10), used_names.frame)
	var group := _group(source, group_id, source.document_id, str(options.get("label", source.tree.attrs.get("model", "Model"))), source_frame, placement, source.provenance)
	group.local_names = {}
	for record in Schema.objects(incoming.tree):
		var old_name: String = record.element.attrs.get("name", "")
		if not old_name.is_empty() and id_map.has(record.element.id): group.local_names[id_map[record.element.id]] = old_name
	# Source sections have one canonical container; every retained source ID has
	# an explicit alias, including the incoming root and section containers.
	_alias(id_map, source.tree.id, working.tree.id)
	if adopt_compiler:
		for child in source.tree.children:
			if child.tag == "compiler": working.tree.children.append(child.duplicate(true))
	for child in source.tree.children:
		if str(child.tag).begins_with("#"):
			working.tree.children.append(child.duplicate(true))
		elif child.tag == "default":
			var defaults := Schema.section(working.tree, "default", used_ids)
			_alias(id_map, child.id, defaults.id)
			defaults.children.append_array(child.children.duplicate(true))
		elif child.tag in Schema.ADDITIVE_SECTIONS:
			var target := Schema.section(working.tree, child.tag, used_ids)
			_alias(id_map, child.id, target.id)
			for nested in child.children:
				if not current_sky.is_empty() and incoming_sky.has(nested):
					current_sky[0].children.append_array(nested.children.duplicate(true))
					continue
				target.children.append(nested.duplicate(true))
		elif child.tag in Schema.UNIQUE_SECTIONS:
			_unique_metadata(working.tree, child, [str(child.tag)], id_map, used_ids)
		elif child.tag == "compiler" and not adopt_compiler:
			_alias_containers(child, Schema.section(working.tree, "compiler", used_ids), id_map)
		elif child.tag in ["extension", "keyframe", "deformable"]:
			# Empty unsupported sections can still carry retained source comments.
			var target := Schema.section(working.tree, child.tag, used_ids)
			_alias(id_map, child.id, target.id)
			target.children.append_array(child.children.duplicate(true))
	var current_fields := _unique_fields(working.tree)
	var incoming_fields := _unique_fields(source.tree)
	if not current_sky.is_empty() and not incoming_sky.is_empty():
		for key in incoming_sky[0].attrs:
			if key not in ["name", "type"]: incoming_fields["asset/skybox/@" + str(key)] = str(incoming_sky[0].attrs[key])
		for key in current_sky[0].attrs:
			if key not in ["name", "type"]: current_fields["asset/skybox/@" + str(key)] = str(current_sky[0].attrs[key])
	for path in incoming_fields:
		var value: String = incoming_fields[path]
		if current_fields.has(path) and not Schema.equal_value(current_fields[path], value): result.conflicts.append({"path":path, "current":current_fields[path], "incoming":value})
		elif not current_fields.has(path): _set_field(working.tree, path, value, used_ids)
	working.dependencies = combined_dependencies
	working.groups[group_id] = group
	error = _state_error(working)
	if not error.is_empty(): return _failure(result, error)
	_place_free_state(working, group, source_frame.attrs)
	var imports: Dictionary = working.provenance.get("imports", {}).duplicate(true)
	imports[group_id] = {"document_id":source.document_id, "provenance":source.provenance.duplicate(true)}
	working.provenance.imports = imports
	working.revision = base.revision + 1
	_reconcile_dependencies(working)
	result.group = group.duplicate(true)
	result.provenance_changes[group_id] = imports[group_id].duplicate(true)
	result.after = working.author_snapshot()
	result.dependency_changes = _dependency_changes(base.dependencies, working.dependencies, result.maps.dependencies)
	# Pin the complete incoming declarations too: resolution rechecks bytes even
	# when a particular incoming sky attribute will later be discarded.
	result["input_dependencies"] = {"current":base.dependencies.duplicate(true), "incoming":incoming.dependencies.duplicate(true)}
	result["available_dependencies"] = combined_dependencies.duplicate(true)
	return Schema.frozen(result)

static func resolve(operation: Dictionary, choices: Dictionary = {}, amendments: Dictionary = {}) -> Dictionary:
	var result: Dictionary = operation.duplicate(true)
	if not result.get("error", "").is_empty(): return Schema.frozen(result)
	result.ready = false
	var design := Author.new()
	var error := design.restore_author(result.get("after", {}))
	if not error.is_empty(): return _failure(result, error)
	var used := {}
	for node in Xml.walk(design.tree): used[node.id] = true
	for conflict in result.conflicts:
		var choice: Variant = choices.get(conflict.path, "")
		if choice not in ["overwrite", "discard"]: return _failure(result, "Choose overwrite or discard for " + str(conflict.path))
		if choice == "overwrite": _set_field(design.tree, conflict.path, conflict.incoming, used)
	# Source-mode repair is a separate explicit user decision. In particular an
	# incoming builtin can conflict with a retained file which had no incoming
	# conflict row. Keep the original baseline/plan and never silently clear it.
	for path in amendments:
		if not path is String or not path.begins_with("asset/skybox/@") or path.trim_prefix("asset/skybox/@") not in SKY_SOURCE_FIELDS:
			return _failure(result, "Only Sky source/layout attributes can be explicitly cleared")
		if amendments[path] != null: return _failure(result, "Sky source amendments must explicitly remove an attribute with null")
		var skies := _skies(design.tree)
		if skies.is_empty(): return _failure(result, "There is no Sky source attribute to clear")
		skies[0].attrs.erase(path.trim_prefix("asset/skybox/@"))
	for manifests in result.get("input_dependencies", {}).values():
		for path in manifests:
			if not FileAccess.file_exists(path) or FileAccess.get_sha256(path) != manifests[path]: return _failure(result, "Import dependency changed since planning: " + str(path))
	design.dependencies = result.get("available_dependencies", design.dependencies).duplicate(true)
	_reconcile_dependencies(design)
	result.after = design.author_snapshot()
	error = source_mode_error(design.tree)
	if error.is_empty(): error = Schema.validate_references(design.tree)
	if error.is_empty(): error = _state_error(design)
	if error.is_empty(): error = design.validate_dependencies()
	if not error.is_empty(): return _failure(result, error)
	result.after = design.author_snapshot()
	result.dependency_changes = _dependency_changes(result.before.dependencies, design.dependencies, result.maps.dependencies)
	result.ready = true
	result["choices"] = choices.duplicate(true)
	result["amendments"] = amendments.duplicate(true)
	result["requires_native_validation"] = true
	return Schema.frozen(result)

static func check_current(candidate: Dictionary, current: Resource, context: Dictionary = {}, generation: String = "") -> String:
	if not candidate.get("error", "").is_empty() or not candidate.get("ready", false): return "The import candidate is unresolved or invalid"
	if current.get_instance_id() != candidate.get("base_instance_id"): return "The target author Resource changed during import"
	if not current.matches_author_snapshot(candidate.get("before", {})): return "The canonical source changed during import; plan again"
	if candidate.get("context", {}) != context: return "The import compilation context changed"
	if candidate.get("generation", "") != generation: return "The import operation was superseded or cancelled"
	for manifests in candidate.get("input_dependencies", {}).values():
		for path in manifests:
			if not FileAccess.file_exists(path) or FileAccess.get_sha256(path) != manifests[path]: return "Import dependency changed before commit: " + str(path)
	return ""

static func source_mode_error(tree: Dictionary) -> String:
	var skies := _skies(tree)
	if skies.size() > 1: return "Only one canonical skybox texture is allowed"
	for sky in skies:
		var attrs: Dictionary = sky.attrs
		var builtin: bool = attrs.get("builtin", "none") != "none"
		var file: bool = not str(attrs.get("file", "")).is_empty()
		var faces := 0
		for key in Schema.FILE_FIELDS:
			if key != "file" and not str(attrs.get(key, "")).is_empty(): faces += 1
		if builtin and (file or faces > 0): return "Sky source conflict: asset/skybox/@builtin ignores selected file/face fields; explicitly clear one source mode"
		if file and faces > 0: return "Sky source conflict: asset/skybox/@file ignores selected face fields; explicitly clear one source mode"
		if not builtin and not file and faces == 0: return "Skybox needs a procedural builtin, one file, or face files"
		if file:
			var grid := Xml.numbers(attrs.get("gridsize", "1 1"))
			if grid.size() != 2 or grid[0] < 1 or grid[1] < 1 or grid[0] != floor(grid[0]) or grid[1] != floor(grid[1]) or grid[0] * grid[1] > 12: return "Skybox gridsize must contain two positive integers with product at most 12"
			var layout: String = attrs.get("gridlayout", "")
			if grid[0] * grid[1] > 1 and layout.length() != int(grid[0] * grid[1]): return "Skybox gridlayout must match gridsize"
			var used := {}
			for face in layout:
				if face not in ["R", "L", "U", "D", "F", "B", "."] or (face != "." and used.has(face)): return "Skybox gridlayout has an invalid or repeated cube face"
				used[face] = true
	return ""

static func _failure(result: Dictionary, message: String) -> Dictionary:
	result.error = message
	result.ready = false
	return Schema.frozen(result)

static func _alias(mapping: Dictionary, old: String, canonical: String) -> void:
	for key in mapping:
		if mapping[key] == old: mapping[key] = canonical

static func _alias_containers(source: Dictionary, target: Dictionary, mapping: Dictionary) -> void:
	_alias(mapping, source.id, target.id)
	for child in source.children:
		if not child.has("id"): continue
		var matching := Xml.section(target, child.tag)
		if not matching.is_empty(): _alias_containers(child, matching, mapping)

static func _consolidate(tree: Dictionary, tags: Array, aliases: Dictionary) -> void:
	var sections := {}
	var children: Array = []
	for child in tree.children:
		if child.tag not in tags or not sections.has(child.tag):
			children.append(child)
			if child.tag in tags: sections[child.tag] = child
			continue
		var destination: Dictionary = sections[child.tag]
		aliases[child.id] = destination.id
		destination.attrs.merge(child.attrs, true)
		if child.tag == "compiler": _combine_compiler(destination, child, aliases)
		else: destination.children.append_array(child.children)
	tree.children = children

static func _combine_compiler(target: Dictionary, source: Dictionary, aliases: Dictionary) -> void:
	for child in source.children:
		if not child.has("id"):
			target.children.append(child)
			continue
		var matching := Xml.section(target, child.tag)
		if matching.is_empty(): target.children.append(child)
		else:
			aliases[child.id] = matching.id
			matching.attrs.merge(child.attrs, true)
			_combine_compiler(matching, child, aliases)

static func _frame(world: Dictionary, group_id: String, placement: Transform3D, used: Dictionary) -> Dictionary:
	var frame := Schema.element("frame", group_id + ":placement", used)
	Xml.write_pose(frame.attrs, placement)
	frame.children = world.children
	world.children = [frame]
	return frame

static func _group(design: Resource, identity: String, source_id: String, label: String, frame: Dictionary, placement: Transform3D, provenance: Dictionary) -> Dictionary:
	var result := {"id":identity, "label":label, "source_document_id":source_id, "frame_id":frame.id, "root_ids":[], "entity_ids":[], "actuator_ids":[], "asset_ids":[], "local_names":{}, "placement":placement, "provenance":provenance.duplicate(true)}
	for child in frame.children:
		if child.has("id"): result.root_ids.append(child.id)
	for object in Schema.objects(design.tree):
		result.entity_ids.append(object.element.id)
		if not str(object.element.attrs.get("name", "")).is_empty(): result.local_names[object.element.id] = str(object.element.attrs.name)
		if object.kind == "actuator": result.actuator_ids.append(object.element.id)
		if object.kind in ["mesh", "material", "texture", "hfield"]: result.asset_ids.append(object.element.id)
	return result

static func _skies(tree: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for child in tree.get("children", []):
		if child.tag != "asset": continue
		for texture in child.children:
			if texture.tag == "texture" and texture.attrs.get("type", "cube") == "skybox": result.append(texture)
	return result

static func _unique_fields(tree: Dictionary) -> Dictionary:
	var result := {}
	for section in tree.children:
		if section.tag in Schema.UNIQUE_SECTIONS: _fields(section, str(section.tag), result)
	return result

static func _fields(node: Dictionary, path: String, output: Dictionary) -> void:
	for key in node.get("attrs", {}): output[path + "/@" + str(key)] = str(node.attrs[key])
	for child in node.get("children", []):
		if not str(child.tag).begins_with("#"): _fields(child, path + "/" + str(child.tag), output)

static func _containers(tree: Dictionary, chain: Array) -> Array[Dictionary]:
	var current: Array[Dictionary] = [tree]
	for tag in chain:
		var next: Array[Dictionary] = []
		for owner in current:
			for child in owner.children:
				if child.tag == tag: next.append(child)
		current = next
	return current

static func _container(tree: Dictionary, chain: Array, used: Dictionary) -> Dictionary:
	var found := _containers(tree, chain)
	if not found.is_empty(): return found.back()
	var owner := tree
	for tag in chain: owner = Schema.section(owner, tag, used)
	return owner

static func _set_field(tree: Dictionary, path: String, value: String, used: Dictionary) -> void:
	var parts: Array = Array(path.split("/"))
	var key: String = str(parts.pop_back()).trim_prefix("@")
	if parts == ["asset", "skybox"]:
		var skies := _skies(tree)
		if not skies.is_empty(): skies[0].attrs[key] = value
		return
	var matching := _containers(tree, parts)
	for index in range(matching.size() - 1, -1, -1):
		if matching[index].attrs.has(key): matching[index].attrs[key] = value; return
	_container(tree, parts, used).attrs[key] = value

static func _unique_metadata(tree: Dictionary, node: Dictionary, chain: Array, aliases: Dictionary, used: Dictionary) -> void:
	var destination := _container(tree, chain, used)
	_alias(aliases, node.id, destination.id)
	for child in node.children:
		if str(child.tag).begins_with("#"): destination.children.append(child.duplicate(true))
		else: _unique_metadata(tree, child, chain + [str(child.tag)], aliases, used)

static func _reconcile_dependencies(design: Resource) -> void:
	var referenced := {}
	for node in Xml.walk(design.tree):
		for key in Schema.FILE_FIELDS:
			var path: String = node.get("attrs", {}).get(key, "")
			if not path.is_empty() and design.dependencies.has(path): referenced[path] = design.dependencies[path]
	design.dependencies = referenced

static func _dependency_changes(before: Dictionary, after: Dictionary, paths: Dictionary) -> Dictionary:
	var result := {"added":{}, "removed":{}, "reused":{}}
	for path in after:
		if not before.has(path): result.added[path] = after[path]
	for path in before:
		if not after.has(path): result.removed[path] = before[path]
	for path in paths:
		if path != paths[path] and after.has(paths[path]): result.reused[path] = paths[path]
	return result

static func _place_free_state(design: Resource, group: Dictionary, frame_attrs: Dictionary) -> void:
	var position := Xml.numbers(frame_attrs.pos)
	var quat: Array = Array(Xml.numbers(frame_attrs.quat))
	for identity in group.entity_ids:
		if not design.initial_pose.has(identity): continue
		var joint := Xml.find(design.tree, identity)
		if joint.get("tag") != "freejoint" and (joint.get("tag") != "joint" or design.effective_attrs(joint).get("type", "hinge") != "free"): continue
		var values: Variant = design.initial_pose[identity]
		if not values is Array or values.size() != 7: continue # _state_error reports malformed source data.
		var point := [0.0, float(values[0]), float(values[1]), float(values[2])]
		var rotated := Defaults.multiply(Defaults.multiply(quat, point), [quat[0], -quat[1], -quat[2], -quat[3]])
		var rotation := Defaults.multiply(quat, [float(values[3]), float(values[4]), float(values[5]), float(values[6])])
		design.initial_pose[identity] = [rotated[1] + position[0], rotated[2] + position[1], rotated[3] + position[2], rotation[0], rotation[1], rotation[2], rotation[3]]

static func _state_error(design: Resource) -> String:
	for identity in design.initial_pose:
		var node := Xml.find(design.tree, str(identity))
		if node.get("tag") not in ["joint", "freejoint"]: return "Initial pose references a missing joint: " + str(identity)
		var kind: String = "free" if node.tag == "freejoint" else design.effective_attrs(node).get("type", "hinge")
		var count: int = {"free":7, "ball":4}.get(kind, 1)
		var values: Variant = design.initial_pose[identity]
		if not values is Array or values.size() != count: return "Initial pose has the wrong coordinate count: " + str(identity)
		for value in values:
			if typeof(value) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(value): return "Initial pose must contain finite numbers"
	for identity in design.initial_controls:
		if Xml.parent(design.tree, str(identity)).get("tag") != "actuator": return "Initial control references a missing actuator: " + str(identity)
		var value: Variant = design.initial_controls[identity]
		if typeof(value) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(value): return "Initial controls must contain finite scalar values"
	return ""
