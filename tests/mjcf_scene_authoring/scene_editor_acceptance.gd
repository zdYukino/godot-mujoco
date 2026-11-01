@tool
extends RefCounted
const F = preload("res://scene_fixtures.gd")
const Fields = preload("res://addons/godot_mujoco/model/scene_fields.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")
const LightNode = preload("res://addons/godot_mujoco/model/light_node.gd")
const SkyNode = preload("res://addons/godot_mujoco/model/sky_node.gd")
var plugin: EditorPlugin
var tree: SceneTree
var root: Node
var world: Node
var other: Node
var checks: Array[Dictionary] = []
var native_cases: Array[Dictionary] = []
var asset_results: Array[Dictionary] = []
var native_expected := {}

func check(condition: bool, label: String) -> void:
	checks.append({"name":label, "passed":condition})
	if not condition: print("FAIL ", label)

func wait_for(condition: Callable, label: String, timeout := 70000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout
	while Time.get_ticks_msec() < deadline:
		if condition.call(): return true
		await tree.process_frame
	check(false, label)
	return false

func settle(target: Node) -> bool:
	return await wait_for(func(): return plugin.author_model_ready(target, true), "Sky/Light World reaches complete source/preview readiness")

func timeline() -> UndoRedo:
	var undo := plugin.get_undo_redo()
	return undo.get_history_undo_redo(undo.get_object_history_id(root))

func snapshot(target: Node) -> Dictionary:
	return target.author_document().author_snapshot()

func named(label: String) -> Dictionary:
	for item in world.scene_snapshot().lights:
		if item.name == label: return item
	return {}

func vec(value: Vector3) -> Array:
	return [value.x, value.y, value.z]

func godot_state() -> Dictionary:
	var lights := {}; var environments := {}
	for node in plugin.all_nodes(root):
		if node is Light3D:
			lights[str(node.get_path())] = {"id":node.get_instance_id(), "color":node.light_color,
				"energy":node.light_energy, "shadow":node.shadow_enabled, "type":node.get_class()}
		if node is WorldEnvironment:
			var resource: Environment = node.environment
			environments[str(node.get_path())] = {"id":node.get_instance_id(), "resource":resource.get_instance_id(),
				"sky":resource.sky.get_instance_id(), "material":resource.sky.sky_material.get_instance_id(),
				"background":resource.background_mode, "ambient":resource.ambient_light_color,
				"energy":resource.ambient_light_energy}
	return {"lights":lights, "environments":environments}

func manual_state(node: Node) -> Dictionary:
	var child: Node = node.get_node_or_null("ManualLightAttachment")
	if not is_instance_valid(child): return {}
	return {"id":child.get_instance_id(), "owner":child.owner.get_instance_id() if child.owner else 0,
		"script":child.get_script().resource_path if child.get_script() else "", "payload":child.get("payload"),
		"position":vec(child.position)}

func record_native(label: String, target: Node, extra: Dictionary = {}) -> void:
	var filename := "scene-editor-" + label + ".xml"
	var stream := FileAccess.open("res://evidence/" + filename, FileAccess.WRITE)
	stream.store_string(target.author_document().worker_xml()); stream.close()
	var item := {"label":label, "xml":filename,
		"state":{"pose":target.author_document().native_initial_pose(), "controls":target.author_document().native_initial_controls()}}
	item.merge(extra)
	native_cases.append(item)

func projections() -> void:
	var stage: Dictionary = world.scene_snapshot()
	check(stage.lights.size() == 7 and world.scene_views().size() == 8,
		"seven real World lights and one Sky each have exactly one actual scene Node")
	check(other.scene_views().is_empty() and other.author_document().groups.is_empty(),
		"independent minimal World needs no fabricated group/Sky/Light")
	for item in stage.lights:
		var view: Node3D = world.scene_view(item.id)
		check(view is LightNode and not view is Light3D and view.author_document_host() == world
			and view.scene_document_id == world.author_document().document_id,
			"Light author node has one source ID/World host without Godot illumination: " + item.name)
		check(not world.author_scene.nodes.has(item.id), "Light source identity stays outside physical AuthorScene maps")
		if item.pose_editable:
			var native: Dictionary = native_expected.WorldA.objects.light[item.name]
			var position := Xml.mj_vector(Vector3(native.xpos[0], native.xpos[1], native.xpos[2]))
			var direction := Xml.mj_vector(Vector3(native.xdir[0], native.xdir[1], native.xdir[2])).normalized()
			var actual: Transform3D = world.global_transform.affine_inverse() * view.global_transform
			check(actual.origin.is_equal_approx(position) and (-actual.basis.z).is_equal_approx(direction),
				"visible Light applies World/global/import/nested frames and source axis once: " + item.name)
		else:
			var property_list: Array = view.get_property_list()
			check(not view.scene_item().unsupported_reason.is_empty()
				and property_list.filter(func(field): return str(field.name) == "mjcf/pos" and (int(field.usage) & PROPERTY_USAGE_READ_ONLY) != 0).size() == 1,
				"unsupported World light is visibly readonly with explicit reason: " + item.name)
	check(stage.body_light_ids.all(func(identity): return not is_instance_valid(world.scene_view(identity))),
		"body-following lights remain source-only without accidental World projection")
	var sky: Node = world.scene_view(stage.sky.id)
	check(sky is SkyNode and plugin.author_document_host(sky) == world, "actual Sky selection/export resolves its one owning World")
	var sun: Node = world.scene_view(named("sun").id)
	var before := snapshot(world)
	var invalid: bool = sun._set("mjcf/dir", Vector3.ZERO)
	check(not invalid and snapshot(world) == before and not sun.scene_edit_error.is_empty(), "invalid Inspector direction fails atomically with visible node feedback")
	var unbound := LightNode.new()
	root.add_child(unbound); unbound.owner = root
	check(unbound.author_document_host() == null and not unbound._get_configuration_warnings().is_empty()
		and snapshot(world) == before, "public Light outside a canonical World shows feedback without automatic adoption")
	root.remove_child(unbound); unbound.free()

func source_history_and_placement() -> void:
	var before := snapshot(world)
	var untouched := snapshot(other)
	var sun: Node = world.scene_view(named("sun").id)
	var identity: String = sun.scene_id
	var original_node := sun.get_instance_id()
	var manual := manual_state(sun)
	check(not manual.is_empty() and manual.owner == root.get_instance_id(), "scripted manual child under actual Light has a valid saved scene owner")
	var current := timeline().get_current_action()
	var result: Dictionary = world.apply_scene_command({"op":"scene_duplicate_light", "id":identity})
	check(result.get("error", "").is_empty() and result.has("selected"), "normal source duplicate produces a distinct Light candidate")
	await settle(world)

	check(timeline().get_current_action() == current + 1 and world.scene_views().size() == 9,
		"source Light duplication uses one complete native history action")
	var copy_id: String = str(result.get("selected", ""))
	var copy: Node = world.scene_view(copy_id)
	var copy_instance := copy.get_instance_id() if is_instance_valid(copy) else 0
	timeline().undo(); await settle(world)
	check(snapshot(world) == before and world.scene_view(identity).get_instance_id() == original_node
		and manual_state(world.scene_view(identity)) == manual, "one Undo restores the exact original source/Light/manual identity")
	timeline().redo(); await settle(world)
	check(is_instance_valid(world.scene_view(copy_id)) and world.scene_view(copy_id).get_instance_id() == copy_instance,
		"source duplicate Redo retains its actual history-owned Light Node")
	timeline().undo(); await settle(world)
	result = world.apply_scene_command({"op":"scene_delete_light", "id":identity})
	await settle(world)
	check(result.get("error", "").is_empty() and not is_instance_valid(world.scene_view(identity)), "source deletion removes exactly the selected Light projection")
	timeline().undo(); await settle(world)
	check(snapshot(world) == before and world.scene_view(identity).get_instance_id() == original_node
		and manual_state(world.scene_view(identity)) == manual, "deletion Undo retains manual child script/payload/Node identity and valid owner")
	var repeated := named("same_a")
	var survivor := named("same_b")
	result = world.apply_scene_command({"op":"scene_delete_light", "id":repeated.id})
	await settle(world)
	check(not is_instance_valid(world.scene_view(repeated.id)) and is_instance_valid(world.scene_view(survivor.id)),
		"an explicit deletion removes only one of two identical imported lights")
	timeline().undo(); await settle(world)
	var point := named("point_preserved")
	result = world.apply_scene_command({"op":"scene_delete_light", "id":point.id})
	await settle(world)
	check(result.get("error", "").is_empty() and not is_instance_valid(world.scene_view(point.id)), "readonly unsupported Light remains explicitly removable")
	timeline().undo(); await settle(world)
	var moved := Transform3D(Basis(Vector3.UP, -.6), Vector3(-1.2, .8, 2.1))
	result = world.apply_author_command({"op":"set_group_pose", "group_id":"scene_import", "transform":moved})
	await settle(world)
	check(result.get("error", "").is_empty(), "existing group placement command refreshes contained World Light views")
	var poses := {}
	for item in world.scene_snapshot().lights:
		if not item.pose_editable: continue
		var node: Node3D = world.scene_view(item.id)
		var displayed: Transform3D = world.global_transform.affine_inverse() * node.global_transform
		poses[item.name] = {"xpos":vec(Xml.source_vector(displayed.origin)), "xdir":vec(Xml.source_vector(-displayed.basis.z))}
	record_native("group-moved-display", world, {"query_lights":poses})
	timeline().undo(); await settle(world)
	check(snapshot(world) == before and snapshot(other) == untouched, "group placement Undo restores complete source and keeps another World unchanged")
	var sky_id: String = world.scene_snapshot().sky.id
	var sky_instance: int = world.scene_view(sky_id).get_instance_id()
	result = world.apply_scene_command({"op":"scene_remove_sky"})
	await settle(world)
	check(result.get("error", "").is_empty() and world.scene_snapshot().sky.is_empty(), "World has no implicit Sky after explicit source removal")
	timeline().undo(); await settle(world)
	check(snapshot(world) == before and world.scene_view(sky_id).get_instance_id() == sky_instance,
		"unique Sky removal Undo reuses the actual retained Sky Node/source identity")

func stripped_sky_lifetime() -> void:
	await settle(world)
	var source_before := snapshot(world)
	var other_before := snapshot(other)
	var sky_id: String = world.scene_snapshot().sky.id
	var sky: Node = world.scene_view(sky_id)
	var sky_instance := sky.get_instance_id()
	var original_script: Script = sky.get_script()
	var attachment: Node3D = load("res://authoring_manual.gd").new()
	attachment.name = "ManualSkyAttachment"
	attachment.set("payload", "sky script lifetime keeps manual saved state")
	attachment.position = Vector3(.11, .22, -.33)
	sky.add_child(attachment); attachment.owner = root
	var attachment_id := attachment.get_instance_id()
	var history := timeline().get_current_action()
	var count := asset_results.size()
	var request: Dictionary = world.replace_scene_sky_source(sky, asset_command("atlas"), asset_inputs("atlas"))
	check(request.get("pending", false), "stale-Sky script test begins an actual native asset candidate")
	sky.set_script(null)
	await wait_for(func(): return asset_results.size() > count, "stripped target cancels or rejects the pending asset exactly once")
	for index in 8: await tree.process_frame
	check(asset_results.size() == count + 1 and not asset_results.back().get("success", true)
		and snapshot(world) == source_before and snapshot(other) == other_before
		and timeline().get_current_action() == history, "stripped Sky cannot receive a successful source/asset/history publication")
	check(is_instance_valid(sky) and sky.get_instance_id() == sky_instance and sky.get_parent() == world
		and not plugin.author_model_ready(world), "live stripped projection stays quarantined by identity and blocks false readiness")
	check(is_instance_valid(attachment) and attachment.get_instance_id() == attachment_id and attachment.owner == root,
		"projection quarantine preserves the actual manual child and its saved owner")
	sky.set_script(original_script)
	await settle(world)
	check(world.scene_view(sky_id) == sky and sky.get_instance_id() == sky_instance
		and sky.scene_id == sky_id and world.scene_views().size() == 8,
		"restoring the Script re-adopts the original Sky Node/ID without a replacement or duplicate")
	check(snapshot(world) == source_before and timeline().get_current_action() == history
		and attachment.owner == root and attachment.get("payload") == "sky script lifetime keeps manual saved state",
		"Script recovery restores readiness with no extra source/native action or manual-state loss")

func asset_command(mode: String) -> Dictionary:
	var values := {"builtin":"none"}
	if mode in ["atlas", "cross"]:
		values.gridsize = Vector2i(2, 3) if mode == "atlas" else Vector2i(3, 4)
		values.gridlayout = "RLUDFB" if mode == "atlas" else ".U..LFRB.D.."
	return {"op":"scene_set_sky", "id":world.scene_snapshot().sky.id, "values":values,
		"explicit_clears":F.FILE_FIELDS + ["builtin", "gridsize", "gridlayout"]}

func asset_inputs(mode: String) -> Dictionary:
	var inputs := {}
	if mode == "faces":
		for entry in [["right","R"],["left","L"],["up","U"],["down","D"],["front","F"],["back","B"]]:
			inputs["file" + entry[0]] = ProjectSettings.globalize_path("res://fixtures/scene/assets/face_" + entry[1] + ".png")
	else: inputs.file = ProjectSettings.globalize_path("res://fixtures/scene/assets/" + ("labeled.ktx" if mode == "ktx" else mode + ".png"))
	return inputs

func assets() -> void:
	var original := snapshot(world)
	for mode in ["single", "atlas", "cross", "faces"]:
		await settle(world)
		var sky: Node = world.scene_view(world.scene_snapshot().sky.id)
		var count := asset_results.size()
		var current := timeline().get_current_action()
		var request: Dictionary = world.replace_scene_sky_source(sky, asset_command(mode), asset_inputs(mode))
		check(request.get("pending", false), "actual scene asset worker begins complete Sky candidate: " + mode)
		if not request.get("pending", false): continue
		check(snapshot(world) == original and world.scene_author_pending(), "pending file replacement publishes no source before full native qualification")
		await wait_for(func(): return asset_results.size() > count, "scene asset operation emits one completed result")
		var result: Dictionary = asset_results.back()
		check(result.get("success", false) and asset_results.size() == count + 1, "complete native PNG candidate is accepted once: " + mode + ": " + str(result.get("error", "")))
		if not result.get("success", false): continue
		await settle(world)
		check(timeline().get_current_action() == current + 1, "asset/source replacement creates exactly one history action: " + mode)
		var accepted := snapshot(world)
		var files: Dictionary = world.author_document().dependencies.duplicate(true)
		record_native("asset-" + mode, world, {"expected_sky_mode":mode, "sky_name":world.scene_snapshot().sky.name})
		timeline().undo(); await settle(world)
		check(snapshot(world) == original, "one Undo restores all Sky source fields/dependency metadata: " + mode)
		for path in files: check(FileAccess.file_exists(path) and FileAccess.get_sha256(path) == files[path], "Sky Undo retains copied asset bytes for Redo")
		timeline().redo(); await settle(world)
		check(snapshot(world) == accepted, "one Redo restores native-qualified Sky source/dependencies: " + mode)
		timeline().undo(); await settle(world)
	var sky: Node = world.scene_view(world.scene_snapshot().sky.id)
	var count := asset_results.size()
	var history := timeline().get_current_action()
	var bad: Dictionary = world.replace_scene_sky_source(sky, asset_command("ktx"), asset_inputs("ktx"))
	check(bad.get("pending", false), "valid KTX is admitted to the actual native capability gate")
	await wait_for(func(): return asset_results.size() > count, "native KTX capability failure completes")
	check(not asset_results.back().get("success", true) and str(asset_results.back().get("error", "")).contains("3 channels")
		and snapshot(world) == original and timeline().get_current_action() == history,
		"unsupported pinned KTX sky fails visibly and atomically without source/history fallback")
	await settle(world)
	count = asset_results.size()
	world.replace_scene_sky_source(sky, asset_command("atlas"), asset_inputs("atlas"))
	world.cancel_scene_asset_operation()
	await wait_for(func(): return asset_results.size() > count, "actual asset worker cancellation retires its operation")
	check(asset_results.back().get("cancelled", false) and snapshot(world) == original
		and timeline().get_current_action() == history, "asset cancellation leaves no partial source/history")
	await settle(world)

func exports_and_save() -> void:
	var untouched := snapshot(other)
	var sky: Node = world.scene_view(world.scene_snapshot().sky.id)
	var sun: Node = world.scene_view(named("sun").id)
	for entry in [[world,"world"],[sky,"sky"],[sun,"light"],[sun.get_node("ManualLightAttachment"),"descendant"]]:
		check(plugin.author_document_host(entry[0]) == world, "existing export target resolves scene node/descendant to the owning World: " + entry[1])
		var directory: String = "res://evidence/scene-export-" + entry[1]
		var result: String = plugin.export_author(entry[0], ProjectSettings.globalize_path(directory))
		check(result.begins_with("已导出"), "existing export accepts actual World/Sky/Light/descendant: " + entry[1])
		native_cases.append({"label":"export-" + entry[1], "xml":ProjectSettings.globalize_path(directory.path_join("model.xml")),
			"state":{"pose":world.author_document().native_initial_pose(), "controls":world.author_document().native_initial_controls()}, "compare_to":"maintained"})
	check(snapshot(other) == untouched, "all scene selection/export operations leave the independent World unchanged")
	F.own(root, root)
	var packed := PackedScene.new()
	check(packed.pack(root) == OK and ResourceSaver.save(packed, "res://SceneAuthor.tscn") == OK,
		"complete scene source/actual nodes/manual child are prepared for graphical save and independent reopen")

func run(editor: EditorPlugin) -> void:
	plugin = editor; tree = editor.get_tree()
	native_expected = JSON.parse_string(FileAccess.get_file_as_string("res://evidence/scene-preview-native.json"))
	for index in 20: await tree.process_frame
	EditorInterface.open_scene_from_path("res://SceneAuthor.tscn")
	var opened := await wait_for(func(): return EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == "res://SceneAuthor.tscn", "actual scene author fixture opens in the editor")
	if not opened: finish(); return
	root = EditorInterface.get_edited_scene_root(); world = root.get_node("Placement/WorldA"); other = root.get_node("WorldB")
	await settle(world); await settle(other)
	world.scene_asset_finished.connect(func(result: Dictionary): asset_results.append(result.duplicate(true)))
	var godot_before := godot_state()
	check(godot_before.lights.size() == 2 and godot_before.environments.size() == 1, "fixture has existing independent Godot lights/environment with distinct settings")
	projections()
	await source_history_and_placement()
	await assets()
	await stripped_sky_lifetime()
	record_native("maintained", world)
	await exports_and_save()
	check(godot_state() == godot_before, "Sky/Light source, history, assets and export preserve actual Godot light/environment Resource identity and settings")
	finish()

func finish() -> void:
	var file := FileAccess.open("res://evidence/scene-editor-native.json", FileAccess.WRITE)
	file.store_string(JSON.stringify({"cases":native_cases}, "\t")); file.close()
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_SCENE_EDITOR_RESULT ", JSON.stringify({"checks":checks, "failed":failed}))
	tree.quit(1 if failed else 0)
