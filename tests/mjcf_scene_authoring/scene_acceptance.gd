extends SceneTree
const F = preload("res://scene_fixtures.gd")
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Fields = preload("res://addons/godot_mujoco/model/scene_fields.gd")
const Commands = preload("res://addons/godot_mujoco/model/scene_commands.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const Schema = preload("res://addons/godot_mujoco/model/author_merge_schema.gd")

var checks: Array[Dictionary] = []
var native_cases: Array[Dictionary] = []
var timings := {}

func check(condition: bool, message: String) -> void:
	checks.append({"name":message, "passed":condition})
	if not condition: print("FAIL ", message)

func write(name: String, text: String) -> void:
	var stream := FileAccess.open("res://evidence/" + name, FileAccess.WRITE)
	check(stream != null, "scene evidence opens: " + name)
	if stream: stream.store_string(text)

func vec(value: Vector3) -> Array:
	return [value.x, value.y, value.z]

func named(stage: Dictionary, label: String) -> Dictionary:
	for item in stage.lights:
		if item.name == label: return item
	return {}

func apply(design: Resource, command: Dictionary, scope := "") -> Dictionary:
	var before: Dictionary = design.author_snapshot()
	var result: Dictionary = Commands.execute(design, command, scope)
	check(design.matches_author_snapshot(before), "pure scene candidate preserves its source: " + command.op)
	check(result.get("error", "").is_empty() and result.has("after"), "production scene command accepts: " + str(command))
	if not result.get("error", "").is_empty() or not result.has("after"): return result
	var restored := F.restored(result.after)
	check(restored.error.is_empty(), "scene command returns a strictly valid complete author snapshot: " + command.op)
	if restored.error.is_empty():
		var error: String = design.restore_author(result.after)
		check(error.is_empty(), "source candidate restores through the normal document boundary: " + command.op)
	return result

func reject(design: Resource, command: Dictionary, label: String, scope := "") -> void:
	var before: Dictionary = design.author_snapshot()
	var result: Dictionary = Commands.execute(design, command, scope)
	check(not result.get("error", "").is_empty() and design.matches_author_snapshot(before), label)

func record_native(design: Resource, label: String, extra: Dictionary = {}) -> void:
	var name := "scene-" + label + ".xml"
	write(name, design.worker_xml())
	var entry := {"label":label, "xml":name, "state":{"pose":design.native_initial_pose(), "controls":design.native_initial_controls()}}
	entry.merge(extra)
	native_cases.append(entry)

func query_contract() -> void:
	var fixture := F.source()
	check(fixture.error.is_empty(), "real light/default/frame fixture parses")
	if not fixture.error.is_empty(): return
	var design: Resource = fixture.design
	var source: Dictionary = design.author_snapshot()
	var stage := Fields.snapshot(design)
	check(stage.document_id == design.document_id and stage.lights.size() == 7 and stage.body_light_ids.size() == 1,
		"one scene stage includes every actual World light and separately retains body-light identity")
	check(stage.is_read_only() and stage.lights.is_read_only() and stage.lights_by_id.is_read_only()
		and stage.lights[0].attrs.is_read_only() and stage.lights[0].fields.is_read_only(), "scene read stage is deeply immutable")
	check(stage.sky.name == "sky" and stage.sky.source_mode == "procedural" and stage.sky.extra_ids.is_empty(),
		"one effective Sky slot is read from standard source")
	check(stage.headlight.fields.active.local and stage.headlight.fields.active.ready
		and stage.headlight.fields.active.value == false,
		"World headlight source active field is read independently of renderer preferences")
	var empty: Resource = Author.from_xml("<mujoco><worldbody/></mujoco>").design
	var default_headlight: Dictionary = Fields.snapshot(empty).headlight.fields.active
	check(default_headlight.ready and default_headlight.value == true and not default_headlight.local,
		"absent headlight active exposes the native builtin default without materializing source")
	check(not stage.lights_by_id.has(stage.body_light_ids[0]), "body light is retained without a new World-editable projection")
	var nested := named(stage, "nested_spot")
	check(nested.frame_ids.size() == 2 and nested.source_parent_id == nested.frame_ids.back(),
		"nested standard frame/source ancestry is preserved instead of flattening to display parent")
	check(nested.fields.ambient.origin == "inherited" and not nested.fields.ambient.local
		and nested.fields.cutoff.local and nested.fields.active.origin == "builtin",
		"Inspector field provenance distinguishes inherited/local/builtin without materializing defaults")
	check(not nested.fields.castshadow.value and nested.fields.cutoff.value == 37,
		"named default inheritance and degree cutoff retain source meaning")
	check(named(stage, "legacy_sun").type == "directional" and named(stage, "legacy_sun").editable,
		"legacy directional flag maps to its native supported type")
	for label in ["point_preserved", "tracking_preserved"]:
		var item := named(stage, label)
		check(not item.editable and not item.pose_editable and not item.unsupported_reason.is_empty(),
			"unsupported source remains identifiable with explicit readonly reason: " + label)
	var same_a := named(stage, "same_a")
	var same_b := named(stage, "same_b")
	check(same_a.id != same_b.id and same_a.attrs.diffuse == same_b.attrs.diffuse,
		"identical light values remain two independent source identities")
	var independent := Fields.light(design, nested.id)
	independent.attrs.diffuse = "1 0 0"
	check(Fields.light(design, nested.id).attrs.diffuse == nested.attrs.diffuse and design.matches_author_snapshot(source),
		"public Light getters return independent values without changing source/stage")
	var independent_sky := Fields.sky(design)
	independent_sky.attrs.rgb1 = "1 0 0"
	check(Fields.sky(design).attrs.rgb1 == stage.sky.attrs.rgb1, "public Sky getter does not grant a writable source alias")
	var query_lights := {}
	for item in stage.lights:
		if item.attrs.get("mode", "fixed") != "fixed": continue
		query_lights[item.name] = {"id":item.id,
			"xpos":vec(Xml.source_vector(item.document_transform.origin)),
			"xdir":vec(Xml.source_vector(-item.document_transform.basis.z).normalized())}
	record_native(design, "query", {"query_lights":query_lights})
	var epoch: int = stage.epoch
	var revision: int = design.revision
	Xml.find(design.tree, nested.id).attrs.diffuse = ".21 .32 .43"
	var changed := Fields.snapshot(design)
	check(design.revision == revision and changed.epoch != epoch
		and changed.lights_by_id[nested.id].attrs.diffuse == ".21 .32 .43"
		and stage.lights_by_id[nested.id].attrs.diffuse != ".21 .32 .43",
		"direct same-revision source aliases invalidate scene data and preserve captured immutable stages")
	design.restore_author(source)
	check(Fields.snapshot(design).lights_by_id[nested.id].attrs.diffuse == nested.attrs.diffuse,
		"same-revision full source restore does not reuse the abandoned read branch")
	var grouped := F.document()
	check(grouped.error.is_empty(), "real merge forms a group-framed scene fixture")
	if grouped.error.is_empty():
		var doc: Resource = grouped.design
		var captured := Fields.snapshot(doc)
		var light := named(captured, "sun")
		check(captured.lights.all(func(item): return item.group_id == "scene_import"), "imported World light membership derives from canonical IDs")
		doc.groups.scene_import.entity_ids.erase(light.id)
		check(Fields.snapshot(doc).lights_by_id[light.id].group_id.is_empty()
			and captured.lights_by_id[light.id].group_id == "scene_import",
			"groups-only metadata mutation invalidates scene ownership at unchanged tree epoch")
		doc.restore_author(grouped.merge.after)
		var poses := {}
		for item in Fields.snapshot(doc).lights:
			if item.attrs.get("mode", "fixed") == "fixed": poses[item.name] = {
				"xpos":vec(Xml.source_vector(item.document_transform.origin)),
				"xdir":vec(Xml.source_vector(-item.document_transform.basis.z).normalized())}
		record_native(doc, "group-frame-query", {"query_lights":poses})

func light_commands() -> void:
	var fixture := F.document()
	if not fixture.error.is_empty(): check(false, fixture.error); return
	var design: Resource = fixture.design
	var before: Dictionary = design.author_snapshot()
	var stage := Fields.snapshot(design)
	var nested := named(stage, "nested_spot")
	var body_before := Xml.find(design.tree, stage.body_light_ids[0]).duplicate(true)
	var new_pose := Transform3D(Fields.direction_basis(Vector3(.3, -.6, -.8).normalized()), Vector3(2.4, 1.6, -.7))
	apply(design, {"op":"scene_light_pose", "id":nested.id, "document_transform":new_pose})
	var edited: Dictionary = Fields.snapshot(design).lights_by_id[nested.id]
	check(edited.document_transform.origin.is_equal_approx(new_pose.origin)
		and (-edited.document_transform.basis.z).is_equal_approx(-new_pose.basis.z), "light pose command converts through import/nested frames exactly once")
	var element := Xml.find(design.tree, nested.id)
	check(not element.attrs.has("quat") and not element.attrs.has("euler") and not element.attrs.has("scale")
		and element.attrs.has("pos") and element.attrs.has("dir"), "Light pose writes only standard pos/dir rather than physical pose fields")
	record_native(design, "edited-pose", {"query_lights":{nested.name:{
		"xpos":vec(Xml.source_vector(new_pose.origin)), "xdir":vec(Xml.source_vector(-new_pose.basis.z))}}})
	var rolled := new_pose
	rolled.basis = new_pose.basis * Basis(Vector3.FORWARD, .6)
	var roll_before: Dictionary = design.author_snapshot()
	var roll: Dictionary = Commands.execute(design, {"op":"scene_light_pose", "id":nested.id, "document_transform":rolled})
	check(roll.get("error", "").is_empty() and roll.get("unchanged", false)
		and roll.get("after", roll_before) == roll_before and design.matches_author_snapshot(roll_before),
		"pure light roll does not dirty source or create a semantic source revision")
	for values in [{"dir":Vector3.ZERO}, {"dir":Vector3(INF, 0, 1)}, {"diffuse":Color(-.1, .2, .3)},
		{"cutoff":91}, {"attenuation":Vector3(1, -.1, 0)}, {"type":"point"}, {"energy":3}]:
		reject(design, {"op":"scene_set_light", "id":nested.id, "values":values}, "invalid/unsupported light field rejects atomically: " + str(values))
	for invalid in [Transform3D(Basis.IDENTITY.scaled(Vector3(2, 1, 1)), Vector3.ZERO),
		Transform3D(Basis.IDENTITY.scaled(Vector3(-1, 1, 1)), Vector3.ZERO), Transform3D(Basis.IDENTITY, Vector3(NAN, 0, 0))]:
		reject(design, {"op":"scene_light_pose", "id":nested.id, "document_transform":invalid}, "invalid light gesture rejects scale/reflection/nonfinite pose")
	apply(design, {"op":"scene_set_light", "id":nested.id, "values":{"active":false, "castshadow":true,
		"diffuse":Color(.8, .6, .4), "ambient":Color(.02, .03, .04), "specular":Color(.5, .4, .3),
		"cutoff":18.5, "exponent":7.5, "attenuation":Vector3(1, .1, .02)}})
	record_native(design, "edited-fields", {"expected_lights":{nested.name:{"active":0, "castshadow":1,
		"diffuse":[.8, .6, .4], "ambient":[.02, .03, .04], "specular":[.5, .4, .3],
		"cutoff":18.5, "exponent":7.5, "attenuation":[1, .1, .02]}}})
	var legacy := named(Fields.snapshot(design), "legacy_sun")
	apply(design, {"op":"scene_set_light", "id":legacy.id, "values":{"type":"spot"}})
	check(Xml.find(design.tree, legacy.id).attrs.type == "spot" and not Xml.find(design.tree, legacy.id).attrs.has("directional"),
		"an intentional type change clears only the conflicting legacy selector")
	var duplicate := apply(design, {"op":"scene_duplicate_light", "id":nested.id}, "scene_import")
	if duplicate.has("selected"):
		check(duplicate.selected != nested.id and design.groups.scene_import.entity_ids.has(duplicate.selected),
			"source duplicate gets a distinct stable ID in the original imported group")
		apply(design, {"op":"scene_delete_light", "id":duplicate.selected}, "scene_import")
		check(Xml.find(design.tree, duplicate.selected).is_empty() and not Xml.find(design.tree, nested.id).is_empty(),
			"explicit deletion removes exactly the chosen duplicate")
	for label in ["point_preserved", "tracking_preserved"]:
		var light := named(Fields.snapshot(design), label)
		reject(design, {"op":"scene_set_light", "id":light.id, "values":{"active":false}}, "unsupported World light remains readonly: " + label)
		apply(design, {"op":"scene_delete_light", "id":light.id})
		check(not Fields.snapshot(design).lights_by_id.has(light.id), "unsupported World light remains explicitly removable: " + label)
	reject(design, {"op":"scene_delete_light", "id":stage.body_light_ids[0]}, "body-following lights cannot be edited through World light commands")
	check(Xml.find(design.tree, stage.body_light_ids[0]) == body_before, "unrelated light source commands preserve the complete body-light definition")
	reject(design, {"op":"scene_set_headlight", "values":{"active":true}}, "group scope cannot acquire unique World headlight rights", "scene_import")
	reject(design, {"op":"scene_set_sky", "values":{"rgb1":Color(.1, .2, .3)}}, "group scope cannot acquire unique Sky rights", "scene_import")
	reject(design, {"op":"scene_set_light", "id":nested.id, "values":{"active":true}}, "ungrouped scope cannot edit an imported group's World light", "@world")
	var added := apply(design, {"op":"scene_add_light", "type":"directional", "name":"authored_sun", "document_transform":new_pose}, "scene_import")
	if added.has("selected"):
		check(design.groups.scene_import.entity_ids.has(added.selected) and Fields.snapshot(design).lights_by_id[added.selected].group_id == "scene_import",
			"group-scoped Light creation preserves source ancestry and complete canonical membership")
	design.restore_author(before)
	check(design.matches_author_snapshot(before), "one complete snapshot restores all Light edits/defaults/memberships together")
	var degree_source := F.source("world_degree", "degree_light_edits")
	if degree_source.error.is_empty():
		var degree_light: Dictionary = named(Fields.snapshot(degree_source.design), "nested_spot")
		apply(degree_source.design, {"op":"scene_set_light", "id":degree_light.id, "values":{"cutoff":42.5}})
		record_native(degree_source.design, "degree-cutoff", {"expected_lights":{"nested_spot":{"cutoff":42.5}}})
	var reference_source := F.source("world_ref", "light_reference_edits")
	if reference_source.error.is_empty():
		var sun: Dictionary = named(Fields.snapshot(reference_source.design), "sun")
		apply(reference_source.design, {"op":"scene_rename_light", "id":sun.id, "name":"renamed_sun"})
		var tuple: Dictionary = F.named(reference_source.design, "tuple", "light_user")
		check(tuple.children[0].attrs.objname == "renamed_sun", "Light rename rewrites real typed source users")
		reject(reference_source.design, {"op":"scene_delete_light", "id":sun.id}, "referenced Light deletion reports impact and preserves all users")
		record_native(reference_source.design, "light-reference", {"expected_tuple_targets":{"light_user":"light:renamed_sun"}})

func sky_commands() -> void:
	var fixture := F.source("sky_faces", "faces_target")
	if not fixture.error.is_empty(): check(false, fixture.error); return
	var design: Resource = fixture.design
	var before: Dictionary = design.author_snapshot()
	var path := "res://fixtures/scene/assets/face_R.png"
	# The same raw file is independently used by another texture/material.
	var asset := Xml.section(design.tree, "asset", true)
	asset.children.append({"tag":"texture", "id":Xml.uuid(), "attrs":{"name":"body_texture", "type":"2d", "file":path}, "children":[]})
	asset.children.append({"tag":"material", "id":Xml.uuid(), "attrs":{"name":"body_material", "texture":"body_texture"}, "children":[]})
	Xml.section(design.tree, "worldbody", true).children.append({"tag":"geom", "id":Xml.uuid(),
		"attrs":{"name":"file_user_geom", "type":"sphere", "size":".1", "material":"body_material"}, "children":[]})
	var shared_before: Dictionary = design.author_snapshot()
	record_native(design, "sky-shared-before")
	var sky_id: String = Fields.snapshot(design).sky.id
	reject(design, {"op":"scene_set_sky", "values":{"builtin":"gradient", "width":64}},
		"procedural mode cannot silently ignore the retained six-face choices")
	var clears: Array = F.FILE_FIELDS.duplicate()
	apply(design, {"op":"scene_set_sky", "values":{"builtin":"gradient", "width":64, "rgb1":Color(.2, .4, .6)}, "explicit_clears":clears})
	check(Fields.snapshot(design).sky.id == sky_id and design.dependencies.size() == 1 and design.dependencies.has(path),
		"explicit mode replacement keeps one Sky identity and retains the file still used elsewhere")
	check(FileAccess.file_exists(path), "dependency manifest replacement never deletes shared source bytes")
	apply(design, {"op":"scene_remove_sky"})
	check(Fields.snapshot(design).sky.is_empty() and design.dependencies.has(path)
		and not F.named(design, "texture", "body_texture").is_empty(), "Sky removal leaves unrelated shared texture/material dependencies intact")
	var added := apply(design, {"op":"scene_set_sky", "values":{}})
	check(Fields.snapshot(design).sky.source_mode == "procedural" and not Fields.snapshot(design).sky.id.is_empty(),
		"adding Sky to a World-only source creates one valid procedural slot")
	var new_id: String = Fields.snapshot(design).sky.id
	apply(design, {"op":"scene_set_sky", "values":{"rgb2":Color(.02, .04, .06)}})
	check(Fields.snapshot(design).sky.id == new_id and Fields.snapshot(design).sky.extra_ids.is_empty(), "editing/readding Sky retains its single source slot")
	apply(design, {"op":"scene_rename_sky", "name":"RenamedSky"})
	check(Fields.snapshot(design).sky.name == "RenamedSky", "Sky name uses typed texture rename")
	apply(design, {"op":"scene_set_headlight", "values":{"active":true, "diffuse":Color(.6, .4, .2),
		"ambient":Color(.05, .03, .01), "specular":Color(.3, .2, .1)}})
	record_native(design, "sky-headlight", {"expected_global":{"headlight_active":1,
		"headlight_diffuse":[.6, .4, .2], "headlight_ambient":[.05, .03, .01], "headlight_specular":[.3, .2, .1]}})
	apply(design, {"op":"scene_set_headlight", "values":{"active":false}})
	record_native(design, "headlight-off", {"expected_global":{"headlight_active":0}})
	for mode in ["single", "atlas", "cross", "faces"]:
		var original := F.source("sky_" + mode, "input_" + mode)
		var values: Dictionary = Fields.snapshot(original.design).sky.local_attrs.duplicate(true)
		values.erase("type"); values.erase("name")
		var candidate := apply(design, {"op":"scene_set_sky", "values":values,
			"explicit_clears":F.FILE_FIELDS + ["builtin", "gridsize", "gridlayout"], "dependencies":original.design.dependencies})
		check(candidate.get("requires_native_validation", false), "file-source candidate requires native validation before UI commit: " + mode)
		check(design.dependencies.has(path) and design.validate_dependencies().is_empty(), "all-document dependency reconciliation retains shared live users: " + mode)
		record_native(design, "sky-" + mode, {"expected_sky_mode":mode, "sky_name":"RenamedSky", "preserve_shared_assets":true})
	design.restore_author(shared_before)
	check(design.matches_author_snapshot(shared_before), "one whole source history restoration includes original face fields and shared manifests")
	design.restore_author(before)
	check(design.matches_author_snapshot(before), "source restoration returns to the exact original sky/dependency snapshot")
	var referenced := F.source("sky_reference", "referenced_sky")
	if referenced.error.is_empty():
		var referenced_id: String = Fields.snapshot(referenced.design).sky.id
		reject(referenced.design, {"op":"scene_remove_sky"}, "Sky removal cannot silently delete a referenced material/texture user")
		apply(referenced.design, {"op":"scene_rename_sky", "name":"SharedSkyRenamed"})
		check(F.named(referenced.design, "material", "sky_user").attrs.texture == "SharedSkyRenamed"
			and Fields.snapshot(referenced.design).sky.id == referenced_id,
			"typed Sky rename preserves stable slot identity and rewrites existing material references")
		record_native(referenced.design, "sky-reference", {"expected_material_textures":{"sky_user":"texture:SharedSkyRenamed"}})

func many_lights() -> void:
	var xml := "<mujoco><worldbody>"
	for index in 240: xml += '<light name="bulk_%03d" type="directional"/>' % index
	xml += "</worldbody></mujoco>"
	var design: Resource = Author.from_xml(xml).design
	var begin := Time.get_ticks_usec()
	var stage := Fields.snapshot(design)
	timings.scene_stage_240_cold_usec = Time.get_ticks_usec() - begin
	begin = Time.get_ticks_usec()
	for index in 30:
		var observed := Fields.snapshot(design)
		check(is_same(observed, stage), "settled many-light reads reuse one immutable source stage")
	timings.scene_stage_240_warm_30_usec = Time.get_ticks_usec() - begin
	check(stage.lights.size() == 240 and stage.lights_by_id.size() == 240, "one stage supplies a complete many-light roster without physical entities")

func _initialize() -> void:
	query_contract()
	light_commands()
	sky_commands()
	many_lights()
	write("scene-source-native.json", JSON.stringify({"cases":native_cases, "timings":timings}, "\t"))
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_SCENE_SOURCE_RESULT ", JSON.stringify({"checks":checks, "failed":failed, "timings":timings}))
	quit(1 if failed else 0)
