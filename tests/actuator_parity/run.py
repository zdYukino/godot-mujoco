#!/usr/bin/env python3
"""Independent actual-model actuator visual acceptance in an isolated project."""
import argparse
from collections import Counter, defaultdict
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

from compare import compare_all, compare_editor, compare_runtime, runtime_intent, source_intent, write_bindings, write_oracle_input, write_runtime_input
from fixture_data import prepare


ROOT = Path(__file__).resolve().parents[2]
TESTS = Path(__file__).resolve().parent
SDK = ROOT / "build-linux/_deps/mujoco-src"
OBSERVER_SOURCE_SHA256 = "f1dede1bfbaff9d83a0985a919b490e8d1e6ba7e544dd9ce452e22bb509cc257"
OBSERVER_MARKER = re.compile(r"GMJ_NATIVE_COMPILE_PROBE pid=(\d+) event=(\w+)")
spec = importlib.util.spec_from_file_location("actuator_authoring_runner", ROOT / "tests/actuator_authoring/run.py")
authoring = importlib.util.module_from_spec(spec)
spec.loader.exec_module(authoring)


def hashes(root):
    return {str(path.relative_to(root)): authoring.digest(path) for path in sorted(root.rglob("*"))
            if path.is_file() and path.suffix != ".uid" and "__pycache__" not in path.parts}


def save(path, value):
    path.write_text(json.dumps(value, indent=2, allow_nan=False) + "\n")


def audit_staged_addons(folder, expected):
    current = hashes(folder)
    assert all(current.get(key) == value for key, value in expected.items()), "original staged addon bytes changed or disappeared"
    additions = {key: value for key, value in current.items() if key not in expected}
    assert all(key.endswith(".svg.import") and key.removesuffix(".import") in expected
               for key in additions), "unexpected staged addon additions"
    return additions


def stage(args):
    source_before = hashes(args.addons_from)
    overlay_before = hashes(args.overlay_from) if args.overlay_from else {}
    native_before = ({"addon":hashes(args.native_from / "addon"),"native_view":hashes(args.native_from / "native_view")}
                     if args.native_from else {})
    project = args.out / "project"
    project.mkdir()
    tests_before = hashes(TESTS)
    args.test_source = args.out / "test-source/tests/actuator_parity"
    shutil.copytree(TESTS,args.test_source,ignore=shutil.ignore_patterns("*.uid","__pycache__"))
    assert hashes(TESTS) == tests_before == hashes(args.test_source),"test source changed during freeze"
    desktop_source = args.test_source.parent / "node_authoring"
    desktop_source.mkdir()
    shutil.copyfile(ROOT / "tests/node_authoring/desktop.py",desktop_source / "desktop.py")
    shutil.copytree(args.addons_from, project / "addons", ignore=shutil.ignore_patterns("*.uid", "__pycache__"))
    if args.overlay_from:
        shutil.copytree(args.overlay_from, project / "addons", dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns("*.uid", "__pycache__"))
    if args.native_from:
        shutil.copytree(args.native_from / "addon", project / "addons/godot_mujoco/bin", dirs_exist_ok=True)
        shutil.copytree(args.native_from / "native_view", project / "addons/godot_mujoco/native_view/bin", dirs_exist_ok=True)
    for path in args.test_source.iterdir():
        if path.suffix in {".gd", ".godot", ".tscn"}:
            # D's original-G1 probes preload example-local files. Keep B's
            # established isolated fixtures and mode-specific parser surface.
            if path.name.startswith(("g1_", "dynamics_")) and not (args.suite == "dynamics" and path.name == "dynamics_probe.gd"):
                continue
            if args.components_only and path.name not in {"native_probe.gd", "project.godot"}:
                continue
            if args.runtime_only and path.name not in {"runtime_probe.gd", "project.godot"}:
                continue
            if args.editor_headless_only and path.name not in {"editor_probe.gd","editor_fixture.gd","gui_probe.gd","project.godot"}:
                continue
            shutil.copyfile(path, project / path.name)
    if not args.components_only:
        shutil.copyfile(ROOT / "tests/node_authoring/gui_probe.gd", project / "author_gui_probe.gd")
        shutil.copyfile(ROOT / "tests/actuator_authoring/gui_probe.gd", project / "actuator_authoring_gui_probe.gd")
    expected = source_before.copy()
    expected.update(overlay_before)
    for kind,values in native_before.items():
        prefix = "godot_mujoco/bin/" if kind == "addon" else "godot_mujoco/native_view/bin/"
        expected.update({prefix + key:value for key,value in values.items()})
    assert hashes(args.addons_from) == source_before,"addon source changed during staging"
    if args.overlay_from: assert hashes(args.overlay_from) == overlay_before,"overlay source changed during staging"
    if args.native_from:
        assert {key:hashes(args.native_from / key) for key in native_before} == native_before,"native source changed during staging"
    assert hashes(project / "addons") == expected,"staged addon bytes do not equal the complete declared source/overlay/native inputs"
    prepare(project)
    env = os.environ.copy()
    # Instrumentation is applied explicitly to owned Godot processes only.
    env.pop("LD_AUDIT", None)
    env.pop("LD_PRELOAD", None)
    env["GMJ_TEST_PYTHON"] = sys.executable
    for name in ("XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"):
        folder = args.out / name.lower()
        folder.mkdir()
        env[name] = str(folder)
    env["LD_LIBRARY_PATH"] = str(project / "addons/godot_mujoco/bin") + (":" + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
    return project, env, {"source":source_before,"overlay":overlay_before,"native":native_before}


def process(name, command, args, env, results, marker=None):
    log = args.out / (name + ".log")
    started = time.time()
    item = {"command": command, "started_unix": started, "status": "running"}
    results[name] = item
    save(args.out / "results.json", results)
    with log.open("w") as stream:
        child = subprocess.Popen(command, env=env, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        item["pid"] = child.pid
        save(args.out / "results.json", results)
        try:
            deadline = time.monotonic() + args.timeout
            while child.poll() is None:
                if time.monotonic() >= deadline:
                    raise subprocess.TimeoutExpired(command, args.timeout)
                if "SCRIPT ERROR:" in log.read_text(errors="replace"):
                    raise AssertionError(name + ": script error; see " + str(log))
                time.sleep(.1)
        finally:
            authoring.retire(child)
            item.update({"seconds":time.time()-started, "exit_code":child.returncode})
            save(args.out / "results.json", results)
    item["report"] = authoring.audit(log, child.returncode, marker)
    item["status"] = "passed"
    save(args.out / "results.json", results)
    print(name + ": PASS", flush=True)
    return item["report"]


def compile_oracle(args, env, results):
    oracle = args.out / "native_oracle"
    compile_command = [args.cxx, "-std=c++17", "-Wall", "-Wextra", "-Werror", "-O2", str(args.test_source / "native_oracle.cpp"),
                       "-I", str(args.sdk / "include"), "-L", str(args.sdk / "lib"),
                       "-Wl,-rpath," + str(args.sdk / "lib"), "-lmujoco", "-o", str(oracle)]
    process("oracle_compile", compile_command, args, env, results)
    return oracle


def native_calls(log, parent_pid):
    counts = defaultdict(Counter)
    for pid,event in OBSERVER_MARKER.findall(log.read_text(errors="replace")):
        counts[int(pid)][event] += 1
    return {"log":str(log),"parent_pid":parent_pid,
            "per_pid":{str(pid):dict(value) for pid,value in sorted(counts.items())},
            "parent_observed":bool(counts[parent_pid]["loaded"] and counts[parent_pid]["bound"]),
            "total_native_compile":sum(value["mj_compile"] for value in counts.values()),
            "child_native_compile":sum(value["mj_compile"] for pid,value in counts.items() if pid != parent_pid)}


def native_intervals(log):
    count = 0; starts = {}; intervals = {}
    for line in log.read_text(errors="replace").splitlines():
        event = OBSERVER_MARKER.search(line)
        if event and event.group(2) == "mj_compile": count += 1
        marker = re.search(r"GMJ_ACTUATOR_GUI_BOUNDARY (\S+)",line)
        if not marker: continue
        label,edge = marker.group(1).rsplit(".",1)
        if edge == "begin":
            assert label not in starts,"duplicate native observation interval"
            starts[label] = count
        elif edge == "end":
            assert label in starts and label not in intervals,"unmatched native observation interval"
            intervals[label] = count-starts[label]
    assert intervals.keys() == starts.keys(),"incomplete native observation interval"
    return intervals


def archive_worker_scratch(args, env, results):
    xdg = Path(env["XDG_DATA_HOME"]).resolve()
    entries = []
    for index,path in enumerate(sorted(xdg.rglob("mujoco_compile"))):
        assert path.resolve().is_relative_to(xdg) and path.resolve().is_relative_to(args.out)
        destination = args.out / ("normal-save-worker-scratch-" + str(index))
        before = hashes(path)
        path.rename(destination)
        assert not path.exists() and hashes(destination) == before
        entries.append({"old_path":str(path),"archived_to":str(destination),"hashes":before,"old_path_absent":True})
    results["warm_reopen_boundary"] = {"normal_save_process_retired":True,"worker_scratch":entries}
    save(args.out / "results.json",results)


def compile_observer(args, project, env, results):
    source = args.test_source / "native_compile_probe.c"
    assert authoring.digest(source) == OBSERVER_SOURCE_SHA256,"reused native observer source differs from the accepted implementation"
    observer = args.out / "native_compile_audit.so"
    process("observer_compile",[args.cc,"-shared","-fPIC","-O2","-Wall","-Wextra","-Werror",str(source),"-o",str(observer)],args,env,results)
    command = [args.godot,"--headless","--path",str(project),"--script","res://observer_control.gd"]
    process("native_call_positive_control",command,args,env | {"LD_AUDIT":str(observer)},results,"ACTUATOR_VISUAL_OBSERVER_RESULT ")
    observed = native_calls(args.out / "native_call_positive_control.log",results["native_call_positive_control"]["pid"])
    assert observed["parent_observed"] and observed["total_native_compile"] == 2,"native observer must see exactly constructor + explicit author compile"
    results["native_call_positive_control"]["native_calls"] = observed
    save(args.out / "results.json",results)
    return observer


def component_stages(args, project, env, results):
    godot = [args.godot, "--headless", "--path", str(project)]
    folder = args.out / "captures"
    report = process("native_capture", godot + ["--script", "res://native_probe.gd", "--", "--capture-dir=" + str(folder)],
                     args, env, results, "ACTUATOR_VISUAL_NATIVE_RESULT ")
    assert len(report["completed"]) == report["expected_cases"] == 10, "incomplete native capture matrix"
    oracle = compile_oracle(args, env, results)
    for path in sorted(folder.glob("*/capture.json")):
        capture = json.loads(path.read_text())
        write_oracle_input(capture, path.parent / "inputs.txt")
        write_bindings(source_intent(capture["source"]), path.parent / "bindings.txt")
        command = [str(oracle), "--mjb", str(path.parent / "actual.mjb"), "--input", str(path.parent / "inputs.txt"),
                   "--bindings", str(path.parent / "bindings.txt"), "--out", str(path.parent / "native.json")]
        process("oracle_" + path.parent.name, command, args, env, results)
        results["oracle_" + path.parent.name]["mjb_sha256"] = authoring.digest(path.parent / "actual.mjb")
    comparison = compare_all(folder)
    save(args.out / "native-comparison.json", comparison)
    results["comparison"] = {"status":"passed" if comparison["failed"] == 0 else "failed", "report":str(args.out / "native-comparison.json"),
                             "checks":len(comparison["checks"]), "failed":comparison["failed"]}
    save(args.out / "results.json", results)
    assert comparison["failed"] == 0, "native/resource comparison failed; see native-comparison.json"
    print(f"native/resource comparison: PASS ({len(comparison['checks'])} checks)", flush=True)


def runtime_stages(args, project, env, results):
    config = project / "project.godot"
    # Graphical editor-only class probing uses the default editor physics; the
    # actual runtime must restore the task's real MuJoCo authority.
    if '3d/physics_engine="MuJoCo"' not in config.read_text():
        shutil.copyfile(args.test_source / "project.godot", config)
    assert '3d/physics_engine="MuJoCo"' in config.read_text(), "runtime fixture requires MuJoCo physics"
    folder = args.out / "runtime"
    command = [args.godot, "--path", str(project)]
    runtime_env = env.copy()
    if args.runtime_headless: command.append("--headless")
    else:
        if not args.display: raise RuntimeError("graphical native runtime acceptance requires an explicitly granted --display")
        runtime_env["DISPLAY"] = args.display
    command += ["--script","res://runtime_probe.gd","--","--capture-dir=" + str(folder)]
    report = process("runtime_capture",command,args,runtime_env,results,"ACTUATOR_VISUAL_RUNTIME_RESULT ")
    assert report["native_graphical"] == (not args.runtime_headless)
    runtime_oracles(args,env,results,folder)


def runtime_oracles(args,env,results,folder):
    oracle = args.out / "native_oracle"
    if not oracle.exists(): oracle = compile_oracle(args,env,results)
    for path in sorted(folder.glob("*/capture.json")):
        capture = json.loads(path.read_text())
        write_runtime_input(capture,path.parent / "inputs.txt")
        write_bindings(runtime_intent(capture),path.parent / "bindings.txt")
        command = [str(oracle),"--mjb",str(folder / "actual-world.mjb"),"--input",str(path.parent / "inputs.txt"),
                   "--bindings",str(path.parent / "bindings.txt"),"--visual",str(path.parent / "scene_visual.bin"),
                   "--stat",str(path.parent / "scene_stat.bin"),"--raw-geoms",str(path.parent / "scene_geoms.bin"),
                   "--raw-out",str(path.parent / "raw-native.json"),"--out",str(path.parent / "native.json")]
        process("runtime_oracle_" + path.parent.name,command,args,env,results)
    comparison = compare_runtime(folder,not args.runtime_headless)
    save(args.out / "runtime-comparison.json",comparison)
    results["runtime_comparison"] = {"status":"passed" if comparison["failed"] == 0 else "failed",
                                     "checks":len(comparison["checks"]),"failed":comparison["failed"],
                                     "actual_world_mjb_sha256":authoring.digest(folder / "actual-world.mjb")}
    save(args.out / "results.json",results)
    assert comparison["failed"] == 0,"runtime/native/raw comparison failed; see runtime-comparison.json"


def gui_stage(name,args,project,env,results,observer):
    if not args.display: raise RuntimeError("actual editor mouse/list acceptance requires an explicitly granted --display")
    config = project / "project.godot"
    old = config.read_text()
    edited = old.replace('3d/physics_engine="MuJoCo"\n','')
    if edited != old:
        config.write_text(edited)
        save(args.out / "gui-editor-environment.json",{"reason":"Pinned editor class probing requires default editor physics; native document/compiler remains identical",
                                                     "before":old,"graphical_editor":edited})
    layout = project / ".godot/editor"
    if layout.exists(): layout.rename(args.out / (name + "-prior-editor-layout"))
    folder = args.out / name
    folder.mkdir()
    command = [args.godot,"--path",str(project),"--editor","--resolution","1024x768","--position","0,0",
               "--","--mj-tool-test=res://gui_probe.gd","--probe-dir=" + str(folder)]
    gui_env = env | {"DISPLAY":args.display}
    engine_env = gui_env | {"LD_AUDIT":str(observer)}
    log = args.out / (name + ".log")
    started = time.time()
    run = None
    with log.open("w") as stream:
        child = subprocess.Popen(command,env=engine_env,stdout=stream,stderr=subprocess.STDOUT,start_new_session=True)
        results[name] = {"command":command,"pid":child.pid,"started_unix":started,"status":"running"}
        save(args.out / "results.json",results)
        try:
            driver = [sys.executable,str(args.test_source / "gui_actions.py"),"--pid",str(child.pid),"--out",str(folder),"--display",args.display]
            if name == "gui_reopen": driver.append("--reopen")
            if args.editor_legacy_only: driver.append("--legacy-only")
            if args.gui_alpha1_only: driver.append("--alpha1-only")
            if args.gui_current_boundary_only: driver.append("--current-boundary-only")
            run = subprocess.run(driver,env=gui_env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=args.timeout)
            (folder / "driver.log").write_text(run.stdout)
            assert run.returncode == 0,run.stdout
            request = folder / "request.tmp"; request.write_text(json.dumps({"quit":True})); request.replace(folder / "request.json")
            child.wait(timeout=30)
        finally:
            if child.poll() is None:
                request = folder / "request.tmp"; request.write_text(json.dumps({"quit":True})); request.replace(folder / "request.json")
                try: child.wait(timeout=10)
                except subprocess.TimeoutExpired: pass
            authoring.retire(child)
            stream.flush()
            observed = native_calls(log,child.pid)
            results[name].update({"native_calls":observed,"seconds":time.time()-started,"exit_code":child.returncode,
                                  "driver_exit_code":run.returncode if run is not None else None,
                                  "status":"completed" if child.returncode == 0 and run is not None and run.returncode == 0 else "failed"})
            save(args.out / "results.json",results)
    report = json.loads((folder / "results.json").read_text())
    assert report["failed"] == 0 and len(report["checks"]) > 0
    assert observed["parent_observed"],"native observer did not bind in the actual editor process"
    if name == "gui_reopen":
        assert observed["total_native_compile"] == 0,"normally saved producer5 scene warm reopen made native Document/compile calls"
    if args.gui_current_boundary_only:
        intervals = native_intervals(log)
        assert intervals.get("VisualA.selection") == intervals.get("CanonicalB.selection") == 0,"current settled source/marker GUI made native Document/compile calls"
        if name != "gui_reopen": assert observed["child_native_compile"] > 0,"current cold workers must positively exercise native observer"
        results[name]["native_intervals"] = intervals
    elif args.gui_alpha1_only:
        intervals = native_intervals(log)
        assert intervals.get("AlphaOneForeground.selection") == intervals.get("header_layout.selection") == 0,"focused alpha1/header GUI made native Document/compile calls"
        results[name]["native_intervals"] = intervals
    elif name != "gui_reopen":
        assert observed["child_native_compile"] > 0,"actual editor source changes must positively exercise observed native worker compilation"
        intervals = native_intervals(log)
        models = ("VisualA","VisualB") if args.editor_legacy_only else ("VisualA","VisualB","CanonicalA","CanonicalB")
        assert all(intervals.get(model + ".selection") == 0 for model in models),"settled GUI selection made native Document/compile calls"
        assert all(count == 0 for name,count in intervals.items() if name.endswith(".selection")),"foreground marker selection made native Document/compile calls"
        assert intervals.get("source_edits",0) > 0,"actual GUI author edits did not positively exercise native observer"
        results[name]["native_intervals"] = intervals
    results[name].update({"report":report,"strict_log":authoring.audit(log,child.returncode),"status":"passed"})
    save(args.out / "results.json",results)
    print(name + ": PASS",flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT_BIN", "godot"))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--suite", choices=("visual", "dynamics", "all"), default="visual")
    parser.add_argument("--dynamics-mode", choices=("all", "small", "g1", "smoke", "lease"), default="all", help="D numerical scope; smoke runs one exact step plus bounded lifetime checks")
    parser.add_argument("--addons-from", type=Path, help="complete frozen addon bundle (default: workspace addons)")
    parser.add_argument("--overlay-from", type=Path, help="explicit frozen addon-only source overlay for component checks")
    parser.add_argument("--native-from", type=Path, help="explicit native stage with addon/ and native_view/ directories")
    parser.add_argument("--sdk", type=Path, default=SDK)
    parser.add_argument("--cxx", default="g++")
    parser.add_argument("--cc", default="cc")
    parser.add_argument("--display", default=os.environ.get("DISPLAY"))
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--components-only", action="store_true", help="native/resource diagnostic only; does not claim B GUI/runtime acceptance")
    scope.add_argument("--runtime-only",action="store_true",help="committed runtime diagnostic only; does not claim editor/GUI acceptance")
    scope.add_argument("--editor-headless-only",action="store_true",help="qualified editor API/coordinates only; real mouse/list/native GL remain required")
    scope.add_argument("--gui-only",action="store_true",help="actual editor GUI and reopen only; runtime/native parity remains separately required")
    scope.add_argument("--gui-alpha1-only",action="store_true",help="focused actual alpha1 occlusion and Inspector metadata regression; prior full GUI/warm evidence remains separately required")
    scope.add_argument("--gui-current-boundary-only",action="store_true",help="current immutable legacy/canonical list-click sample plus normal save/fresh native-zero reopen")
    parser.add_argument("--runtime-headless",action="store_true",help="skip real native GL; diagnostic scope remains incomplete")
    parser.add_argument("--editor-legacy-only",action="store_true",help="with --editor-headless-only, run only legacy cases while canonical integration is unavailable")
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--timeout", type=float, default=180)
    args = parser.parse_args()
    if args.gui_alpha1_only or args.gui_current_boundary_only: args.gui_only = True
    if (args.gui_alpha1_only or args.gui_current_boundary_only) and args.editor_legacy_only: parser.error("focused current/formal GUI modes use the complete six-model fixture")
    if args.editor_legacy_only and not (args.editor_headless_only or args.gui_only): parser.error("--editor-legacy-only requires --editor-headless-only or --gui-only")
    args.out = args.out.resolve()
    if args.out.exists() and any(args.out.iterdir()): parser.error("--out must be fresh and empty")
    args.out.mkdir(parents=True, exist_ok=True)
    explicit_addons = args.addons_from is not None
    args.addons_from = (args.addons_from or ROOT / "addons").resolve()
    args.sdk = args.sdk.resolve()
    if not args.addons_from.is_dir(): parser.error("--addons-from must contain the complete addons")
    if args.overlay_from: args.overlay_from = args.overlay_from.resolve()
    if args.native_from: args.native_from = args.native_from.resolve()
    if args.suite == "dynamics":
        if args.components_only or args.runtime_only or args.editor_headless_only or args.gui_only or args.runtime_headless:
            parser.error("D modes are selected by --dynamics-mode; visual scope flags require --suite visual")
        import dynamics_run
        dynamics_run.run(args, sys.modules[__name__])
        return
    if args.suite == "all" and (args.components_only or args.runtime_only or args.editor_headless_only or args.gui_only or args.runtime_headless or args.dynamics_mode != "all"):
        parser.error("--suite all requires the complete visual and D numerical matrices; use a dedicated suite for limited modes")
    project, env, staged_inputs = stage(args)
    manifest = {"suite":args.suite, "scope":"B structure/visual; suite all additionally dispatches D exact dynamics and actual G1",
                "component_diagnostic":args.components_only, "prepared_only":args.prepare_only,
                "runtime_diagnostic":args.runtime_only,"runtime_headless":args.runtime_headless,
                "editor_headless_diagnostic":args.editor_headless_only,
                "editor_legacy_diagnostic":args.editor_legacy_only,
                "gui_diagnostic":args.gui_only,
                "gui_alpha1_diagnostic":args.gui_alpha1_only,
                "gui_current_boundary_diagnostic":args.gui_current_boundary_only,
                "source_root":str(ROOT), "addon_source":str(args.addons_from),
                "input_kind":"explicit_frozen_bundle" if explicit_addons else "workspace",
                "source_hashes":staged_inputs["source"], "staged_addon_hashes":hashes(project / "addons"),
                "overlay_source":str(args.overlay_from) if args.overlay_from else None,
                "overlay_hashes":staged_inputs["overlay"],"native_input_hashes":staged_inputs["native"],
                "native_source":str(args.native_from) if args.native_from else None,
                "native_manifest":json.loads((args.native_from / "manifest.json").read_text()) if args.native_from and (args.native_from / "manifest.json").is_file() else None,
                "test_hashes":hashes(args.test_source),"test_source_freeze":str(args.test_source),
                "desktop_source_sha256":authoring.digest(args.test_source.parent / "node_authoring/desktop.py"),
                "reused_authoring_runner_sha256":authoring.digest(ROOT / "tests/actuator_authoring/run.py"),
                "native_call_observer":{"method":"glibc LD_AUDIT mj_compile interposition; actual Godot parent and inherited workers; no counts subtracted",
                                        "source":"tests/actuator_parity/native_compile_probe.c","sha256":OBSERVER_SOURCE_SHA256,
                                        "reused_from":"10-31-g1-editor-performance/research/native_compile_probe.c"},
                "sdk":str(args.sdk), "sdk_library_sha256":authoring.digest(args.sdk / "lib/libmujoco.so.3.16.0"),
                "sdk_header_hashes":hashes(args.sdk / "include/mujoco"),
                "godot":args.godot, "display":args.display}
    if Path(args.godot).is_file(): manifest["godot_sha256"] = authoring.digest(Path(args.godot))
    bundle_manifest = args.addons_from.parent / "manifest.json"
    if bundle_manifest.is_file(): manifest["addon_bundle_manifest"] = {"path":str(bundle_manifest),"sha256":authoring.digest(bundle_manifest)}
    save(args.out / "manifest.json", manifest)
    if args.prepare_only:
        print("Prepared only; no engine invocation: " + str(project))
        return
    results = {}
    try:
        version = subprocess.run([args.godot, "--version"], env=env, capture_output=True, text=True, timeout=20)
        assert version.returncode == 0 and "4.7.2.stable" in version.stdout, version.stdout + version.stderr
        manifest["godot_version"] = version.stdout.strip()
        save(args.out / "manifest.json", manifest)
        godot = [args.godot,"--headless","--path",str(project)]
        process("import",godot + ["--editor","--import","--frame-delay","50"],args,env,results)
        scripts = ["native_probe"] if args.components_only else ["runtime_probe"] if args.runtime_only else ["editor_probe","editor_fixture","gui_probe"] if (args.editor_headless_only or args.gui_only) else ["native_probe","runtime_probe","editor_probe","editor_fixture","gui_probe"]
        for script in scripts:
            process("parse_" + script,godot + ["--check-only","--script","res://" + script + ".gd"],args,env,results)
        if not (args.runtime_only or args.editor_headless_only or args.gui_only): component_stages(args, project, env, results)
        if args.editor_headless_only:
            editor_command = godot + ["--editor","--","--mj-tool-test=res://editor_probe.gd"]
            if args.editor_legacy_only: editor_command.append("--legacy-only")
            process("editor_headless",editor_command,args,env,results,"ACTUATOR_VISUAL_EDITOR_RESULT ")
        elif not args.components_only:
            if not args.runtime_only:
                focused = args.gui_alpha1_only or args.gui_current_boundary_only
                script = "editor_fixture" if focused else "editor_probe"
                editor_command = godot + ["--editor","--","--mj-tool-test=res://" + script + ".gd"]
                if args.editor_legacy_only: editor_command.append("--legacy-only")
                process("editor_fixture" if focused else "editor_headless",editor_command,args,env,results,
                        "ACTUATOR_VISUAL_FIXTURE_RESULT " if focused else "ACTUATOR_VISUAL_EDITOR_RESULT ")
                observer = compile_observer(args,project,env,results)
                gui_stage("gui",args,project,env,results,observer)
                if not args.gui_alpha1_only:
                    archive_worker_scratch(args,env,results)
                    gui_stage("gui_reopen",args,project,env,results,observer)
                    required = {"VisualA","CanonicalB"} if args.gui_current_boundary_only else None
                    editor_comparison = compare_editor(args.out / "gui",not args.editor_legacy_only,required)
                    if args.gui_current_boundary_only: editor_comparison["scope"] = "current legacy/canonical boundary sample; prior full GUI remains separate evidence"
                    save(args.out / "editor-comparison.json",editor_comparison)
                    assert editor_comparison["failed"] == 0,"editor coordinate/identity comparison failed"
                    results["editor_comparison"] = {"checks":len(editor_comparison["checks"]),"failed":editor_comparison["failed"]}
                    save(args.out / "results.json",results)
            if not args.gui_only: runtime_stages(args,project,env,results)
        manifest["generated_svg_import_hashes"] = audit_staged_addons(project / "addons", manifest["staged_addon_hashes"])
        save(args.out / "manifest.json", manifest)
        assert hashes(args.test_source) == manifest["test_hashes"],"frozen test source changed during test"
        assert hashes(args.addons_from) == manifest["source_hashes"], "source bundle changed during test"
        if args.overlay_from:
            assert hashes(args.overlay_from) == manifest["overlay_hashes"], "source overlay changed during test"
        complete = not (args.components_only or args.runtime_only or args.runtime_headless or args.editor_headless_only or args.gui_only)
        scope = ("visual" if complete else "components_only" if args.components_only else
                 "editor_legacy_diagnostic" if args.editor_headless_only and args.editor_legacy_only else
                 "editor_headless_diagnostic" if args.editor_headless_only else
                 "gui_alpha1_diagnostic" if args.gui_alpha1_only else
                 "gui_current_boundary_diagnostic" if args.gui_current_boundary_only else
                 "gui_legacy_diagnostic" if args.gui_only and args.editor_legacy_only else
                 "gui_diagnostic" if args.gui_only else
                 "runtime_headless_diagnostic" if args.runtime_headless else "runtime_diagnostic")
        completion = {"status":"passed", "scope":scope,
                      "b_acceptance_complete":complete,"limitations":[] if complete else ["diagnostic scope does not certify all B editor/runtime/GUI gates"]}
        if args.suite == "all":
            import copy
            import dynamics_run
            dynamics_args = copy.copy(args)
            dynamics_args.out = args.out / "dynamics"
            completion["dynamics"] = dynamics_run.run(dynamics_args, sys.modules[__name__])
            completion["integrated_acceptance_complete"] = False
            completion["limitations"] = ["Original G1 GUI/live controls, performance and broad regressions remain user-owned"]
        save(args.out / "completion.json", completion)
        print("ACTUATOR VISUAL " + ("PASS: " if complete else "DIAGNOSTIC PASS: ") + str(args.out))
    except Exception as error:
        save(args.out / "completion.json", {"status":"failed", "b_acceptance_complete":False, "error":str(error)})
        raise


if __name__ == "__main__":
    main()
