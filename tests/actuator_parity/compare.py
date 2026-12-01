"""Independent source/native/actual-resource comparisons for child B."""
import copy
import json
import math
from pathlib import Path

from fixture_data import source_intent


POSITION_ABS, POSITION_REL = 1e-5, 1e-6
VALUE_ABS, VALUE_REL = 1e-12, 1e-10
AXIS_RAD, COLOR_ABS = 1e-4, 1e-6
C = ((1, 0, 0), (0, 0, 1), (0, -1, 0))


class Checks:
    def __init__(self):
        self.items = []

    def check(self, condition, name, detail=None):
        item = {"name": name, "passed": bool(condition)}
        if detail is not None:
            item["detail"] = detail
        self.items.append(item)
        return bool(condition)

    def near(self, actual, expected, name, absolute=VALUE_ABS, relative=VALUE_REL):
        ok = (isinstance(actual, (int, float)) and isinstance(expected, (int, float))
              and math.isfinite(actual) and math.isfinite(expected)
              and abs(actual - expected) <= absolute + relative * max(abs(actual), abs(expected)))
        return self.check(ok, name, {"actual": actual, "expected": expected})

    def vector(self, actual, expected, name, absolute=VALUE_ABS, relative=VALUE_REL):
        self.check(len(actual) == len(expected), name + " dimensions")
        for i, (a, b) in enumerate(zip(actual, expected)):
            self.near(a, b, f"{name}[{i}]", absolute, relative)

    def report(self):
        return {"checks": self.items, "failed": sum(not item["passed"] for item in self.items)}


def all_finite(value):
    if isinstance(value, dict):
        return all(all_finite(item) for item in value.values())
    if isinstance(value, list):
        return all(all_finite(item) for item in value)
    return not isinstance(value, (int, float)) or math.isfinite(value)


def convert_position(value):
    return [value[0], value[2], -value[1]]


def matmul(left, right):
    return [[sum(left[i][k] * right[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def transpose(value):
    return list(map(list, zip(*value)))


def converted_basis(matrix):
    native = [matrix[i:i+3] for i in (0, 3, 6)]
    # JSON's Godot Basis uses columns. C is independently written from the
    # project's documented native Z-up -> Godot Y-up coordinate contract.
    return transpose(matmul(matmul(C, native), transpose(C)))


def angle(left, right):
    a = math.sqrt(sum(v*v for v in left))
    b = math.sqrt(sum(v*v for v in right))
    if a == 0 or b == 0:
        return math.inf
    cosine = sum(x*y for x, y in zip(left, right)) / (a*b)
    return math.acos(max(-1.0, min(1.0, cosine)))


def write_oracle_input(capture, path):
    state, packet = capture["snapshot"]["state"], capture["packet"]
    values = {key: state[key] for key in ("qpos", "qvel", "ctrl", "act")}
    values["time"] = [state["time"]]
    values["category_mask"] = [packet["options"].get("category_mask", 4)]
    if "integration" in state:
        values["integration"] = state["integration"]
    for key in ("actuator", "activation"):
        values[key] = [int(packet["options"][key])]
    values["groups"] = [int(value) for value in packet["options"]["groups"]]
    for key in ("meansize", "actuatorlength", "actuatorwidth"):
        values[key] = [packet["scales"][key]]
    for key, native in (("rgba_actuator", "actuator"), ("rgba_negative", "actuatornegative"),
                        ("rgba_positive", "actuatorpositive")):
        values[key] = packet["scales"][native]
    assert all_finite(values), "oracle input must be finite"
    lines = ["GMJ_ACTUATOR_ORACLE_INPUT 1"]
    for key, value in values.items():
        lines.append(f"{key} {len(value)} " + " ".join(format(v, ".17g") for v in value))
    path.write_text("\n".join(lines) + "\n")


def write_bindings(intent, path):
    lines = ["GMJ_ACTUATOR_BINDINGS 1"]
    for item in intent["actuators"]:
        fields = [item["source_id"], item["name"], item["target_joint"], item["family"]]
        lines.append(" ".join(json.dumps(value) for value in fields) + " " +
                     str({"hinge": 3, "slide": 2}[item["target_joint_type"]]))
    path.write_text("\n".join(lines) + "\n")


def check_parts(checks, record, parts, name):
    """Check actual transformed vertices against pinned classic renderer math.

    render_gl3.c lines 389-413 and render_context.c's unit cylinder/cone define
    these bounds. The feature's part transforms are observations, never expected
    output. Stronger relative geometry checks deliberately catch tiny clamps.
    """
    primitive = record["type"]
    if primitive not in (100, 101, 102):
        checks.check(False, name + " supported arrow primitive", primitive)
        return
    x, y, z = record["size"]
    double = primitive == 102
    width = 1 if primitive == 101 else 1.75
    expected = [([-x, -z/3 if double else 0, -y], [x, z/3, y]),
                ([-width*x, z/3, -width*y], [width*x, z/2, width*y])]
    if double:
        expected.append(([-width*x, -z/2, -width*y], [width*x, -z/3, width*y]))
    checks.check(len(parts) == len(expected), name + " actual shaft/head count")
    for index, (part, (minimum, maximum)) in enumerate(zip(parts, expected)):
        vertices = part["vertices"]
        checks.check(bool(vertices) and all_finite(vertices), f"{name} part {index} finite actual vertices")
        if not vertices:
            continue
        lo = [min(v[axis] for v in vertices) for axis in range(3)]
        hi = [max(v[axis] for v in vertices) for axis in range(3)]
        # Unit mesh float32 vertices can introduce proportional roundoff. There
        # is no positive absolute floor large enough to hide a tiny/zero clamp.
        for axis in range(3):
            checks.near(lo[axis], minimum[axis], f"{name} part {index} actual min {axis}", 1e-16, 2e-6)
            checks.near(hi[axis], maximum[axis], f"{name} part {index} actual max {axis}", 1e-16, 2e-6)
        if index == 0:
            checks.check(part.get("cap_top") is (not double) and part.get("cap_bottom") is (not double),
                         name + " native shaft end caps")
        else:
            checks.near(part.get("top_radius", math.nan), 0.0, f"{name} part {index} pointed cone")


def check_material(checks, record, material, name):
    checks.vector(material["color"], record["color"], name + " material CPU RGBA", COLOR_ABS, 0)
    checks.check(material["transparency"] == (1 if record["color"][3] < 1 else 0),
                 name + " material alpha blending enabled consistently")
    checks.check(material["shading_mode"] == 0 and material["cull_mode"] == 2
                 and material["no_depth_test"] is False, name + " native diagnostic material policy")


def check_record(checks, actual, expected, name):
    for key in ("type", "objtype", "objid", "category", "segid", "native_name", "supported_joint",
                "transmission_type", "target_joint", "target_joint_type", "control_address", "control_count",
                "output_address", "output_count", "scene_index", "label"):
        checks.check(actual[key] == expected[key], name + " exact " + key)
    checks.vector(actual["size"], expected["size"], name + " native size", POSITION_ABS, POSITION_REL)
    checks.vector(actual["color"], expected["color"], name + " native CPU RGBA", COLOR_ABS, 0)
    checks.vector(actual["transform"]["origin"], convert_position(expected["position_native"]), name + " converted world centre", POSITION_ABS, POSITION_REL)
    basis = converted_basis(expected["matrix_native"])
    for axis in range(3):
        error = angle(actual["transform"]["basis"][axis], basis[axis])
        checks.check(error <= AXIS_RAD, f"{name} converted axis {axis}", {"radians":error})
    if "native_position" in actual:
        checks.vector(actual["native_position"], expected["position_native"], name + " raw native centre", POSITION_ABS, POSITION_REL)
        checks.vector(actual["native_matrix"], expected["matrix_native"], name + " raw native matrix", 1e-6, 1e-6)


def compare_capture(capture, native, checks, prefix):
    packet = capture["packet"]
    intent = source_intent(capture["source"])
    checks.check(all_finite(capture) and all_finite(native), prefix + " all captured/native fields finite")
    checks.check(native["version"] == "3.16.0", prefix + " pinned independent SDK")
    checks.check(native["phase"] == "explicit_forward_from_captured_state", prefix + " explicit accepted preview evaluation phase")
    checks.check(native["warnings"] == [0] * len(native["warnings"]), prefix + " zero native warning baseline")
    for key, expected in intent["inventory"].items():
        checks.check(native["inventory"][key] == expected, prefix + " independent source inventory " + key)
    for key in ("nactuator", "nu", "nout"):
        checks.check(packet[key] == native["inventory"][key], prefix + " feature/native inventory " + key)
    physical = capture["physical"]["entities"]
    for kind, key in (("body", "nbody"), ("joint", "njnt"), ("geom", "ngeom")):
        checks.check(sum(item["kind"] == kind for item in physical) == native["inventory"][key],
                     prefix + " unchanged physical " + kind + " inventory")
    for expected, actual in zip(intent["actuators"], native["actuators"]):
        label = prefix + " source " + expected["name"]
        checks.check(actual["index"] == expected["index"] and actual["name"] == expected["name"], label + " exact native identity")
        checks.check(actual["target_joint"] == expected["target_joint"] and actual["transmission_type"] == 0, label + " exact direct joint binding")
        checks.check(actual["control_count"] == 1 and actual["output_count"] == 1 and
                     actual["control_address"] == expected["index"] and actual["output_address"] == expected["index"], label + " exact scalar addresses")
        for key in ("gear", "ctrl_range", "force_range"):
            checks.vector(actual[key], expected[key], label + " " + key)
        for key in ("group", "ctrl_limited", "force_limited"):
            checks.check(actual[key] == expected[key], label + " " + key)
        checks.near(actual["gain_parameters"][0], expected["gain0"], label + " source family gain")
        checks.near(actual["bias_parameters"][1], expected["bias1"], label + " source family position bias")
        checks.near(actual["bias_parameters"][2], expected["bias2"], label + " source family velocity bias")
        checks.check(actual["activation_count"] == int(expected["activation"]), label + " retained activation state")
    for key in ("qpos", "qvel", "ctrl", "act"):
        checks.vector(native["state"][key], capture["snapshot"]["state"][key], prefix + " captured state " + key)
        checks.vector(packet["state"][key], native["state"][key], prefix + " same marker state " + key)
    for name,values in capture["case"]["initial_pose"].items():
        joint = next(item for item in native["joints"] if item["name"] == name)
        address = joint["qpos_address"]
        checks.vector(native["state"]["qpos"][address:address+len(values)],values,prefix + " independent authored initial pose " + name)
    for name,value in capture["case"]["initial_controls"].items():
        actuator = next(item for item in native["actuators"] if item["name"] == name)
        checks.near(native["state"]["ctrl"][actuator["control_address"]],value,prefix + " independent authored initial control " + name)
    checks.vector(native["state"]["act"],capture["case"]["activation"],prefix + " independent retained activation input")
    checks.vector(native["state"]["qvel"],[0.0]*native["inventory"]["nv"],prefix + " reset initial velocity")
    checks.near(packet["state"]["time"], native["state"]["time"], prefix + " same marker time")
    for key in ("actuator", "activation"):
        checks.check(packet["options"][key] == native["options"][key], prefix + " same option " + key)
    checks.check([bool(v) for v in packet["options"]["groups"]] == [bool(v) for v in native["options"]["groups"]], prefix + " same group visibility")
    for key in ("meansize", "actuatorlength", "actuatorwidth"):
        checks.near(packet["scales"][key], native["scales"][key], prefix + " same visual scale " + key)
    expected_records = [record for record in native["records"] if record["supported_joint"]]
    actual_records = packet["records"]
    checks.check(len(actual_records) == len(expected_records), prefix + " exact supported marker count")
    source_by_name = {item["name"]: item for item in intent["actuators"]}
    for index, (actual, expected) in enumerate(zip(actual_records, expected_records)):
        name = prefix + " marker " + expected["native_name"]
        source = source_by_name[expected["native_name"]]
        check_record(checks, actual, expected, name)
        checks.check(expected["type"] == (101 if source["target_joint_type"] == "hinge" else 100)
                     and expected["category"] == 4, name + " native hinge/slide primitive and decor category")
        joint = next(j for j in native["joints"] if j["name"] == expected["target_joint"])
        checks.vector(expected["position_native"], joint["anchor"], name + " independent actual joint anchor", POSITION_ABS, POSITION_REL)
        marker_axis = [expected["matrix_native"][i] for i in (2, 5, 8)]
        if expected["size"][2] > 0:
            checks.check(angle(marker_axis, joint["axis"]) <= AXIS_RAD, name + " independent target axis ignores gear sign")
        else:
            checks.vector(expected["matrix_native"], [1,0,0,0,1,0,0,0,1], name + " native zero-length connector identity fallback")
        check_parts(checks, actual, capture["parts"][index], name)
        check_material(checks, actual, capture["materials"][index], name)
    return intent


def compare_all(folder: Path):
    checks = Checks()
    captures = {}
    for path in sorted(folder.glob("*/capture.json")):
        capture = json.loads(path.read_text())
        native = json.loads((path.parent / "native.json").read_text())
        captures[capture["case"]["name"]] = capture
        compare_capture(capture, native, checks, capture["case"]["name"])
    checks.check(len(captures) == 10, "every required native visual case completed")
    for scenario in json.loads((folder / "synthetic-parts.json").read_text()):
        label = "resource convention " + str(scenario["record"]["type"]) + " " + str(scenario["record"]["size"])
        check_parts(checks, scenario["record"], scenario["parts"], label)
        check_material(checks, scenario["record"], scenario["material"], label)
    for index, scenario in enumerate(json.loads((folder / "material-cache.json").read_text())):
        check_material(checks, {"color":scenario["requested"]}, scenario["observed"], f"adjacent/opaque cached material {index}")
    def records(case):
        return {record["native_name"]: record for record in captures[case]["packet"]["records"]}
    negative, zero, positive = records("negative"), records("zero"), records("positive")
    for name in zero:
        checks.vector(zero[name]["color"], [.2,.4,.6,.35], name + " native zero control neutral color", COLOR_ABS, 0)
        checks.check(negative[name]["color"][0] > negative[name]["color"][1] and
                     positive[name]["color"][1] > positive[name]["color"][0], name + " signed ctrl selects native negative/positive colors")
        checks.vector(negative[name]["size"], positive[name]["size"], name + " control is not force-arrow length")
    checks.check(records("activation_positive")["filtered_h"]["color"][1] > records("activation_positive")["filtered_h"]["color"][0], "positive retained activation overrides negative ctrl color")
    checks.check(records("activation_negative")["filtered_h"]["color"][0] > records("activation_negative")["filtered_h"]["color"][1], "negative retained activation overrides positive ctrl color")
    for key in ("hidden", "zero_records"):
        checks.check(captures[key]["packet"]["records"] == [], key + " produces zero marker resources")
    # Positive controls for the acceptance machinery: plausible wrong serializer
    # identity/size/color and a wrong resource transform must be detected.
    base = captures["positive"]
    native = json.loads((folder / "positive/native.json").read_text())
    for mutation in ("primitive", "binding", "size", "color", "mesh"):
        changed = copy.deepcopy(base)
        record = changed["packet"]["records"][0]
        if mutation == "primitive": record["type"] = 100
        if mutation == "binding": record["target_joint"] = "wrong_joint"
        if mutation == "size": record["size"][2] += .1
        if mutation == "color": record["color"][0] += .1
        if mutation == "mesh":
            for vertex in changed["parts"][0][0]["vertices"]: vertex[1] *= 2
        control = Checks()
        compare_capture(changed, native, control, "negative control " + mutation)
        checks.check(control.report()["failed"] > 0, "comparison rejects deliberately wrong " + mutation)
    return checks.report()


def runtime_intent(capture):
    actuators = []
    inventory = {key:0 for key in ("njnt", "ngeom", "nq", "nv", "nactuator", "nu", "nout", "na")}
    for model in capture["models"]:
        intent = source_intent(model["source"])
        for key in inventory:
            inventory[key] += intent["inventory"][key]
        for item in intent["actuators"]:
            item = copy.deepcopy(item)
            item["source_id"] = model["name"] + ":" + item["source_id"]
            item["name"] = model["prefix"] + item["name"]
            item["target_joint"] = model["prefix"] + item["target_joint"]
            item["index"] = len(actuators)
            actuators.append(item)
    return {"actuators":actuators, "inventory":inventory}


def write_runtime_input(capture, path):
    assert capture["boundary_state_unchanged"], "complete paused boundary must remain unchanged during presentation barrier"
    packet = capture["packet"]
    for flag,value in capture["expected_flags"].items():
        assert packet["settings"]["vis"][int(flag)] == value, "presented packet must contain the expected committed flag value"
    assert packet["settings"]["groups"]["actuator"][2] == capture["expected_group_two"]
    for name,values in capture["expected_visual"].items():
        assert next(field["values"] for field in packet["settings"]["visual"] if field["name"] == name) == values, "presented visual float32 fields match the explicit command boundary"
    inspect = packet["inspect"]
    joints = sorted(inspect["joints"], key=lambda item:item["id"])
    controls = sorted(inspect["controls"], key=lambda item:item["id"])
    assert [j["id"] for j in joints] == list(range(len(joints))), "scalar fixture joint indices must be contiguous"
    velocities = {}
    committed_controls = {}
    activations = []
    for model in capture["models"]:
        for name, state in model["state"]["joints"].items():
            assert len(state["qvel"]) == len(state["qpos"]) == 1
            velocities[model["prefix"] + name] = state["qvel"][0]
        for name,value in model["state"]["controls"].items():
            committed_controls[model["prefix"] + name] = value
        for source in source_intent(model["source"])["actuators"]:
            activations.extend(model["state"]["actuator_parameters"][source["name"]]["activation"])
    flags = [int(value) for value in packet["settings"]["vis"]]
    catalog = capture["catalog"]["vis"]
    actuator = next(item["id"] for item in catalog if item["name"] == "Actuator")
    activation = next(item["id"] for item in catalog if item["name"] == "Activation")
    source_order = runtime_intent(capture)["actuators"]
    for visible in controls:
        assert source_order[visible["id"]]["name"] == visible["name"], "visible row uses exact committed control address"
        assert committed_controls[visible["name"]] == visible["value"], "visible row agrees with full committed state"
    values = {"qpos":[j["value"] for j in joints], "qvel":[velocities[j["name"]] for j in joints],
              "ctrl":[committed_controls[a["name"]] for a in source_order], "act":activations, "time":[packet["time"]],
              "category_mask":[packet["actuator_marker_category_mask"]], "flags":flags,
              "actuator":[flags[actuator]], "activation":[flags[activation]],
              "groups":[int(value) for value in packet["settings"]["groups"]["actuator"]]}
    assert all_finite(values), "finite runtime oracle input"
    lines = ["GMJ_ACTUATOR_ORACLE_INPUT 1"]
    lines.extend(f"{key} {len(value)} " + " ".join(format(v,".17g") for v in value) for key,value in values.items())
    path.write_text("\n".join(lines) + "\n")


def compare_runtime(folder: Path, require_native: bool):
    checks = Checks()
    cases = []
    for path in sorted(folder.glob("*/capture.json")):
        capture = json.loads(path.read_text())
        native = json.loads((path.parent / "native.json").read_text())
        raw = json.loads((path.parent / "raw-native.json").read_text())
        label = capture["label"]
        cases.append(label)
        checks.check(all_finite(capture) and all_finite(native) and all_finite(raw), label + " finite actual-world/native/display fields")
        checks.check(native["warnings"] == [0] * len(native["warnings"]), label + " independent native has zero warnings")
        checks.check(raw["phase"] == "actual_frozen_scene_bytes", label + " native decoder uses actual frozen scene bytes")
        checks.check(capture["boundary_state_unchanged"],label + " complete committed paused state stays unchanged across presentation barrier")
        flags = {item["name"]:bool(capture["packet"]["settings"]["vis"][item["id"]]) for item in capture["catalog"]["vis"]}
        early = {"godot_default_off","godot_negative","godot_positive","godot_opaque"}
        checks.check(flags["Actuator"] == (label not in {"godot_default_off","native_explicit_off"}),label + " independent expected Actuator flag")
        checks.check(flags["Activation"] == (label not in early),label + " independent expected Activation flag")
        checks.check(flags["Joint"] == (label not in early | {"godot_activation"}),label + " independent expected Joint flag")
        checks.check(capture["packet"]["settings"]["groups"]["actuator"][2] == (label != "godot_group_hidden"),label + " independent expected group mask")
        control = -.8 if label in {"godot_default_off","godot_negative"} else .8
        checks.vector(native["state"]["ctrl"],[control]*native["inventory"]["nu"],label + " independent commanded controls")
        checks.vector(native["state"]["qpos"],[0.0]*native["inventory"]["nq"],label + " independent reset joint posture")
        if label != "godot_default_off":
            opaque = label == "godot_opaque"
            for key,values in (("actuator",[.2,.4,.6,1.0 if opaque else .35]),
                               ("actuatornegative",[.8,.1,.2,1.0 if opaque else .25]),
                               ("actuatorpositive",[.1,.8,.2,1.0 if opaque else .75])):
                checks.vector(native["scales"][key],values,label + " independently requested " + key + " palette",COLOR_ABS,0)
        if label.endswith("_tiny"):
            checks.near(native["scales"]["actuatorlength"],7e-8,label + " independently requested tiny length",1e-16,1e-6)
            checks.near(native["scales"]["actuatorwidth"],4e-9,label + " independently requested tiny width",1e-17,1e-6)
        if label.endswith("_zero_dimensions"):
            checks.near(native["scales"]["actuatorlength"],0.0,label + " independently requested zero length",0,0)
            checks.near(native["scales"]["actuatorwidth"],0.0,label + " independently requested zero width",0,0)
        expected = runtime_intent(capture)
        for key,value in expected["inventory"].items():
            checks.check(native["inventory"][key] == value, label + " independent composed source inventory " + key)
        for source, actual in zip(expected["actuators"],native["actuators"]):
            name = label + " " + source["name"]
            checks.check(actual["name"] == source["name"] and actual["target_joint"] == source["target_joint"], name + " exact committed namespaced source binding")
            checks.vector(actual["gear"],source["gear"],name + " independent source gear")
            checks.near(actual["gain_parameters"][0],source["gain0"],name + " source family gain")
            checks.near(actual["bias_parameters"][1],source["bias1"],name + " source family position bias")
            checks.near(actual["bias_parameters"][2],source["bias2"],name + " source family velocity bias")
        generation = capture["actual_generation"]
        checks.check(generation["revision"] == generation["presented_revision"] and generation["frame_id"] == generation["presented_frame_id"], label + " one actual presented frozen generation")
        checks.near(native["state"]["time"],0.0,label + " independent paused time")
        for field in ("qvel","act"):
            checks.vector(native["state"][field],[0.0]*len(native["state"][field]),label + " reset-only " + field)
        checks.check(len(native["records"]) == len(raw["records"]) == len(capture["packet"]["actuator_markers"]), label + " independently generated/raw/Godot exact marker count")
        for actual, observed, independent in zip(capture["packet"]["actuator_markers"],raw["records"],native["records"]):
            name = label + " " + independent["native_name"]
            check_record(checks,actual,observed,name + " frozen raw native -> Godot")
            for key in ("type","objtype","objid","category","segid","native_name","target_joint","scene_index"):
                checks.check(observed[key] == independent[key], name + " independent frozen native identity " + key)
            for key in ("position_native","size"):
                checks.vector(observed[key],independent[key],name + " independent frozen " + key,POSITION_ABS,POSITION_REL)
            checks.vector(observed["color"],independent["color"],name + " independent frozen CPU RGBA",COLOR_ABS,0)
            for axis in range(3):
                a = [observed["matrix_native"][3*r+axis] for r in range(3)]
                b = [independent["matrix_native"][3*r+axis] for r in range(3)]
                checks.check(angle(a,b) <= AXIS_RAD,name + " independent frozen axis " + str(axis))
        checks.check(capture["packet"]["decorations"] == [] or all(r["objtype"] != 19 for r in capture["packet"]["decorations"]), label + " no duplicate actuator in legacy diagnostics")
        checks.check(len(capture["parts"]) == (0 if capture["native_active"] else 2*len(raw["records"])),label + " one aggregate runtime presentation")
        for index,part in enumerate(capture["parts"]):
            marker = capture["packet"]["actuator_markers"][index//2]
            checks.vector(part["material_color"],marker["color"],label + " actual aggregate material RGBA " + str(index),COLOR_ABS,0)
            checks.check(part["transparency"] == (1 if marker["color"][3] < 1 else 0),label + " actual aggregate alpha mode " + str(index))
    required = {"godot_default_off","godot_negative","godot_positive","godot_activation","godot_other_diagnostics","godot_group_hidden","godot_opaque","godot_tiny","godot_zero_dimensions"}
    if require_native: required.update({"native_explicit_on","native_explicit_off","godot_restored","native_tiny","native_zero_dimensions"})
    checks.check(set(cases) == required,"every required committed runtime display case completed")
    return checks.report()


def compose_transform(left,right):
    lb,rb = transpose(left["basis"]),transpose(right["basis"])
    basis = transpose(matmul(lb,rb))
    origin = [left["origin"][i] + sum(lb[i][j]*right["origin"][j] for j in range(3)) for i in range(3)]
    return {"basis":basis,"origin":origin}


def compare_editor(folder: Path,require_canonical=True,required_models=None):
    checks = Checks()
    seen = set()
    colors = {}
    for path in sorted(folder.glob("*.json")):
        if path.name in {"state.json","expected.json","results.json","failure-state.json","timeout-state.json"}:
            continue
        state = json.loads(path.read_text())
        if "collections" not in state: continue
        models = {m["name"]:m for m in state["models"]}
        checks.check(len(models) == len(state["collections"]) == (6 if require_canonical else 3),path.name + " exact per-model aggregate count")
        selected = set(state["selected"])
        for collection in state["collections"]:
            model = models[collection["model"]]
            checks.check(collection["children"] == 0,path.name + " no record nodes " + model["name"])
            snapshot = collection["snapshot"]
            if snapshot.get("visible"):
                checks.check(collection["path"] in selected,path.name + " selected-only overlay " + model["name"])
                seen.add(model["name"])
            roster = {item["id"]:item for item in model["actuators"]}
            for record in snapshot.get("records",[]):
                name = path.name + " " + model["name"] + " " + record["native_name"]
                checks.check(record["source_id"] in roster,name + " current source ID mapping")
                source = roster.get(record["source_id"],{})
                checks.check(record["native_name"] == source.get("attrs",{}).get("name"),name + " current source/native name mapping")
                world = compose_transform(collection["transform"],record["local_transform"])
                expected = compose_transform(model["host_transform"],record["transform"])
                checks.vector(world["origin"],expected["origin"],name + " exactly once host placement",POSITION_ABS,POSITION_REL)
                for axis in range(3):
                    checks.check(angle(world["basis"][axis],expected["basis"][axis]) <= AXIS_RAD,name + " exactly once orientation " + str(axis))
                key = (model["name"],snapshot.get("generation"),record["source_id"])
                if key in colors: checks.vector(record["color"],colors[key],name + " independent selection preserves native RGBA",COLOR_ABS,0)
                colors[key] = record["color"]
    required = (set(required_models) if required_models is not None else
                {"VisualA","VisualB","CanonicalA","CanonicalB"} if require_canonical else {"VisualA","VisualB"})
    checks.check(required.issubset(seen),"actual requested transformed legacy/canonical duplicate overlays were observed")
    return checks.report()
