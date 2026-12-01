extends RefCounted
## One aggregate owner of RenderingServer instances; no actuator SceneTree nodes.
const Decorations = preload("native_decoration.gd")
var _resources := Decorations.new()
var _slots: Array[Dictionary] = []
var _scenario := RID()
var _revision := -1
var records: Array = []

func resource_count() -> int:
	return _slots.size()

func clear() -> void:
	for slot in _slots: RenderingServer.free_rid(slot.instance)
	_slots.clear()
	records = []
	_scenario = RID()
	_revision = -1
	# GDScript may release RefCounted members before PREDELETE is delivered.
	# RID values still need deterministic retirement; resource refs may be null.
	if is_instance_valid(_resources): _resources.clear()

func apply(frame: Dictionary, world: Node3D) -> void:
	if not is_instance_valid(world) or not world.is_inside_tree() or world.native_view_active:
		clear(); return
	var scenario: RID = world.get_world_3d().scenario
	var revision: int = frame.get("revision", -1)
	if revision != _revision or scenario != _scenario: clear()
	_scenario = scenario; _revision = revision
	records = frame.get("actuator_markers", [])
	var used := 0
	for record in records:
		var pose: Transform3D = record.transform
		var color: Color = record.color
		for part in _resources.parts(record):
			_write(used, part.mesh, _resources.material(color), pose * part.transform)
			used += 1
		var label: String = record.get("label", "")
		if not label.is_empty():
			_write(used, _resources.label_mesh(label), _resources.material(color, true), Transform3D(Basis.IDENTITY, pose.origin))
			used += 1
	while _slots.size() > used:
		RenderingServer.free_rid(_slots.pop_back().instance)

func _write(index: int, mesh: Mesh, material: Material, pose: Transform3D) -> void:
	if index == _slots.size(): _slots.append({"instance":RenderingServer.instance_create(), "mesh":null, "material":null})
	var slot: Dictionary = _slots[index]
	RenderingServer.instance_set_scenario(slot.instance, _scenario)
	if slot.mesh != mesh:
		slot.mesh = mesh
		RenderingServer.instance_set_base(slot.instance, mesh.get_rid())
	if slot.material != material:
		slot.material = material
		RenderingServer.instance_geometry_set_material_override(slot.instance, material.get_rid())
	RenderingServer.instance_set_transform(slot.instance, pose)
	RenderingServer.instance_set_visible(slot.instance, true)

func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE: return
	# At refcount zero the engine can no longer dispatch a GDScript self-method
	# call. Retire value-owned RIDs directly instead of calling clear() here.
	for slot in _slots: RenderingServer.free_rid(slot.instance)
	_slots.clear()
