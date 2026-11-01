@tool
extends RefCounted
## Native editor history can still own an invalid duplicate's Node argument.
## Retire its projection, not that object/parent identity. Never edit history.
const PENDING := "_mj_actuators_retiring"
const RETIRED := "_mj_actuators_retired"
static var _jobs := {}

static func pending_for_host(host: Node) -> int:
	var count := 0
	for job in _jobs.values():
		if job.host and job.host.get_ref() == host and not job.finished: count += 1
	return count

static func schedule(node: Node3D, replacement: Node3D, model: Node3D) -> void:
	if node.has_meta(PENDING) or node.has_meta(RETIRED): return
	node.set_meta(PENDING, true)
	node.owner = null
	node.hide(); node.set_process(false); node.set_physics_process(false)
	model.actuator_projection_pending += 1
	var job := Retirement.new()
	job.target = weakref(node); job.replacement = weakref(replacement); job.model = weakref(model)
	var host: Variant = model.author_document_host() if model.has_method("author_document_host") else model
	if is_instance_valid(host): job.host = weakref(host)
	job.key = node.get_instance_id()
	job.pending_key = PENDING; job.retired_key = RETIRED
	job.hide_callback = _hide_history_node; job.release_callback = _release
	_jobs[job.key] = job
	# This independent RefCounted owns the deferred call. No Actuators instance
	# method/frame is executing when its script is removed.
	job.call_deferred("finish")

static func _hide_history_node(node: Node3D) -> void:
	node.owner = null
	node.hide(); node.set_process(false); node.set_physics_process(false)
	var parent := node.get_parent()
	if parent and node in parent.get_children():
		parent.remove_child(node)
		parent.add_child(node, false, Node.INTERNAL_MODE_BACK)
		node.owner = null

static func sanitize(root: Node) -> void:
	for child in root.get_children(true):
		if not is_instance_valid(child) or child.is_queued_for_deletion(): continue
		if child.has_meta(RETIRED): _hide_history_node(child)
		else: sanitize(child)

static func _release(key: int) -> void:
	_jobs.erase(key)

class Retirement extends RefCounted:
	var target: WeakRef
	var replacement: WeakRef
	var model: WeakRef
	var host: WeakRef
	var finished := false
	var key := 0
	var pending_key := ""
	var retired_key := ""
	var hide_callback: Callable
	var release_callback: Callable

	func finish() -> void:
		var old: Variant = target.get_ref()
		var canonical: Variant = replacement.get_ref()
		var owner_model: Variant = model.get_ref()
		if is_instance_valid(old) and old.has_meta(pending_key):
			if is_instance_valid(canonical) and Engine.is_editor_hint() and canonical.is_inside_tree():
				var selection := EditorInterface.get_selection()
				if old in selection.get_selected_nodes():
					selection.remove_node(old); selection.add_node(canonical)
					if selection.get_selected_nodes().size() == 1: EditorInterface.inspect_object(canonical)
			# Cleanup hooks are synchronous; no actuator script survives this call.
			if old.has_method("retire_projection"): old.retire_projection(canonical if is_instance_valid(canonical) else null)
			old.set_notify_local_transform(false)
			old.set_meta(retired_key, true)
			old.remove_meta(pending_key)
			old.set_script(null)
			old.name = "_MjActuatorHistory_" + str(key)
			hide_callback.call(old)
		if is_instance_valid(owner_model) and owner_model.has_method("ensure_actuators"):
			owner_model.actuator_projection_pending = maxi(0, owner_model.actuator_projection_pending - 1)
		finished = true
		# Release the final job reference from a separate static deferred frame.
		release_callback.call_deferred(key)
