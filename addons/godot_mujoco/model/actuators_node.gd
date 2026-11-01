@tool
class_name MjActuators3D
extends Node3D
## One derived collection entry per model. Actuator definitions live in source XML.
const Fields = preload("actuator_fields.gd")
const Retirement = preload("actuators_retirement.gd")
signal selection_changed(identity: String)
signal collection_changed
signal projection_retiring(replacement: Node3D)
var _retiring := false
var source_model: WeakRef
var selected_id := ""
var _normalizing := false
var _source_epoch := -1
var _source_roster: Array = []

func _validate_property(property: Dictionary) -> void:
	# The custom collection Inspector supplies its complete UI. These builtin
	# groups are editor metadata; ordinary value/storage flags stay unchanged.
	if property.usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP): property.usage = PROPERTY_USAGE_NONE

static func _collections(parent: Node, output: Array[Node]) -> void:
	for child in parent.get_children(true):
		if child is MjActuators3D and not child.has_meta(Retirement.PENDING): output.append(child)
		if not child.has_method("apply_author_command"): _collections(child, output)

static func ensure(model: Node3D) -> Node3D:
	Retirement.sanitize(model)
	var candidates: Array[Node] = []
	_collections(model, candidates)
	var collection: Node3D
	var retiring: Array[Node] = []
	for candidate in candidates:
		if candidate.is_queued_for_deletion(): continue
		var original: Variant = candidate.source_model.get_ref() if candidate.source_model else null
		if is_instance_valid(original) and original != model and not original.is_queued_for_deletion():
			if Engine.is_editor_hint(): retiring.append(candidate)
			else: candidate.reparent(original, false)
			continue
		if Engine.is_editor_hint() and candidate.get_parent() != model:
			retiring.append(candidate)
			continue
		if not collection: collection = candidate
		else:
			if Engine.is_editor_hint(): retiring.append(candidate)
			else:
				candidate.get_parent().remove_child(candidate)
				candidate.queue_free()
	if not collection:
		collection = MjActuators3D.new()
		collection.name = "Actuators"
		model.add_child(collection, true)
	elif collection.get_parent() != model: collection.reparent(model, false)
	collection.source_model = weakref(model)
	if Engine.is_editor_hint(): collection.set_meta("_edit_lock_", true)
	collection.owner = model.owner if model.owner else model
	collection._normalizing = true
	collection.transform = Transform3D.IDENTITY
	collection._normalizing = false
	collection.refresh_collection()
	for candidate in retiring:
		var original: Variant = candidate.source_model.get_ref() if candidate.source_model else null
		var owner_model: Node3D = original if is_instance_valid(original) and not original.is_queued_for_deletion() else model
		var replacement: Node3D = collection if owner_model == model else ensure(owner_model)
		Retirement.schedule(candidate, replacement, owner_model)
	return collection

func collection_model() -> Node:
	var original: Variant = source_model.get_ref() if source_model else null
	if is_instance_valid(original) and not original.is_queued_for_deletion(): return original
	var node := get_parent()
	while node:
		if node.has_method("apply_author_command"): return node
		node = node.get_parent()
	return null

func _ready() -> void:
	if Engine.is_editor_hint(): set_meta("_edit_lock_", true)
	var model := collection_model()
	if model and not source_model: source_model = weakref(model)
	set_notify_local_transform(true)
	refresh_collection()

func _notification(what: int) -> void:
	if what == NOTIFICATION_PARENTED and not _normalizing: call_deferred("_normalize_parent")
	if what == NOTIFICATION_LOCAL_TRANSFORM_CHANGED and not _normalizing and not transform.is_equal_approx(Transform3D.IDENTITY):
		_normalizing = true; transform = Transform3D.IDENTITY; _normalizing = false

func _normalize_parent() -> void:
	if not is_inside_tree() or is_queued_for_deletion(): return
	var model: Variant = source_model.get_ref() if source_model else null
	if is_instance_valid(model) and not model.is_queued_for_deletion() and get_parent() != model:
		if Engine.is_editor_hint():
			# Native reparent Undo retains this exact Node and its destination
			# parent. Retire in place, leaving the native inverse operation valid.
			var replacement: Node3D = ensure(model)
			if replacement != self: Retirement.schedule(self, replacement, model)
		else:
			_normalizing = true; reparent(model, false); _normalizing = false
			owner = model.owner if model.owner else model

func select_actuator(identity: String) -> void:
	var model := collection_model()
	if not model or not model.design: identity = ""
	elif not identity.is_empty() and not Fields.scope_snapshot(model).get("actuators_by_id", {}).has(identity): return
	if selected_id == identity: return
	selected_id = identity
	selection_changed.emit(selected_id)

func refresh_collection(snapshot: Dictionary = {}) -> void:
	var model := collection_model()
	var stage: Dictionary = snapshot if not snapshot.is_empty() else Fields.scope_snapshot(model)
	var ids: Dictionary = stage.get("actuators_by_id", {})
	if not ids.has(selected_id):
		select_actuator(str(stage.actuators[0].id) if not stage.get("actuators", []).is_empty() else "")
	if int(stage.get("epoch", -1)) != _source_epoch or stage.get("actuators", []) != _source_roster:
		_source_epoch = int(stage.get("epoch", -1))
		_source_roster = stage.get("actuators", [])
		collection_changed.emit()

func selected_detail() -> Dictionary:
	var model := collection_model()
	if not model or not model.design: return {}
	var stage: Dictionary = Fields.scope_snapshot(model)
	return Fields.detail(model, selected_id, stage, Fields.native_index(model))

func retire_projection(replacement: Node3D) -> void:
	if _retiring: return
	_retiring = true
	projection_retiring.emit(replacement)

func request_command(command: Dictionary) -> Dictionary:
	if _retiring or has_meta(Retirement.PENDING): return {"error":"Actuator collection projection is being retired"}
	var model := collection_model()
	return model.apply_author_command(command) if model else {"error":"Collection is not owned by a model"}
