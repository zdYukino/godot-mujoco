extends RefCounted
const Author = preload("res://addons/godot_mujoco/model/author_resource.gd")

# Six supported combinations plus retained records. A's acceptance deliberately
# does not use the old fixed-base G1 as a substitute for this source contract.
const XML := '<mujoco model="actuator_authoring"><compiler angle="radian" autolimits="true"/><option gravity="0 0 0"/><default><joint damping=".15" armature=".1"/><default class="servo"><position kp="12" dampratio=".6" gear="-2 3 4 5 6 7" ctrllimited="auto" ctrlrange="-2 2" forcelimited="auto" forcerange="-9 9"/></default><default class="window"><position kp="3" inheritrange=".8"/></default></default><worldbody><body name="hinged" pos="0 0 1"><joint name="hinge" type="hinge" limited="true" range="-1 1"/><geom name="hinge_shape" type="capsule" size=".05 .3"/></body><body name="slider" pos="1 0 1"><joint name="slide" type="slide" limited="true" range="-.5 .5"/><geom name="slide_shape" type="box" size=".1 .1 .1"/></body><body name="ballbody" pos="2 0 1"><joint name="ball" type="ball"/><geom name="ball_shape" size=".1"/></body></worldbody><actuator><motor name="motor_h" joint="hinge"/><position name="position_h" joint="hinge"/><velocity name="velocity_h" joint="hinge"/><motor name="motor_s" joint="slide"/><position name="position_s" joint="slide"/><velocity name="velocity_s" joint="slide"/><position name="inherited" class="servo" joint="hinge"/><position name="filtered" joint="hinge" timeconst=".02" gear="-3 4 5 6 7 8" group="2" damping=".1" armature=".01"/><position name="windowed" class="window" joint="hinge"/><position name="explicit_ratio" joint="hinge" dampratio=".7"/><intvelocity name="legacy" joint="hinge" kp="4" kv=".2" actrange="-1 1"/><general name="retained_general" joint="hinge"/></actuator><sensor><actuatorpos name="drive_length" actuator="motor_h"/></sensor></mujoco>'
const GUI_XML := '<mujoco model="actuator_gui"><compiler angle="radian"/><option gravity="0 0 0"/><worldbody><body name="hinged" pos="0 0 1"><joint name="hinge" range="-1 1"/><geom name="hinge_shape" type="capsule" size=".05 .3"/></body><body name="slider" pos="1 0 1"><joint name="slide" type="slide" range="-.5 .5"/><geom name="slide_shape" type="box" size=".1 .1 .1"/></body></worldbody><actuator><motor name="motor_h" joint="hinge"/><position name="position_h" joint="hinge" kp="3" kv=".2" gear="-2 3 4 5 6 7" group="2"/><velocity name="velocity_s" joint="slide"/></actuator></mujoco>'
const ZERO_XML := '<mujoco><worldbody><body name="empty_body"><joint name="hinge"/><geom name="shape" size=".1"/></body></worldbody></mujoco>'

static func design(xml := XML) -> Resource:
	return Author.from_xml(xml).design

static func entity(source: Resource, label: String) -> Dictionary:
	for item in source.entities():
		if item.name == label: return item
	return {}

static func actuator(source: Resource, label: String) -> Dictionary:
	for item in source.actuators():
		if item.attrs.get("name", "") == label: return item
	return {}
