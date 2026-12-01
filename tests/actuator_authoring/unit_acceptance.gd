extends SceneTree
## Pure wording contract: no model compilation, editor construction or source edit.
const Fields = preload("res://addons/godot_mujoco/model/actuator_fields.gd")
var checks: Array[Dictionary] = []

func check(actual: String, expected: String, label: String) -> void:
	checks.append({"name":label, "passed":actual == expected, "actual":actual, "expected":expected})

func _initialize() -> void:
	for target in ["hinge", "slide", ""]:
		var coordinate := "gear × rad" if target == "hinge" else "gear × m" if target == "slide" else "执行器传动坐标"
		check(Fields.control_unit("position", target), coordinate, "position control uses transmission position: " + target)
		for kind in ["velocity", "intvelocity"]:
			check(Fields.control_unit(kind, target), coordinate + "/s", kind + " control uses transmission velocity: " + target)
	for target in ["hinge", "slide"]:
		check(Fields.control_unit("motor", target), "执行器力 / 力矩（经 gear 传动）", "motor control keeps its force/torque label: " + target)
		for kind in ["general", "muscle", "cylinder", "adhesion"]:
			check(Fields.control_unit(kind, target), "MJCF 定义的控制量（单位未指定）", "unsupported family does not fabricate position units: " + kind + ":" + target)
	var failed := checks.filter(func(item): return not item.passed).size()
	print("ACTUATOR_UNIT_RESULT " + JSON.stringify({"checks":checks, "failed":failed}))
	quit(0 if failed == 0 else 1)
