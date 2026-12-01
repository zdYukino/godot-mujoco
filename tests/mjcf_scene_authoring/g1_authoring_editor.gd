@tool
extends RefCounted
const F = preload("res://authoring_fixtures.gd")

var plugin: EditorPlugin
var checks: Array[Dictionary] = []

func check(ok: bool, label: String) -> void:
	checks.append({"name":label,"passed":ok})
	if not ok: print("FAIL ",label)

func wait_for(condition: Callable, label: String) -> bool:
	var until := Time.get_ticks_msec() + 90000
	while Time.get_ticks_msec() < until:
		if condition.call(): return true
		await plugin.get_tree().process_frame
	check(false,label)
	return false

func distribution(values: Array[int]) -> Dictionary:
	values.sort()
	return {"samples":values.size(),"p50_us":values[values.size()/2],
		"p95_us":values[int(values.size()*.95)],"max_us":values[-1]}

func run(editor: EditorPlugin) -> void:
	plugin = editor
	for frame in 30: await plugin.get_tree().process_frame
	EditorInterface.open_scene_from_path("res://CanonicalG1.tscn")
	var opened: bool = await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == "res://CanonicalG1.tscn",
		"actual G1 canonical fixture opens in the editor")
	if not opened: plugin.get_tree().quit(1); return
	var root := EditorInterface.get_edited_scene_root()
	var world: Node = root.get_node("G1World")
	var ready: bool = await wait_for(func(): return plugin.author_model_ready(world,true), "actual G1 reaches complete source/preview readiness")
	if not ready: plugin.get_tree().quit(1); return
	var identity: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://evidence/g1-source-identity.json"))
	var group: Node = world.author_group_view(identity.group_id)
	var stage: Dictionary = group.author_scope_snapshot()
	var pelvis: Dictionary = F.first(stage,"body","pelvis")
	var body: Node = world.author_scene.nodes[pelvis.id]
	check(stage.entities.size() > 100 and stage.actuators.size() == 29 and group.design == world.world_design and group.author_scene == world.author_scene,
		"actual G1 editor has one source/manager and a complete scoped hierarchy")
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(body)
	EditorInterface.inspect_object(body)
	await wait_for(func(): return EditorInterface.get_inspector().get_edited_object() == body, "actual G1 body Inspector binds the source entity")
	var until := Time.get_ticks_msec() + 1500
	while Time.get_ticks_msec() < until: await plugin.get_tree().process_frame
	var snapshot: Dictionary = world.world_design.author_snapshot()
	var serial: int = world.author_scene.compiler.serial
	var reads: Array[int] = []
	var scans: Array[int] = []
	var inert := true
	var finite := true
	for sample in 80:
		var start := Time.get_ticks_usec()
		var current: Dictionary = group.author_scope_snapshot()
		var mass: Variant = body.get("mjcf/mass")
		var inertia: Variant = body.get("mjcf/inertia")
		var layout: Array = body.get_property_list()
		reads.append(Time.get_ticks_usec() - start)
		finite = finite and current.by_id.has(pelvis.id) and mass != null and is_finite(float(mass)) and inertia is Vector3 and not layout.is_empty()
		start = Time.get_ticks_usec()
		var intents: Array = plugin.native_edit_intents(root)
		scans.append(Time.get_ticks_usec() - start)
		inert = inert and intents.is_empty()
	check(finite, "settled actual G1 source and mass/inertia Inspector reads remain available")
	check(inert and world.world_design.matches_author_snapshot(snapshot), "settled G1 intent scans remain inert and preserve exact author data")
	check(world.author_scene.compiler.serial == serial and plugin.author_model_ready(world),
		"settled G1 query/scan observation schedules no continuing document jobs")
	check(world.canonical_runtime_error().is_empty(), "prepared G1 World has the current canonical runtime available")
	var metrics := {"entities":stage.entities.size(),"document_managers":1,"compiler_requests":serial,
		"query_and_inspector":distribution(reads),"native_intent_scan":distribution(scans),
		"measurement":"headless editor source/query/scan observation; no graphical FPS or speedup claim"}
	var record := FileAccess.open("res://evidence/g1-editor-observation.json",FileAccess.WRITE)
	record.store_string(JSON.stringify(metrics,"\t"))
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_G1_EDITOR_RESULT ",JSON.stringify({"checks":checks,"failed":failed,"metrics":metrics}))
	plugin.get_tree().quit(1 if failed else 0)
