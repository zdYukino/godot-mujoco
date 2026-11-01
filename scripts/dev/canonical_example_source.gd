extends RefCounted
## Development-only conversion of the checked-in examples. This is not an
## editor migration entry point and never changes a source supplied by a caller.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Schema = preload("res://addons/godot_mujoco/model/author_merge_schema.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")

static func compose(world_source: Resource, instances: Array) -> Dictionary:
	if not world_source: return {"error":"The example World has no author source"}
	if instances.is_empty():
		if not Schema.objects(world_source.tree).is_empty():
			return {"error":"A World with unprojected source objects cannot be upgraded by this example tool"}
		var document := Author.new()
		var error := document.restore_author(world_source.author_snapshot())
		return {"error":error, "design":document, "bindings":[], "fork_proof":"empty World source"}
	var proof := redundant_fork(world_source, instances)
	if not proof.error.is_empty(): return proof
	var empty := Author.from_xml("<mujoco><worldbody/></mujoco>")
	var current: Resource = empty.design
	current.document_id = world_source.document_id
	current.tree.id = world_source.tree.id
	current.tree.attrs = world_source.tree.attrs.duplicate(true)
	# Legacy runtime consumes World options. Preserve the declared unique World
	# settings too; source content from the historical fork is imported only via
	# the real Model instances below, once for each actual instance.
	for section in world_source.tree.children:
		if section.tag in Schema.UNIQUE_SECTIONS + ["compiler"]:
			current.tree.children.append(section.duplicate(true))
	current.provenance = world_source.provenance.duplicate(true)
	current.provenance.example_upgrade = {"world_document_id":world_source.document_id, "fork_proof":proof.proof.duplicate(true)}
	var bindings := []
	for instance in instances:
		var source: Resource = instance.design
		# The legacy World owned every option, including omitted native defaults.
		# A later Model's explicit value must not fill one of those omissions.
		var incoming := Author.new()
		var copy_error: String = incoming.restore_author(source.author_snapshot())
		if not copy_error.is_empty(): return {"error":copy_error}
		incoming.tree.children = incoming.tree.children.filter(func(section): return section.tag != "option")
		var group_id: String = str(instance.get("group_id", "example_" + str(instance.path).sha256_text().left(24)))
		var plan := Merge.plan(current, incoming, {"group_id":group_id, "label":str(instance.label), "placement":instance.pose})
		if not plan.error.is_empty(): return {"error":str(instance.path) + ": " + str(plan.error)}
		# Other differing unique settings need explicit development review.
		if not plan.conflicts.is_empty():
			return {"error":"Unresolved example scene conflict at " + str(instance.path) + ": " + str(plan.conflicts[0].path)}
		var resolved := Merge.resolve(plan)
		if not resolved.get("ready", false): return {"error":str(resolved.get("error", "Example merge is not source-ready"))}
		bindings.append({"path":str(instance.path), "group_id":str(resolved.group.id), "ids":resolved.maps.ids.duplicate(true), "names":resolved.maps.names.duplicate(true), "source_document_id":source.document_id})
		var error: String = current.restore_author(resolved.after)
		if not error.is_empty(): return {"error":error}
	return {"error":"", "design":current, "bindings":bindings, "fork_proof":proof.proof}

static func redundant_fork(world_source: Resource, instances: Array) -> Dictionary:
	var originals := {}
	var contents := {}
	for instance in instances:
		for node in Xml.walk(instance.design.tree):
			originals[str(node.id)] = node
			contents[var_to_str(_without_ids(node)).sha256_text()] = true
	# Some early examples regenerated all author IDs before their later edits.
	# A shared, hash-verified original source can independently prove the old
	# World fork; names alone cannot prove that it contains no unique source.
	var archive := _archived_fork(world_source, instances)
	for node in Xml.walk(archive.get("tree", {})):
		if not node.is_empty(): contents[var_to_str(_without_ids(node)).sha256_text()] = true
	var evidence := {"matched_ids":0, "matched_content":0, "source_documents":[], "verified_archive":archive.get("source", "")}
	for instance in instances: evidence.source_documents.append(str(instance.design.document_id))
	for section in world_source.tree.children:
		if str(section.tag).begins_with("#") or section.tag in Schema.UNIQUE_SECTIONS + ["compiler"]: continue
		if section.get("children", []).is_empty() and section.get("attrs", {}).is_empty(): continue
		for node in Xml.walk(section):
			if node == section and section.tag in Schema.ADDITIVE_SECTIONS + ["default", "extension", "keyframe", "deformable"]: continue
			var previous: Dictionary = originals.get(str(node.id), {})
			if not previous.is_empty() and _local_fields(previous) == _local_fields(node):
				evidence.matched_ids += 1
			elif contents.has(var_to_str(_without_ids(node)).sha256_text()):
				evidence.matched_content += 1
			else:
				return {"error":"Unexplained World-only source element " + str(node.tag) + " (" + str(node.id) + "); the example was left unchanged"}
	return {"error":"", "proof":evidence}

static func _local_fields(node: Dictionary) -> Dictionary:
	var result := _without_ids(node)
	result.erase("children")
	return result

static func _without_ids(node: Dictionary) -> Dictionary:
	var result := node.duplicate(true)
	result.erase("id")
	if result.has("children"):
		var children := []
		for child in result.children:
			if not str(child.tag).begins_with("#"): children.append(_without_ids(child))
		result.children = children
	return result

static func _archived_fork(world_source: Resource, instances: Array) -> Dictionary:
	var provenance: Dictionary = world_source.provenance
	var source: String = str(provenance.get("source", ""))
	var hashes: Dictionary = provenance.get("sources", {})
	if source.is_empty() or hashes.is_empty() or not hashes.has(source): return {}
	var shared := false
	for instance in instances:
		if instance.design.provenance.get("source") == source and instance.design.provenance.get("sources", {}) == hashes: shared = true
	if not shared: return {}
	for path in hashes:
		if not FileAccess.file_exists(path) or FileAccess.get_sha256(path) != hashes[path]: return {}
	var native: RefCounted = ClassDB.instantiate("MjEditorDocument")
	if not native or not native.import_file(source): return {}
	var imported := Author.from_native_document(native)
	if not str(imported.get("error", "")).is_empty(): return {}
	return {"source":source, "tree":imported.design.tree}
