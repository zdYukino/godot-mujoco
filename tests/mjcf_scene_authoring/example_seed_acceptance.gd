extends SceneTree
## Focused new-scene seed check. Full example/UI/render acceptance is manual.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Builder = preload("res://addons/godot_mujoco/model/scene_builder.gd")
var checks := 0

func _initialize() -> void:
	call_deferred("run")

func check(value: bool, message: String) -> void:
	checks += 1
	if not value: push_error(message); quit(1); assert(value, message)

func run() -> void:
	var parsed := Author.from_xml('<mujoco><compiler angle="radian"/><worldbody><body name="arm"><joint name="hinge" axis="0 1 0"/><geom name="shape" type="box" size=".1 .1 .3" mass="1"/></body></worldbody><actuator><position name="drive" joint="hinge" kp="20"/></actuator></mujoco>')
	var source: Resource = parsed.design
	var before: Dictionary = source.author_snapshot()
	var world := Builder.create(source)
	check(world.last_error.is_empty(), "Fresh canonical seed failed: " + world.last_error)
	check(world.canonical_authoring and world.world_design != source, "New World must own a separate canonical author document")
	check(source.matches_author_snapshot(before), "New-scene creation changed its input source")
	var groups: Array = world.author_group_views()
	check(groups.size() == 1, "A first source must create exactly one Model view")
	var group: Node = groups[0]
	check(group.design == world.world_design and group.author_document_host() == world, "Model must read through to its owning World")
	check(group._legacy_design == null and group.author_scene == world.author_scene, "A canonical Model must not keep an independent source or manager")
	check(world.world_design.groups.size() == 1 and group.runtime_group_descriptor().actuators.size() == 1, "The source actuator must belong to the single group")
	var error: String = await Builder.prepare_tree(world)
	check(error.is_empty(), "Canonical seed native qualification failed: " + error)
	check(world.world_design.cached_entities.filter(func(record): return record.kind == "geom").size() == 1, "Native seed geometry was duplicated")
	check(world.world_design.cached_entities.filter(func(record): return record.kind == "actuator").size() == 1, "Native seed actuator was duplicated")
	check(source.matches_author_snapshot(before), "Native seed preparation changed the input source")
	world.free()
	await process_frame
	print("EXAMPLE_SEED_PASS ", checks)
	quit(0)
