@tool
extends RefCounted
## Derived group nodes. Their source is always the owning World document.
const Xml = preload("author_xml.gd")
var host: Node3D
var registered := {}
var applied := {}
var retired := {}
var retired_owners := {}
var initialized := false
var synchronizing := false

func initialize(value: Node3D) -> void:
	host = value

func views() -> Array[Node]:
	var result: Array[Node] = []
	_collect(host, result)
	return result

func _collect(parent: Node, result: Array[Node]) -> void:
	for child in parent.get_children():
		if not is_instance_valid(child) or child.is_queued_for_deletion(): continue
		if child.has_method("author_document") and child != host: continue
		if child.has_method("runtime_group_descriptor") and child.find_world() == host and child.author_document_host() == host and not str(child.group_id).is_empty(): result.append(child)
		_collect(child, result)

func view(identity: String) -> Node:
	var known: Variant = registered.get(identity)
	var node: Variant = known.get_ref() if known is WeakRef else null
	if is_instance_valid(node) and node.group_id == identity:
		if not node.is_queued_for_deletion() and host.is_ancestor_of(node): return node
		# Retain the original weak binding through pending delete/foreign move.
		# A native duplicate with the same group ID cannot silently replace it.
		return null
	for candidate in views():
		if candidate.group_id == identity:
			registered[identity] = weakref(candidate)
			return candidate
	return null

func refresh() -> void:
	if synchronizing or not host.world_design: return
	synchronizing = true
	for identity in host.world_design.groups:
		var group: Dictionary = host.world_design.groups[identity]
		var node := view(identity)
		# A detached native root is pending intent, not permission to undo the
		# deletion during an unrelated group's authoritative source refresh.
		if not node and initialized and applied.has(identity) and registered.has(identity): continue
		if not node:
			var old: Variant = retired.get(identity)
			if is_instance_valid(old) and old.get_parent() == null: node = old; retired.erase(identity)
			else:
				node = load("res://addons/godot_mujoco/model/model_instance.gd").new()
				node.group_id = identity; node.design_instance_id = Xml.uuid()
			host.add_child(node)
			node.owner = host.owner if host.owner else host
			_restore_owners(identity)
			registered[identity] = weakref(node)
		node.source_world = weakref(host)
		var previous: Dictionary = applied.get(identity, {})
		var pose: Transform3D = host.world_design.group_pose(identity)
		node.synchronizing_group = true
		if previous.get("source_label") != group.label: node.name = str(group.label).validate_node_name()
		if previous.get("pose") != pose: node.transform = _parent_pose(node).affine_inverse() * pose
		node.displayed_group_transform = node.transform
		node.synchronizing_group = false
		applied[identity] = {"source_label":group.label, "node_name":str(node.name) if previous.get("source_label") != group.label else previous.get("node_name", str(node.name)), "pose":pose, "parent":weakref(node.get_parent()), "local_pose":node.transform}
		_remember_owners(identity, node)
	for identity in applied.keys():
		if host.world_design.groups.has(identity): continue
		var value: Variant = registered.get(identity)
		var node: Variant = value.get_ref() if value is WeakRef else null
		if is_instance_valid(node):
			if node.get_parent():
				_remember_owners(identity, node)
				node.get_parent().remove_child(node)
			retired[identity] = node
		registered.erase(identity); applied.erase(identity)
	initialized = true; synchronizing = false

func _remember_owners(identity: String, target: Node, source: Node = null) -> void:
	if not source: source = target
	var pending: Array[Node] = [source]
	var references := []
	while not pending.is_empty():
		var original: Node = pending.pop_back()
		pending.append_array(original.get_children(true))
		if not original.owner: continue
		var node: Node = target if original == source else target.get_node_or_null(source.get_path_to(original))
		var owner: Node = original.owner
		if owner == source or source.is_ancestor_of(owner): owner = target.get_node_or_null(source.get_path_to(owner))
		if is_instance_valid(node) and is_instance_valid(owner): references.append({"node":weakref(node), "owner":weakref(owner)})
	retired_owners[identity] = references

func _restore_owners(identity: String) -> void:
	for reference in retired_owners.get(identity, []):
		var node: Variant = reference.node.get_ref()
		var owner: Variant = reference.owner.get_ref()
		if is_instance_valid(node) and is_instance_valid(owner) and owner.is_ancestor_of(node): node.owner = owner

func intents() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if synchronizing or not initialized or not host.world_design: return result
	for identity in registered:
		var node: Variant = registered[identity].get_ref()
		if is_instance_valid(node) and node.get_parent() and node.find_world() != host:
			result.append({"op":"repair_group", "group_id":identity, "node":weakref(node)})
	if not result.is_empty(): return result
	var found := {}
	for node in views():
		var identity: String = node.group_id
		if not host.world_design.groups.has(identity): continue
		var binding: Variant = registered.get(identity)
		var original_node: Variant = binding.get_ref() if binding is WeakRef else null
		if is_instance_valid(original_node) and original_node != node:
			result.append({"op":"duplicate_group", "group_id":identity, "node":weakref(node), "name":str(node.name), "transform":_local_pose(node)})
			continue
		if found.has(identity):
			var original := view(identity)
			var copy: Node = node if node != original else found[identity]
			result.append({"op":"duplicate_group", "group_id":identity, "node":weakref(copy), "name":str(copy.name), "transform":_local_pose(copy)})
			continue
		found[identity] = node
		var previous: Dictionary = applied.get(identity, {})
		if previous.is_empty(): continue
		if str(node.name) != previous.node_name: result.append({"op":"rename_group", "group_id":identity, "name":str(node.name)})
		var pose := _local_pose(node)
		if not pose.is_equal_approx(previous.pose): result.append({"op":"set_group_pose", "group_id":identity, "transform":pose})
		else:
			# A same-World reparent can preserve source pose and need no command.
			# Remember its actual parent for a later rejected foreign move, while
			# refusing a temporarily foreign-bound ancestor as a repair anchor.
			var parent := node.get_parent()
			while parent and parent != host:
				if parent.has_method("author_document_host") and parent.author_document_host() != host: break
				parent = parent.get_parent()
			if parent == host:
				if not previous.has("parent") or previous.parent.get_ref() != node.get_parent(): _remember_owners(identity, node)
				previous.parent = weakref(node.get_parent())
				previous.local_pose = node.transform
	for identity in applied:
		if host.world_design.groups.has(identity) and not found.has(identity): result.append({"op":"delete_group", "group_id":identity})
	return result

func _local_pose(node: Node3D) -> Transform3D:
	return _parent_pose(node) * node.transform

func _parent_pose(node: Node3D) -> Transform3D:
	var pose := Transform3D.IDENTITY
	var parent := node.get_parent()
	while parent and parent != host:
		if parent is Node3D: pose = parent.transform * pose
		parent = parent.get_parent()
	return pose

func reconcile() -> bool:
	var changes := intents()
	if changes.is_empty(): return false
	var command: Dictionary = changes[0].duplicate()
	var target: Variant = command.get("node")
	command.erase("node")
	if command.op == "repair_group":
		var node: Variant = target.get_ref()
		var previous: Dictionary = applied.get(command.group_id, {})
		var parent: Variant = previous.parent.get_ref() if previous.has("parent") else host
		if is_instance_valid(node) and is_instance_valid(parent):
			node.synchronizing_group = true; node.reparent(parent, false)
			node.transform = previous.get("local_pose", previous.get("pose", Transform3D.IDENTITY)); node.synchronizing_group = false
			_restore_owners(command.group_id)
			host.last_error = "Canonical groups cannot be moved across Worlds"
		return true
	var result: Dictionary = host.author_command_candidate("", command)
	if result.get("confirmation_required", false):
		var plugin: Variant = host._document_controller.editor_plugin()
		if is_instance_valid(plugin) and plugin.has_method("confirm_native_author_command"): plugin.confirm_native_author_command(host, command, result)
		return true
	if not result.get("error", "").is_empty():
		host.last_error = result.get("error", "Confirm the group's dependent deletion before saving")
		return false
	if target is WeakRef:
		var node: Variant = target.get_ref()
		if is_instance_valid(node):
			node.group_id = result.group_id; node.design_instance_id = Xml.uuid()
			node.source_world = weakref(host)
			_remap_nodes(node, result.get("id_map", {}))
			registered[result.group_id] = weakref(node)
	host.restore_author_snapshot(result.after)
	return true

func _remap_nodes(parent: Node, mapping: Dictionary) -> void:
	for child in parent.get_children():
		if child.has_method("author_kind") and mapping.has(child.entity_id): child.entity_id = mapping[child.entity_id]
		_remap_nodes(child, mapping)

func shutdown() -> void:
	for node in retired.values():
		# Editor history owns its retained Node arguments and their release.
		if not Engine.is_editor_hint() and is_instance_valid(node) and not node.get_parent(): node.free()
	retired.clear()
	retired_owners.clear()

func prepare_history(command: Dictionary, result: Dictionary) -> Dictionary:
	var references := {"do":[], "undo":[]}
	var before: Dictionary = result.get("before", {}).get("groups", {})
	var after: Dictionary = result.get("after", {}).get("groups", {})
	for identity in before:
		if not after.has(identity):
			var node := view(identity)
			if is_instance_valid(node): references.undo.append(node)
	for identity in after:
		if before.has(identity): continue
		var node: Variant = retired.get(identity)
		if not is_instance_valid(node):
			var original := view(str(command.get("group_id", "")))
			if command.get("op") == "duplicate_group" and is_instance_valid(original):
				node = original.duplicate()
				_remap_nodes(node, result.get("id_map", {}))
				_remember_owners(identity, node, original)
			else: node = load("res://addons/godot_mujoco/model/model_instance.gd").new()
			node.group_id = identity; node.design_instance_id = Xml.uuid(); node.source_world = weakref(host)
			retired[identity] = node
		references.do.append(node)
	return references
