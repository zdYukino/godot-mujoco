extends RefCounted
## Internal per-component provider lifetime. Never creates a scene node or another UI role.
var _owner: WeakRef
var _role: String
var _generation := 0
var _next_token := 1
var _registrations: Array[Dictionary] = []
var _scope := {}
var _last_report := ""

func _init(component: Node) -> void:
	_owner=weakref(component)
	_role=component._extension_role()

static func path_error(path: NodePath) -> String:
	if path.is_empty() or path.is_absolute() or path.get_subname_count()>0:
		return "use a nonempty node path relative to the committed World."
	return ""

func _component() -> Node:
	var candidate: Variant=_owner.get_ref()
	return candidate if is_instance_valid(candidate) else null

func _active(target: Variant, generation: int) -> bool:
	var component := _component()
	return generation==_generation and is_instance_valid(component) and component.is_inside_tree() and not component.is_queued_for_deletion() and component.enabled and component.status=="ACTIVE" and is_instance_valid(target) and target.is_inside_tree() and not target.is_queued_for_deletion() and component.bound_world==target

func invalidate() -> void:
	_generation+=1

func clear() -> void:
	invalidate()
	for registration in _registrations.duplicate():_retire(registration)
	# Keep an in-flight scope until its provider returns. Further registrations
	# from that retired callback must be rejected rather than treated as direct API calls.

func refresh(target: Node3D, paths: Array[NodePath]) -> bool:
	clear()
	var component := _component()
	if is_instance_valid(component) and not _last_report.is_empty():
		if component.last_error==_last_report:component.last_error=""
		if is_instance_valid(component.ui) and component.ui.feedback==_last_report:component.ui.feedback=""
	_last_report=""
	var generation := _generation
	var seen := {}
	for path in paths:
		if not _active(target,generation):return false
		var error := path_error(path)
		if not error.is_empty():_report(path,error);continue
		var provider := target.get_node_or_null(path)
		var method := "get_viewer_help" if _role=="help" else "register_extras"
		if not is_instance_valid(provider) or not provider.has_method(method):
			_report(path,"provider must implement "+method+".");continue
		if seen.has(provider.get_instance_id()):
			_report(path,"duplicate provider entry.");continue
		seen[provider.get_instance_id()]=true
		var registration := {"token":_next_token,"generation":generation,"target":target,"path":path,"provider":weakref(provider),"key":"","failed":false,"retired":false}
		_next_token+=1
		var exiting := func():_retire(registration)
		registration.exiting=exiting
		_registrations.append(registration)
		provider.tree_exiting.connect(exiting)
		var previous_scope := _scope
		_scope=registration
		if _role=="help":
			var content: Variant=provider.call(method)
			if _scope_active(registration):
				if not content is Dictionary or not content.get("key") is String or content.key.is_empty() or not content.get("title") is String or not content.get("text") is String:
					_reject("get_viewer_help must return nonempty key, title and text strings.")
				else:_component().add_help(content.key,content.title,content.text)
		else:
			var key: Variant=provider.call(method,_component())
			if _scope_active(registration) and not registration.failed:
				if not key is String or key.is_empty() or key!=registration.key:
					_reject("register_extras must return its single registered extension key.")
		_scope=previous_scope
		if not _scope_active(registration) or registration.failed:_retire(registration)
	return _active(target,generation)

func _scope_active(registration: Dictionary) -> bool:
	if registration.retired or not _active(registration.target,registration.generation):return false
	var provider: Variant=registration.provider.get_ref()
	return is_instance_valid(provider) and provider.is_inside_tree() and not provider.is_queued_for_deletion()

func token() -> int:
	return int(_scope.get("token",0))

func admit(key: String, widget: Control = null) -> bool:
	if _scope.is_empty():return true
	if not _scope_active(_scope) or _scope.failed:
		_discard_widget(widget);return false
	if key.is_empty():
		_reject("extension key must not be empty.");_discard_widget(widget);return false
	var entries: Dictionary=_component()._extension_entries()
	if entries.has(key):
		_reject("duplicate extension key '"+key+"'.");_discard_widget(widget);return false
	if not str(_scope.key).is_empty():
		_reject("register_extras must register a single extension key.");_discard_widget(widget);return false
	_scope.key=key
	return true

func _reject(reason: String) -> void:
	_scope.failed=true
	_report(_scope.path,reason)

func _report(path: NodePath, reason: String) -> void:
	var component := _component()
	if not is_instance_valid(component):return
	var label := "<empty>" if path.is_empty() else str(path)
	var message: String=component._component_name()+" Extension Providers ["+_role+": "+label+"]: "+reason
	_last_report=message
	component.last_error=message
	if is_instance_valid(component.ui):component.ui.feedback=message
	push_error(message)

func _retire(registration: Dictionary) -> void:
	if registration.retired:return
	registration.retired=true
	_registrations.erase(registration)
	var component := _component()
	if is_instance_valid(component) and not str(registration.key).is_empty():
		var content: Dictionary=component._extension_entries().get(registration.key,{})
		if content.get("_provider",0)==registration.token:
			component.call("remove_help" if _role=="help" else "remove_extension",registration.key)
	var provider: Variant=registration.provider.get_ref()
	if is_instance_valid(provider) and provider.tree_exiting.is_connected(registration.exiting):provider.tree_exiting.disconnect(registration.exiting)
	registration.erase("exiting")

func _discard_widget(widget: Control) -> void:
	if not is_instance_valid(widget) or widget.is_queued_for_deletion():return
	var component := _component()
	if is_instance_valid(component):
		for content in component._extension_entries().values():
			if content.get("widget")==widget:return
	# A rejected fresh widget has no owner yet. Never destroy an existing external
	# or direct registration supplied again by an invalid provider.
	if widget.get_parent()==null:widget.queue_free()
