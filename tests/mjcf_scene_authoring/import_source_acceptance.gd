extends SceneTree
const F = preload("res://scene_fixtures.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")

var checks := 0
var failures: Array[String] = []
var outputs: Array[Dictionary] = []

func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures.append(message)
		print("FAIL ", message)

func write_text(name: String, text: String) -> void:
	var file := FileAccess.open("res://evidence/" + name, FileAccess.WRITE)
	check(file != null, "source evidence opens: " + name)
	if file: file.store_string(text)

func choices_for(plan: Dictionary) -> Dictionary:
	var choices := {}
	for conflict in plan.get("conflicts", []):
		choices[conflict.path] = "overwrite" if conflict.path in ["option/@cone", "visual/headlight/@active"] else "discard"
	return choices

func mode_amendments() -> void:
	var base_result := F.source("import_base", "import_target")
	var incoming_result := F.source("incoming_globals", "import_incoming")
	check(base_result.error.is_empty() and incoming_result.error.is_empty(), "actual conflict input files parse")
	if not base_result.error.is_empty() or not incoming_result.error.is_empty(): return
	var base: Resource = base_result.design
	var incoming: Resource = incoming_result.design
	var before: Dictionary = base.author_snapshot()
	var incoming_before: Dictionary = incoming.author_snapshot()
	var context := {"scene":"source-gate", "limit":8192}
	var plan: Dictionary = Merge.plan(base, incoming,
		{"group_id":"incoming_scene", "label":"Incoming scene", "context":context, "generation":"import_1"})
	check(plan.error.is_empty(), "actual unique-field source plan builds: " + plan.error)
	if not plan.error.is_empty(): return
	var paths: Array = []
	for conflict in plan.conflicts: paths.append(conflict.path)
	paths.sort()
	var expected_paths := ["option/@cone", "option/@timestep", "visual/headlight/@active", "visual/headlight/@diffuse"]
	expected_paths.sort()
	check(paths == expected_paths, "only explicit different values conflict; omitted/new/equal values do not acquire rows")
	var choices := choices_for(plan)
	var incomplete := choices.duplicate(true)
	incomplete.erase("option/@cone")
	var missing: Dictionary = Merge.resolve(plan, incomplete, {"asset/skybox/@file":null})
	check(not missing.ready and not missing.error.is_empty(), "an amendment never supplies an omitted conflict decision")
	var invalid_mode: Dictionary = Merge.resolve(plan, choices)
	check(not invalid_mode.ready and not invalid_mode.error.is_empty(), "native-ignored retained file plus new builtin is a source-mode error")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(incoming_before),
		"invalid attempted choices leave both real source inputs unchanged")
	var candidate: Dictionary = Merge.resolve(plan, choices, {"asset/skybox/@file":null})
	check(candidate.error.is_empty() and candidate.ready, "explicit retained-file removal corrects the complete candidate: " + candidate.error)
	if not candidate.error.is_empty() or not candidate.ready: return
	check(candidate.before == before and candidate.base_instance_id == plan.base_instance_id
		and candidate.context == context and candidate.generation == "import_1",
		"mode repair retains the original immutable target/before/context/generation guard")
	check(candidate.after.revision == before.revision + 1, "choices and amendments form one source revision")
	check(candidate.is_read_only() and candidate.after.is_read_only() and candidate.after.tree.is_read_only(),
		"resolved amended candidate remains deeply immutable")
	check(candidate.requires_native_validation, "mode-correct source remains subject to complete native preflight")
	var restored := F.restored(candidate.after)
	check(restored.error.is_empty(), "amended complete snapshot restores through the public author API")
	if not restored.error.is_empty(): return
	var design: Resource = restored.design
	var option: Dictionary = Xml.section(design.tree, "option")
	var headlight: Dictionary = Xml.section(Xml.section(design.tree, "visual"), "headlight")
	var sky: Dictionary = F.named(design, "texture", "sky")
	if sky.is_empty():
		for texture in Xml.section(design.tree, "asset").children:
			if texture.tag == "texture" and texture.attrs.get("type", "") == "skybox": sky = texture
	check(option.attrs.get("cone") == "elliptic" and option.attrs.get("timestep") == ".002",
		"mixed option overwrite/discard are honored independently")
	check(option.attrs.get("gravity") == "0 0 -4", "incoming omitted gravity preserves explicit current source")
	check(option.attrs.get("ccd_iterations") == "47", "new incoming collision-context attribute adds automatically")
	check(headlight.attrs.get("active") == "0" and headlight.attrs.get("diffuse") == ".2 .3 .4",
		"mixed headlight overwrite/discard are honored independently")
	check(headlight.attrs.get("ambient") == ".09 .08 .07" and headlight.attrs.get("specular") == ".2 .3 .4",
		"equal ambient passes and new specular adds automatically")
	check(sky.attrs.get("builtin") == "gradient" and not sky.attrs.has("file"),
		"explicit clear removes the retained source field without discarding the incoming builtin")
	check(not design.dependencies.has("res://fixtures/scene/assets/single.png")
		and design.dependencies.has("res://fixtures/scene/assets/face_B.png") and design.dependencies.size() == 1
		and design.validate_dependencies().is_empty(),
		"final procedural candidate prunes only its unused old file while retaining the incoming texture dependency")
	check(FileAccess.file_exists("res://fixtures/scene/assets/single.png"), "dependency pruning preserves shared/original physical input")
	check(Merge.check_current(candidate, base, context, "import_1").is_empty(), "original guard accepts its unchanged baseline")
	check(not Merge.check_current(candidate, base, {"scene":"other"}, "import_1").is_empty(), "corrected candidate cannot use a changed baseline context")
	check(not Merge.check_current(candidate, base, context, "import_2").is_empty(), "corrected candidate cannot use a retired import generation")
	var arbitrary: Dictionary = Merge.resolve(plan, choices, {"option/@cone":null})
	var replacement: Dictionary = Merge.resolve(plan, choices, {"asset/skybox/@file":"res://fixtures/scene/assets/face_L.png"})
	check(not arbitrary.ready and not arbitrary.error.is_empty(), "amendments cannot clear arbitrary global fields")
	check(not replacement.ready and not replacement.error.is_empty(), "amendments cannot smuggle a new file value past ordinary choices")
	var reset_attempt: Dictionary = Merge.resolve(plan, choices)
	check(not reset_attempt.ready and not reset_attempt.error.is_empty(), "removing an amendment rebuilds from the original plan and exposes the mode error again")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(incoming_before),
		"every amended/rejected attempt leaves original inputs unchanged")
	write_text("import-mixed-source.xml", design.worker_xml())
	outputs.append({"label":"mixed-source", "xml":"import-mixed-source.xml", "state":{"pose":{}, "controls":{}},
		"expected_global":{"cone":1, "timestep":.002, "ccd_iterations":47, "gravity":[0, 0, -4], "headlight_active":0,
		"headlight_diffuse":[.2, .3, .4], "headlight_ambient":[.09, .08, .07], "headlight_specular":[.2, .3, .4]}})

func no_original_conflict() -> void:
	var base_result := F.source("import_base", "no_conflict_target")
	var incoming_result := F.source("mode_amendment", "no_conflict_incoming")
	if not base_result.error.is_empty() or not incoming_result.error.is_empty():
		check(false, "no-original-conflict fixture parses"); return
	var base: Resource = base_result.design
	var incoming: Resource = incoming_result.design
	var before: Dictionary = base.author_snapshot()
	var plan: Dictionary = Merge.plan(base, incoming, {"group_id":"mode_import"})
	check(plan.error.is_empty() and plan.conflicts.is_empty(), "retained absent file/new builtin case has no invented attribute conflict")
	if not plan.error.is_empty(): return
	var unresolved: Dictionary = Merge.resolve(plan)
	check(not unresolved.ready and not unresolved.error.is_empty(), "no-conflict import still rejects inconsistent source modes")
	var result: Dictionary = Merge.resolve(plan, {}, {"asset/skybox/@file":null})
	check(result.ready and result.error.is_empty() and result.before == before,
		"explicit source-mode correction is available even when the original conflict list is empty")
	check(base.matches_author_snapshot(before), "no-conflict correction remains a private candidate")
	if not result.ready or not result.error.is_empty(): return
	var restored := F.restored(result.after)
	check(restored.error.is_empty(), "no-conflict amended candidate restores atomically")
	if not restored.error.is_empty(): return
	write_text("import-no-conflict-source.xml", restored.design.worker_xml())
	outputs.append({"label":"no-conflict-source", "xml":"import-no-conflict-source.xml", "state":{"pose":{}, "controls":{}},
		"expected_light_count":1})

func _initialize() -> void:
	mode_amendments()
	no_original_conflict()
	write_text("import-source-native.json", JSON.stringify({"cases":outputs}, "\t"))
	var result := {"checks":checks, "failed":failures.size(), "failures":failures}
	print("MJCF_IMPORT_SOURCE_RESULT ", JSON.stringify(result))
	quit(1 if not failures.is_empty() else 0)
