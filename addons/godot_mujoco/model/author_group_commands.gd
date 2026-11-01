@tool
extends RefCounted
## Complete document candidates with scoped mutation and atomic group rosters.
const Xml = preload("author_xml.gd")
const Author = preload("author_resource.gd")
const Commands = preload("author_commands.gd")
const Schema = preload("author_merge_schema.gd")
const SceneCommands = preload("scene_commands.gd")

static func execute(design: Resource, scope: String, command: Dictionary) -> Dictionary:
	var before: Dictionary = design.author_snapshot()
	var working := Author.new()
	var error := working.restore_author(before)
	if not error.is_empty(): return {"error":error}
	working.cached_entities = design.cached_entities.duplicate(true)
	var operation: String = command.get("op", "")
	var group_id: String = command.get("group_id", scope)
	if SceneCommands.handles(command):
		var result := SceneCommands._apply(working, scope, command)
		if not str(result.get("error", "")).is_empty() or result.get("confirmation_required", false): return result
		if result.get("unchanged", false):
			result.before = before; result.after = before.duplicate(true)
			return result
		return _finish(working, before, result, str(result.get("origin_group", "")))
	if operation in ["set_group_pose", "duplicate_group", "delete_group", "rename_group"]:
		if scope not in ["", "@world"] and group_id != scope: return {"error":"The group command targets another canonical group"}
		var result := _group_command(working, group_id, command)
		if not result.error.is_empty() or result.get("confirmation_required", false): return result
		return _finish(working, before, result, str(result.get("group_id", group_id)))
	# Ordinary edits acquire membership from their granted view scope. A field
	# intended for explicit group operations cannot redirect a new global record.
	group_id = scope
	var prepared := command.duplicate(true)
	var stage: Dictionary = design.scope_snapshot(scope)
	if not scope.is_empty():
		if scope != "@world" and not design.groups.has(scope): return {"error":"This canonical group no longer exists"}
		var allowed := {}
		for entity in stage.entities: allowed[entity.id] = true
		for actuator in stage.actuators: allowed[actuator.id] = true
		if scope != "@world": allowed[str(design.groups[scope].frame_id)] = true
		for key in ["id", "parent_id", "actuator_id", "joint_id"]:
			var identity: String = prepared.get(key, "")
			if not identity.is_empty() and not allowed.has(identity): return {"error":"The command target belongs to another canonical group"}
		if scope != "@world":
			if operation.begins_with("add_") and operation != "add_actuator" and str(prepared.get("id", "")).is_empty(): prepared.id = design.groups[scope].frame_id
			if operation == "reparent" and str(prepared.get("parent_id", "")).is_empty(): prepared.parent_id = design.groups[scope].frame_id
			if operation == "pose" and str(stage.by_id.get(prepared.get("id", ""), {}).get("parent_id", "")).is_empty(): prepared.transform = design.group_pose(scope) * prepared.get("transform", Transform3D.IDENTITY)
	if group_id.is_empty(): group_id = owner_of(design, str(command.get("id", command.get("joint_id", ""))))
	var original: Dictionary = Xml.find(design.tree, str(prepared.get("id", "")))
	var result := Commands._apply(working, prepared)
	if not result.error.is_empty() or result.get("confirmation_required", false): return result
	# The legacy command helper intentionally has a smaller reference table.
	# Complete canonical rename/copy repair uses the pinned typed schema surface.
	var replacements := {}
	if operation == "rename" and not original.is_empty(): replacements[Xml.entity_kind(original) + ":" + str(original.attrs.get("name", ""))] = str(prepared.name)
	if operation == "duplicate":
		for old in result.get("id_map", {}):
			var previous := Xml.find(design.tree, str(old))
			var copied := Xml.find(working.tree, str(result.id_map[old]))
			if not previous.is_empty() and not copied.is_empty() and previous.attrs.has("name"):
				var kind := Schema.object_kind(previous, str(Xml.parent(design.tree, str(old)).get("tag", "")))
				replacements[kind + ":" + str(previous.attrs.name)] = str(copied.attrs.name)
	var old_ids := {}
	for node in Xml.walk(design.tree): old_ids[node.id] = true
	for reference in Schema.references(working.tree):
		if operation == "duplicate" and old_ids.has(reference.element.id): continue
		var key: String = reference.kind + ":" + reference.name
		if replacements.has(key): reference.element.attrs[reference.key] = replacements[key]
	return _finish(working, before, result, group_id)

static func owner_of(design: Resource, identity: String) -> String:
	for group_id in design.groups:
		if identity == design.groups[group_id].get("frame_id") or identity in design.groups[group_id].get("entity_ids", []): return str(group_id)
	return ""

static func _finish(design: Resource, before: Dictionary, result: Dictionary, origin: String) -> Dictionary:
	reconcile_membership(design, before, origin)
	var error := Schema.validate_references(design.tree)
	if not error.is_empty(): return {"error":error}
	design.revision = int(before.revision) + 1
	var after: Dictionary = design.author_snapshot()
	var verified := Author.new()
	error = verified.restore_author(after)
	if not error.is_empty(): return {"error":error}
	result.before = before; result.after = after
	return result

static func reconcile_membership(design: Resource, before: Dictionary, origin := "") -> void:
	var objects := Schema.objects(design.tree)
	var records := {}; var parents := {}; var source_names := {}
	for record in objects:
		records[record.element.id] = record
		var label: String = record.element.attrs.get("name", "")
		if not label.is_empty(): source_names[record.kind + ":" + label] = record.element.id
	_index_parents(design.tree, "", parents)
	var old_ids := {}
	for node in Xml.walk(before.tree): old_ids[node.id] = true
	var frames := {}
	for group_id in design.groups: frames[design.groups[group_id].frame_id] = group_id
	var source: Dictionary = design.entity_snapshot()
	for group_id in design.groups:
		var group: Dictionary = design.groups[group_id]
		var frame := Xml.find(design.tree, str(group.frame_id))
		var members := {}; var assets := {}; var actuators := {}
		for identity in group.get("entity_ids", []):
			if records.has(identity) and not _in_world_tree(identity, parents, design.tree): members[identity] = true
		for record in objects:
			var identity: String = record.element.id
			var owner := identity
			while not owner.is_empty() and not frames.has(owner): owner = parents.get(owner, "")
			if frames.get(owner, "") == group_id or (group_id == origin and not old_ids.has(identity) and not _in_world_tree(identity, parents, design.tree)): members[identity] = true
		# Shared dependencies remain legal and referenced newly staged meshes join
		# the roster even when the importer appended them before this command.
		var pending: Array = members.keys()
		var visited := {}
		while not pending.is_empty():
			var identity: String = pending.pop_back()
			if visited.has(identity): continue
			visited[identity] = true
			var record: Dictionary = records.get(identity, {})
			if record.is_empty(): continue
			if record.kind in ["mesh", "material", "texture", "hfield"]: assets[identity] = true
			if record.kind == "actuator": actuators[identity] = true
			var references := Schema.references(record.element)
			var entity: Dictionary = source.by_id.get(identity, {})
			for key in ["mesh", "material", "hfield"]:
				if entity.get("attrs", {}).has(key): references.append({"kind":key, "name":str(entity.attrs[key])})
			for reference in references:
				if reference.kind not in ["mesh", "material", "texture", "hfield"]: continue
				var dependency: String = source_names.get(reference.kind + ":" + reference.name, "")
				if not dependency.is_empty() and not members.has(dependency): members[dependency] = true; pending.append(dependency)
		group.entity_ids = members.keys(); group.asset_ids = assets.keys(); group.actuator_ids = actuators.keys()
		group.root_ids = []
		for child in frame.get("children", []):
			if child.has("id"): group.root_ids.append(child.id)
		var aliases: Dictionary = group.get("local_names", {}).duplicate(true)
		for identity in aliases.keys():
			if not members.has(identity): aliases.erase(identity)
		for identity in members:
			if not aliases.has(identity): aliases[identity] = str(records[identity].element.attrs.get("name", ""))
		group.local_names = aliases
	for field in ["initial_pose", "initial_controls", "mesh_options"]:
		var values: Dictionary = design.get(field)
		for identity in values.keys():
			if not records.has(identity): values.erase(identity)

static func _index_parents(node: Dictionary, parent: String, output: Dictionary) -> void:
	if not node.has("id"): return
	output[node.id] = parent
	for child in node.get("children", []): _index_parents(child, node.id, output)

static func _in_world_tree(identity: String, parents: Dictionary, tree: Dictionary) -> bool:
	var world := Xml.section(tree, "worldbody")
	var current := identity
	while not current.is_empty():
		if current == world.get("id"): return true
		current = parents.get(current, "")
	return false

static func _group_command(design: Resource, identity: String, command: Dictionary) -> Dictionary:
	if not design.groups.has(identity): return {"error":"This canonical group no longer exists"}
	var group: Dictionary = design.groups[identity]
	var operation: String = command.op
	var result := {"error":"", "affected":[], "omitted":[], "group_id":identity}
	match operation:
		"rename_group":
			var label: String = str(command.get("name", "")).strip_edges()
			if label.is_empty(): return {"error":"Group names cannot be empty"}
			group.label = label
		"set_group_pose":
			var pose: Variant = command.get("transform")
			if not pose is Transform3D or not pose.is_finite() or not pose.basis.is_equal_approx(pose.basis.orthonormalized()) or pose.basis.determinant() <= 0: return {"error":"Group placement must be a finite rigid transform"}
			var frame := Xml.find(design.tree, str(group.frame_id))
			var delta: Transform3D = pose * design.group_pose(identity).affine_inverse()
			_transform_free_state(design, group.entity_ids, delta)
			Xml.write_pose(frame.attrs, pose); group.placement = pose
			result.affected = group.entity_ids.duplicate()
		"duplicate_group":
			return _duplicate_group(design, identity, command)
		"delete_group":
			var removed := {}
			for member in group.entity_ids:
				if member not in group.asset_ids: removed[member] = true
			removed[group.frame_id] = true
			var objects := Schema.objects(design.tree)
			var targets := {}
			for object in objects:
				if removed.has(object.element.id): targets[object.kind + ":" + str(object.element.attrs.get("name", ""))] = true
			var impacts: Array = []
			var progress := true
			while progress:
				progress = false
				for object in objects:
					if removed.has(object.element.id) or object.kind in ["mesh", "material", "texture", "hfield", "body", "joint", "geom", "site", "frame"]: continue
					if not Schema.references(object.element).any(func(ref): return targets.has(ref.kind + ":" + ref.name)): continue
					removed[object.element.id] = true; progress = true
					targets[object.kind + ":" + str(object.element.attrs.get("name", ""))] = true
					impacts.append({"id":object.element.id, "type":object.kind, "name":object.element.attrs.get("name", object.kind)})
			if not impacts.is_empty() and not command.get("confirmed", false): return {"error":"", "confirmation_required":true, "impacts":impacts}
			for member in removed: Commands.remove(design.tree, member)
			design.groups.erase(identity)
			result.affected = removed.keys()
	return result

static func _duplicate_group(design: Resource, identity: String, command: Dictionary) -> Dictionary:
	var original: Dictionary = design.groups[identity]
	var wrapper := {"tag":"mujoco", "attrs":{}, "children":[], "id":Xml.uuid()}
	var world := Xml.section(wrapper, "worldbody", true)
	world.children.append(Xml.find(design.tree, str(original.frame_id)).duplicate(true))
	for section in design.tree.children:
		if section.tag not in ["actuator", "sensor", "tendon", "equality", "contact", "custom"]: continue
		for child in section.children:
			if child.get("id", "") in original.entity_ids: Xml.section(wrapper, section.tag, true).children.append(child.duplicate(true))
	var ids := {}
	Xml.clone_ids(wrapper, ids)
	var reserved := {}
	for record in Schema.objects(design.tree): reserved[record.kind + ":" + str(record.element.attrs.get("name", ""))] = true
	var replacements := {}
	for record in Schema.objects(wrapper):
		var old: String = record.element.attrs.get("name", "")
		if old.is_empty(): continue
		var label := old + "_copy"
		while reserved.has(record.kind + ":" + label): label += "_2"
		reserved[record.kind + ":" + label] = true
		replacements[record.kind + ":" + old] = label; record.element.attrs.name = label
	for reference in Schema.references(wrapper):
		var key: String = reference.kind + ":" + reference.name
		if replacements.has(key): reference.element.attrs[reference.key] = replacements[key]
	for section in wrapper.children: Xml.section(design.tree, section.tag, true).children.append_array(section.children)
	var group_id := identity + "_copy"
	while design.groups.has(group_id): group_id += "_2"
	var group: Dictionary = original.duplicate(true)
	group.id = group_id; group.label = command.get("name", str(original.label) + " copy"); group.frame_id = ids[original.frame_id]
	for field in ["root_ids", "entity_ids", "actuator_ids", "asset_ids"]:
		var members: Array = []
		for member in original[field]: members.append(ids.get(member, member))
		group[field] = members
	group.local_names = {}
	for member in original.get("local_names", {}): group.local_names[ids.get(member, member)] = original.local_names[member]
	design.groups[group_id] = group
	for field in ["initial_pose", "initial_controls", "mesh_options"]:
		var values: Dictionary = design.get(field)
		for old in ids:
			if values.has(old): values[ids[old]] = values[old].duplicate(true) if values[old] is Array or values[old] is Dictionary else values[old]
	if command.has("transform"):
		var moved := _group_command(design, group_id, {"op":"set_group_pose", "transform":command.transform})
		if not moved.error.is_empty(): return moved
	return {"error":"", "group_id":group_id, "selected_group_id":group_id, "group":group.duplicate(true), "selected":group.frame_id, "id_map":ids, "names":replacements, "affected":group.entity_ids.duplicate(), "omitted":[]}

static func _transform_free_state(design: Resource, members: Array, delta: Transform3D) -> void:
	for identity in members:
		if not design.initial_pose.has(identity): continue
		var node := Xml.find(design.tree, str(identity))
		if node.get("tag") != "freejoint" and (node.get("tag") != "joint" or design.effective_attrs(node).get("type", "hinge") != "free"): continue
		var values: Array = design.initial_pose[identity]
		if values.size() != 7: continue
		var pose := Transform3D(Xml.mj_basis(Basis(Quaternion(values[4],values[5],values[6],values[3]))), Xml.mj_vector(Vector3(values[0],values[1],values[2])))
		var moved := delta * pose
		var position := Xml.source_vector(moved.origin)
		var rotation := Xml.source_basis(moved.basis).get_rotation_quaternion()
		design.initial_pose[identity] = [position.x, position.y, position.z, rotation.w, rotation.x, rotation.y, rotation.z]
