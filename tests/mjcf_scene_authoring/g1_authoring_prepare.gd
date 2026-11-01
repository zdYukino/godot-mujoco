extends SceneTree
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const F = preload("res://authoring_fixtures.gd")

var checks: Array[Dictionary] = []

func check(ok: bool, label: String) -> void:
	checks.append({"name":label,"passed":ok})
	if not ok: print("FAIL ", label)

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var source: Resource = load("res://G1Source.tres")
	check(source != null and source.validate_dependencies().is_empty(), "actual maintained G1 source loads with all declared original dependency bytes")
	var original: Dictionary = source.author_snapshot()
	var canonical: Resource = Author.from_xml("<mujoco><worldbody/></mujoco>").design
	canonical.document_id = "b_local_actual_g1"
	var result: Dictionary = Merge.resolve(Merge.plan(canonical, source, {"group_id":"g1_group","label":"G1Group"}))
	check(result.get("error", "").is_empty() and result.get("ready", false), "actual G1 source merges into an internal canonical fixture")
	if not result.get("ready", false):
		print("MJCF_G1_PREPARE_RESULT ", JSON.stringify({"checks":checks,"failed":1,"error":result.get("error","")}))
		quit(1); return
	check(canonical.restore_author(result.after).is_empty() and source.matches_author_snapshot(original), "canonical G1 construction retains the read-only original author snapshot")
	var root := Node3D.new()
	root.name = "CanonicalG1"
	var world := World.new()
	world.name = "G1World"
	root.add_child(world)
	world.owner = root
	check(world.configure_author_document(canonical).is_empty(), "actual G1 binds the B World host without legacy migration")
	var before: Dictionary = canonical.author_snapshot()
	var start := Time.get_ticks_msec()
	var error: String = await world.prepare_author_document()
	var prepare_ms := Time.get_ticks_msec() - start
	check(error.is_empty(), "actual G1 preview prepares and drains through one document host: " + error)
	var stage: Dictionary = world.author_scope_snapshot("g1_group")
	var view: Node = world.author_group_view("g1_group")
	check(stage.entities.size() > 100 and world.author_group_views().size() == 1, "fixture uses the real body-heavy G1 source rather than a compact stand-in")
	check(view.design == canonical and view.author_scene == world.author_scene and world.author_scene.nodes.size() == stage.entities.size(),
		"all actual G1 projections share one complete document and manager")
	var visuals := 0
	for item in stage.entities:
		if item.kind != "geom": continue
		var node: Variant = world.author_scene.nodes.get(item.id)
		var visual: Variant = node.get_node_or_null("_Visual") if is_instance_valid(node) else null
		if visual is MeshInstance3D and visual.mesh != null: visuals += 1
	check(visuals > 50 and world.author_scene.geometry_queue.is_empty(), "real G1 mesh/shape visuals finish bounded preparation")
	check(canonical.matches_author_snapshot(before), "preparing real G1 changes derived preview data without author source mutation")
	F.own(root, root)
	var packed := PackedScene.new()
	check(packed.pack(root) == OK and ResourceSaver.save(packed, "res://CanonicalG1.tscn") == OK, "prepared actual G1 fixture saves one canonical World authority")
	var text := FileAccess.get_file_as_string("res://CanonicalG1.tscn")
	check(text.count("canonical_authoring = true") == 1 and text.count("\ndocument_id = ") == 1 and not text.contains("\ndesign = "),
		"actual G1 fixture persists one author Resource plus its group view")
	var metrics := {"entities":stage.entities.size(),"visuals":visuals,"prepare_ms":prepare_ms,
		"document_id":canonical.document_id,"group_id":"g1_group","runtime_guard":world.canonical_runtime_error()}
	var record := FileAccess.open("res://evidence/g1-prepare.json", FileAccess.WRITE)
	record.store_string(JSON.stringify(metrics,"\t"))
	if world.author_scene: world.author_scene.shutdown()
	root.free()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_G1_PREPARE_RESULT ", JSON.stringify({"checks":checks,"failed":failed,"metrics":metrics}))
	quit(1 if failed else 0)
