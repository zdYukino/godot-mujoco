extends SceneTree
const F = preload("res://scene_fixtures.gd")
const Attachment = preload("res://authoring_manual.gd")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var fixture := F.scene()
	var failures: Array[String] = []
	if not fixture.error.is_empty(): failures.append(fixture.error)
	if failures.is_empty():
		var stage: Dictionary = fixture.world.scene_snapshot()
		var target: Node = fixture.world.scene_view(stage.lights[0].id)
		if not is_instance_valid(target): failures.append("World scene projection was not created by canonical configuration")
		else:
			var child := Attachment.new()
			child.name = "ManualLightAttachment"
			child.payload = "manual Light child survives native history and ordinary save"
			child.position = Vector3(.21, .32, -.43)
			target.add_child(child)
		F.own(fixture.root, fixture.root)
		var packed := PackedScene.new()
		if packed.pack(fixture.root) != OK or ResourceSaver.save(packed, "res://SceneAuthor.tscn") != OK:
			failures.append("Cannot save prepared Sky/Light canonical fixture")
		if ResourceSaver.save(packed, "res://SceneGui.tscn") != OK:
			failures.append("Cannot save fresh actual graphical Sky/Light baseline")
		var entries := []
		for world in [fixture.world, fixture.other]:
			var filename: String = "scene-preview-" + str(world.name) + ".xml"
			var stream := FileAccess.open("res://evidence/" + filename, FileAccess.WRITE)
			stream.store_string(world.author_document().worker_xml()); stream.close()
			entries.append({"name":str(world.name), "xml":filename,
				"state":{"pose":world.author_document().native_initial_pose(), "controls":world.author_document().native_initial_controls()}})
		var manifest := FileAccess.open("res://evidence/scene-preview-inputs.json", FileAccess.WRITE)
		manifest.store_string(JSON.stringify({"worlds":entries}, "\t")); manifest.close()
		fixture.root.free()
	print("MJCF_SCENE_PREPARE_RESULT ", JSON.stringify({"checks":4, "failed":failures.size(), "failures":failures}))
	quit(1 if not failures.is_empty() else 0)
