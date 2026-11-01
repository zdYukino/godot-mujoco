"""Independent original-G1 intent, derived from pinned URDF and author identities.

No production actuator serializer, native observation or compiled PD classifier
supplies the expected gains, targets or force limits.
"""

import hashlib
import json
import math
from pathlib import Path
import xml.etree.ElementTree as ET


URDF = Path(__file__).resolve().parents[2] / "assets/robots/unitree_g1/g1_29dof_mode_18/g1_29dof_mode_18.urdf"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def walk(element):
    if not element.get("tag", "").startswith("#"):
        yield element
    for child in element.get("children", []):
        yield from walk(child)


def numbers(value):
    result = [float(item) for item in value.split()]
    require(all(math.isfinite(item) for item in result), "nonfinite G1 source value")
    return result


def pinned_joints(urdf=URDF):
    urdf = Path(urdf)
    manifest = json.loads(urdf.with_name("upstream-manifest.json").read_text())
    entries = [item for item in manifest["files"] if item["path"] == urdf.name]
    require(len(entries) == 1, "missing pinned G1 URDF manifest entry")
    require(hashlib.sha256(urdf.read_bytes()).hexdigest() == entries[0]["sha256"], "G1 URDF differs from pinned manifest")
    joints = {}
    for joint in ET.fromstring(urdf.read_bytes()).findall("joint"):
        if joint.get("type") != "revolute":
            continue
        name = joint.attrib["name"]
        limit = joint.find("limit")
        require(limit is not None and name not in joints, "missing/duplicate G1 joint limit: " + name)
        effort = float(limit.attrib["effort"])
        require(math.isfinite(effort) and effort > 0, "invalid G1 effort: " + name)
        joints[name] = {"effort": effort}
    require(len(joints) == 29, "expected 29 pinned G1 revolute joints")
    return joints


def build_intent(capture, urdf=URDF):
    """Return source-ID/native-name expectations for one canonical G1 group.

    capture: {source_xml: World.worker_xml(), author: World.author_snapshot(),
              groups: optional saved Model descriptors,
              initial_pose/initial_controls: optional native-name dictionaries}.
    Transform values in the author snapshot may be JSON-encoded independently.
    Native entity/force/marker observations are deliberately not read here.
    """
    joints = pinned_joints(urdf)
    author = capture["author"]
    elements = list(walk(author["tree"]))
    by_id = {element["id"]: element for element in elements}
    require(len(by_id) == len(elements), "duplicate G1 source identity")
    candidates = []
    for group in author["groups"].values():
        aliases = group.get("local_names", {})
        local_joints = {aliases.get(identity): identity for identity in group["entity_ids"]
                        if by_id[identity]["tag"] == "joint"}
        if joints.keys() <= local_joints.keys():
            candidates.append((group, local_joints))
    require(len(candidates) == 1, "expected one original G1 canonical group")
    group, local_joints = candidates[0]
    require(len(group["actuator_ids"]) == 29, "expected 29 G1 group actuator records")
    aliases = group["local_names"]
    local_actuators = {aliases.get(identity): identity for identity in group["actuator_ids"]}
    require(len(local_actuators) == 29, "duplicate G1 actuator alias")
    xml = ET.fromstring(capture["source_xml"])
    compiler = xml.find("compiler")
    radians = compiler is not None and compiler.get("angle") == "radian"
    xml_joints = {element.get("name"): element for element in xml.findall(".//worldbody//joint")}
    xml_actuators = {element.get("name"): element for element in xml.findall("./actuator/*")}
    result = []
    for local_name, source in joints.items():
        joint_id = local_joints[local_name]
        joint = by_id[joint_id]
        name = local_name + "_position"
        identity = local_actuators.get(name)
        expected_id = hashlib.sha256(("unitree-g1-29:" + name).encode()).hexdigest()[:32]
        require(identity == expected_id, "G1 actuator source identity changed: " + name)
        actuator = by_id[identity]
        attrs = actuator["attrs"]
        joint_name = joint["attrs"]["name"]
        native_name = attrs["name"]
        require(actuator["tag"] == "position" and attrs.get("joint") == joint_name, "wrong G1 source family/target: " + name)
        require(native_name in xml_actuators and xml_actuators[native_name].get("joint") == joint_name,
                "worker XML disagrees with G1 source target: " + name)
        require(xml_actuators[native_name].tag == "position", "worker XML lost G1 shortcut: " + name)
        native_joint = xml_joints[joint_name]
        require(native_joint.get("type", "hinge") == "hinge", "G1 target must remain hinge: " + name)
        bounds = numbers(native_joint.attrib["range"])
        if not radians:
            bounds = [math.radians(value) for value in bounds]
        require(len(bounds) == 2 and bounds[0] < bounds[1], "invalid G1 native joint bounds: " + name)
        pose = author["initial_pose"][joint_id]
        require(len(pose) == 1 and math.isfinite(pose[0]) and bounds[0] <= pose[0] <= bounds[1], "invalid saved G1 posture: " + name)
        initial = float(pose[0])
        require(author["initial_controls"].get(identity) == initial, "initial target differs from saved posture: " + name)
        for field, expected in [("kp", 10), ("kv", 5)]:
            require(float(attrs[field]) == expected, "wrong G1 source gain: " + name)
        gear = numbers(attrs["gear"])
        require(0 < len(gear) <= 6 and gear + [0] * (6 - len(gear)) == [1, 0, 0, 0, 0, 0], "wrong G1 source gear: " + name)
        require(attrs.get("ctrllimited") == "true" and attrs.get("forcelimited") == "true", "G1 source limit disabled: " + name)
        require(numbers(attrs["ctrlrange"]) == bounds, "G1 control range differs from native-radian joint bounds: " + name)
        force_range = [-source["effort"], source["effort"]]
        require(numbers(attrs["forcerange"]) == force_range, "G1 force cap differs from pinned effort: " + name)
        require(numbers(joint["attrs"]["actuatorfrcrange"]) == force_range, "original G1 joint force cap changed: " + name)
        result.append({"source_id": identity, "name": native_name, "family": "position",
                       "target_joint": joint_name, "target_joint_type": "hinge", "gear": [1, 0, 0, 0, 0, 0],
                       "gain0": 10, "bias1": -10, "bias2": -5, "ctrl_limited": True, "ctrl_range": bounds,
                       "force_limited": True, "force_range": force_range, "initial_control": initial})
    return result


def compare_native(capture, intent):
    """Check the short actual-source native compile; this is not a trajectory gate."""
    entities = capture["native"]["entities"]
    actuators = {entity["name"]: entity["properties"] for entity in entities if entity["kind"] == "actuator"}
    require(len(actuators) == len(intent) == 29, "expected 29 actual-source native actuators")
    for expected in intent:
        props = actuators[expected["name"]]
        for key in ["target_joint", "target_joint_type", "gear", "ctrl_limited", "ctrl_range", "force_limited", "force_range"]:
            require(props[key] == expected[key], "native G1 " + key + " disagrees: " + expected["name"])
        require(props["control_count"] == props["output_count"] == 1, "non-scalar G1 input/output")
        require(props["transmission_type"] == 0 and props["dynamics_type"] == 0 and props["gain_type"] == 0 and props["bias_type"] == 1,
                "wrong native G1 drive enums: " + expected["name"])
        require(props["gain_parameters"][0] == expected["gain0"] and props["bias_parameters"][1:3] == [expected["bias1"], expected["bias2"]],
                "wrong native G1 gain/bias: " + expected["name"])
        require(props["control"] == expected["initial_control"], "wrong native G1 initial control: " + expected["name"])
