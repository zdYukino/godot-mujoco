@tool
extends EditorNode3DGizmoPlugin
## One selected-only aggregate gizmo. Mouse selection is routed by the plugin;
## no handles/subgizmo transform can manufacture an actuator pose.
const Markers = preload("../godot_mujoco/model/actuator_markers.gd")
var _watches: Dictionary = {}
var _designs: Dictionary = {}

func _get_gizmo_name() -> String:
	return "MuJoCo actuators"

func _has_gizmo(node: Node3D) -> bool:
	return is_instance_valid(node) and node is MjActuators3D and node.is_inside_tree() and not node.is_queued_for_deletion() and not node._retiring and not node.has_meta("_mj_actuators_retiring")

func _redraw(gizmo: EditorNode3DGizmo) -> void:
	gizmo.clear()
	var collection := gizmo.get_node_3d()
	if not _has_gizmo(collection): return
	var watch := _watch(collection)
	watch.gizmo = weakref(gizmo)
	watch.visible = EditorInterface.get_selection().get_selected_nodes().has(collection)
	if not watch.visible:
		watch.view.clear(); return
	if not watch.view.prepare(collection): return
	for entry in watch.view.entries():
		var record: Dictionary = entry.record
		for part in entry.parts:
			gizmo.add_mesh(part.mesh, watch.view.material(record.color), record.local_transform * part.transform)
		if record.source_id == collection.selected_id:
			gizmo.add_lines(_outline(entry.bounds), _outline_material())

func _outline_material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(1, .95, .55, 1)
	material.no_depth_test = true
	return material

static func _outline(bounds: AABB) -> PackedVector3Array:
	var expanded := bounds.grow(maxf(.0015, bounds.size.length() * .025))
	var points := PackedVector3Array()
	for corner in 8:
		for bit in [1, 2, 4]:
			var other: int = corner ^ bit
			if corner < other:
				points.append(expanded.get_endpoint(corner)); points.append(expanded.get_endpoint(other))
	return points

func _watch(collection: Node3D) -> Dictionary:
	var identity := collection.get_instance_id()
	var model: Node = collection.collection_model()
	var design: Resource = model.design if model else null
	if _watches.has(identity):
		var prior: Dictionary = _watches[identity]
		if prior.design and prior.design.get_ref() == design: return prior
		_retire(identity)
	var callbacks := {
		"selection_changed":_selection_changed.bind(identity),
		"collection_changed":_changed.bind(identity),
		"projection_retiring":_retiring.bind(identity),
		"tree_exiting":_exiting.bind(identity),
	}
	for signal_name in callbacks: collection.connect(signal_name, callbacks[signal_name])
	var design_id := design.get_instance_id() if design else 0
	if design:
		# Canonical groups share one Resource. One weak fanout subscription also
		# avoids the pinned engine's bound-Callable identity collisions.
		if not _designs.has(design_id):
			var callback := _design_changed.bind(design_id)
			design.design_changed.connect(callback)
			_designs[design_id] = {"design":weakref(design), "callback":callback, "views":{}}
		_designs[design_id].views[identity] = true
	var watch := {"collection":weakref(collection), "design":weakref(design) if design else null, "design_id":design_id, "gizmo":null, "view":Markers.new(), "visible":false, "callbacks":callbacks}
	_watches[identity] = watch
	return watch

func _design_changed(identity: int) -> void:
	if not _designs.has(identity): return
	for view in _designs[identity].views.keys(): _changed(view)

func _selection_changed(_selected: String, identity: int) -> void:
	if not _watches.has(identity): return
	var collection: Variant = _watches[identity].collection.get_ref()
	if is_instance_valid(collection) and _has_gizmo(collection) and collection.is_inside_tree(): collection.update_gizmos()

func _changed(identity: int) -> void:
	if not _watches.has(identity): return
	var watch: Dictionary = _watches[identity]
	watch.view.clear(); watch.visible = false
	var gizmo: Variant = watch.gizmo.get_ref() if watch.gizmo else null
	if is_instance_valid(gizmo): gizmo.clear()
	var collection: Variant = watch.collection.get_ref()
	if is_instance_valid(collection) and _has_gizmo(collection) and collection.is_inside_tree(): collection.update_gizmos()

func _retiring(_replacement: Node3D, identity: int) -> void:
	_retire(identity)

func _exiting(identity: int) -> void:
	_retire(identity)

func _retire(identity: int) -> void:
	if not _watches.has(identity): return
	var watch: Dictionary = _watches[identity]
	_watches.erase(identity)
	watch.view.clear()
	var gizmo: Variant = watch.gizmo.get_ref() if watch.gizmo else null
	if is_instance_valid(gizmo): gizmo.clear()
	if _designs.has(watch.design_id):
		var source: Dictionary = _designs[watch.design_id]
		source.views.erase(identity)
		if source.views.is_empty():
			_designs.erase(watch.design_id)
			var design: Variant = source.design.get_ref()
			if is_instance_valid(design) and design.design_changed.is_connected(source.callback): design.design_changed.disconnect(source.callback)
	var collection: Variant = watch.collection.get_ref()
	if not is_instance_valid(collection): return
	for signal_name in watch.callbacks:
		if collection.has_signal(signal_name) and collection.is_connected(signal_name, watch.callbacks[signal_name]): collection.disconnect(signal_name, watch.callbacks[signal_name])

func clear() -> void:
	for identity in _watches.keys(): _retire(identity)

func refresh_selection() -> void:
	var selected := EditorInterface.get_selection().get_selected_nodes()
	for identity in _watches.keys():
		var watch: Dictionary = _watches[identity]
		var collection: Variant = watch.collection.get_ref()
		if not is_instance_valid(collection) or not _has_gizmo(collection):
			_retire(identity); continue
		if watch.visible != selected.has(collection): _changed(identity)

func refresh_model(model: Node) -> void:
	for identity in _watches.keys():
		var collection: Variant = _watches[identity].collection.get_ref()
		if not is_instance_valid(collection) or not _has_gizmo(collection):
			_retire(identity); continue
		var owner: Node = collection.collection_model()
		if owner == model or (owner and owner.author_document_host() == model): _changed(identity)

func snapshot(collection: Node3D) -> Dictionary:
	var watch: Dictionary = _watches.get(collection.get_instance_id(), {}) if is_instance_valid(collection) else {}
	if watch.is_empty(): return {"visible":false, "generation":"", "records":[]}
	var result: Dictionary = watch.view.snapshot()
	result["visible"] = watch.visible and not result.is_empty()
	if not result.has("records"): result["records"] = []
	if not result.has("generation"): result["generation"] = ""
	result["selected_id"] = collection.selected_id if _has_gizmo(collection) else ""
	return result

func pick(collection: Node3D, camera: Camera3D, position: Vector2) -> Dictionary:
	if not _has_gizmo(collection): return {}
	var watch: Dictionary = _watches.get(collection.get_instance_id(), {})
	if watch.is_empty() or not watch.visible: return {}
	return watch.view.pick(camera, position, str(watch.view.snapshot().get("generation", "")))
