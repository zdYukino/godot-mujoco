@tool
extends RefCounted
## One owning-World projection. Scene IDs never enter physical AuthorScene maps.
const Fields = preload("scene_fields.gd")
const Commands = preload("scene_commands.gd")
const Author = preload("author_resource.gd")
const INVALID_PROJECTION_ERROR = "场景投影脚本已改变；请恢复原脚本后再保存、导出或编辑此 MJCF 配置。"
var host: Node3D
var registered := {}
var applied := {}
var retired := {}
var retired_owners := {}
var pending_transforms := {}
var quarantined := {}
var initialized := false
var synchronizing := false
var stage: Dictionary = {}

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
		if child.has_method("scene_author_kind"): result.append(child)
		_collect(child,result)

func view(identity: String) -> Node:
	var value: Variant = registered.get(identity)
	var node: Variant = value.get_ref() if value is WeakRef else null
	if is_instance_valid(node):
		if not _author_api_available(identity,node): return null
		if str(node.scene_id) == identity:
			return node if not node.is_queued_for_deletion() and host.is_ancestor_of(node) else null
	for candidate in views():
		if str(candidate.scene_id) == identity and candidate.parent_world() == host:
			registered[identity] = weakref(candidate); return candidate
	return null

func _author_api_available(identity: String, node: Node) -> bool:
	if not node.has_method("scene_author_kind") or not node.has_method("scene_item") or not node.has_method("parent_world") or not node.has_method("author_document_host"): return false
	var original: Variant = applied.get(identity,{}).get("script")
	return not original is WeakRef or node.get_script() == original.get_ref()

func _quarantine(identity: String, node: Node) -> void:
	pending_transforms.erase(identity)
	if quarantined.has(identity): return
	quarantined[identity] = weakref(node)
	host.last_error = INVALID_PROJECTION_ERROR
	host.cancel_scene_asset_operation()

func _clear_quarantine(identity: String) -> void:
	quarantined.erase(identity)
	if quarantined.is_empty() and host.last_error == INVALID_PROJECTION_ERROR: host.last_error = ""

func _records(source: Dictionary) -> Dictionary:
	var result: Dictionary = source.lights_by_id.duplicate()
	if not source.sky.is_empty(): result[source.sky.id] = source.sky
	return result

func refresh() -> void:
	if synchronizing or not is_instance_valid(host) or not host.world_design: return
	synchronizing = true
	stage = Fields.snapshot(host.world_design)
	var records := _records(stage)
	if not initialized:
		for node in views():
			if node.parent_world() == host and not str(node.scene_id).is_empty() and not records.has(node.scene_id) and not str(node.scene_document_id).is_empty():
				_retire_extra(node); continue
			if node.parent_world() == host and records.has(node.scene_id) and not registered.has(node.scene_id):
				node.source_world = weakref(host); node.scene_document_id = stage.document_id
				registered[node.scene_id] = weakref(node)
	for identity in records:
		var record: Dictionary = records[identity]
		var binding: Variant = registered.get(identity)
		var bound: Variant = binding.get_ref() if binding is WeakRef else null
		if is_instance_valid(bound) and not _author_api_available(identity,bound):
			_quarantine(identity,bound); continue
		if quarantined.has(identity):
			if is_instance_valid(bound):
				bound.scene_id = identity; bound.scene_document_id = stage.document_id; bound.source_world = weakref(host)
			_clear_quarantine(identity)
		var node := view(identity)
		# A native Delete is pending source intent, not a missing cache to replace.
		if not node and initialized and applied.has(identity) and registered.has(identity): continue
		if not node:
			var old: Variant = retired.get(identity)
			if is_instance_valid(old) and not old.get_parent(): node = old; retired.erase(identity)
			else: node = _new_node("sky" if identity == str(stage.sky.get("id","")) else "light")
			host.add_child(node)
			node.owner = host.owner if host.owner else host
			_restore_owners(identity)
			registered[identity] = weakref(node)
		node.scene_id = identity; node.scene_document_id = stage.document_id; node.source_world = weakref(host)
		var previous: Dictionary = applied.get(identity,{})
		var label: String = str(record.get("name",""))
		node.synchronizing = true
		if previous.get("source_name") != label: node.name = label.validate_node_name() if not label.is_empty() else ("Sky" if node.scene_author_kind() == "sky" else "Light")
		var pose: Transform3D = record.get("document_transform",Transform3D.IDENTITY)
		if previous.get("pose") != pose or node.scene_author_kind() == "sky": node.set_display_transform(_parent_pose(node).affine_inverse() * pose)
		else: node.displayed_transform = node.transform
		node.synchronizing = false
		applied[identity] = {"source_name":label,"node_name":str(node.name) if previous.get("source_name") != label else previous.get("node_name",str(node.name)),"pose":pose,"parent":weakref(node.get_parent()),"local_pose":node.transform,"script":weakref(node.get_script())}
		_remember_owners(identity,node)
		node.refresh_inspector_schema(stage)
	for identity in applied.keys():
		if records.has(identity): continue
		var value: Variant = registered.get(identity)
		var node: Variant = value.get_ref() if value is WeakRef else null
		if is_instance_valid(node):
			if node.get_parent(): _remember_owners(identity,node); node.get_parent().remove_child(node)
			retired[identity] = node
		registered.erase(identity); applied.erase(identity); pending_transforms.erase(identity); _clear_quarantine(identity)
	initialized = true; synchronizing = false

func _new_node(kind: String) -> Node:
	return load("res://addons/godot_mujoco/model/sky_node.gd" if kind == "sky" else "res://addons/godot_mujoco/model/light_node.gd").new()

func _parent_pose(node: Node) -> Transform3D:
	var pose := Transform3D.IDENTITY
	var parent := node.get_parent()
	while parent and parent != host:
		if parent is Node3D: pose = parent.transform * pose
		parent = parent.get_parent()
	return pose

func _document_pose(node: Node3D) -> Transform3D:
	return _parent_pose(node) * node.transform

func _display_parent_valid(node: Node) -> bool:
	var parent := node.get_parent()
	while parent and parent != host:
		if parent.has_method("author_kind") or parent.has_method("runtime_group_descriptor") or parent.has_method("scene_author_kind") or parent.has_method("author_document"): return false
		parent = parent.get_parent()
	return parent == host

func node_transform_changed(node: Node3D) -> void:
	if synchronizing or not initialized or str(node.scene_id).is_empty(): return
	var record: Dictionary = _records(stage).get(node.scene_id,{})
	if record.is_empty(): return
	if node.scene_author_kind() == "sky" or not record.get("pose_editable",false) or not _display_parent_valid(node) or not Commands.rigid(_document_pose(node)):
		host.last_error = "Sky 没有物理姿态；灯光必须处于同一 World 的刚性显示层级。" if node.scene_author_kind() == "sky" else str(record.get("unsupported_reason","灯光姿态必须是有限刚性变换。"))
		node.scene_edit_error = host.last_error; node.update_configuration_warnings()
		node.set_display_transform(_parent_pose(node).affine_inverse() * record.get("document_transform",Transform3D.IDENTITY)); return
	node.scene_edit_error = ""; node.update_configuration_warnings()
	pending_transforms[str(node.scene_id)] = {"node":weakref(node),"pose":_document_pose(node)}
	host.notify_native_author_intent()

func flush_transforms() -> void:
	var pending := pending_transforms.duplicate(); pending_transforms.clear()
	for identity in pending:
		var node: Variant = pending[identity].node.get_ref()
		if not is_instance_valid(node): continue
		if not _author_api_available(identity,node): _quarantine(identity,node); continue
		if node.author_document_host() != host: continue
		var result: Dictionary = host.apply_scene_command({"op":"scene_light_pose","id":identity,"document_transform":pending[identity].pose},false)
		if not str(result.get("error","")).is_empty(): refresh()

func intents() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if synchronizing or not initialized or not host.world_design: return result
	var records := _records(Fields.snapshot(host.world_design))
	var blocked := {}
	for identity in registered:
		var node: Variant = registered[identity].get_ref()
		if not is_instance_valid(node): _clear_quarantine(identity); continue
		if not _author_api_available(identity,node):
			_quarantine(identity,node); blocked[node.get_instance_id()] = true; continue
		if quarantined.has(identity): refresh(); return intents()
		if is_instance_valid(node) and node.get_parent() and (node.parent_world() != host or not _display_parent_valid(node)):
			result.append({"op":"repair_scene","id":identity,"node":weakref(node)})
	if not result.is_empty(): return result
	var found := {}
	for node in views():
		if blocked.has(node.get_instance_id()): continue
		if node.parent_world() != host: continue
		var original: Variant = node.source_world.get_ref() if node.source_world else null
		if is_instance_valid(original) and original != host: continue # The original host repairs it first.
		var identity: String = str(node.scene_id)
		if not _display_parent_valid(node):
			result.append({"op":"repair_scene","id":identity,"node":weakref(node)}); continue
		if identity.is_empty() or not records.has(identity):
			if not identity.is_empty() and node.scene_document_id == stage.document_id: continue # Retired native history argument.
			result.append({"op":"add_scene","kind":node.scene_author_kind(),"node":weakref(node),"pose":_document_pose(node),"name":str(node.name)}); continue
		var binding: Variant = registered.get(identity)
		var original_node: Variant = binding.get_ref() if binding is WeakRef else null
		if (is_instance_valid(original_node) and original_node != node) or found.has(identity):
			result.append({"op":"duplicate_scene","id":identity,"kind":node.scene_author_kind(),"node":weakref(node)}); continue
		found[identity] = node
		var previous: Dictionary = applied.get(identity,{})
		if previous.is_empty(): continue
		if str(node.name) != previous.node_name: result.append({"op":"rename_scene","id":identity,"kind":node.scene_author_kind(),"node":weakref(node),"name":str(node.name)})
		var pose := _document_pose(node)
		if node.scene_author_kind() == "light" and not pose.is_equal_approx(previous.pose): result.append({"op":"pose_scene","id":identity,"node":weakref(node),"pose":pose})
		elif node.scene_author_kind() == "sky" and not pose.is_equal_approx(Transform3D.IDENTITY): result.append({"op":"repair_scene","id":identity,"node":weakref(node)})
		else:
			# A valid display reparent can leave the source pose unchanged. Retain
			# that accepted hierarchy for a later rejected foreign move.
			if not previous.has("parent") or previous.parent.get_ref() != node.get_parent(): _remember_owners(identity,node)
			previous.parent = weakref(node.get_parent())
			previous.local_pose = node.transform
			pending_transforms.erase(identity)
	for identity in applied:
		if records.has(identity) and not found.has(identity) and not quarantined.has(identity): result.append({"op":"delete_scene","id":identity,"kind":"sky" if identity == str(stage.sky.get("id","")) else "light"})
	return result

func capture_intents() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for change in intents(): result.append({"op":"scene_intent","host":weakref(host),"document":weakref(host.world_design),"change":change.duplicate(true)})
	return result

func restore_intent(intent: Dictionary) -> bool:
	if intent.get("host") is not WeakRef or intent.host.get_ref() != host or intent.document.get_ref() != host.world_design: return true
	var change: Dictionary = intent.change
	var identity: String = str(change.get("id",""))
	if change.op == "delete_scene":
		if not _records(Fields.snapshot(host.world_design)).has(identity): return true
		var node := view(identity)
		if node and node.get_parent(): node.get_parent().remove_child(node)
		return false
	var node: Variant = change.get("node").get_ref() if change.get("node") is WeakRef else null
	if not is_instance_valid(node) or node.is_queued_for_deletion(): return true
	if not _author_api_available(identity,node):
		if registered.has(identity) and registered[identity].get_ref() == node: _quarantine(identity,node)
		return true
	if change.op in ["add_scene","duplicate_scene","repair_scene"]: return false if intents().any(func(value): return value.get("node") is WeakRef and value.node.get_ref() == node) else true
	if not _records(Fields.snapshot(host.world_design)).has(str(node.scene_id)): return true
	if change.op == "rename_scene":
		if applied.get(node.scene_id,{}).get("source_name") == change.name: return true
		node.name = change.name; return false
	if change.op == "pose_scene":
		var candidate: Dictionary = host.author_command_candidate("",{"op":"scene_light_pose","id":node.scene_id,"document_transform":change.pose})
		if candidate.get("unchanged",false) or not candidate.get("error","").is_empty(): return true
		node.set_display_transform(_parent_pose(node).affine_inverse() * change.pose)
		pending_transforms[node.scene_id] = {"node":weakref(node),"pose":change.pose}
		return false
	return true

func reconcile() -> bool:
	var changes := intents()
	if changes.is_empty(): return false
	var change: Dictionary = changes[0]
	var node: Variant = change.node.get_ref() if change.get("node") is WeakRef else null
	var identity: String = str(change.get("id",""))
	if change.op == "repair_scene": _repair(node,identity,"场景节点只能在所属 World 的显示层级中移动。"); return true
	if change.op in ["add_scene","duplicate_scene"] and change.get("kind") == "sky" and not stage.sky.is_empty():
		_retire_extra(node); host.last_error = "每个 World 只维护一个 Sky；已保留现有天空盒。"; return true
	var command := {}
	match change.op:
		"add_scene": command = {"op":"scene_set_sky","values":{}} if change.kind == "sky" else {"op":"scene_add_light","type":"directional","document_transform":change.pose}
		"duplicate_scene": command = {"op":"scene_duplicate_light","id":identity}
		"rename_scene": command = {"op":"scene_rename_sky" if change.kind == "sky" else "scene_rename_light","id":identity,"name":change.name}
		"delete_scene": command = {"op":"scene_remove_sky" if change.kind == "sky" else "scene_delete_light","id":identity}
		"pose_scene": command = {"op":"scene_light_pose","id":identity,"document_transform":change.pose}
	var result: Dictionary = host.author_command_candidate("",command)
	if not str(result.get("error","")).is_empty():
		host.last_error = result.error
		if is_instance_valid(node):
			if change.op in ["add_scene","duplicate_scene"]: _retire_extra(node)
			else: _repair(node,identity,str(result.error))
		else: _restore_deleted(identity)
		return false
	if change.op in ["add_scene","duplicate_scene"] and is_instance_valid(node):
		identity = str(result.selected); node.scene_id = identity; node.scene_document_id = host.world_design.document_id; node.source_world = weakref(host)
		registered[identity] = weakref(node); _remember_owners(identity,node)
	pending_transforms.erase(identity)
	if is_instance_valid(node): node.scene_edit_error = ""; node.update_configuration_warnings()
	if result.get("unchanged",false):
		if is_instance_valid(node): _repair(node,identity,"")
		return true
	host.notify_native_author_intent(); host.restore_author_snapshot(result.after)
	return true

func _repair(node: Node, identity: String, message: String) -> void:
	if not is_instance_valid(node): return
	var previous: Dictionary = applied.get(identity,{})
	var parent: Variant = previous.parent.get_ref() if previous.get("parent") is WeakRef else host
	if not is_instance_valid(parent) or (parent != host and not host.is_ancestor_of(parent)): parent = host
	var unbound_pose := _document_pose(node) if previous.is_empty() and node.parent_world() == host else Transform3D.IDENTITY
	node.synchronizing = true
	if node.get_parent() != parent: node.reparent(parent,false)
	node.name = str(previous.get("node_name",node.name))
	node.set_display_transform(previous.get("local_pose",unbound_pose)); node.synchronizing = false
	pending_transforms.erase(identity); _restore_owners(identity); host.last_error = message
	node.scene_edit_error = message; node.update_configuration_warnings()

func _restore_deleted(identity: String) -> void:
	var value: Variant = registered.get(identity)
	var node: Variant = value.get_ref() if value is WeakRef else null
	if is_instance_valid(node) and not node.get_parent(): host.add_child(node); _restore_owners(identity); _repair(node,identity,host.last_error)

func _retire_extra(node: Node) -> void:
	if not is_instance_valid(node): return
	# Never free an argument retained by the native Add/Duplicate action.
	node.scene_id = ""; node.scene_document_id = stage.document_id; node.source_world = weakref(host)
	if node.get_parent(): node.get_parent().remove_child(node)
	retired["extra:" + str(node.get_instance_id())] = node

func _remember_owners(identity: String, target: Node, source: Node = null) -> void:
	if not source: source = target
	var pending: Array[Node] = [source]; var references := []
	while not pending.is_empty():
		var original: Node = pending.pop_back(); pending.append_array(original.get_children(true))
		if not original.owner: continue
		var node: Node = target if original == source else target.get_node_or_null(source.get_path_to(original))
		var owner: Node = original.owner
		if owner == source or source.is_ancestor_of(owner): owner = target.get_node_or_null(source.get_path_to(owner))
		if is_instance_valid(node) and is_instance_valid(owner): references.append({"node":weakref(node),"owner":weakref(owner)})
	retired_owners[identity] = references

func _restore_owners(identity: String) -> void:
	for reference in retired_owners.get(identity,[]):
		var node: Variant = reference.node.get_ref(); var owner: Variant = reference.owner.get_ref()
		if is_instance_valid(node) and is_instance_valid(owner) and owner.is_ancestor_of(node): node.owner = owner

func prepare_history(command: Dictionary, result: Dictionary) -> Dictionary:
	var references := {"do":[],"undo":[]}
	var before := Author.new(); var after := Author.new()
	if not before.restore_author(result.get("before",{})).is_empty() or not after.restore_author(result.get("after",{})).is_empty(): return references
	var previous := _records(Fields.snapshot(before)); var next := _records(Fields.snapshot(after))
	for identity in previous:
		if not next.has(identity):
			var node := view(identity)
			if is_instance_valid(node): references.undo.append(node)
	for identity in next:
		if previous.has(identity): continue
		var node: Variant = retired.get(identity)
		if not is_instance_valid(node):
			var original_identity: String = str(command.get("id",""))
			if command.get("op") == "duplicate_group": original_identity = str(result.get("id_map",{}).find_key(identity))
			var original := view(original_identity)
			if command.get("op") in ["scene_duplicate_light","duplicate_group"] and original:
				node = original.duplicate(); _remember_owners(identity,node,original)
			else: node = _new_node("sky" if identity == str(Fields.snapshot(after).sky.get("id","")) else "light")
			node.scene_id = identity; node.scene_document_id = after.document_id; node.source_world = weakref(host)
			retired[identity] = node
		references.do.append(node)
	return references

func pending() -> bool:
	var changes := intents()
	return not pending_transforms.is_empty() or not changes.is_empty() or not quarantined.is_empty()

func shutdown() -> void:
	pending_transforms.clear()
	for node in retired.values():
		if not Engine.is_editor_hint() and is_instance_valid(node) and not node.get_parent(): node.free()
	retired.clear(); retired_owners.clear(); quarantined.clear()
