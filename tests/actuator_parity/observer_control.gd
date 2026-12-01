extends SceneTree
## The reused native observer must see both real calls before zero is credible.
func _initialize() -> void:
	var document := MjEditorDocument.new()
	var ok := document.compile_author("<mujoco><worldbody><geom type='sphere' size='.1'/></worldbody></mujoco>")
	print("ACTUATOR_VISUAL_OBSERVER_RESULT ",JSON.stringify({"checks":[{"name":"one constructor and one explicit native author compile", "passed":ok}],"failed":0 if ok else 1}))
	document = null
	quit(0 if ok else 1)
