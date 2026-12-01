#!/usr/bin/env python3
"""Necessary current-G1 source/preparation checks; no GUI or trajectory suite."""

import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess

from g1_intent import build_intent, compare_native, require
from g1_staging import ROOT, IGNORE, addon_hashes, hashes, stage_g1


STRICT = re.compile(r"SCRIPT ERROR:|(?:^|\n)ERROR:|G1_STRUCTURE_FAIL|ObjectDB instances leaked|resources still in use|Unreferenced static string|Orphan StringName", re.I)


def save(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n")


def run(label, command, out, env, results, timeout=180):
    print(label, flush=True)
    log = out / (label + ".log")
    with log.open("wb") as stream:
        child = subprocess.Popen([str(item) for item in command], stdout=stream, stderr=subprocess.STDOUT,
                                 env=env, start_new_session=True)
        try:
            code = child.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGTERM)
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
            results[label] = {"status": "timeout", "pid": child.pid}
            save(out / "results.json", results)
            raise RuntimeError(label + " timed out; see " + str(log))
    results[label] = {"exit_code": code, "log": str(log)}
    save(out / "results.json", results)
    require(code == 0 and STRICT.search(log.read_text(errors="replace")) is None, label + " failed; see " + str(log))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--addons-from", type=Path, default=ROOT / "addons")
    args = parser.parse_args()
    out = args.out.resolve()
    require(not out.exists() or not any(out.iterdir()), "--out must be new or empty")
    out.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    for key, folder in [("XDG_CONFIG_HOME", "config"), ("XDG_CACHE_HOME", "cache"), ("XDG_DATA_HOME", "data"), ("DOTNET_CLI_HOME", "dotnet")]:
        path = out / folder
        path.mkdir()
        env[key] = str(path)
    env["GODOT_BIN"] = str(args.godot.resolve())
    results = {}
    try:
        # Freeze the complete input before running the real assembly script.
        frozen = out / "input"
        source_project = frozen / "examples/g1_passive"
        manifest = stage_g1(source_project, args.addons_from.resolve(), repo_root=ROOT, with_upstream=True)
        (source_project / "addons").rename(frozen / "addons")
        shutil.copytree(ROOT / "examples/shape_gallery", frozen / "examples/shape_gallery", ignore=IGNORE)
        (frozen / "scripts").mkdir()
        shutil.copy2(ROOT / "scripts/import_headless.sh", frozen / "scripts/import_headless.sh")
        test_source = out / "test-source"
        test_source.mkdir()
        for name in ["g1_check.py", "g1_probe.gd", "g1_intent.py", "g1_staging.py"]:
            shutil.copy2(Path(__file__).with_name(name), test_source / name)
        manifest["tests"] = hashes(test_source)
        manifest["godot_sha256"] = hashlib.sha256(args.godot.read_bytes()).hexdigest()
        manifest["godot_version"] = subprocess.check_output([str(args.godot), "--version"], env=env, text=True).strip()
        pins = json.loads((ROOT / "scripts/ci/toolchain.json").read_text())
        require(manifest["godot_version"] == pins["godot_version"], "use pinned Godot " + pins["godot_version"])
        save(out / "manifest.json", manifest)
        prepared = out / "prepared"
        prepared.mkdir()
        run("prepare", ["bash", source_project / "prepare.sh"], out, env | {"OUT": str(prepared), "REBUILD": "0"}, results)
        require(STRICT.search((prepared / "import.log").read_text(errors="replace")) is None, "prepared import contains errors")
        project = prepared / "project"
        for relative, digest in manifest["addon_hashes"].items():
            require(hashlib.sha256((project / "addons" / relative).read_bytes()).hexdigest() == digest, "prepared addon/native input changed: " + relative)
        require((project / "G1.tscn").read_bytes() == (source_project / "G1.tscn").read_bytes(), "assembly changed saved G1 scene/layout")
        require((project / "project.godot").read_bytes() == (source_project / "project.godot").read_bytes(), "assembly changed G1 project settings")
        # Check every declared saved external resource before any script can repair it.
        external = re.findall(r'\[ext_resource[^\n]*path="res://([^"]+)"', (project / "G1.tscn").read_text())
        require(all((project / path).is_file() for path in external), "saved G1 external resource missing from preparation")
        for relative, digest in manifest["example_hashes"].items():
            if relative.startswith(("models/", "mujoco_models/")):
                require(hashlib.sha256((project / relative).read_bytes()).hexdigest() == digest, "assembly changed G1 model/visual asset: " + relative)
        results["assembly"] = {"saved_scene_unchanged": True, "project_settings_unchanged": True, "external_resources": len(external)}
        shutil.copytree(source_project / "assets/robots/unitree_g1", project / "assets/robots/unitree_g1")
        shutil.copy2(test_source / "g1_probe.gd", project / "g1_probe.gd")
        godot = [args.godot.resolve(), "--headless", "--path", project]
        for script in ["g1_actuation.gd", "prepare_g1.gd", "g1_controls.gd", "g1_probe.gd"]:
            run("parse_" + script, godot + ["--script", "res://" + script, "--check-only"], out, env, results, 30)
        capture_dir = out / "capture"
        run("structure", godot + ["--script", "res://g1_probe.gd", "--", "--capture-dir=" + str(capture_dir)], out, env, results)
        capture = json.loads((capture_dir / "capture.json").read_text())
        require(capture["checks"] and all(item["passed"] for item in capture["checks"]), "incomplete source/preparation checks")
        urdf = project / "assets/robots/unitree_g1/g1_29dof_mode_18/g1_29dof_mode_18.urdf"
        intent = build_intent(capture, urdf)
        compare_native(capture, intent)
        save(capture_dir / "intent.json", intent)
        # Shared wrong bindings must not pass because producer and oracle agree.
        wrong = copy.deepcopy(capture)
        first = next(item for item in wrong["native"]["entities"] if item["kind"] == "actuator")
        first["properties"]["target_joint"] = "wrong_shared_target"
        try:
            compare_native(wrong, intent)
        except ValueError:
            results["negative_binding_control"] = "rejected"
        else:
            raise RuntimeError("independent native comparison accepted a deliberately wrong target")
        require(hashes(ROOT / "examples/g1_passive") == manifest["example_hashes"], "original G1 source/assets changed during check")
        require(addon_hashes(args.addons_from) == manifest["addon_hashes"], "original addon/native input changed during check")
        require(hashes(ROOT / "assets/robots/unitree_g1") == manifest["upstream_hashes"], "original upstream source changed during check")
        require(hashes(test_source) == manifest["tests"], "frozen check source changed")
        for relative, digest in manifest["addon_hashes"].items():
            require(hashlib.sha256((project / "addons" / relative).read_bytes()).hexdigest() == digest, "executed addon/native input changed: " + relative)
        results["source_structure"] = {"checks": len(capture["checks"]), "actuators": len(intent), "native_mapping": "passed", "original_inputs_unchanged": True}
        save(out / "results.json", results)
        save(out / "completion.json", {"status": "passed", "scope": "source_structure_and_private_preparation", "full_acceptance": False,
                                       "pending": ["full numerical matrix", "GUI/F5", "persistence", "performance", "broad regression"]})
        print("G1 NECESSARY CHECKS PASS: " + str(out))
    except Exception as error:
        save(out / "completion.json", {"status": "failed", "full_acceptance": False, "error": str(error)})
        raise


if __name__ == "__main__":
    main()
