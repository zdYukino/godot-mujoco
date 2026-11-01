extends SceneTree
const F = preload("res://import_fixtures.gd")
const SceneF = preload("res://scene_fixtures.gd")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var fixture := F.scene()
	var errors: Array[String] = []
	if not fixture.error.is_empty(): errors.append(fixture.error)
	if errors.is_empty():
		SceneF.own(fixture.root, fixture.root)
		var packed := PackedScene.new()
		if packed.pack(fixture.root) != OK or ResourceSaver.save(packed, "res://ImportAuthor.tscn") != OK:
			errors.append("Cannot save canonical import fixture")
		if ResourceSaver.save(packed, "res://ImportGui.tscn") != OK:
			errors.append("Cannot save a fresh baseline for real graphical import")
		var other := PackedScene.new()
		var empty := Node3D.new()
		empty.name = "OtherEditedScene"
		if other.pack(empty) != OK or ResourceSaver.save(other, "res://OtherImportScene.tscn") != OK:
			errors.append("Cannot save independent edited-scene lifetime fixture")
		empty.free()
		var values := []
		for world in [fixture.world, fixture.other]:
			var filename: String = "import-preview-" + str(world.name) + ".xml"
			var file := FileAccess.open("res://evidence/" + filename, FileAccess.WRITE)
			file.store_string(world.author_document().worker_xml())
			values.append({"name":str(world.name), "xml":filename,
				"state":{"pose":world.author_document().native_initial_pose(), "controls":world.author_document().native_initial_controls()}})
		var manifest := FileAccess.open("res://evidence/import-preview-inputs.json", FileAccess.WRITE)
		manifest.store_string(JSON.stringify({"worlds":values}, "\t"))
		fixture.root.free()
	print("MJCF_IMPORT_PREPARE_RESULT ", JSON.stringify({"checks":3, "failed":errors.size(), "failures":errors}))
	quit(1 if not errors.is_empty() else 0)
