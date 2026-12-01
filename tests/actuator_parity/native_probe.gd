extends SceneTree
## Capture actual accepted document MJB/state/records and actual mesh vertices.
const Decoration = preload("res://addons/godot_mujoco/viewer/native_decoration.gd")
const Drawer = preload("res://addons/godot_mujoco/viewer/actuator_drawer.gd")
var checks: Array[Dictionary] = []
var decoration := Decoration.new()

class PresentationWorld extends Node3D:
	var native_view_active := false

func drawer_resources(records: Array) -> void:
	var world := PresentationWorld.new()
	root.add_child(world)
	var children := world.get_child_count(true)
	var drawer := Drawer.new()
	var frame := {"revision":1, "actuator_markers":records}
	drawer.apply(frame, world)
	var expected := records.size() * 2
	check(drawer.resource_count() == expected and drawer.records.size() == records.size(), "aggregate renderer owns native shaft/head RIDs")
	var identities: Array = drawer._slots.map(func(item): return item.instance)
	for repeat in 4: drawer.apply(frame, world)
	check(drawer._slots.map(func(item): return item.instance) == identities, "same frozen generation reuses bounded aggregate resources")
	check(world.get_child_count(true) == children, "aggregate renderer creates no per-actuator SceneTree nodes")
	drawer.apply({"revision":2, "actuator_markers":records}, world)
	check(drawer.resource_count() == expected and drawer._slots.map(func(item): return item.instance) != identities, "revision change retires old aggregate resource identities")
	world.native_view_active = true
	drawer.apply(frame, world)
	check(drawer.resource_count() == 0 and drawer.records.is_empty(), "native backend clears aggregate Godot draw to prevent duplicate presentation")
	world.native_view_active = false
	drawer.apply(frame, world)
	drawer.apply({"revision":3, "actuator_markers":[]}, world)
	check(drawer.resource_count() == 0 and drawer.records.is_empty(), "explicit hidden/zero frame retires all draw resources")
	drawer.apply(frame, world)
	root.remove_child(world)
	drawer.apply(frame, world)
	check(drawer.resource_count() == 0 and drawer.records.is_empty(), "world tree loss retires bounded resources")
	world.free()
	drawer.clear()
	var implicit := Drawer.new()
	var live_world := PresentationWorld.new()
	root.add_child(live_world)
	implicit.apply(frame, live_world)
	check(implicit.resource_count() == expected, "implicit retirement starts with active RIDs")
	var observation: WeakRef = weakref(implicit)
	implicit = null
	check(observation.get_ref() == null, "dropping the last aggregate owner retires active draw RIDs")
	live_world.free()

func check(ok: bool, label: String) -> bool:
	checks.append({"name":label, "passed":ok})
	if not ok: print("FAIL ", label)
	return ok

func encode(value: Variant) -> Variant:
	if value is Transform3D:
		return {"origin":encode(value.origin), "basis":[encode(value.basis.x), encode(value.basis.y), encode(value.basis.z)]}
	if value is Vector3: return [value.x, value.y, value.z]
	if value is Color: return [value.r, value.g, value.b, value.a]
	if value is Dictionary:
		var result := {}
		for key in value: result[str(key)] = encode(value[key])
		return result
	if value is Array:
		var result := []
		for item in value: result.append(encode(item))
		return result
	return value

func mesh_parts(record: Dictionary) -> Array:
	var result := []
	for part in decoration.parts(record):
		var mesh: Mesh = part.mesh
		var transform: Transform3D = part.transform
		var vertices := []
		for surface in mesh.get_surface_count():
			var arrays: Array = mesh.surface_get_arrays(surface)
			for vertex in arrays[Mesh.ARRAY_VERTEX]: vertices.append(encode(transform * vertex))
		var item := {"mesh_class":mesh.get_class(), "transform":encode(transform), "vertices":vertices}
		if mesh is CylinderMesh:
			item.merge({"top_radius":mesh.top_radius, "bottom_radius":mesh.bottom_radius, "height":mesh.height, "cap_top":mesh.cap_top, "cap_bottom":mesh.cap_bottom})
		result.append(item)
	return result

func material_state(color: Color) -> Dictionary:
	var value: StandardMaterial3D = decoration.material(color)
	return {"color":encode(value.albedo_color), "transparency":value.transparency, "shading_mode":value.shading_mode, "cull_mode":value.cull_mode, "no_depth_test":value.no_depth_test}

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var folder := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture-dir="): folder = arg.trim_prefix("--capture-dir=")
	if not check(not folder.is_empty(), "explicit native capture output is provided"):
		quit(1); return
	DirAccess.make_dir_recursive_absolute(folder)
	var cases: Array = JSON.parse_string(FileAccess.get_file_as_string("res://cases.json"))
	var completed := []
	for scenario in cases:
		var document := MjEditorDocument.new()
		var source := FileAccess.get_file_as_string("res://" + scenario.source)
		if not check(document.compile_author(source, scenario.initial_pose, {}, scenario.initial_controls), "compile actual source: " + scenario.name + " " + document.get_error()):
			continue
		var snapshot: Dictionary = document.snapshot()
		snapshot.state.act = scenario.activation
		# The integration vector must agree with the explicit activation override.
		# Restore's ordinary state path performs the accepted preview forward.
		snapshot.state.erase("integration")
		if not check(document.restore(snapshot), "accepted preview activation state: " + scenario.name): continue
		var before: Dictionary = document.snapshot()
		var inventory: Dictionary = document.inspect().duplicate(true)
		var packet: Dictionary = document.actuator_markers(scenario.options)
		check(str(packet.get("error", "")).is_empty(), "native marker extraction succeeds: " + scenario.name)
		check(document.snapshot() == before and document.inspect() == inventory, "marker extraction does not mutate source/state/physical inventory: " + scenario.name)
		var parts := []
		var materials := []
		for record in packet.get("records", []):
			parts.append(mesh_parts(record))
			materials.append(material_state(record.color))
		if scenario.name == "positive": drawer_resources(packet.records)
		var path := folder.path_join(scenario.name)
		DirAccess.make_dir_recursive_absolute(path)
		check(document.save_compiled(path.path_join("actual.mjb")), "save actual accepted MJB: " + scenario.name)
		var output := FileAccess.open(path.path_join("capture.json"), FileAccess.WRITE)
		output.store_string(JSON.stringify(encode({"case":scenario, "source":source, "snapshot":before, "packet":packet, "parts":parts, "materials":materials, "physical":inventory}), "\t", false, true))
		output.close()
		completed.append(scenario.name)
	# Resource convention cases also exercise elliptical widths and double arrows.
	var synthetic := []
	for primitive in [100, 101, 102]:
		for size in [Vector3(.03,.07,.6), Vector3(3e-10,7e-10,6e-9), Vector3.ZERO, Vector3(0,.07,.6), Vector3(.03,0,.6), Vector3(.03,.07,0)]:
			var record := {"type":primitive, "size":size, "color":Color(.2,.4,.6,.35), "transform":Transform3D.IDENTITY}
			synthetic.append({"record":encode(record), "parts":mesh_parts(record), "material":material_state(record.color)})
	var synthetic_output := FileAccess.open(folder.path_join("synthetic-parts.json"), FileAccess.WRITE)
	synthetic_output.store_string(JSON.stringify(synthetic, "\t", false, true)); synthetic_output.close()
	var adjacent_colors := [Color(.123441,.4,.6,.35), Color(.123449,.4,.6,.35), Color(.2,.4,.6,1.0)]
	var material_cache := []
	for color in adjacent_colors:
		material_cache.append({"requested":encode(color), "observed":material_state(color)})
	for index in adjacent_colors.size():
		material_cache.append({"requested":encode(adjacent_colors[index]), "observed":material_state(adjacent_colors[index])})
	var cache_output := FileAccess.open(folder.path_join("material-cache.json"), FileAccess.WRITE)
	cache_output.store_string(JSON.stringify(material_cache, "\t", false, true)); cache_output.close()
	decoration.clear()
	var report := {"checks":checks, "completed":completed, "expected_cases":cases.size(), "failed":checks.filter(func(item): return not item.passed).size()}
	print("ACTUATOR_VISUAL_NATIVE_RESULT ", JSON.stringify(report))
	quit(1 if report.failed else 0)
