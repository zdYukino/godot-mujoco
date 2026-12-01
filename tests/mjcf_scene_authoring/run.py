#!/usr/bin/env python3
"""Run canonical MJCF merge tests in a fresh project and an independent MuJoCo process.

Merge, authoring and focused native-runtime suites are implemented. Native image,
GUI, GL-OFF and full regression acceptance remain separate user-owned checks.
"""

import argparse
import copy
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import signal
import struct
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
import zlib
sys.dont_write_bytecode = True


SOURCE = Path(__file__).resolve().parents[2]
TESTS = Path(__file__).resolve().parent
SUITES = ("merge", "authoring", "import", "scene", "native", "migration", "all")
BAD_LOG = ("SCRIPT ERROR:", "ERROR:", "leaked", "still in use at exit", "signal 11")
sys.path.insert(0, str(TESTS))
from g1_staging import stage_g1


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def png_bytes():
    """A deterministic square PNG shared by two separately named source assets."""
    def chunk(kind, data):
        return struct.pack("!I", len(data)) + kind + data + struct.pack("!I", zlib.crc32(kind + data))
    pixels = bytes((255, 32, 16, 16, 255, 32, 32, 16, 255, 255, 255, 255))
    raw = b"\x00" + pixels[:6] + b"\x00" + pixels[6:]
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!2I5B", 2, 2, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def command(argv, log, env=None, timeout=180):
    with log.open("w") as stream:
        result = subprocess.Popen([str(arg) for arg in argv], env=env, stdout=stream,
                                  stderr=subprocess.STDOUT, start_new_session=True)
        try:
            deadline = time.monotonic() + timeout
            while result.poll() is None:
                if time.monotonic() >= deadline:
                    raise subprocess.TimeoutExpired(argv, timeout)
                if any(token in log.read_text(errors="replace") for token in BAD_LOG):
                    raise RuntimeError("Strict process diagnostics; see " + str(log) + "\n" + log.read_text()[-10000:])
                time.sleep(.1)
        finally:
            retire(result)
    if result.returncode:
        raise RuntimeError(f"Command failed ({result.returncode}): {argv}\n{log.read_text()[-12000:]}")
    return log.read_text()


def extract_report(content, marker, log):
    if any(token in content for token in BAD_LOG):
        raise RuntimeError("Strict Godot diagnostics in " + str(log) + ":\n" + content[-12000:])
    reports = [json.loads(line[len(marker):]) for line in content.splitlines() if line.startswith(marker)]
    if len(reports) != 1 or reports[0]["failed"]:
        raise RuntimeError("Missing or failed acceptance report in " + str(log) + ":\n" + content[-12000:])
    return reports[0]


def retire(process):
    if process.poll() is not None:
        return
    os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=10)


def editor_layout(project, out, label):
    layout = project / ".godot/editor"
    if layout.exists():
        layout.rename(out / (label + "-prior-editor-layout"))


def graphical_authoring(godot, project, out, env, display, stage):
    editor_layout(project, out, stage)
    folder = out / stage
    folder.mkdir()
    log = out / (stage + ".log")
    argv = [godot, "--path", str(project), "--editor", "--resolution", "1280x900", "--position", "0,0",
            "--", "--mj-tool-test=res://authoring_gui_probe.gd", "--probe-dir=" + str(folder)]
    if stage.startswith("g1_"):
        argv.append("--authoring-scene=res://CanonicalG1.tscn")
    gui_env = env | {"DISPLAY":display}
    gui_env.setdefault("XAUTHORITY", "/run/user/1000/gdm/Xauthority")
    started = time.time()
    with log.open("w") as stream:
        process = subprocess.Popen(argv, env=gui_env, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        (folder / "pid").write_text(str(process.pid) + "\n")
        try:
            driver = subprocess.run([sys.executable, str(TESTS / "authoring_gui_actions.py"), "--pid", str(process.pid),
                                     "--out", str(folder), "--display", display, "--stage", stage],
                                    env=gui_env, text=True, capture_output=True, timeout=240)
            (folder / "driver.log").write_text(driver.stdout + driver.stderr)
            if driver.returncode:
                raise RuntimeError("Graphical input failed; see " + str(folder / "driver.log") + "\n" + driver.stdout + driver.stderr)
            request = folder / "request.tmp"
            request.write_text(json.dumps({"quit":True}))
            request.replace(folder / "request.json")
            process.wait(timeout=30)
        finally:
            if process.poll() is None:
                request = folder / "request.tmp"
                request.write_text(json.dumps({"quit":True}))
                request.replace(folder / "request.json")
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    pass
            retire(process)
    if process.returncode or any(token in log.read_text() for token in BAD_LOG):
        raise RuntimeError("Graphical editor diagnostics: " + str(log) + "\n" + log.read_text()[-12000:])
    value = json.loads((folder / "results.json").read_text())
    if value["failed"]:
        raise RuntimeError("Graphical authoring checks failed: " + str(folder))
    return {"command":argv, "pid":process.pid, "started_unix":started, "seconds":time.time()-started, "report":value}


def authoring_suite(godot, project, out, env, display, probe, headless_only=False):
    results = {}
    for script in ("authoring_fixtures", "authoring_acceptance", "authoring_editor_acceptance", "authoring_name_widget", "authoring_gui_probe"):
        log = out / ("parse_" + script + ".log")
        content = command([godot, "--headless", "--path", project, "--check-only", "--script", "res://" + script + ".gd"], log, env)
        if any(token in content for token in BAD_LOG):
            raise RuntimeError("Authoring parse diagnostics: " + str(log) + "\n" + content[-10000:])
    for label, flags, marker in [
        ("authoring_source", ["--script", "res://authoring_acceptance.gd"], "MJCF_AUTHORING_SOURCE_RESULT "),
        ("authoring_name_widget", ["--editor", "--max-fps", "60", "--", "--mj-tool-test=res://authoring_name_widget.gd"],
         "MJCF_AUTHORING_NAME_WIDGET_RESULT "),
        ("authoring_editor", ["--editor", "--max-fps", "60", "--", "--mj-tool-test=res://authoring_editor_acceptance.gd"],
         "MJCF_AUTHORING_EDITOR_RESULT ")
    ]:
        editor_layout(project, out, label)
        argv = [godot, "--headless", "--path", project, *flags]
        log = out / (label + ".log")
        started = time.time()
        content = command(argv, log, env, timeout=240)
        results[label] = {"command":[str(item) for item in argv], "started_unix":started,
                          "seconds":time.time()-started, "report":extract_report(content, marker, log)}
        if label == "authoring_source":
            evidence = project / "evidence"
            preview = json.loads((evidence / "authoring-preview-inputs.json").read_text())
            oracle = NativeAcceptance(probe, evidence)
            expected = {entry["name"]:oracle.load(entry, "preview-" + entry["name"]) for entry in preview["worlds"]}
            oracle.load({"xml":"scoped-reference-duplicate.xml", "state":{"pose":{}, "controls":{}}}, "scoped-reference-duplicate")
            (evidence / "authoring-preview-native.json").write_text(json.dumps(expected, indent=2) + "\n")
        (out / "authoring-results.json").write_text(json.dumps(results, indent=2) + "\n")
        print(label, "PASS", flush=True)
    evidence = project / "evidence"
    manifest = json.loads((evidence / "authoring-exports.json").read_text())
    if len(manifest["exports"]) != 4:
        raise RuntimeError("Expected existing export from World/group/descendant/minimal World")
    native = NativeAcceptance(probe, evidence)
    for entry in manifest["exports"]:
        label = "export-" + entry["label"]
        canonical = native.load({"xml":entry["canonical_xml"], "state":entry["state"]}, label + "-canonical")
        exported = native.load({"xml":entry["xml"], "state":entry["state"]}, label + "-package")
        native.equal(canonical["objects"], exported["objects"], label + "/maintained-source-equivalence")
        native.equal(canonical["global"], exported["global"], label + "/maintained-global-equivalence")
        if entry["state"]["pose"]:
            keys = ET.parse(entry["xml"]).getroot().findall("./keyframe/key")
            expected_qpos = [number for joint in canonical["objects"]["joint"].values() for number in joint["qpos"]]
            expected_ctrl = [number for actuator in canonical["objects"]["actuator"].values() for number in actuator["control"]]
            native.check(bool(keys), label + ": existing export contains canonical initial keyframe")
            if keys:
                native.equal(expected_qpos, [float(value) for value in keys[-1].get("qpos", "").split()], label + "/canonical-initial-qpos")
                native.equal(expected_ctrl, [float(value) for value in keys[-1].get("ctrl", "").split()], label + "/canonical-initial-controls")
    native_report = {"checks":native.checks, "failed":len(native.failures), "failures":native.failures}
    (out / "authoring-export-results.json").write_text(json.dumps(native_report, indent=2) + "\n")
    if native.failures:
        raise RuntimeError("Standalone canonical exports failed:\n" + "\n".join(native.failures[:30]))
    results["native_exports"] = native_report
    g1_identity = stage_g1(SOURCE, project, out)
    identity_path = out / "identity.json"
    identity = json.loads(identity_path.read_text())
    identity["g1_source"] = g1_identity
    identity_path.write_text(json.dumps(identity, indent=2) + "\n")
    for label, flags, marker in [
        ("g1_prepare", ["--script", "res://g1_authoring_prepare.gd"], "MJCF_G1_PREPARE_RESULT "),
        ("g1_editor", ["--editor", "--max-fps", "60", "--", "--mj-tool-test=res://g1_authoring_editor.gd"], "MJCF_G1_EDITOR_RESULT ")
    ]:
        editor_layout(project, out, label)
        argv = [godot, "--headless", "--path", project, *flags]
        log = out / (label + ".log")
        started = time.time()
        content = command(argv, log, env, timeout=240)
        results[label] = {"command":[str(item) for item in argv], "seconds":time.time()-started,
                          "report":extract_report(content, marker, log)}
        (out / "authoring-results.json").write_text(json.dumps(results, indent=2) + "\n")
        print(label, "PASS", flush=True)
    if headless_only:
        results["graphical"] = {"status":"not run", "reason":"explicit --authoring-headless-only development selection"}
        (out / "authoring-results.json").write_text(json.dumps(results, indent=2) + "\n")
        print("AUTHORING PARTIAL: source/editor/export passed; graphical edit/save/reopen not run", out, flush=True)
        return
    for stage in ("gui", "gui_reopen", "g1_gui", "g1_gui_reopen"):
        results[stage] = graphical_authoring(godot, project, out, env, display, stage)
        (out / "authoring-results.json").write_text(json.dumps(results, indent=2) + "\n")
        print(stage, "PASS", flush=True)
    print("AUTHORING PASS", out, flush=True)


def quaternion_product(a, b):
    w, x, y, z = a
    v, i, j, k = b
    return [w*v-x*i-y*j-z*k, w*i+x*v+y*k-z*j,
            w*j-x*k+y*v+z*i, w*k+x*j-y*i+z*v]


def rotate(q, value):
    conjugate = [q[0], -q[1], -q[2], -q[3]]
    return quaternion_product(quaternion_product(q, [0, *value]), conjugate)[1:]


class NativeAcceptance:
    def __init__(self, probe, evidence):
        self.probe = probe
        self.evidence = evidence
        self.checks = 0
        self.failures = []

    def check(self, condition, label):
        self.checks += 1
        if not condition:
            self.failures.append(label)

    def load(self, entry, label):
        rows = []
        for name, value in entry["state"]["pose"].items():
            rows.append("joint\t" + name + "\t" + " ".join(str(number) for number in value))
        for name, value in entry["state"]["controls"].items():
            values = value if isinstance(value, list) else [value]
            rows.append("actuator\t" + name + "\t" + " ".join(str(number) for number in values))
        state = self.evidence / f"{label}-state.tsv"
        state.write_text("\n".join(rows) + ("\n" if rows else ""))
        log = self.evidence / f"{label}-native.json"
        content = command([self.probe, self.evidence / entry["xml"], state], log)
        value = json.loads(content)
        self.check(value["version"] == "3.16.0", label + ": independent loader uses MuJoCo 3.16.0")
        return value

    def equal(self, expected, actual, label, pose=False):
        if isinstance(expected, dict):
            self.check(isinstance(actual, dict) and set(expected) == set(actual), label + ": same fields")
            if isinstance(actual, dict):
                for key in expected.keys() & actual.keys():
                    self.equal(expected[key], actual[key], label + "/" + key,
                               pose=pose or key in {"xpos", "xquat", "xdir", "xaxis", "iquat", "qpos0", "qpos_spring", "qpos"})
        elif isinstance(expected, list):
            if label.endswith(("/xquat", "/iquat")) and len(expected) == 4 and len(actual) == 4:
                distance = min(max(abs(a-b) for a, b in zip(expected, actual)),
                               max(abs(a+b) for a, b in zip(expected, actual)))
                self.check(distance <= 2e-6, f"{label}: quaternion distance {distance:.6g}")
            else:
                self.check(isinstance(actual, list) and len(expected) == len(actual), label + ": same vector width")
                if isinstance(actual, list):
                    for i, (a, b) in enumerate(zip(expected, actual)):
                        self.equal(a, b, f"{label}[{i}]", pose=pose)
        elif isinstance(expected, (int, float)):
            tolerance = 2e-6 if pose else 2e-9
            self.check(isinstance(actual, (int, float)) and math.isclose(expected, actual,
                       rel_tol=tolerance, abs_tol=tolerance), f"{label}: expected {expected}, got {actual}")
        else:
            self.check(expected == actual, f"{label}: expected {expected!r}, got {actual!r}")

    def reference_map(self, value, names):
        if isinstance(value, dict):
            return {key: self.reference_map(item, names) for key, item in value.items()}
        if isinstance(value, list):
            return [self.reference_map(item, names) for item in value]
        if isinstance(value, str) and ":" in value:
            kind, name = value.split(":", 1)
            if value in names:
                return kind + ":" + names[value]
        return value

    def placed_source(self, entry, unplaced, placement, label):
        """Native reference retaining the source compiler/defaults and object names.

        Tracking cameras use a global-up rule: their final orientation cannot be
        predicted by multiplying the unplaced camera quaternion by placement.
        Let native MuJoCo evaluate the independently framed original source.
        """
        reference = ET.parse(self.evidence / entry["xml"])
        worlds = reference.getroot().findall("worldbody")
        for world in worlds:
            frame = ET.Element("frame", {key:" ".join(map(str, value))
                                        for key, value in placement.items()})
            for child in list(world):
                world.remove(child)
                frame.append(child)
            world.append(frame)
        filename = label + "-placed-reference.xml"
        reference.write(self.evidence / filename)
        initial = copy.deepcopy(entry["state"])
        for name, values in initial["pose"].items():
            if unplaced["objects"]["joint"][name]["type"] != 0:  # mjJNT_FREE
                continue
            initial["pose"][name] = ([a+b for a, b in zip(placement["pos"], rotate(placement["quat"], values[:3]))]
                                      + quaternion_product(placement["quat"], values[3:]))
        return self.load({"xml":filename, "state":initial}, label + "-placed-reference")

    def case(self, case):
        label = case["label"]
        models = {side: self.load(case[side], f"{label}-{side}")
                  for side in ("base", "incoming", "merged")}
        actual = models["merged"]["objects"]
        if case.get("compare_entities", True):
            models["incoming"] = self.placed_source(case["incoming"], models["incoming"], case["placement"], label)
            expected_names = {kind: set() for kind in actual}
            for side in ("base", "incoming"):
                names = case["names"] if side == "incoming" else {}
                for kind, objects in models[side]["objects"].items():
                    for name, original in objects.items():
                        if kind == "body" and name == "world":
                            expected_names[kind].add("world")
                            continue
                        mapped = names.get(f"{kind}:{name}", name)
                        self.check(mapped not in expected_names[kind], f"{label}: {kind}:{mapped} has exactly one source owner")
                        expected_names[kind].add(mapped)
                        self.check(mapped in actual[kind], f"{label}: independently compiled {side} {kind}:{mapped} exists")
                        if mapped in actual[kind]:
                            expected = self.reference_map(original, names)
                            self.equal(expected, actual[kind][mapped], f"{label}/{side}/{kind}:{name}")
            for kind, names in expected_names.items():
                self.check(names == set(actual[kind]), f"{label}: complete {kind} inventory matches both sources exactly once")
            self.equal(models["base"]["global"]["gravity"], models["merged"]["global"]["gravity"], label + "/gravity")
            self.equal(models["base"]["global"]["timestep"], models["merged"]["global"]["timestep"], label + "/timestep")
            for field in ("rgba_actuator", "rgba_joint", "rgba_camera", "rgba_light", "scale_camera", "scale_light"):
                self.equal(models["base"]["global"][field], models["merged"]["global"][field], label + "/" + field)
        else:
            for kind, count in case["counts"].items():
                self.check(len(actual[kind]) == count, f"{label}: native {kind} count is {count}")
            for key, expected in case["global"].items():
                if key in {"headlight_diffuse", "headlight_ambient", "headlight_specular"}:
                    # mjVisual stores these fields as float, unlike mjOption.
                    expected = [struct.unpack("f", struct.pack("f", value))[0] for value in expected]
                self.equal(expected, models["merged"]["global"][key], label + "/global/" + key)
            lights = list(actual["light"].values())
            if len(lights) == 2:
                self.equal(lights[0], lights[1], label + "/two-identical-logical-lights")

    def reject(self, entry):
        result = subprocess.run([str(self.probe), str(self.evidence / entry["xml"])],
                                capture_output=True, text=True, timeout=60)
        (self.evidence / (entry["xml"] + ".rejection.log")).write_text(result.stdout + result.stderr)
        self.check(result.returncode != 0 and "Native probe:" in result.stderr,
                   "native compiler rejects candidate with " + entry["reason"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--godot", default=os.environ.get("GODOT_BIN", "godot"))
    parser.add_argument("--suite", choices=SUITES, default="merge")
    parser.add_argument("--display", default=os.environ.get("DISPLAY", ":1"),
                        help="owned X11 display for the authoring suite's graphical stages")
    parser.add_argument("--authoring-headless-only", action="store_true",
                        help="development-only partial authoring run; reports graphical edit/save/reopen as not run")
    parser.add_argument("--mujoco-root", type=Path, default=Path(os.environ.get(
        "GMJ_MUJOCO_ROOT", SOURCE / "build-linux/_deps/mujoco-src")))
    parser.add_argument("--native-seed", type=Path,
                        help="optional frozen godot_mujoco bin/ and native_view/bin/ input")
    args = parser.parse_args()
    if args.suite not in {"merge", "authoring", "native"}:
        parser.error(f"suite {args.suite!r} is not implemented yet; run --suite merge, authoring or native")
    out = args.out.resolve()
    if out.exists() and any(out.iterdir()):
        parser.error("--out must be a fresh empty output directory")
    out.mkdir(parents=True, exist_ok=True)
    project = out / "project"
    shutil.copytree(SOURCE / "addons", project / "addons", ignore=shutil.ignore_patterns("*.uid"))
    native_seed_hashes = {}
    if args.native_seed:
        for relative in ("bin", "native_view/bin"):
            destination = project / "addons/godot_mujoco" / relative
            if destination.exists():
                shutil.rmtree(destination)
            shutil.copytree(args.native_seed.resolve() / relative, destination, symlinks=True)
        native_seed_hashes = {str(path.relative_to(args.native_seed.resolve())):digest(path)
                              for path in args.native_seed.resolve().rglob("*") if path.is_file()}
    filenames = ["project.godot", "merge_acceptance.gd"]
    if args.suite == "authoring":
        filenames.extend(path.name for path in TESTS.glob("authoring*.gd"))
        filenames.extend(path.name for path in TESTS.glob("g1_*.gd"))
    if args.suite == "native":
        filenames.append("native_acceptance.gd")
    for filename in filenames:
        shutil.copyfile(TESTS / filename, project / filename)
    if args.suite == "authoring":
        shutil.copyfile(SOURCE / "tests/node_authoring/gui_probe.gd", project / "author_gui_probe.gd")
        with (project / "project.godot").open("a") as config:
            config.write('\n[editor_plugins]\nenabled=PackedStringArray("res://addons/mujoco_editor/plugin.cfg")\n')
    if args.suite == "native":
        with (project / "project.godot").open("a") as config:
            config.write('\n[physics]\n3d/physics_engine="MuJoCo"\n')
    shutil.copytree(TESTS / "fixtures", project / "fixtures")
    for label in ("base", "incoming"):
        folder = project / "fixtures" / label
        folder.mkdir()
        (folder / "checker.png").write_bytes(png_bytes())
        shutil.copyfile(TESTS / "fixtures/tetra.obj", folder / "tetra.obj")
    evidence = project / "evidence"
    evidence.mkdir()
    original_fixture_hashes = {str(path.relative_to(project)):digest(path)
                              for path in (project / "fixtures").rglob("*") if path.is_file()}
    library = args.mujoco_root.resolve() / "lib/libmujoco.so.3.16.0"
    staged_library = project / "addons/godot_mujoco/bin/libmujoco.so.3.16.0"
    if digest(library) != digest(staged_library):
        raise RuntimeError("Pinned SDK library differs from the addon library under test")
    probe = out / "native_probe"
    if args.suite != "native":
        command([os.environ.get("CXX", "c++"), "-std=c++17", "-O2", "-Wall", "-Wextra", "-Werror",
                 TESTS / "native_probe.cpp", "-I", args.mujoco_root.resolve() / "include", library,
                 "-Wl,-rpath," + str(library.parent), "-o", probe], out / "native-build.log")
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    for name in ("XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"):
        folder = out / name.lower()
        folder.mkdir()
        env[name] = str(folder)
    godot = shutil.which(args.godot) or args.godot
    godot_version = command([godot, "--version"], out / "godot-version.log").strip()
    staged_addons = sorted(path for path in (project / "addons").rglob("*")
                           if path.is_file() and (path.suffix in {".gd", ".gdextension", ".cs"} or ".so" in path.name))
    identities = {str(path.relative_to(project)):digest(path) for path in staged_addons}
    source_files = []
    if args.suite == "authoring":
        source_files += [SOURCE / "tests/node_authoring/gui_probe.gd", SOURCE / "tests/node_authoring/desktop.py"]
    source_files += sorted(path for path in TESTS.rglob("*") if path.is_file() and "__pycache__" not in path.parts)
    identities.update({str(path.relative_to(SOURCE)):digest(path) for path in source_files})
    (out / "identity.json").write_text(json.dumps({"godot":godot_version,
        "godot_binary":str(Path(godot).resolve()), "godot_sha256":digest(Path(godot)),
        "mujoco_library":str(library), "mujoco_sha256":digest(library),
        "suite":args.suite, "display":args.display,
        "native_seed":str(args.native_seed.resolve()) if args.native_seed else None,
        "native_seed_sha256":native_seed_hashes,
        "source_sha256":identities}, indent=2) + "\n")
    print("import", flush=True)
    imported = command([godot, "--headless", "--path", project, "--editor", "--import",
                        "--frame-delay", "1000", *(["--quit"] if args.suite == "native" else [])],
                       out / "import.log", env)
    if any(token in imported for token in ("SCRIPT ERROR:", "ERROR:", "leaked")):
        raise RuntimeError("Godot import diagnostics:\n" + imported[-12000:])
    if args.suite == "native":
        argv = [godot, "--headless", "--path", project, "--script", "res://native_acceptance.gd"]
        content = command(argv, out / "native.log", env)
        result = extract_report(content, "MJCF_NATIVE_RESULT ", out / "native.log")
        result.update(validation_scope="code-and-focused-runtime",
                      manual_deferred=["native-images", "GUI", "GL-OFF", "full-regression"],
                      command=[str(value) for value in argv])
        (out / "native-results.json").write_text(json.dumps(result, indent=2) + "\n")
        print("FOCUSED NATIVE PASS (full validation deferred)", out, flush=True)
        return
    if args.suite == "authoring":
        authoring_suite(godot, project, out, env, args.display, probe, args.authoring_headless_only)
        (out / "fixture-sha256.json").write_text(json.dumps(original_fixture_hashes, indent=2) + "\n")
        if any(digest(project / path) != expected for path, expected in original_fixture_hashes.items()):
            raise RuntimeError("Authoring tests changed original fixture XML or asset bytes")
        g1_identity = json.loads((out / "g1-source-identity.json").read_text())
        if (digest(project / "G1Source.tres") != g1_identity["extracted_source_sha256"]
                or digest(Path(g1_identity["original_scene"])) != g1_identity["original_scene_sha256"]):
            raise RuntimeError("Authoring tests changed the maintained G1 World source during the run")
        for uri, expected in g1_identity["dependencies"].items():
            if digest(project / uri.removeprefix("res://")) != expected:
                raise RuntimeError("Authoring tests changed staged original G1 dependency bytes: " + uri)
        return
    print("merge source acceptance", flush=True)
    content = command([godot, "--headless", "--path", project, "--script", "res://merge_acceptance.gd"],
                      out / "merge.log", env)
    if any(token in content for token in ("SCRIPT ERROR:", "ERROR:", "leaked")):
        raise RuntimeError("Godot merge diagnostics:\n" + content[-12000:])
    reports = [json.loads(line.removeprefix("MJCF_MERGE_RESULT ")) for line in content.splitlines()
               if line.startswith("MJCF_MERGE_RESULT ")]
    if len(reports) != 1 or reports[0]["failed"]:
        raise RuntimeError("Missing or failed source acceptance report:\n" + content[-12000:])
    (out / "source-results.json").write_text(json.dumps(reports[0], indent=2) + "\n")
    if any(digest(project / path) != expected for path, expected in original_fixture_hashes.items()):
        raise RuntimeError("Merge tests changed original fixture XML or asset bytes")
    (out / "fixture-sha256.json").write_text(json.dumps(original_fixture_hashes, indent=2) + "\n")
    manifest = json.loads((evidence / "manifest.json").read_text())
    if len(manifest["cases"]) < 2:
        raise RuntimeError("Merge acceptance did not produce both semantic and presence cases")
    print("independent MuJoCo equivalence", flush=True)
    acceptance = NativeAcceptance(probe, evidence)
    for case in manifest["cases"]:
        acceptance.case(case)
    for entry in manifest["compiler_rejections"]:
        acceptance.reject(entry)
    report = {"checks":acceptance.checks, "failed":len(acceptance.failures), "failures":acceptance.failures}
    (out / "native-results.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"source":reports[0], "native":report}, indent=2), flush=True)
    if acceptance.failures:
        raise RuntimeError("Independent MuJoCo equivalence failed")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.TimeoutExpired, ValueError) as error:
        print(error, file=sys.stderr)
        raise SystemExit(1)
