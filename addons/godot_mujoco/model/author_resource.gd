@tool
class_name MjAuthorResource
extends Resource
## Persistent author data. Compilation is optional and never a condition of saving.
const Xml = preload("author_xml.gd")
signal design_changed
@export_storage var format_version := 1
@export_storage var document_id := ""
@export_storage var tree: Dictionary = {}
@export_storage var initial_pose: Dictionary = {}
@export_storage var initial_controls: Dictionary = {}
@export_storage var dependencies: Dictionary = {}
@export_storage var provenance: Dictionary = {}
## Canonical import groups contain source identities, never a second XML tree.
@export_storage var groups: Dictionary = {}
@export_storage var revision := 0
@export_storage var validated_revision := -1
@export_storage var validation_error := ""
@export_storage var cached_entities: Array = []
@export_storage var cached_geometry: Array = []
@export_storage var cached_actuator_markers: Dictionary = {}
@export_storage var collision_geometry: Array = []
@export_storage var cache_path := ""
@export_storage var mesh_options: Dictionary = {}
@export_storage var collision_stats: Array = []
@export_storage var validated_context := ""
@export_storage var compiled_snapshot: Dictionary = {}
@export_storage var editor_artifact_stamp: Dictionary = {}
var _source_epoch := 0
var _projection_epoch := -1
var _projection_source: Dictionary = {}
var _projection: Dictionary = {}
var _scope_cache: Dictionary = {}
var _entity_paths: Dictionary = {}

static func from_xml(text: String) -> Dictionary:
	var parsed := Xml.parse(text)
	if not parsed.error.is_empty(): return parsed
	if parsed.tree.tag != "mujoco": return {"error":"Select an MJCF <mujoco> document"}
	var result := MjAuthorResource.new()
	result.document_id = Xml.uuid()
	result.tree = parsed.tree
	Xml.ensure_names(result.tree)
	result.normalize_geometries()
	return {"error":"", "design":result}

static func from_native_document(document: RefCounted) -> Dictionary:
	var result := from_xml(document.snapshot().xml)
	if not result.error.is_empty(): return result
	var joints := {}
	for entity in document.inspect().entities:
		if entity.kind == "joint": joints[entity.name] = entity.properties.qpos
	var options: Dictionary = document.snapshot().get("mesh_options", {})
	for asset in Xml.walk(result.design.tree):
		if asset.tag == "mesh" and options.has(asset.attrs.get("name", "")):
			result.design.mesh_options[asset.id] = options[asset.attrs.name].duplicate(true)
	for entity in result.design.entities():
		if entity.kind == "joint" and joints.has(entity.name): result.design.initial_pose[entity.id] = Array(joints[entity.name])
	for element in Xml.section(result.design.tree,"actuator").get("children",[]):
		if not element.has("attrs"): continue
		for entity in document.inspect().entities:
			if entity.kind == "actuator" and entity.name == element.attrs.get("name", ""): result.design.initial_controls[element.id] = entity.properties.control
	return result

func author_snapshot() -> Dictionary:
	return {"format":format_version, "document_id":document_id, "tree":tree.duplicate(true), "initial_pose":initial_pose.duplicate(true), "initial_controls":initial_controls.duplicate(true), "mesh_options":mesh_options.duplicate(true), "dependencies":dependencies.duplicate(true), "provenance":provenance.duplicate(true), "groups":groups.duplicate(true), "revision":revision}

func matches_author_snapshot(value: Dictionary) -> bool:
	if value.is_empty(): return false
	for field in value:
		if get("format_version" if field == "format" else field) != value[field]: return false
	return true

func restore_author(value: Dictionary) -> String:
	if value.get("format") != 1 or not value.get("tree") is Dictionary: return "Unsupported author document"
	var candidate: Dictionary = value.tree.duplicate(true)
	if candidate.get("tag") != "mujoco": return "Author document must contain a mujoco root"
	var identities := {}
	for element in Xml.walk(candidate):
		if not element.get("id") is String or str(element.id).is_empty() or identities.has(element.id): return "Missing or duplicate author identity"
		identities[element.id] = true
	var native_options: Variant = value.get("mesh_options", {})
	if not native_options is Dictionary: return "Invalid mesh options"
	for identity in native_options:
		var mesh := Xml.find(candidate,str(identity))
		var fields: Variant = native_options[identity]
		if mesh.get("tag") != "mesh" or not fields is Dictionary or fields.size() != 1: return "Invalid mesh option target"
		var depth: Variant = fields.get("octree_maxdepth")
		if typeof(depth) not in [TYPE_FLOAT,TYPE_INT] or not is_finite(depth) or depth != floor(depth) or depth < 3 or depth > 8: return "SDF depth must be an integer in 3..8"
	var candidate_groups: Variant = value.get("groups", {})
	if not candidate_groups is Dictionary: return "Invalid canonical groups"
	var body_tree_ids := {}
	for section in candidate.get("children", []):
		if section.tag == "worldbody":
			for element in Xml.walk(section): body_tree_ids[element.id] = true
	var group_owners := {}
	for identity in candidate_groups:
		var group: Variant = candidate_groups[identity]
		if not identity is String or identity.is_empty() or not group is Dictionary or group.get("id") != identity: return "Invalid canonical group identity"
		for field in ["root_ids", "entity_ids", "actuator_ids", "asset_ids"]:
			if not group.get(field, []) is Array: return "Invalid canonical group membership"
			var seen := {}
			for member in group.get(field, []):
				if not member is String or not identities.has(member) or seen.has(member): return "Missing or duplicate canonical group member"
				seen[member] = true
				# Assets/defaults can be shared. Visible body-tree objects have one
				# group owner; root_ids and entity_ids may repeat within that owner.
				if field in ["root_ids", "entity_ids"] and body_tree_ids.has(member):
					if group_owners.has(member) and group_owners[member] != identity: return "A body-tree identity cannot belong to multiple canonical groups"
					group_owners[member] = identity
		var frame_id: Variant = group.get("frame_id", "")
		if not frame_id is String or (not frame_id.is_empty() and Xml.find(candidate, frame_id).get("tag") != "frame"): return "Invalid canonical group frame"
		if not frame_id.is_empty():
			if group_owners.has(frame_id) and group_owners[frame_id] != identity: return "A placement frame cannot belong to multiple canonical groups"
			group_owners[frame_id] = identity
		var aliases: Variant = group.get("local_names", {})
		if not aliases is Dictionary: return "Invalid canonical group aliases"
		for member in aliases:
			if not member is String or member not in group.get("entity_ids", []) or not aliases[member] is String: return "Canonical aliases must belong to this group's source identities"
	mesh_options = native_options.duplicate(true)
	format_version = 1
	document_id = value.get("document_id", Xml.uuid())
	tree = candidate
	initial_pose = value.get("initial_pose", {}).duplicate(true)
	initial_controls = value.get("initial_controls", {}).duplicate(true)
	dependencies = value.get("dependencies", {}).duplicate(true)
	provenance = value.get("provenance", {}).duplicate(true)
	groups = candidate_groups.duplicate(true)
	revision = int(value.get("revision", 0))
	invalidate_source_projection()
	design_changed.emit()
	emit_changed()
	return ""

func xml() -> String:
	return Xml.write(tree)

func group(identity: String) -> Dictionary:
	return groups.get(identity, {}).duplicate(true)

func group_source_names(identity: String) -> Dictionary:
	# Names are a projection of current source IDs; rename never leaves a saved
	# native-name map as a competing authority. Callers own the returned data.
	var result := {}
	var names: Dictionary = entity_snapshot().names
	for member in groups.get(identity, {}).get("entity_ids", []):
		var label: String = names.get(member, "")
		if not label.is_empty(): result[member] = label
	return result

func group_pose(identity: String) -> Transform3D:
	var frame := Xml.find(tree, str(groups.get(identity, {}).get("frame_id", "")))
	return source_pose(frame.get("attrs", {})) if not frame.is_empty() else Transform3D.IDENTITY

func scope_snapshot(identity := "") -> Dictionary:
	var source := entity_snapshot()
	var membership: Dictionary = groups if identity in ["", "@world"] else groups.get(identity, {})
	var cached: Dictionary = _scope_cache.get(identity, {})
	if cached.get("epoch", -1) == source.epoch and cached.get("document_id", "") == document_id and cached.get("membership", {}) == membership:
		return cached.snapshot
	var selected := {}
	if identity == "@world":
		for data in groups.values():
			for member in data.get("entity_ids", []): selected[member] = true
	elif not identity.is_empty():
		for member in membership.get("entity_ids", []): selected[member] = true
	var entities: Array[Dictionary] = []
	var by_id := {}; var geoms := {}; var actuators: Array[Dictionary] = []
	var actuator_ids := {}; var by_joint := {}
	var placement := group_pose(identity)
	for entity in source.entities:
		if not identity.is_empty() and selected.has(entity.id) == (identity == "@world"): continue
		var item: Dictionary = entity.duplicate(true)
		if identity not in ["", "@world"] and str(item.parent_id).is_empty():
			item.canonical_transform = item.transform
			item.canonical_frame_transform = item.frame_transform
			item.transform = placement.affine_inverse() * item.transform
			item.frame_transform = placement.affine_inverse() * item.frame_transform
		entities.append(item); by_id[item.id] = item
		if item.kind == "geom": geoms[item.name] = item
	for actuator in source.actuators:
		if not identity.is_empty() and selected.has(actuator.id) == (identity == "@world"): continue
		actuators.append(actuator); actuator_ids[actuator.id] = actuator
		var joint: String = actuator.attrs.get("joint", "")
		if not by_joint.has(joint): by_joint[joint] = []
		by_joint[joint].append(actuator)
	var result := {"epoch":source.epoch, "document_id":document_id, "group_id":identity, "group":(membership.duplicate(true) if identity not in ["", "@world"] else {}), "group_transform":placement, "entities":entities, "by_id":by_id, "geom_by_name":geoms, "actuators":actuators, "actuators_by_id":actuator_ids, "actuators_by_joint":by_joint, "names":source.names}
	_make_read_only(result)
	_scope_cache[identity] = {"epoch":source.epoch, "document_id":document_id, "membership":membership.duplicate(true), "snapshot":result}
	return result

func normalize_geometries() -> void:
	invalidate_source_projection()
	Xml.normalize_fromto(tree)
	var world := Xml.section(tree,"worldbody")
	if world.is_empty(): return
	for element in Xml.walk(world):
		if element.tag!="geom" or not element.attrs.has("fromto"): continue
		var normalized := {"tag":"geom","attrs":effective_attrs(element),"children":[]}
		Xml.normalize_fromto(normalized)
		if normalized.attrs.has("fromto"): continue
		for key in ["pos","quat","size"]: element.attrs[key]=normalized.attrs[key]
		for key in ["fromto","euler","axisangle","xyaxes","zaxis"]: element.attrs.erase(key)

func source_pose(attrs: Dictionary) -> Transform3D:
	return Xml.pose(attrs,compiler_degrees(),Xml.section(tree,"compiler").get("attrs",{}).get("eulerseq","xyz"))

func compiler_degrees() -> bool:
	return Xml.section(tree, "compiler").get("attrs", {}).get("angle", "degree") != "radian"

func entities() -> Array[Dictionary]:
	# Public callers own their results; internal read passes use entity_snapshot().
	return entity_snapshot().entities.duplicate(true)

func invalidate_source_projection() -> void:
	# This lifetime is independent of serialized revision (notably after Undo).
	_source_epoch += 1

func entity_snapshot() -> Dictionary:
	# tree is deliberately a public mutable Dictionary. Compare actual content,
	# including XML that is not a visible entity, rather than trusting revision or
	# a hash. This also detects mutations through Xml.find()/section() aliases in
	# the middle of a command. A read pass acquires once, then discards on mutation.
	# epoch covers this tree projection only, not initial state, mesh options or
	# dependencies. It cannot certify a complete author/compiled artifact.
	if _projection_epoch == _source_epoch and tree == _projection_source: return _projection
	if _projection_epoch == _source_epoch: _source_epoch += 1
	var result: Array[Dictionary] = []
	var classes := {}
	for kind in ["body","geom","joint"]:
		classes[kind] = {}
		default_classes(kind, Xml.section(tree,"default"), {}, classes[kind])
	_entity_paths.clear()
	var path: Array[int] = []
	_collect(Xml.section(tree, "worldbody"), "", Transform3D.IDENTITY, [], result, classes, "main", path)
	var by_id := {}
	var geom_by_name := {}
	var names := {}
	var actuators_by_joint := {}
	var actuators: Array[Dictionary] = []
	var actuators_by_id := {}
	for element in Xml.walk(tree): names[element.get("id", "")] = str(element.get("attrs", {}).get("name", ""))
	for item in result:
		by_id[item.id] = item
		if item.kind == "geom" and not geom_by_name.has(item.name): geom_by_name[item.name] = item
	for actuator in Xml.section(tree, "actuator").get("children", []):
		if not actuator.has("id") or not actuator.has("attrs"): continue
		var record: Dictionary = actuator.duplicate(true)
		actuators.append(record)
		actuators_by_id[record.id] = record
		var joint: String = actuator.get("attrs", {}).get("joint", "")
		if not actuators_by_joint.has(joint): actuators_by_joint[joint] = []
		actuators_by_joint[joint].append(actuator.duplicate(true))
	_projection_source = tree.duplicate(true)
	_projection_epoch = _source_epoch
	_projection = {"epoch":_source_epoch, "entities":result, "by_id":by_id, "geom_by_name":geom_by_name, "names":names, "actuators_by_joint":actuators_by_joint, "actuators":actuators, "actuators_by_id":actuators_by_id}
	_make_read_only(_projection)
	return _projection

func _make_read_only(value: Variant) -> void:
	if value is Dictionary:
		for child in value.values(): _make_read_only(child)
		value.make_read_only()
	elif value is Array:
		for child in value: _make_read_only(child)
		value.make_read_only()

func actuators() -> Array:
	return entity_snapshot().actuators.duplicate(true)

func actuator(identity: String) -> Dictionary:
	return entity_snapshot().actuators_by_id.get(identity, {}).duplicate(true)

func joint_actuators(identity: String) -> Array:
	var snapshot := entity_snapshot()
	return snapshot.actuators_by_joint.get(snapshot.names.get(identity, ""), []).duplicate(true)

func default_classes(kind: String, block: Dictionary, inherited: Dictionary, result: Dictionary) -> void:
	var values := inherited.duplicate(true)
	for child in block.get("children", []):
		if child.tag == kind: values.merge(child.attrs, true)
	result[str(block.get("attrs", {}).get("class", "main"))] = values
	for child in block.get("children", []):
		if child.tag == "default": default_classes(kind, child, values, result)

func effective_attrs(element: Dictionary) -> Dictionary:
	var classes := {}
	var kind := "joint" if element.tag == "freejoint" else str(element.tag)
	default_classes(kind, Xml.section(tree,"default"), {}, classes)
	var class_name_value: String = element.attrs.get("class", "")
	var ancestor := Xml.parent(tree, element.id)
	while class_name_value.is_empty() and not ancestor.is_empty():
		class_name_value = ancestor.get("attrs", {}).get("childclass", "")
		ancestor = Xml.parent(tree, ancestor.get("id", ""))
	var values: Dictionary = classes.get(class_name_value if not class_name_value.is_empty() else "main", {}).duplicate(true)
	# freejoint deliberately ignores the joint default class in MJCF.
	if element.tag == "freejoint": values = {"type":"free"}
	values.merge(element.attrs, true)
	if kind == "geom" and values.has("mesh") and not values.has("type"): values.type = "mesh"
	return values

func _collect(element: Dictionary, parent_id: String, frame_pose: Transform3D, frames: Array, output: Array[Dictionary], classes: Dictionary, inherited_class: String, path: Array[int]) -> void:
	if element.is_empty(): return
	var kind := Xml.entity_kind(element)
	var next_parent := parent_id
	var next_pose := frame_pose
	var next_frames := frames
	if element.tag == "frame":
		next_pose = frame_pose * source_pose(element.attrs)
		next_frames = frames.duplicate()
		next_frames.append(element.id)
	elif not kind.is_empty():
		var class_name_value: String = element.attrs.get("class", inherited_class)
		var attrs: Dictionary = classes.get(kind,{}).get(class_name_value,{}).duplicate(true)
		if element.tag == "freejoint": attrs = {"type":"free"}
		attrs.merge(element.attrs,true)
		if kind == "geom" and attrs.has("mesh") and not attrs.has("type"): attrs.type = "mesh"
		var editable := not attrs.has("fromto")
		for frame_id in frames:
			var frame_attrs: Dictionary = Xml.find(tree, frame_id).attrs
			if frame_attrs.has("scale") or frame_attrs.has("scaling") or frame_attrs.has("massscale") or frame_attrs.has("childclass"): editable = false
		output.append({"id":element.id, "kind":kind, "name":element.attrs.get("name", ""), "parent_id":parent_id, "attrs":attrs, "transform":frame_pose * source_pose(attrs), "frame_transform":frame_pose, "pose_editable":editable})
		_entity_paths[element.id] = PackedInt32Array(path)
		if kind == "body":
			next_parent = element.id
			next_pose = Transform3D.IDENTITY
			next_frames = []
	var children: Array = element.get("children", [])
	var child_class: String = element.get("attrs", {}).get("childclass", inherited_class)
	for index in children.size():
		path.append(index)
		_collect(children[index], next_parent, next_pose, next_frames, output, classes, child_class, path)
		path.pop_back()

func inspector_source_attributes(identity: String, group_id: String) -> Variant:
	# Reuse only the effective attributes. Other projection data can depend on
	# source outside this path, including frame transforms and actuator targets.
	if not group_id.is_empty() and not groups.get(group_id, {}).get("entity_ids", []).has(identity): return null
	if not _entity_attributes_current(identity): entity_snapshot()
	var entity: Dictionary = _projection.by_id.get(identity, {})
	return entity.attrs.duplicate() if not entity.is_empty() else null

func _entity_attributes_current(identity: String) -> bool:
	if _projection_epoch != _source_epoch or not _entity_paths.has(identity): return false
	var current := Xml.section(tree, "worldbody")
	var captured := Xml.section(_projection_source, "worldbody")
	for index in _entity_paths[identity]:
		var children: Array = current.get("children", [])
		if index >= children.size() or current.get("attrs", {}).get("childclass") != captured.get("attrs", {}).get("childclass"): return false
		current = children[index]
		captured = captured.children[index]
	# Local attributes, ancestor childclasses, and defaults determine inheritance.
	return current.get("id", "") == identity and current.tag == captured.tag \
		and current.attrs == captured.attrs and Xml.section(tree, "default") == Xml.section(_projection_source, "default")

func entity(identity: String) -> Dictionary:
	return entity_snapshot().by_id.get(identity, {}).duplicate(true)

func source_name(identity: String) -> String:
	return entity_snapshot().names.get(identity, "")

func touch() -> void:
	invalidate_source_projection()
	revision += 1
	validation_error = ""
	design_changed.emit()
	emit_changed()

func fork() -> MjAuthorResource:
	var result := MjAuthorResource.new()
	result.restore_author(author_snapshot())
	result.document_id = Xml.uuid()
	result.cached_entities = cached_entities.duplicate(true)
	result.cached_geometry = cached_geometry.duplicate(true)
	result.cached_actuator_markers = cached_actuator_markers.duplicate(true)
	result.collision_geometry = collision_geometry.duplicate(true)
	result.cache_path = cache_path
	result.validated_revision = validated_revision
	result.collision_stats = collision_stats.duplicate(true)
	result.validated_context = validated_context
	result.compiled_snapshot = compiled_snapshot.duplicate(true)
	result.editor_artifact_stamp = editor_artifact_stamp.duplicate(true)
	return result

func worker_xml(collision_options: Dictionary = {}, dependency_paths: Dictionary = {}) -> String:
	var copy := tree.duplicate(true)
	if not collision_options.is_empty(): preload("collision_settings.gd").write_world(copy,collision_options)
	for element in Xml.walk(copy):
		for key in element.get("attrs", {}):
			if key in ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"]:
				var path: String = element.attrs[key]
				if dependency_paths.has(path): element.attrs[key] = dependency_paths[path]
				elif path.begins_with("res://"): element.attrs[key] = ProjectSettings.globalize_path(path)
	return Xml.write(copy)

func native_initial_pose() -> Dictionary:
	var result := {}
	for identity in initial_pose:
		var name := source_name(identity)
		if not name.is_empty(): result[name] = initial_pose[identity].duplicate() if initial_pose[identity] is Array else initial_pose[identity]
	return result

func native_mesh_options() -> Dictionary:
	var result := {}
	for identity in mesh_options:
		var asset := Xml.find(tree,identity)
		if not asset.is_empty(): result[str(asset.attrs.name)] = mesh_options[identity].duplicate(true)
	return result

func runtime_xml(collision_options: Dictionary = {}) -> String:
	if compiled_snapshot.is_empty() or validated_revision != revision: return worker_xml(collision_options)
	if not compiled_snapshot.get("xml") is String: return worker_xml(collision_options)
	var parsed := Xml.parse(compiled_snapshot.get("xml", ""))
	if not parsed.error.is_empty(): return worker_xml(collision_options)
	_remap_snapshot_assets(parsed.tree, true)
	if not collision_options.is_empty(): preload("collision_settings.gd").write_world(parsed.tree,collision_options)
	return Xml.write(parsed.tree)

func portable_snapshot(value: Dictionary) -> Dictionary:
	var result := value.duplicate(true)
	var parsed := Xml.parse(result.get("xml", ""))
	if not parsed.error.is_empty(): return {}
	_remap_snapshot_assets(parsed.tree, false)
	result.xml = Xml.write(parsed.tree)
	return result

func _remap_snapshot_assets(snapshot_tree: Dictionary, absolute: bool) -> void:
	var assets := {}
	for element in Xml.walk(tree):
		if element.get("attrs", {}).has("name"): assets[str(element.tag) + ":" + str(element.attrs.name)] = element.attrs
	for element in Xml.walk(snapshot_tree):
		var source: Dictionary = assets.get(str(element.tag) + ":" + str(element.get("attrs", {}).get("name", "")), {})
		for key in element.get("attrs", {}):
			if key in ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"] and source.has(key):
				var path: String = source[key]
				element.attrs[key] = ProjectSettings.globalize_path(path) if absolute and path.begins_with("res://") else path

func validate_dependencies() -> String:
	if format_version != 1 or tree.get("tag") != "mujoco": return "Invalid author design"
	var referenced := {}
	for element in Xml.walk(tree):
		if element.tag == "include": return "Import MJCF first to expand source includes"
		if element.tag == "compiler":
			for key in ["assetdir","meshdir","texturedir"]:
				if not element.attrs.get(key, "").is_empty(): return "Author assets cannot redirect directories"
		for key in ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"]:
			var path: String = element.get("attrs", {}).get(key, "")
			if not path.is_empty(): referenced[path] = true
	for path in referenced:
		if not dependencies.has(path): return "Untracked author dependency: " + str(path)
	for path in dependencies:
		if not path is String or not path.begins_with("res://") or path.contains("..") or path.contains("\\") or path.trim_prefix("res://").split("/").has(""):
			return "Author dependencies must belong to this project"
		if not referenced.has(path): return "Unreferenced author dependency: " + str(path)
		if not FileAccess.file_exists(path): return "Missing author dependency: " + str(path)
		if FileAccess.get_sha256(path) != dependencies[path]: return "Author dependency hash mismatch: " + str(path)
	return ""

func native_initial_controls() -> Dictionary:
	var result := {}
	for identity in initial_controls:
		var label := source_name(identity)
		if not label.is_empty(): result[label] = initial_controls[identity]
	return result
