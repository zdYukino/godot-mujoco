extends RefCounted
## A frozen runtime projection of the one World source. Group handles own no XML.
const Author = preload("author_resource.gd")
const Xml = preload("author_xml.gd")
const Schema = preload("author_merge_schema.gd")
const Artifact = preload("editor_artifact.gd")
const Collision = preload("collision_settings.gd")
const Live = preload("actuator_live_protocol.gd")
const TARGET_KINDS := {"joint":"joint", "jointinparent":"joint", "tendon":"tendon", "site":"site", "refsite":"site", "cranksite":"site", "slidersite":"site", "body":"body"}
const COORDINATE_FIELDS := ["pos", "quat", "euler", "axisangle", "xyaxes", "zaxis", "scale", "scaling"]
var cached := {}

func source(world: Node3D, design: Resource) -> Dictionary:
	var context: Dictionary = Collision.context(null, design)
	if cached.get("context") == context and design.matches_author_snapshot(cached.get("author", {})):
		return cached
	var author: Dictionary = design.author_snapshot()
	var xml: String = design.worker_xml(context.collision_options)
	var objects: Array = Schema.objects(design.tree)
	var entities := []
	var names := []
	var discard_visual: bool = Schema.compiler(design.tree).get("discardvisual", "false") == "true"
	var referenced_geoms := {}
	for reference in Schema.references(design.tree):
		if reference.kind == "geom": referenced_geoms[reference.name] = true
	for element in Xml.walk(design.tree):
		var attrs: Dictionary = element.get("attrs", {})
		if not str(attrs.get("name", "")).is_empty(): names.append(str(attrs.name))
		if element.tag == "default" and not str(attrs.get("class", "")).is_empty(): names.append(str(attrs["class"]))
	var typed_ids := {}
	for object in objects:
		var label: String = object.element.attrs.get("name", "")
		if not label.is_empty(): typed_ids[str(object.kind) + ":" + label] = object.element.id
	for object in objects:
		var element: Dictionary = object.element
		var name: String = element.attrs.get("name", "")
		var effective: Dictionary = design.effective_attrs(element)
		var parent: Dictionary = Xml.parent(design.tree, element.id)
		# Include real XML/frame ancestors, not only the visible body parent.
		var coordinates := []
		while not parent.is_empty():
			var attrs := {}
			var inherited: Dictionary = design.effective_attrs(parent)
			for field in COORDINATE_FIELDS:
				if inherited.has(field): attrs[field] = inherited[field]
			if parent.tag in ["body", "frame"]: coordinates.append({"id":parent.id, "tag":parent.tag, "attrs":attrs})
			parent = Xml.parent(design.tree, parent.id)
		var targets := {}
		if object.kind == "actuator":
			for field in TARGET_KINDS:
				var kind: String = TARGET_KINDS[field]
				if effective.has(field): targets[field] = typed_ids.get(kind + ":" + str(effective[field]), "")
		# Runtime compatibility observes inherited physics fields too. Source XML
		# and its certificate still retain the exact unmodified author snapshot.
		var optional_visual: bool = discard_visual and object.kind == "geom" and str(effective.get("contype", "1")).to_int() == 0 and str(effective.get("conaffinity", "1")).to_int() == 0 and effective.get("fluidshape", "none") == "none" and not referenced_geoms.has(name)
		entities.append({"id":element.id, "kind":object.kind, "tag":element.tag, "name":name, "parent_id":design.entity(element.id).get("parent_id", ""), "attrs":effective, "runtime_optional":optional_visual, "targets":targets, "coordinate_identity":coordinates})
	var prefix := "__godot_"
	while names.any(func(name): return str(name).begins_with(prefix)): prefix += "_"
	if not design.matches_author_snapshot(author): return {}
	cached = {"author":author, "context":context.duplicate(true), "xml":xml, "xml_sha256":xml.sha256_text(), "entities":entities, "discard_visual":discard_visual, "augmentation_prefix":prefix, "author_digest":Artifact.digest(author), "context_digest":Artifact.digest(context)}
	return cached

func descriptor(world: Node3D, design: Resource, group_id: String, instance_id: String) -> Dictionary:
	var input := source(world, design)
	if input.is_empty(): return {}
	var stage: Dictionary = design.scope_snapshot(group_id)
	var joints := {}
	for entity in stage.entities:
		if entity.kind == "joint": joints[str(entity.name)] = str(entity.id)
	var roster := []
	for record in stage.actuators:
		var target: String = record.attrs.get("joint", "")
		roster.append({"id":str(record.id), "name":str(record.attrs.get("name", "")), "family":str(record.tag), "target_id":joints.get(target, ""), "target_name":target})
	var result := {"schema":1, "instance_id":instance_id, "document_id":design.document_id, "group_id":group_id, "author_digest":input.author_digest, "context_digest":input.context_digest, "xml_sha256":input.xml_sha256, "roster":roster}
	result.token = Artifact.digest(result)
	return result

func definition(world: Node3D, design: Resource, views: Dictionary, pose: Transform3D) -> Dictionary:
	var input := source(world, design)
	if input.is_empty(): return {"error":"Source changed during canonical runtime staging"}
	var groups := []
	for identity in design.groups:
		var group: Dictionary = design.groups[identity]
		var node: Variant = views.get(identity)
		if not is_instance_valid(node): return {"error":"Missing runtime view for canonical group: " + str(identity)}
		var members := []
		var aliases: Dictionary = group.get("local_names", {})
		for entity in input.entities:
			if not group.entity_ids.has(entity.id) and not group.get("actuator_ids", []).has(entity.id) and not group.get("asset_ids", []).has(entity.id): continue
			var member: Dictionary = entity.duplicate(true)
			member.local_name = aliases.get(entity.id, entity.name)
			if str(member.local_name).is_empty(): member.local_name = member.name
			members.append(member)
		var initial := {}
		var controls := {}
		for member in members:
			if design.initial_pose.has(member.id): initial[member.name] = design.initial_pose[member.id]
			if design.initial_controls.has(member.id): controls[member.name] = design.initial_controls[member.id]
		groups.append({"group_id":identity, "instance_id":node.design_instance_id, "label":str(node.name), "owner":node.get_instance_id(), "entities":members, "actuator_source":descriptor(world, design, identity, node.design_instance_id), "initial":initial, "initial_controls":controls, "pose":pose})
	return {"error":"", "schema":1, "mode":"canonical", "document_id":design.document_id, "source_digest":input.author_digest, "context_digest":input.context_digest, "xml":input.xml, "author":input.author.duplicate(true), "context":input.context.duplicate(true), "world_transform":pose, "entities":input.entities.duplicate(true), "discard_visual":input.discard_visual, "initial":design.native_initial_pose(), "initial_controls":design.native_initial_controls(), "mesh_options":design.native_mesh_options(), "augmentation_prefix":input.augmentation_prefix, "owner":world.get_instance_id(), "groups":groups}

static func placed_xml(design: Resource, context: Dictionary, paths: Dictionary, pose: Transform3D, prefix: String) -> String:
	var parsed := Xml.parse(design.worker_xml(context.get("collision_options", {}), paths))
	if not parsed.error.is_empty(): return ""
	var body: Dictionary = Xml.section(parsed.tree, "worldbody", true)
	var attrs := {"name":prefix + "document_frame"}
	Xml.write_pose(attrs, pose)
	body.children = [{"tag":"frame", "id":Xml.uuid(), "attrs":attrs, "children":body.children}]
	return Xml.write(parsed.tree)
