#!/usr/bin/env python3
"""Profile actual canonical G1 CPU paths in a private copy; no GUI automation."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil

from g1_check import run, save
from g1_intent import require
from g1_staging import ROOT, addon_hashes, hashes, stage_g1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--addons-from", type=Path, default=ROOT / "addons", help="complete normal/test-OFF addon bundle")
    parser.add_argument("--display", help="explicit owned display; omitted uses headless CPU sampling")
    parser.add_argument("--prepare-only", action="store_true", help="stage inputs without invoking Godot")
    args = parser.parse_args()
    out = args.out.resolve()
    require(not out.exists() or not any(out.iterdir()), "--out must be new or empty")
    out.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    require(not env.get("LD_AUDIT") and not env.get("LD_PRELOAD"), "CPU profile must be uninstrumented; remove LD_AUDIT/LD_PRELOAD")
    env["GODOT_BIN"] = str(args.godot.resolve())
    for key in ["XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "DOTNET_CLI_HOME"]:
        path = out / key.lower(); path.mkdir(); env[key] = str(path)
    if args.display:
        env["DISPLAY"] = args.display
    project = out / "project"
    manifest = stage_g1(project, args.addons_from.resolve(), repo_root=ROOT)
    shutil.copy2(Path(__file__).with_suffix(".gd"), project / "g1_profile.gd")
    manifest["test_hashes"] = {name:hashlib.sha256(Path(__file__).with_name(name).read_bytes()).hexdigest()
                               for name in ["g1_profile.py", "g1_profile.gd", "g1_check.py", "g1_staging.py", "g1_intent.py"]}
    manifest["godot"] = str(args.godot.resolve())
    manifest["godot_sha256"] = hashlib.sha256(args.godot.read_bytes()).hexdigest()
    import_script = out / "import_headless.sh"
    shutil.copy2(ROOT / "scripts/import_headless.sh", import_script)
    manifest["import_script_sha256"] = hashlib.sha256(import_script.read_bytes()).hexdigest()
    save(out / "manifest.json", manifest)
    save(out / "configuration.json", {"source":str(ROOT), "headless":not bool(args.display), "display":args.display,
                                      "samples":{"scan":25, "reconcile":25, "refresh":5, "getter":1001, "getter_warmup":30},
                                      "full_acceptance":False, "instrumentation":"none"})
    if args.prepare_only:
        print("G1 PROFILE PREPARED: " + str(out)); return
    results = {}
    run("import", ["bash", import_script, project], out, env, results)
    command = [args.godot.resolve(), "--path", project, "--editor", "--max-fps", "60"]
    if not args.display:
        command.append("--headless")
    command += ["--", "--mj-tool-test=res://g1_profile.gd"]
    run("profile", command, out, env, results, timeout=240)
    data = json.loads((project / "profile-result.json").read_text())
    timings = data["timings"]
    checks = {"open_ms":timings["open_scene_call"]["elapsed_ms"] <= 3000,
              "scan_median":timings["plugin_scan"]["median_ms"] <= 5, "scan_max":timings["plugin_scan"]["max_ms"] <= 10,
              "refresh":timings["refresh_nodes"]["median_ms"] <= 40,
              "edit_source_apply_cpu":timings["edit_apply_before_background_compile"]["median_ms"] <= 40,
              "selected_actuator_source_apply_cpu":timings["selected_actuator_source_apply_cpu"]["median_ms"] <= 40,
              "joint_getter":timings["joint_read_damping"]["median_ms"] <= .1,
              "geom_getter":timings["geom_read_friction"]["median_ms"] <= .1,
              "samples":timings["plugin_scan"]["n"] >= 20,
              "workload":data["counts"]["robot_entities"] == 129 and data["counts"]["actuators"] == 29
                         and data["counts"]["models"] == data["counts"]["collections"] == 2,
              "idle_requests":data["idle_requests_unchanged"]}
    require(hashes(ROOT / "examples/g1_passive") == manifest["example_hashes"], "original G1 source/assets changed during profile")
    require(addon_hashes(args.addons_from) == manifest["addon_hashes"], "source addon/native input changed during profile")
    save(out / "profile-result.json", data)
    save(out / "cpu-budgets.json", checks)
    save(out / "completion.json", {"status":"passed" if all(checks.values()) else "failed", "scope":"actual_g1_cpu_profile",
                                   "full_acceptance":False, "pending":["real GUI acceptance", "native compilation observer", "qualified warm reopen"]})
    print(json.dumps({"cpu_budgets":checks, "timings":timings}, ensure_ascii=False, indent=2))
    require(all(checks.values()), "G1 CPU budget failed; see cpu-budgets.json")


if __name__ == "__main__":
    main()
