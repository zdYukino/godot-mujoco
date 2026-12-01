extends SceneTree
## Run in the development converter's staged example project, passing the helper
## URI after --. The checked-in default also supports a root-project fixture.
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")

func _initialize() -> void:
	call_deferred("run")

func run() -> void:
	var arguments := OS.get_cmdline_user_args()
	var helper_path := str(arguments[0]) if not arguments.is_empty() else "res://scripts/dev/canonical_example_source.gd"
	var helper: Script = load(helper_path)
	var imported := Author.from_xml("<mujoco><worldbody><geom name='floor' type='plane' size='1 1 .1'/></worldbody></mujoco>")
	var model: Resource = imported.design
	var world: Resource = model.fork()
	Xml.section(model.tree, "option", true).attrs.integrator = "implicitfast"
	Xml.section(model.tree, "option", true).attrs.timestep = "0.01"
	var before: Dictionary = world.author_snapshot()
	var model_before: Dictionary = model.author_snapshot()
	var converted: Dictionary = helper.compose(world, [{"design":model, "path":"Runtime/Model", "label":"Model", "pose":Transform3D.IDENTITY}])
	var checks := [{"name":"conversion accepts a valid historical fork", "passed":str(converted.get("error", "")).is_empty()},
		{"name":"World input is unchanged", "passed":world.matches_author_snapshot(before)},
		{"name":"Model input is unchanged", "passed":model.matches_author_snapshot(model_before)}]
	if str(converted.get("error", "")).is_empty():
		checks.append({"name":"omitted World options retain their native defaults", "passed":Xml.section(converted.design.tree, "option").get("attrs", {}) == Xml.section(world.tree, "option").get("attrs", {})})
	var failed: int = checks.filter(func(row): return not row.passed).size()
	print("MJCF_EXAMPLE_OPTION_AUTHORITY_RESULT ", JSON.stringify({"checks":checks, "failed":failed}))
	quit(1 if failed else 0)
