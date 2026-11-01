extends RefCounted
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")
const Xml = preload("res://addons/godot_mujoco/model/author_xml.gd")

# Both instances deliberately have identical actuator names. XML IDs belong to
# their saved source; runtime instance, native address and request IDs do not.
const XML := '<mujoco model="actuator_live"><compiler angle="radian"/><option timestep=".002" gravity="0 0 0"/><default><joint damping=".5" armature=".1"/></default><worldbody><body name="arm" pos="0 0 1"><joint name="hinge" type="hinge" axis="0 1 0" range="-1 1"/><geom name="arm_shape" type="capsule" size=".07 .3" mass="1"/></body><body name="slider" pos="1 0 1"><joint name="slide" type="slide" axis="1 0 0" range="-.5 .5"/><geom name="slide_shape" type="box" size=".1 .1 .1" mass="1"/></body></worldbody><actuator><motor name="motor_h" joint="hinge" ctrlrange="-1 1" forcerange="-2 2"/><position name="position_h" joint="hinge" kp="10" kv="2" ctrlrange="-.7 .7"/><velocity name="velocity_h" joint="hinge" kv="2" ctrlrange="-1 1"/><motor name="motor_s" joint="slide" ctrlrange="-1 1"/><position name="position_s" joint="slide" kp="10" kv="2" ctrlrange="-.4 .4"/><velocity name="velocity_s" joint="slide" kv="2" ctrlrange="-1 1"/><intvelocity name="retained" joint="hinge" kp="2" kv=".2" actrange="-1 1"/></actuator></mujoco>'
const WORLD_XML := '<mujoco model="live_world"><compiler angle="radian"/><option timestep=".002" gravity="0 0 0"/><worldbody/></mujoco>'
const INITIAL := {"motor_h":.1, "position_h":.2, "velocity_h":-.1, "motor_s":-.15, "position_s":.1, "velocity_s":.05}

static func design() -> Resource:
	var result: Resource = Author.from_xml(XML).design
	for actuator in result.actuators():
		var label: String = str(actuator.attrs.get("name", ""))
		if INITIAL.has(label): result.initial_controls[actuator.id] = INITIAL[label]
	return result

static func actuator(source: Resource, label: String) -> Dictionary:
	for item in source.actuators():
		if item.attrs.get("name", "") == label: return item
	return {}

static func by_name(binding: Dictionary, label: String) -> Dictionary:
	var entries: Variant = binding.get("actuators", {})
	if entries is Dictionary:
		for entry in entries.values():
			if entry.get("name", "") == label: return entry
	elif entries is Array:
		for entry in entries:
			if entry.get("name", "") == label: return entry
	return {}
