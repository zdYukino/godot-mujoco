"""Small visual cases and independent source intent (no addon imports)."""
from pathlib import Path
import json
import xml.etree.ElementTree as ET


MATRIX_XML = '''<mujoco model="actuator_visual_matrix">
  <compiler angle="radian" autolimits="true"/>
  <option gravity="0 0 0" timestep=".002"/>
  <statistic meansize=".23"/>
  <visual><scale actuatorlength=".7" actuatorwidth=".04"/>
    <rgba actuator=".2 .4 .6 .35" actuatornegative=".8 .1 .2 .25" actuatorpositive=".1 .8 .2 .75"/>
  </visual>
  <default><joint damping=".15" armature=".1"/>
    <default class="servo"><position kp="12" kv=".7" ctrllimited="true" ctrlrange="-2 2" forcelimited="true" forcerange="-9 9"/></default>
  </default>
  <worldbody><frame pos=".2 -.1 .3" euler=".2 .1 -.3">
    <body name="motor_h_body" pos="-.9 0 .7" euler=".1 .3 .2"><joint name="motor_h_joint" axis="1 2 3" range="-1 1"/><geom name="motor_h_geom" type="capsule" size=".04 .12"/></body>
    <body name="position_h_body" pos="-.3 0 .7" euler="-.2 .1 .4"><joint name="position_h_joint" axis="2 -1 1" range="-1 1"/><geom name="position_h_geom" type="box" size=".05 .04 .12"/></body>
    <body name="velocity_h_body" pos=".3 0 .7" euler=".2 -.4 .1"><joint name="velocity_h_joint" axis="-1 1 2" range="-1 1"/><geom name="velocity_h_geom" type="capsule" size=".04 .12"/></body>
    <body name="motor_s_body" pos="-.9 0 .1" euler=".3 .2 -.1"><joint name="motor_s_joint" type="slide" axis="1 -2 1" range="-.5 .5"/><geom name="motor_s_geom" type="box" size=".05 .04 .12"/></body>
    <body name="position_s_body" pos="-.3 0 .1" euler="-.1 .2 .3"><joint name="position_s_joint" type="slide" axis="1 1 2" range="-.5 .5"/><geom name="position_s_geom" type="capsule" size=".04 .12"/></body>
    <body name="velocity_s_body" pos=".3 0 .1" euler=".2 -.3 -.2"><joint name="velocity_s_joint" type="slide" axis="-1 3 1" range="-.5 .5"/><geom name="velocity_s_geom" type="box" size=".05 .04 .12"/></body>
    <body name="filtered_body" pos=".9 0 .7"><joint name="filtered_joint" axis="0 1 1" range="-1 1"/><geom name="filtered_geom" type="capsule" size=".04 .12"/></body>
  </frame></worldbody>
  <actuator>
    <motor name="motor_h" joint="motor_h_joint" gear="1" ctrllimited="true" ctrlrange="-2 2" forcelimited="true" forcerange="-7 7"/>
    <position name="position_h" class="servo" joint="position_h_joint" gear="-2 3 4 5 6 7"/>
    <velocity name="velocity_h" joint="velocity_h_joint" kv="3" gear=".5" ctrllimited="true" ctrlrange="-2 2"/>
    <motor name="motor_s" joint="motor_s_joint" gear="-3" ctrllimited="true" ctrlrange="-2 2"/>
    <position name="position_s" class="servo" joint="position_s_joint" gear="2"/>
    <velocity name="velocity_s" joint="velocity_s_joint" kv="2" gear="-1.5" ctrllimited="true" ctrlrange="-2 2"/>
    <position name="filtered_h" joint="filtered_joint" timeconst=".03" kp="4" kv=".2" gear="-3 4 5 6 7 8" group="2" ctrllimited="true" ctrlrange="-2 2"/>
    <motor name="overlap_h" joint="motor_h_joint" gear="-1" ctrllimited="true" ctrlrange="-2 2"/>
  </actuator>
</mujoco>'''

ZERO_XML = '''<mujoco model="zero_actuator_visual"><compiler angle="radian"/>
  <option gravity="0 0 0"/>
  <worldbody><body name="zero_body"><joint name="zero_joint"/>
    <geom name="zero_geom" size=".1"/></body></worldbody>
</mujoco>'''


def source_intent(xml):
    """Parse fixture source independently of the project's source/native adapters."""
    root = ET.fromstring(xml)
    defaults = {}
    for item in root.findall("default/default"):
        defaults[item.attrib["class"]] = {child.tag: child.attrib for child in item}
    joints = {j.attrib["name"]: j.attrib for j in root.findall(".//worldbody//joint")}
    actuators = []
    section = root.find("actuator")
    for index, item in enumerate(list(section) if section is not None else []):
        attrs = dict(defaults.get(item.get("class"), {}).get(item.tag, {}))
        attrs.update(item.attrib)
        family = item.tag
        target = attrs["joint"]
        gear = [float(v) for v in attrs.get("gear", "1").split()]
        gear += [0.0] * (6 - len(gear))
        kp = float(attrs.get("kp", 1.0))
        kv = float(attrs.get("kv", 0.0 if family == "position" else 1.0))
        actuators.append({"source_id": "fixture:" + item.attrib["name"],
                          "name": item.attrib["name"], "family": family,
                          "target_joint": target,
                          "target_joint_type": joints[target].get("type", "hinge"),
                          "gear": gear, "group": int(attrs.get("group", 0)),
                          "gain0": 1.0 if family == "motor" else kp if family == "position" else kv,
                          "bias1": -kp if family == "position" else 0.0,
                          "bias2": -kv if family in {"position", "velocity"} else 0.0,
                          "ctrl_limited": attrs.get("ctrllimited") == "true",
                          "ctrl_range": [float(v) for v in attrs.get("ctrlrange", "0 0").split()],
                          "force_limited": attrs.get("forcelimited") == "true",
                          "force_range": [float(v) for v in attrs.get("forcerange", "0 0").split()],
                          "activation": "timeconst" in attrs, "index": index})
    return {"inventory": {"nbody": 1 + len(root.findall(".//worldbody//body")),
                           "njnt": len(joints), "ngeom": len(root.findall(".//worldbody//geom")),
                           "nq": len(joints), "nv": len(joints), "nactuator": len(actuators),
                           "nu": len(actuators), "nout": len(actuators),
                           "na": sum(item["activation"] for item in actuators)},
            "actuators": actuators, "xml": xml}


def prepare(project: Path):
    folder = project / "fixtures"
    folder.mkdir()
    (folder / "matrix.xml").write_text(MATRIX_XML)
    (folder / "zero.xml").write_text(ZERO_XML)
    tiny = MATRIX_XML.replace('actuatorlength=".7" actuatorwidth=".04"',
                              'actuatorlength=".00000007" actuatorwidth=".000000004"')
    zero = MATRIX_XML.replace('actuatorlength=".7" actuatorwidth=".04"',
                              'actuatorlength="0" actuatorwidth="0"')
    (folder / "tiny.xml").write_text(tiny)
    (folder / "degenerate.xml").write_text(zero)
    intent = source_intent(MATRIX_XML)
    initial_pose = {item["target_joint"]: [.07 * (-1 if i % 2 else 1)]
                    for i, item in enumerate(intent["actuators"])}
    initial_pose["motor_h_joint"] = [.17]
    cases = []
    for label, control, activation in (("negative", -.8, .6), ("zero", 0.0, .6),
                                       ("positive", .8, -.6), ("activation_positive", -.8, .6),
                                       ("activation_negative", .8, -.6), ("hidden", .8, .6),
                                       ("group_hidden", .8, .6), ("tiny", .8, .6),
                                       ("degenerate", .8, .6)):
        groups = [True] * 6
        if label == "group_hidden": groups[2] = False
        cases.append({"name": label, "source": "fixtures/" + (label if label in {"tiny", "degenerate"} else "matrix") + ".xml",
                      "initial_pose": initial_pose,
                      "initial_controls": {item["name"]: control for item in intent["actuators"]},
                      "activation": [activation],
                      "options": {"actuator": label != "hidden", "activation": label.startswith("activation_"), "groups": groups}})
    cases.append({"name": "zero_records", "source": "fixtures/zero.xml", "initial_pose": {},
                  "initial_controls": {}, "activation": [],
                  "options": {"actuator": True, "activation": False, "groups": [True] * 6}})
    (project / "cases.json").write_text(json.dumps(cases, indent=2) + "\n")
    return cases


def dynamics_xml(second=False):
    """Stateless, contact-free six-family matrix; B's activation fixture stays intact."""
    bodies, drives = [], []
    for i, (family, joint_type, gear) in enumerate((
            ('motor', 'hinge', 1), ('position', 'hinge', -2),
            ('velocity', 'hinge', .5), ('motor', 'slide', -3),
            ('position', 'slide', 2), ('velocity', 'slide', -1.5))):
        name = family + '_' + joint_type
        bodies.append(f'<body name="{name}_body" pos="{i*.4} 0 .5">'
                      f'<joint name="{name}_joint" type="{joint_type}" axis="1 2 3" '
                      'range="-1 1" damping=".15" armature=".1"/>'
                      f'<geom name="{name}_geom" type="box" size=".05 .04 .12" '
                      'mass="1" contype="0" conaffinity="0"/></body>')
        gains = (f'kp="{8 if second else 12}" kv="{1.1 if second else .7}"' if family == 'position'
                 else f'kv="{5 if second else 3}"' if family == 'velocity' else '')
        drives.append(f'<{family} name="{name}" joint="{name}_joint" {gains} gear="{gear}" '
                      'ctrllimited="true" ctrlrange="-.5 .5" '
                      'forcelimited="true" forcerange="-.15 .15"/>')
    return ('<mujoco><compiler angle="radian" autolimits="true"/>'
            '<option gravity="0 0 0" timestep=".002"/>'
            '<worldbody><frame pos=".2 -.1 .3" euler=".2 .1 -.3">' + ''.join(bodies) +
            '</frame></worldbody><actuator>' + ''.join(drives) + '</actuator></mujoco>')


def prepare_dynamics(project, mode):
    for index in range(2):
        (project / f'dynamics{index}.xml').write_text(dynamics_xml(bool(index)))
    cases = [{'name': f'{label}_N{steps}', 'steps': steps, 'control': control}
             for label, control in (('initial', 0.0), ('positive', .12), ('negative', -.12),
                                    ('upper_limit', .5), ('lower_limit', -.5))
             for steps in (0, 1, 10, 100, 500)]
    if mode == 'smoke':
        cases = [{'name': 'plumbing_N1', 'steps': 1, 'control': .12}]
    (project / 'dynamics-cases.json').write_text(json.dumps(cases, indent=2) + '\n')
    return cases
