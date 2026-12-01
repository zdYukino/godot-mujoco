"""Independent MuJoCo assertions for deterministic C/D source and image inputs."""

import hashlib
import json
import copy
from pathlib import Path
import struct
import subprocess


def f32(value):
    if isinstance(value, list):
        return [f32(component) for component in value]
    return struct.unpack("f", struct.pack("f", value))[0]


def empty_state():
    return {"pose":{}, "controls":{}}


def texture_hash(texture):
    return hashlib.sha256(bytes(texture["pixels"])).hexdigest()


def compact_objects(objects):
    value = copy.deepcopy(objects)
    for texture in value.get("texture", {}).values():
        texture["rgb_sha256"] = texture_hash(texture)
        texture.pop("pixels")
    return value


def verify_inputs(oracle, inputs):
    """Qualify the fixtures against the pinned compiler before any addon test.

    A face hash checks the actual complete decoded RGB buffer, including labels,
    arrows and distinct corners. Counts alone would miss swapped or flipped faces.
    This certifies compiler inputs, not native renderer appearance.
    """
    inputs = Path(inputs)
    manifest = json.loads((inputs / "manifest.json").read_text())
    models = {}
    for label in manifest["valid_skies"]:
        value = oracle.load({"xml":str(inputs / ("sky_" + label + ".xml")),
                             "state":empty_state()}, "input-sky-" + label)
        models[label] = value
        textures = value["objects"]["texture"]
        oracle.check(set(textures) == {"sky"}, label + ": one real native sky texture")
        texture = textures["sky"]
        oracle.check(texture["type"] == 2 and texture["nchannel"] == 3,
                     label + ": compiled skybox has decoded three-channel data")
        oracle.check(texture["width"] == manifest["size"], label + ": native face width")
        if label in {"atlas", "cross", "faces"}:
            oracle.check(texture["height"] == 6 * manifest["size"], label + ": six native faces")
            oracle.check(texture_hash(texture) == manifest["cube_rgb_sha256"],
                         label + ": exact labeled/oriented native six-face RGB bytes")
            stride = 3 * manifest["size"] ** 2
            for face, offset in zip(manifest["face_order"], range(6)):
                pixels = bytes(texture["pixels"][offset * stride:(offset + 1) * stride])
                oracle.check(hashlib.sha256(pixels).hexdigest() == manifest["face_rgb_sha256"][face],
                             label + ": native cube face " + face + " is not swapped/flipped")
        elif label == "single":
            oracle.check(texture["height"] == manifest["size"], "single PNG stores one repeated face")
            oracle.check(texture_hash(texture) == manifest["single_rgb_sha256"],
                         "single PNG preserves the complete labeled RGB buffer")
        else:
            oracle.check(texture["height"] == 6 * manifest["size"], label + ": procedural native cube storage")
    errors = {}
    for label in manifest["invalid_skies"]:
        process = subprocess.run([str(oracle.probe), str(inputs / ("sky_" + label + ".xml"))],
                                 capture_output=True, text=True, timeout=30)
        (oracle.evidence / ("input-sky-" + label + ".rejected.log")).write_text(process.stdout + process.stderr)
        errors[label] = process.stderr.strip()
        oracle.check(process.returncode != 0 and "Native probe:" in process.stderr,
                     label + ": native source/image input rejection is explicit")
    oracle.check("3 channels" in errors["ktx"],
                 "pinned KTX sky capability failure is decoded-channel support, not an absent file")
    opaque = oracle.load({"xml":str(inputs / "ktx_2d.xml"), "state":empty_state()}, "input-ktx-2d")
    oracle.check(opaque["objects"]["texture"]["ktx2d"]["nchannel"] == 1,
                 "generic KTX opaque 2D storage is not misreported as skybox decoding")

    radians = oracle.load({"xml":str(inputs / "world.xml"), "state":empty_state()}, "input-lights-radian")
    degrees = oracle.load({"xml":str(inputs / "world_degree.xml"), "state":empty_state()}, "input-lights-degree")
    oracle.equal(compact_objects(radians["objects"]), compact_objects(degrees["objects"]),
                 "equivalent-degree/radian-scene")
    lights = radians["objects"]["light"]
    oracle.check(len(lights) == 8, "fixture has seven real World lights and one retained body light")
    oracle.equal(lights["same_a"], lights["same_b"], "two-distinct-identical-input-lights")
    oracle.check(lights["nested_spot"]["cutoff"] == 37
                 and degrees["objects"]["light"]["nested_spot"]["cutoff"] == 37,
                 "cutoff remains degrees under either compiler angle convention")
    oracle.equal(f32([1, .2, .03]), lights["nested_spot"]["attenuation"], "native-spot-attenuation")
    oracle.check(lights["nested_spot"]["exponent"] == 9, "native spotlight exponent is retained")
    oracle.equal(f32([.07, .08, .09]), lights["nested_spot"]["ambient"], "native-default-light-ambient")
    oracle.check(lights["nested_spot"]["castshadow"] == 0, "named inherited light default affects shadow")
    oracle.check(lights["legacy_sun"]["type"] == 1, "legacy directional flag has native directional semantics")
    oracle.check(lights["point_preserved"]["type"] == 2, "unsupported author palette point light stays a real native point")
    oracle.check(lights["tracking_preserved"]["mode"] == 3
                 and lights["tracking_preserved"]["target"] == "body:robot",
                 "unsupported editable tracking light keeps its typed native target")
    oracle.check(lights["body_light"]["body"] == "body:robot", "body light is attached to its authored body")
    oracle.check(radians["global"]["headlight_active"] == 0, "World headlight native active field is off")
    oracle.equal(f32([.3, .2, .1]), radians["global"]["headlight_diffuse"], "native-World-headlight-diffuse")
    return {"reference_cases":len(models), "negative_cases":len(errors), "errors":errors,
            "ktx_sky_capability":"unsupported by pinned MuJoCo 3.16 cube loader",
            "labeled_cube_rgb_sha256":manifest["cube_rgb_sha256"]}


def verify_scene_candidates(oracle, inputs, filename="scene-source-native.json"):
    manifest = json.loads((oracle.evidence / filename).read_text())
    images = json.loads((Path(inputs) / "manifest.json").read_text())
    models = {}
    for case in manifest["cases"]:
        label = case["label"]
        value = oracle.load(case, "candidate-" + label)
        models[label] = value
        for name, desired in case.get("query_lights", {}).items():
            oracle.check(name in value["objects"]["light"], label + ": native source Light exists: " + name)
            if name not in value["objects"]["light"]:
                continue
            expected = {key:component for key, component in desired.items() if key in {"xpos", "xdir"}}
            actual = {key:value["objects"]["light"][name][key] for key in expected}
            oracle.equal(expected, actual, label + ": independent frame/axis pose " + name)
        for name, desired in case.get("expected_lights", {}).items():
            oracle.check(name in value["objects"]["light"], label + ": changed native Light exists: " + name)
            if name not in value["objects"]["light"]:
                continue
            for field, component in desired.items():
                if field in {"ambient", "diffuse", "specular", "attenuation", "cutoff", "exponent"}:
                    component = f32(component)
                oracle.equal(component, value["objects"]["light"][name][field], label + "/" + name + "/" + field)
        for field, component in case.get("expected_global", {}).items():
            if field.startswith("headlight_") and isinstance(component, list):
                component = f32(component)
            oracle.equal(component, value["global"][field], label + "/" + field)
        for name, target in case.get("expected_tuple_targets", {}).items():
            entries = value["objects"]["tuple"].get(name, {}).get("elements", [])
            oracle.check(len(entries) == 1 and entries[0]["target"] == target,
                         label + ": actual typed native Light reference follows rename")
        for name, target in case.get("expected_material_textures", {}).items():
            material = value["objects"]["material"].get(name, {})
            oracle.check(target in material.values(), label + ": real native material texture follows Sky rename")
        if "expected_sky_mode" in case:
            texture = value["objects"]["texture"].get(case["sky_name"], {})
            oracle.check(texture.get("type") == 2, label + ": one authored native Sky slot exists")
            if texture:
                wanted = (images["single_rgb_sha256"] if case["expected_sky_mode"] == "single"
                          else images["cube_rgb_sha256"])
                oracle.check(texture_hash(texture) == wanted,
                             label + ": command/export preserves every labeled native RGB byte")
            if case.get("preserve_shared_assets"):
                oracle.check("body_texture" in value["objects"]["texture"]
                             and "body_material" in value["objects"]["material"],
                             label + ": unrelated file-sharing native material remains present")
        if "compare_to" in case:
            reference = models[case["compare_to"]]
            oracle.equal(compact_objects(reference["objects"]), compact_objects(value["objects"]),
                         label + ": existing scene export preserves all native source objects")
            oracle.equal(reference["global"], value["global"],
                         label + ": existing scene export preserves source globals")
    shared = models.get("sky-shared-before")
    if shared:
        for label, value in models.items():
            if "body_material" not in value["objects"]["material"]:
                continue
            oracle.equal(shared["objects"]["geom"], value["objects"]["geom"],
                         label + ": Sky edits preserve all material-using native geometry")
            oracle.equal(shared["objects"]["material"]["body_material"],
                         value["objects"]["material"]["body_material"],
                         label + ": shared native material relationship is retained")
    reference = models.get("group-frame-query")
    if reference:
        for label in ("edited-pose", "edited-fields"):
            if label not in models:
                continue
            for kind in ("body", "joint", "geom"):
                oracle.equal(reference["objects"][kind], models[label]["objects"][kind],
                             label + ": Light edits preserve all native " + kind + " semantics")
            oracle.equal(reference["objects"]["light"]["body_light"],
                         models[label]["objects"]["light"]["body_light"],
                         label + ": unrelated body light native semantics remain exact")
    return {"native_candidates":len(models), "timings":manifest.get("timings", {})}


def verify_import_candidates(oracle, filename):
    manifest = json.loads((oracle.evidence / filename).read_text())
    models = {}
    for case in manifest["cases"]:
        label = case["label"]
        value = oracle.load(case, "import-" + label)
        models[label] = value
        for kind, count in case.get("expected_counts", {}).items():
            oracle.check(len(value["objects"][kind]) == count,
                         label + ": independently loaded complete native " + kind + " count")
        for field, component in case.get("expected_global", {}).items():
            if field.startswith("headlight_") and isinstance(component, list):
                component = f32(component)
            oracle.equal(component, value["global"][field], label + "/" + field)
        if "expected_light_count" in case:
            oracle.check(len(value["objects"]["light"]) == case["expected_light_count"],
                         label + ": real additive native Light is present")
        if case.get("expected_counts", {}).get("light") == 2:
            lights = list(value["objects"]["light"].values())
            oracle.equal(lights[0], lights[1], label + ": two distinct same-appearance lights have equal native semantics")
        if "compare_to" in case:
            reference = models[case["compare_to"]]
            oracle.equal(compact_objects(reference["objects"]), compact_objects(value["objects"]),
                         label + ": actual compiled/package objects match the complete canonical candidate")
            oracle.equal(reference["global"], value["global"],
                         label + ": actual binary/package uses candidate globals rather than baseline overrides")
    return {"native_candidates":len(models)}
