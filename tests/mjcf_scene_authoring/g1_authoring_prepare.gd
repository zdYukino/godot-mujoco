extends SceneTree
const World = preload("res://addons/godot_mujoco/model/runtime_world.gd")
const F = preload("res://authoring_fixtures.gd")

var checks: Array[Dictionary] = []

func check(ok: bool, label: String) -> bool:
	checks.append({"name":label,"passed":ok})
	if not ok: print("FAIL ", label)
	return ok

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var source: Resource = load("res://G1Source.tres")
	if not check(source != null and source.validate_dependencies().is_empty(), "actual maintained G1 World loads with all declared original dependencies"):
		finish(); return
	var identity: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://evidence/g1-source-identity.json"))
	var group_id: String = identity.group_id
	var original: Dictionary = source.author_snapshot()
	# Embed an editable copy of the extracted World resource in the generated fixture.
	var canonical: Resource = source.duplicate(true)
	check(canonical.matches_author_snapshot(original), "editable fixture retains the exact original World document and group memberships")
	var root := Node3D.new()
	root.name = "CanonicalG1"
	var world := World.new()
	world.name = "G1World"
	root.add_child(world)
	world.owner = root
	if not check(world.configure_author_document(canonical).is_empty(), "actual G1 document binds to the canonical World host"):
		root.free(); finish(); return
	var start := Time.get_ticks_msec()
	var error: String = await world.prepare_author_document()
	var prepare_ms := Time.get_ticks_msec() - start
	if not check(error.is_empty(), "actual G1 preview prepares through one document host: " + error):
		root.free(); finish(); return
	var stage: Dictionary = world.author_scope_snapshot(group_id)
	var views: Array[Node] = world.author_group_views()
	check(stage.entities.size() > 100 and stage.actuators.size() == 29, "fixture exercises the actual G1 hierarchy and all 29 scoped drives")
	check(views.size() == canonical.groups.size() and world.author_group_view(group_id) != null
		and views.all(func(view): return view.design == canonical and view.author_scene == world.author_scene)
		and stage.entities.all(func(item): return world.author_scene.nodes.has(item.id)),
		"all maintained World groups share one document and complete G1 projections")
	var visuals := 0
	for item in stage.entities:
		if item.kind != "geom": continue
		var node: Variant = world.author_scene.nodes.get(item.id)
		var visual: Variant = node.get_node_or_null("_Visual") if is_instance_valid(node) else null
		if visual is MeshInstance3D and visual.mesh != null: visuals += 1
	check(visuals > 50 and world.author_scene.geometry_queue.is_empty(), "real G1 mesh/shape visuals finish bounded preparation")
	check(canonical.matches_author_snapshot(original) and source.matches_author_snapshot(original), "preparing real G1 preserves the maintained World source")
	F.own(root, root)
	var packed := PackedScene.new()
	check(packed.pack(root) == OK and ResourceSaver.save(packed, "res://CanonicalG1.tscn") == OK, "prepared actual G1 fixture saves one canonical World authority")
	var text := FileAccess.get_file_as_string("res://CanonicalG1.tscn")
	check(text.count("canonical_authoring = true") == 1 and text.count("\ndocument_id = ") == 1
		and text.count("\ngroup_id = ") == canonical.groups.size() and not text.contains("\ndesign = "),
		"actual G1 fixture persists one author Resource plus all group views")
	var metrics := {"entities":stage.entities.size(),"actuators":stage.actuators.size(),"visuals":visuals,"prepare_ms":prepare_ms,
		"document_id":canonical.document_id,"group_id":group_id,"runtime_guard":world.canonical_runtime_error()}
	var record := FileAccess.open("res://evidence/g1-prepare.json", FileAccess.WRITE)
	record.store_string(JSON.stringify(metrics,"\t"))
	if world.author_scene: world.author_scene.shutdown()
	root.free()
	finish(metrics)

func finish(metrics: Dictionary = {}) -> void:
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_G1_PREPARE_RESULT ", JSON.stringify({"checks":checks,"failed":failed,"metrics":metrics}))
	quit(1 if failed else 0)
