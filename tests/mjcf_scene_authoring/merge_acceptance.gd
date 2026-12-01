extends SceneTree
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Schema = preload("res://addons/godot_mujoco/model/author_merge_schema.gd")
const Commands = preload("res://addons/godot_mujoco/model/author_commands.gd")

var checks := 0
var failures: Array[String] = []
var cases: Array[Dictionary] = []
var compiler_rejections: Array[Dictionary] = []

func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures.append(message)
		print("FAIL ", message)

func make(text: String, document_id := "") -> Resource:
	var result: Dictionary = Author.from_xml(text)
	check(result.error.is_empty(), "fixture XML parses: " + result.error)
	if not result.error.is_empty(): return null
	if not document_id.is_empty(): result.design.document_id = document_id
	return result.design

func find(design: Resource, tag: String, label: String) -> Dictionary:
	for element in Xml.walk(design.tree):
		if element.tag == tag and element.attrs.get("name", "") == label: return element
	return {}

func from_snapshot(snapshot: Dictionary) -> Resource:
	var design := Author.new()
	var error := design.restore_author(snapshot)
	check(error.is_empty(), "candidate restores through the public author contract: " + error)
	return design

func save_text(path: String, value: String) -> void:
	var file := FileAccess.open("res://evidence/" + path, FileAccess.WRITE)
	check(file != null, "evidence file opens: " + path)
	if file: file.store_string(value)

func dependencies(design: Resource) -> void:
	for element in Xml.walk(design.tree):
		for key in ["file", "fileleft", "fileright", "fileup", "filedown", "filefront", "fileback"]:
			if element.get("attrs", {}).has(key):
				var path: String = element.attrs[key]
				design.dependencies[path] = FileAccess.get_sha256(path)

func fixture(label: String) -> Resource:
	var design := make(FileAccess.get_file_as_string("res://fixtures/" + label + ".xml"), label + "_document")
	# Deliberate incoming source-ID collisions, including non-visible elements.
	var index := 0
	for element in Xml.walk(design.tree):
		element.id = "source_%03d" % index
		index += 1
	if label == "incoming": find(design, "site", "fresh_site").id = "fresh_site_identity"
	dependencies(design)
	var incoming := label == "incoming"
	design.initial_pose[find(design, "joint", "hinge").id] = [.25 if incoming else .4]
	design.initial_pose[find(design, "joint", "slide").id] = [.36 if incoming else .12]
	design.initial_pose[find(design, "joint", "ball").id] = [.984807753012208, .17364817766693, 0., 0.]
	design.initial_pose[find(design, "freejoint", "free").id] = [1.4 if incoming else 1.1, .2, 2.3, .9659258262890683, 0., .25881904510252074, 0.]
	design.initial_controls[find(design, "position", "drive").id] = -.2 if incoming else .35
	design.initial_controls[find(design, "motor", "pull").id] = -.4 if incoming else .6
	design.mesh_options[find(design, "mesh", "tetra").id] = {"octree_maxdepth":6 if incoming else 5}
	design.provenance = {"source":"external/" + label + ".xml", "archive":"immutable/" + label + ".xml"}
	return design

func state(design: Resource) -> Dictionary:
	return {"pose":design.native_initial_pose(), "controls":design.native_initial_controls()}

func record_case(label: String, base: Resource, incoming: Resource, merged: Resource,
		mapping: Dictionary, placement: Transform3D, extra: Dictionary = {}) -> void:
	for entry in [["base",base], ["incoming",incoming], ["merged",merged]]:
		save_text(label + "-" + entry[0] + ".xml", entry[1].worker_xml())
	var attrs := {}
	Xml.write_pose(attrs, placement)
	var record := {"label":label, "names":mapping.get("names", {}),
		"placement":{"pos":Array(Xml.numbers(attrs.pos)), "quat":Array(Xml.numbers(attrs.quat))},
		"base":{"xml":label + "-base.xml", "state":state(base)},
		"incoming":{"xml":label + "-incoming.xml", "state":state(incoming)},
		"merged":{"xml":label + "-merged.xml", "state":state(merged)}}
	record.merge(extra)
	cases.append(record)

func semantic_merge() -> void:
	var base := fixture("base")
	var incoming := fixture("incoming")
	var before: Dictionary = base.author_snapshot()
	var incoming_before: Dictionary = incoming.author_snapshot()
	var placement := Transform3D(Basis(Quaternion(Vector3(1, 2, 3).normalized(), .7)), Vector3(2, 1, -3))
	var options := {"group_id":"second_group", "label":"Second import", "placement":placement,
		"context":{"collision":"source", "budget":4096}, "generation":"operation_17"}
	var planned: Dictionary = Merge.plan(base, incoming, options)
	check(planned.error.is_empty(), "colliding supported sources plan: " + planned.error)
	if not planned.error.is_empty(): return
	check(not planned.ready, "a plan never certifies a resolved/native candidate")
	check(planned.conflicts.is_empty(), "equivalent explicit numeric options do not create conflicts")
	check(planned.is_read_only() and planned.after.is_read_only() and planned.after.tree.children.is_read_only()
		and planned.maps.ids.is_read_only() and planned.group.is_read_only(), "plan source, maps and group are deeply immutable")
	var candidate: Dictionary = Merge.resolve(planned)
	check(candidate.error.is_empty() and candidate.ready, "semantic candidate resolves: " + candidate.error)
	if not candidate.error.is_empty() or not candidate.ready: return
	check(candidate.get("requires_native_validation", false), "source-ready result still requires independent native validation")
	check(candidate.is_read_only() and candidate.after.initial_pose.is_read_only()
		and candidate.conflicts.is_read_only(), "resolved source/state/conflicts remain deeply immutable")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(incoming_before), "plan and resolve leave both source resources byte-for-byte unchanged")
	check(candidate.before == before, "candidate carries the exact canonical before snapshot")
	var merged := from_snapshot(candidate.after)
	check(merged.document_id == base.document_id, "merge retains canonical document identity")
	var rgba: Dictionary = Xml.section(Xml.section(merged.tree, "visual"), "rgba")
	check(rgba.attrs == Xml.section(Xml.section(base.tree, "visual"), "rgba").attrs
		and rgba.attrs == Xml.section(Xml.section(incoming.tree, "visual"), "rgba").attrs,
		"numeric visual actuator/joint/camera/light colors survive colliding typed namespaces unchanged")
	check(Schema.references(rgba).is_empty() and Commands.references(rgba).is_empty(),
		"merge and legacy command reference discovery both treat visual rgba as numeric colors")
	var scale: Dictionary = Xml.section(Xml.section(merged.tree, "visual"), "scale")
	check(scale.attrs == Xml.section(Xml.section(base.tree, "visual"), "scale").attrs
		and scale.attrs == Xml.section(Xml.section(incoming.tree, "visual"), "scale").attrs,
		"numeric visual camera/light scale values survive source merging unchanged")
	check(Schema.references(scale).is_empty() and Commands.references(scale).is_empty(),
		"merge and legacy command discovery treat visual scale fields as numeric rather than camera links")
	var projection: Dictionary = find(merged, "camprojection", candidate.maps.names["sensor:projection"])
	check(projection.attrs.camera == candidate.maps.names["camera:camera"]
		and projection.attrs.site == candidate.maps.names["site:tip"]
		and Commands.references(projection).size() == 2,
		"real sensor camera/site references remain typed and remap beside same-name rgba color fields")
	check(merged.validate_dependencies().is_empty(), "merged dependency manifest matches actual file references and bytes")
	check(merged.groups.size() == 2 and merged.groups.has("second_group"), "ungrouped baseline and incoming become two stable groups")
	var clean_groups: Dictionary = merged.author_snapshot()
	var overlapping: Dictionary = clean_groups.duplicate(true)
	overlapping.groups.second_group.entity_ids.append(find(base, "body", "arm").id)
	Xml.find(overlapping.tree, find(base, "body", "arm").id).attrs.pos = "99 0 0"
	overlapping.initial_controls[find(base, "position", "drive").id] = .99
	overlapping.mesh_options[find(base, "mesh", "tetra").id].octree_maxdepth = 7
	check(not merged.restore_author(overlapping).is_empty() and merged.matches_author_snapshot(clean_groups),
		"two groups cannot own the same body identity; rejected restore preserves the accepted document")
	overlapping = clean_groups.duplicate(true)
	overlapping.groups.second_group.root_ids.append(find(base, "body", "arm").id)
	check(not merged.restore_author(overlapping).is_empty() and merged.matches_author_snapshot(clean_groups),
		"cross-group root/entity overlap rejects atomically across different roster lists")
	overlapping = clean_groups.duplicate(true)
	overlapping.groups.second_group.frame_id = clean_groups.groups[base.document_id].frame_id
	check(not merged.restore_author(overlapping).is_empty() and merged.matches_author_snapshot(clean_groups),
		"a placement frame cannot be claimed by another group through frame_id alone")
	merged.restore_author(clean_groups)
	check(candidate.group.source_document_id == incoming.document_id and candidate.group.label == "Second import", "incoming group preserves source identity and label")
	check(candidate.group.placement == placement and not candidate.group.frame_id.is_empty(), "group placement is retained with one source frame")
	for element in Xml.walk(base.tree):
		check(not Xml.find(merged.tree, element.id).is_empty(), "baseline source identity survives: " + str(element.id))
	for old_id in incoming.initial_pose:
		check(candidate.maps.ids.has(old_id) and merged.initial_pose.has(candidate.maps.ids[old_id]), "initial pose targets use the incoming ID map: " + old_id)
	for old_id in incoming.initial_controls:
		var mapped: String = candidate.maps.ids.get(old_id, "")
		check(merged.initial_controls.get(mapped) == incoming.initial_controls[old_id], "independent controls use remapped stable IDs: " + old_id)
	for old_id in incoming.mesh_options:
		check(merged.mesh_options.get(candidate.maps.ids.get(old_id, "")) == incoming.mesh_options[old_id], "mesh option targets remap with their assets")
	check(candidate.maps.ids.get("fresh_site_identity") == "fresh_site_identity", "a noncolliding incoming identity is preserved")
	for key in ["body:arm", "joint:hinge", "geom:shape", "site:tip", "camera:camera", "light:sun",
		"actuator:drive", "sensor:hinge_pos", "tendon:coupler", "material:paint", "texture:tex", "mesh:tetra"]:
		check(candidate.maps.names.has(key) and candidate.maps.names[key] != key.get_slice(":", 1), "colliding native namespace has an explicit name remap: " + key)
	check(candidate.maps.classes.has("soft") and candidate.maps.classes.soft != "soft"
		and candidate.maps.classes.has("hinges"), "nested default classes have explicit isolated remaps")
	check(merged.dependencies.size() == 2 and candidate.dependency_changes.reused.size() == 2,
		"identical PNG/OBJ bytes share physical dependencies while logical assets remain distinct")
	check(not candidate.provenance_changes.is_empty() and candidate.group.provenance == incoming.provenance,
		"merge carries explicit provenance changes and original source metadata")
	check(merged.xml().contains("Keep the baseline source comment") and merged.xml().contains("Keep the incoming source comment")
		and merged.xml().contains("arm hinge paint are literal incoming text"), "comments and literal custom text survive source-aware merging")
	check(Merge.check_current(candidate, base, options.context, options.generation).is_empty(), "matching source/context/generation accepts the candidate")
	check(not Merge.check_current(candidate, base, {"collision":"different"}, options.generation).is_empty(), "changed compile context rejects a candidate")
	check(not Merge.check_current(candidate, base, options.context, "operation_18").is_empty(), "superseded generation rejects a candidate")
	var equal_resource := from_snapshot(before)
	check(not Merge.check_current(candidate, equal_resource, options.context, options.generation).is_empty(), "equal content on a different resource is a stale target")
	Xml.section(base.tree, "option").attrs.gravity = "0 0 -8"
	check(not Merge.check_current(candidate, base, options.context, options.generation).is_empty(), "same-revision direct source mutation rejects the candidate")
	base.restore_author(before)
	base.initial_controls[find(base, "position", "drive").id] = .99
	check(not Merge.check_current(candidate, base, options.context, options.generation).is_empty(), "non-tree initial-control mutation rejects the candidate")
	base.restore_author(before)
	var repeated: Dictionary = Merge.resolve(Merge.plan(base, incoming, options))
	check(repeated.error.is_empty() and repeated.maps == candidate.maps and repeated.group.id == candidate.group.id,
		"same pinned sources/options allocate deterministic ID, name and class maps")
	record_case("defaults-angles-state", base, incoming, merged, candidate.maps, placement)
	var renamed_id: String = candidate.maps.ids[find(incoming, "joint", "hinge").id]
	Xml.find(merged.tree, renamed_id).attrs.name = "renamed_after_merge"
	check(merged.group_source_names("second_group").get(renamed_id) == "renamed_after_merge",
		"group native names derive from current IDs after a source rename")
	check(merged.group_source_names("missing_group").is_empty(), "unknown group returns an independent empty name map")

func unique_conflicts() -> void:
	var base := make('<mujoco><option gravity="0 0 -9.81" timestep=".002"/><visual><headlight active="1" diffuse=".4 .4 .4" ambient=".1 .1 .1"/></visual><statistic extent="3"/><asset><texture name="sky" type="skybox" builtin="gradient" width="4" height="24" rgb1=".2 .3 .4" rgb2=".1 .1 .1"/></asset><worldbody><light name="sun" type="directional" pos="0 0 4" dir="0 0 -1" diffuse=".6 .6 .6"/></worldbody></mujoco>', "unique_base")
	var incoming := make('<mujoco><option gravity="0 0 -5" timestep="0.0020"/><visual><headlight active="1" diffuse=".7 .6 .5" specular=".2 .3 .4"/></visual><statistic extent="7"/><asset><texture name="other_sky" type="skybox" builtin="gradient" width="4" height="24" rgb1=".5 .6 .7"/></asset><worldbody><light name="sun" type="directional" pos="0 0 4" dir="0 0 -1" diffuse=".6 .6 .6"/></worldbody></mujoco>', "unique_incoming")
	var before: Dictionary = base.author_snapshot()
	var original_incoming: Dictionary = incoming.author_snapshot()
	var planned: Dictionary = Merge.plan(base, incoming, {"group_id":"identical_light_import"})
	check(planned.error.is_empty(), "unique-field conflict planning succeeds: " + planned.error)
	if not planned.error.is_empty(): return
	var paths: Array = []
	for conflict in planned.conflicts:
		paths.append(conflict.path)
		check(conflict.has("current") and conflict.has("incoming"), "conflict displays both explicit source values: " + conflict.path)
	paths.sort()
	var expected: Array = ["asset/skybox/@rgb1", "option/@gravity", "statistic/@extent", "visual/headlight/@diffuse"]
	check(paths == expected, "only differing explicit fields conflict; omitted/new/equal/numeric-equivalent values follow presence rules")
	var unresolved: Dictionary = Merge.resolve(planned)
	check(not unresolved.error.is_empty() and not unresolved.ready, "every real conflict needs an explicit choice")
	var invalid: Dictionary = Merge.resolve(planned, {"option/@gravity":"silently_accept"})
	check(not invalid.error.is_empty() and not invalid.ready, "invalid or incomplete choices cannot publish a candidate")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(original_incoming), "abandoning a plan is atomic cancellation with no source mutation")
	var choices := {"option/@gravity":"overwrite", "visual/headlight/@diffuse":"discard",
		"statistic/@extent":"discard", "asset/skybox/@rgb1":"overwrite"}
	var candidate: Dictionary = Merge.resolve(planned, choices)
	check(candidate.error.is_empty() and candidate.ready, "mixed per-attribute choices resolve: " + candidate.error)
	if not candidate.error.is_empty() or not candidate.ready: return
	var merged := from_snapshot(candidate.after)
	var sky_id := ""
	for element in Xml.walk(merged.tree):
		if element.tag == "texture" and element.attrs.get("type") == "skybox": sky_id = element.id
	var sky_owners := 0
	for group in merged.groups.values():
		if group.asset_ids.has(sky_id): sky_owners += 1
	check(not sky_id.is_empty() and sky_owners == 2,
		"two groups may reference the same accepted global sky asset identity")
	var shared_sky: Dictionary = merged.author_snapshot()
	check(merged.restore_author(shared_sky).is_empty(), "shared global asset ownership remains a valid saved-author restore")
	var head: Dictionary = Xml.section(Xml.section(merged.tree, "visual"), "headlight").attrs
	check(Xml.numbers(Xml.section(merged.tree, "option").attrs.gravity) == PackedFloat64Array([0,0,-5]), "overwrite applies only the chosen incoming gravity")
	check(Xml.numbers(head.diffuse) == PackedFloat64Array([.4,.4,.4]) and Xml.numbers(head.ambient) == PackedFloat64Array([.1,.1,.1]), "discard and omitted incoming fields retain canonical values")
	check(Xml.numbers(head.specular) == PackedFloat64Array([.2,.3,.4]) and float(Xml.section(merged.tree, "statistic").attrs.extent) == 3,
		"new fields add while a discarded statistic retains its original value")
	var lights: Array = []
	for element in Xml.walk(merged.tree):
		if element.tag == "light": lights.append(element)
	check(lights.size() == 2 and lights[0].id != lights[1].id and lights[0].attrs.name != lights[1].attrs.name,
		"two logically separate lights with identical fields remain distinct source entities")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(original_incoming), "resolved mixed choices preserve original author resources")
	record_case("presence-identical-lights", base, incoming, merged, candidate.maps, Transform3D.IDENTITY,
		{"compare_entities":false, "counts":{"light":2,"texture":1}, "global":{"gravity":[0,0,-5],
		"timestep":.002, "headlight_active":1, "headlight_diffuse":[.4,.4,.4], "headlight_ambient":[.1,.1,.1],
		"headlight_specular":[.2,.3,.4], "extent":3}})

func repeated_source_sections() -> void:
	var base := make('<mujoco><compiler angle="degree"/><default><joint damping=".2"/><geom friction=".6 .03 .004"/><default class="named"><joint stiffness="2"/></default></default><default><joint damping=".8"/><geom density="200"/><default class="later"><geom rgba=".3 .4 .5 1"/></default></default><worldbody><body name="legacy" childclass="named"><joint name="j"/><geom name="g" size=".1"/></body><body name="main" pos="0 0 1"><joint name="main_j"/><geom name="main_g" size=".15"/></body></worldbody></mujoco>', "repeated_defaults")
	var incoming := make('<mujoco><default><joint damping="1.2"/><geom density="300"/></default><worldbody><body name="legacy"><joint name="j"/><geom name="g" size=".12"/></body></worldbody></mujoco>', "another_source")
	var planned: Dictionary = Merge.plan(base, incoming)
	check(planned.error.is_empty() and planned.conflicts.is_empty(), "repeated root defaults plan without changing named/main inheritance")
	if not planned.error.is_empty(): return
	var candidate: Dictionary = Merge.resolve(planned)
	check(candidate.error.is_empty() and candidate.ready, "repeated root defaults produce a source-ready candidate: " + candidate.error)
	if not candidate.error.is_empty() or not candidate.ready: return
	var merged := from_snapshot(candidate.after)
	record_case("repeated-main-defaults", base, incoming, merged, candidate.maps, Transform3D.IDENTITY)

func exact_numeric_conflicts() -> void:
	var base := make('<mujoco><visual><headlight ambient=".2 .2 .2"/></visual><worldbody/></mujoco>')
	var incoming := make('<mujoco><visual><headlight ambient=".200000001 .2 .2"/></visual><worldbody/></mujoco>')
	var planned: Dictionary = Merge.plan(base, incoming)
	check(planned.error.is_empty() and planned.conflicts.size() == 1
		and planned.conflicts[0].path == "visual/headlight/@ambient", "close but distinct explicit doubles remain a real conflict")

func exact_filename_conflicts() -> void:
	var paths := ["res://evidence/sky.png", "res://evidence/sky.png "]
	for path in paths:
		var file := FileAccess.open(path, FileAccess.WRITE)
		file.store_buffer(FileAccess.get_file_as_bytes("res://fixtures/base/checker.png"))
		file.close()
	var base := make('<mujoco><asset><texture name="sky" type="skybox" content_type="image/png" file="' + paths[0] + '"/></asset><worldbody/></mujoco>')
	var incoming := make('<mujoco><asset><texture name="sky" type="skybox" content_type="image/png" file="' + paths[1] + '"/></asset><worldbody/></mujoco>')
	dependencies(base)
	dependencies(incoming)
	var planned: Dictionary = Merge.plan(base, incoming)
	check(planned.error.is_empty() and planned.conflicts.size() == 1
		and planned.conflicts[0].path == "asset/skybox/@file", "nonnumeric filenames with significant whitespace require an explicit choice")
	if not planned.error.is_empty() or planned.conflicts.size() != 1: return
	var candidate: Dictionary = Merge.resolve(planned, {"asset/skybox/@file":"overwrite"})
	check(candidate.error.is_empty() and candidate.ready and candidate.after.dependencies.has(paths[1])
		and not candidate.after.dependencies.has(paths[0]), "filename overwrite retains the selected exact path and reconciles its dependency")
	if not candidate.error.is_empty() or not candidate.ready: return
	record_case("exact-sky-filename", base, incoming, from_snapshot(candidate.after), candidate.maps,
		Transform3D.IDENTITY, {"compare_entities":false, "counts":{"texture":1}, "global":{}})

func plan_ownership_and_dependency_race() -> void:
	var base := fixture("base")
	var incoming := fixture("incoming")
	var before: Dictionary = base.author_snapshot()
	var incoming_before: Dictionary = incoming.author_snapshot()
	var planned: Dictionary = Merge.plan(base, incoming)
	check(planned.error.is_empty(), "dependency-race plan starts from valid declared hashes")
	if not planned.error.is_empty(): return
	incoming.initial_controls[find(incoming, "position", "drive").id] = .99
	var frozen: Dictionary = Merge.resolve(planned)
	check(frozen.error.is_empty()
		and frozen.after.initial_controls[frozen.maps.ids[find(incoming, "position", "drive").id]] == -.2,
		"plan owns an independent incoming snapshot after caller mutation")
	incoming.restore_author(incoming_before)
	var path := "res://fixtures/base/checker.png"
	var original := FileAccess.get_file_as_bytes(path)
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(original + PackedByteArray([0]))
	file.close()
	var failed: Dictionary = Merge.resolve(planned)
	file = FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(original)
	file.close()
	check(not failed.error.is_empty() and not failed.ready, "dependency bytes changed after planning reject resolve before compilation")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(incoming_before),
		"failed dependency race does not bless new hashes or mutate either source")
	check(FileAccess.get_sha256(path) == before.dependencies[path], "operation-private dependency mutation is restored to its original bytes")

func rejection(base: Resource, incoming: Resource, reason: String) -> void:
	var before: Dictionary = base.author_snapshot()
	var incoming_before: Dictionary = incoming.author_snapshot()
	var planned: Dictionary = Merge.plan(base, incoming)
	var result := planned
	if planned.error.is_empty():
		var choices := {}
		for conflict in planned.conflicts: choices[conflict.path] = "overwrite"
		result = Merge.resolve(planned, choices)
	check(not result.error.is_empty() and not result.ready, "unsupported/invalid case has an actionable source rejection: " + reason)
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(incoming_before), "rejection preserves source and declared dependency hashes: " + reason)

func negative_cases() -> void:
	var empty := '<mujoco><worldbody/></mujoco>'
	var occupied := '<mujoco><worldbody><body name="existing"><geom size=".2"/></body></worldbody></mujoco>'
	for compiler in ['inertiafromgeom="false"', 'fusestatic="true"', 'settotalmass="2"']:
		rejection(make(occupied), make('<mujoco><compiler ' + compiler + '/><worldbody><body name="b"><inertial pos="0 0 0" mass="1" diaginertia=".1 .1 .1"/><geom size=".1"/></body></worldbody></mujoco>'), "incompatible compiler " + compiler)
	for unsupported in ['<keyframe><key name="k"/></keyframe>', '<size nuserdata="1"/>', '<worldbody><body mocap="true"/></worldbody>', '<extension><plugin plugin="missing"/></extension>']:
		rejection(make(empty), make('<mujoco>' + unsupported + '</mujoco>'), "existing import restriction " + unsupported)
	rejection(make(empty), make('<mujoco><worldbody><body name="b"><joint name="j"/><geom size=".1"/></body></worldbody><actuator><motor joint="missing"/></actuator></mujoco>'), "unresolved typed joint reference")
	var color_header := '<visual><rgba actuator=".2 .4 .6 .35" joint=".3 .4 .5 1" camera=".5 .6 .7 1" light=".1 .2 .3 1"/></visual>'
	rejection(make(empty), make('<mujoco>' + color_header + '<worldbody/><sensor><actuatorpos name="bad" actuator="missing"/></sensor></mujoco>'), "real unresolved actuator reference beside visual color field")
	rejection(make(empty), make('<mujoco>' + color_header + '<worldbody><site name="s"/></worldbody><sensor><camprojection name="bad" site="s" camera="missing"/></sensor></mujoco>'), "real unresolved camera reference beside visual color field")
	var procedural := make('<mujoco><asset><texture name="sky" type="skybox" builtin="gradient" width="4" height="24"/></asset><worldbody/></mujoco>')
	var file_sky := make('<mujoco><asset><texture name="sky" type="skybox" file="res://fixtures/base/checker.png"/></asset><worldbody/></mujoco>')
	dependencies(file_sky)
	rejection(procedural, file_sky, "procedural sky would ignore the chosen file")
	var faces := make('<mujoco><asset><texture name="sky" type="skybox" fileleft="res://fixtures/base/checker.png" fileright="res://fixtures/base/checker.png" fileup="res://fixtures/base/checker.png" filedown="res://fixtures/base/checker.png" filefront="res://fixtures/base/checker.png" fileback="res://fixtures/base/checker.png"/></asset><worldbody/></mujoco>')
	dependencies(faces)
	rejection(file_sky, faces, "single-file sky would ignore the chosen six faces")
	var untracked := make('<mujoco><asset><texture name="tex" type="2d" file="res://fixtures/base/checker.png"/></asset><worldbody/></mujoco>')
	rejection(make(empty), untracked, "untracked file dependency")
	dependencies(untracked)
	untracked.dependencies["res://fixtures/base/checker.png"] = "wrong_hash"
	rejection(make(empty), untracked, "file hash mismatch")
	var missing := make('<mujoco><asset><mesh name="mesh" file="res://fixtures/does-not-exist.obj"/></asset><worldbody/></mujoco>')
	missing.dependencies["res://fixtures/does-not-exist.obj"] = "1".repeat(64)
	rejection(make(empty), missing, "missing declared asset file")
	# This source passes structural/reference validation but must fail real compilation.
	var invalid_native := make('<mujoco><worldbody><body name="bad"><geom name="bad_geom" size="-1"/></body></worldbody></mujoco>')
	var base := make(empty)
	var before: Dictionary = base.author_snapshot()
	var planned: Dictionary = Merge.plan(base, invalid_native)
	var candidate := planned if not planned.error.is_empty() else Merge.resolve(planned)
	if candidate.error.is_empty() and candidate.ready:
		var merged := from_snapshot(candidate.after)
		save_text("native-compiler-rejection.xml", merged.worker_xml())
		compiler_rejections.append({"xml":"native-compiler-rejection.xml", "reason":"negative geom size"})
		check(candidate.requires_native_validation, "native compiler rejection is not misrepresented as a fully validated candidate")
	else:
		check(not candidate.error.is_empty() and not candidate.ready, "invalid physical source is rejected before compilation")
	check(base.matches_author_snapshot(before), "failed native candidate preparation preserves canonical source")

func isolated_input_references() -> void:
	var owner := make('<mujoco><worldbody><body name="arm"><joint name="existing"/><geom size=".1"/></body></worldbody></mujoco>')
	var unresolved := make('<mujoco><worldbody/><actuator><motor joint="existing"/></actuator></mujoco>')
	# Validate both input directions: the incoming source cannot borrow a base
	# object, and a malformed baseline cannot be repaired by the import.
	for sources in [[owner, unresolved], [unresolved, owner]]:
		var before: Dictionary = sources[0].author_snapshot()
		var incoming_before: Dictionary = sources[1].author_snapshot()
		var planned: Dictionary = Merge.plan(sources[0], sources[1])
		check(planned.error.contains("Unresolved joint reference 'existing'") and not planned.ready,
			"each input resolves typed references before the other document can supply a coincident name")
		check(sources[0].matches_author_snapshot(before) and sources[1].matches_author_snapshot(incoming_before),
			"independent input-reference rejection preserves both exact source snapshots")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	semantic_merge()
	unique_conflicts()
	repeated_source_sections()
	exact_numeric_conflicts()
	exact_filename_conflicts()
	plan_ownership_and_dependency_race()
	negative_cases()
	isolated_input_references()
	save_text("manifest.json", JSON.stringify({"cases":cases, "compiler_rejections":compiler_rejections}, "\t"))
	print("MJCF_MERGE_RESULT ", JSON.stringify({"checks":checks,"failed":failures.size(),"failures":failures}))
	quit(0 if failures.is_empty() else 1)
