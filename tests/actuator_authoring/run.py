#!/usr/bin/env python3
"""Actuator source/editor/actual-GUI acceptance in a fresh private Godot project."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[2]
TESTS = ROOT / "tests/actuator_authoring"
MARKERS = {"source": "ACTUATOR_SOURCE_RESULT ", "query": "NODE_QUERY_RESULT ",
           "editor": "ACTUATOR_EDITOR_RESULT ", "lifecycle": "ACTUATOR_EDITOR_RESULT ", "retirement": "ACTUATOR_EDITOR_RESULT "}
MARKERS.update({f"race_{mode}": "ACTUATOR_RACE_RESULT " for mode in ("rename", "reparent", "pose")})
MARKERS["publication"] = "ACTUATOR_PUBLICATION_RESULT "
MARKERS["units"] = "ACTUATOR_UNIT_RESULT "
BAD_LOG = ("SCRIPT ERROR:", "ERROR:", "leaked", "still in use at exit", "signal 11")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def hashes(root):
    return {str(path.relative_to(root)): digest(path) for path in sorted(root.rglob("*"))
            if path.is_file() and (path.suffix in {".gd", ".py", ".godot", ".gdextension"} or ".so" in path.name)}


def audit(log, returncode, marker=None):
    content = log.read_text(errors="replace")
    assert returncode == 0, f"{log.name}: exit {returncode}\n{content[-8000:]}"
    assert not any(token in content for token in BAD_LOG), f"{log.name}: strict log failure\n{content[-8000:]}"
    if marker:
        reports = [json.loads(line[len(marker):]) for line in content.splitlines() if line.startswith(marker)]
        assert len(reports) == 1, f"{log.name}: expected exactly one {marker} report"
        report = reports[0]
        assert report["failed"] == 0, report
        checks = report["checks"]
        assert (len(checks) > 0 and all(item["passed"] for item in checks)) if isinstance(checks, list) else checks > 0
        return report
    return {"strict_log": "pass"}


def stage(out, addons):
    project = out / "project"
    project.mkdir()
    shutil.copytree(addons, project / "addons", ignore=shutil.ignore_patterns("*.uid"))
    for path in TESTS.iterdir():
        if path.suffix in {".gd", ".godot"}:
            shutil.copyfile(path, project / path.name)
    shutil.copyfile(ROOT / "tests/node_authoring/gui_probe.gd", project / "author_gui_probe.gd")
    shutil.copyfile(ROOT / "tests/node_authoring/query_acceptance.gd", project / "query_acceptance.gd")
    env = os.environ.copy()
    env["GMJ_TEST_PYTHON"] = sys.executable
    for name in ("XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"):
        folder = out / name.lower()
        folder.mkdir()
        env[name] = str(folder)
    return project, env


def retire(process):
    """Retire only the process group created for this isolated test stage."""
    if process.poll() is not None:
        return
    os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=10)


def run_stage(name, flags, args, project, env, results):
    log = args.out / f"{name}.log"
    command = [args.godot, "--headless", "--path", str(project), *flags]
    started = time.time()
    with log.open("w") as stream:
        run = subprocess.Popen(command, env=env, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            deadline = time.monotonic() + args.timeout
            while run.poll() is None:
                if time.monotonic() >= deadline:
                    raise subprocess.TimeoutExpired(command, args.timeout)
                if "SCRIPT ERROR:" in log.read_text(errors="replace"):
                    raise AssertionError(f"{name}: script failure; see {log}")
                time.sleep(.1)
        finally:
            retire(run)
    results[name] = {"command": command, "started_unix": started, "seconds": time.time() - started,
                     "exit_code": run.returncode, "report": audit(log, run.returncode, MARKERS.get(name))}
    (args.out / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    print(f"{name}: PASS", flush=True)


def gui_stage(name, args, project, env, results):
    if not args.display:
        raise RuntimeError("GUI acceptance needs the current owned display; pass --display or set DISPLAY")
    # Native author validation still uses the identical MjEditorDocument addon.
    # Only these graphical Controls use the default Godot editor physics: the
    # minimal MuJoCo backend does not implement the editor's probing shapes.
    config = project / "project.godot"
    old_config = config.read_text()
    new_config = old_config.replace('3d/physics_engine="MuJoCo"\n', '')
    if old_config != new_config:
        config.write_text(new_config)
        (args.out / "gui-editor-environment.json").write_text(json.dumps({
            "removed_setting": '3d/physics_engine="MuJoCo"',
            "headless_backend": "MuJoCo", "graphical_backend": "Godot default editor physics",
            "project_before": old_config, "project_graphical": new_config,
            "native_libraries": {k: v for k, v in hashes(project / "addons").items() if ".so" in k},
            "reason": "Pre-existing unsupported editor class-probing shape errors; no error suppression or native author compiler replacement"
        }, indent=2) + "\n")
    # Archive only this private project's restoration state before each process.
    layout = project / ".godot/editor"
    if layout.exists(): layout.rename(args.out / f"{name}-prior-editor-layout")
    folder = args.out / name
    folder.mkdir()
    log = args.out / f"{name}.log"
    command = [args.godot, "--path", str(project), "--editor", "--resolution", "1024x768", "--position", "0,0",
               "--", "--mj-tool-test=res://gui_probe.gd", f"--probe-dir={folder}"]
    gui_env = env | {"DISPLAY": args.display}
    started = time.time()
    with log.open("w") as stream:
        process = subprocess.Popen(command, env=gui_env, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        (folder / "pid").write_text(str(process.pid) + "\n")
        try:
            driver_command = [sys.executable, str(TESTS / "gui_actions.py"), "--pid", str(process.pid),
                              "--out", str(folder), "--display", args.display, "--stage", name]
            driver = subprocess.run(driver_command, env=gui_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=args.timeout)
            (folder / "driver.log").write_text(driver.stdout)
            assert driver.returncode == 0, driver.stdout
            request = folder / "request.tmp"
            request.write_text(json.dumps({"quit": True}))
            request.replace(folder / "request.json")
            code = process.wait(timeout=30)
        finally:
            if process.poll() is None:
                # Retire through the observer before escalating an owned test
                # failure, so normal engine shutdown still has a chance to run.
                request = folder / "request.tmp"
                request.write_text(json.dumps({"quit": True}))
                request.replace(folder / "request.json")
                try: process.wait(timeout=10)
                except subprocess.TimeoutExpired: pass
            retire(process)
    results[name] = {"command": command, "pid": process.pid, "started_unix": started,
                     "seconds": time.time() - started, "exit_code": code,
                     "report": json.loads((folder / "results.json").read_text()), "strict_log": audit(log, code)}
    assert results[name]["report"]["failed"] == 0
    (args.out / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    print(f"{name}: PASS", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT_BIN", "godot"))
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--display", default=os.environ.get("DISPLAY"))
    parser.add_argument("--addons-from", type=Path, help="explicit immutable addon bundle; defaults to workspace addons")
    parser.add_argument("--suite", choices=("all", "source", "editor", "gui", "lifecycle", "race", "retirement", "publication", "units"), default="all")
    parser.add_argument("--timeout", type=float, default=240)
    parser.add_argument("--prepare-only", action="store_true", help="stage files without invoking Godot")
    args = parser.parse_args()
    args.out = args.out.resolve()
    if args.out.exists() and any(args.out.iterdir()): parser.error("--out must be fresh and empty")
    args.out.mkdir(parents=True, exist_ok=True)
    addons = (args.addons_from or ROOT / "addons").resolve()
    if not addons.is_dir(): parser.error("--addons-from must contain the addon bundle")
    project, env = stage(args.out, addons)
    manifest = {"source_root": str(ROOT), "addon_source": str(addons),
                "input_kind": "explicit_frozen_bundle" if args.addons_from else "workspace",
                "godot": args.godot, "source_hashes": hashes(addons),
                "staged_hashes": hashes(project), "tests": hashes(TESTS), "display": args.display,
                "prepared_only": args.prepare_only}
    binary = Path(args.godot)
    if binary.is_file(): manifest["godot_sha256"] = digest(binary)
    (args.out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    if args.prepare_only:
        print(f"Prepared only; no Godot invocation: {project}")
        return
    version = subprocess.run([args.godot, "--version"], env=env, text=True, capture_output=True, timeout=20)
    assert version.returncode == 0 and "4.7.2.stable" in version.stdout, version.stdout + version.stderr
    manifest["godot_version"] = version.stdout.strip()
    (args.out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    results = {}
    if args.suite == "units":
        run_stage("units", ["--script", "res://unit_acceptance.gd"], args, project, env, results)
        assert hashes(project / "addons") == manifest["source_hashes"], "staged addon changed during acceptance"
        print(f"ACTUATOR UNIT PASS: {args.out}")
        return
    run_stage("import", ["--editor", "--import", "--frame-delay", "50"], args, project, env, results)
    # Editor symbols/global classes are available after import. The tools build
    # can parse @tool scripts without starting EditorNode; adding --editor to
    # --check-only leaks startup RIDs on the pinned engine's early-return path.
    for script in ("source_acceptance", "editor_acceptance", "race_acceptance", "publication_acceptance", "unit_acceptance", "gui_probe"):
        run_stage(f"parse_{script}", ["--check-only", "--script", f"res://{script}.gd"], args, project, env, results)
    if args.suite in {"lifecycle", "retirement"}:
        run_stage(args.suite, ["--editor", "--", "--mj-tool-test=res://editor_acceptance.gd", f"--actuator-{args.suite}-only"], args, project, env, results)
    elif args.suite not in {"race", "publication"}:
        run_stage("source", ["--script", "res://source_acceptance.gd"], args, project, env, results)
    if args.suite in {"all", "source"}:
        run_stage("units", ["--script", "res://unit_acceptance.gd"], args, project, env, results)
    if args.suite in {"all", "editor"}:
        run_stage("query", ["--script", "res://query_acceptance.gd"], args, project, env, results)
    if args.suite in {"all", "publication"}:
        run_stage("publication", ["--editor", "--", "--mj-tool-test=res://publication_acceptance.gd"], args, project, env, results)
    if args.suite in {"all", "editor"}:
        layout = project / ".godot/editor"
        if layout.exists(): layout.rename(args.out / "editor-prior-editor-layout")
        run_stage("editor", ["--editor", "--", "--mj-tool-test=res://editor_acceptance.gd"], args, project, env, results)
    if args.suite in {"all", "race"}:
        for mode in ("rename", "reparent", "pose"):
            layout = project / ".godot/editor"
            if layout.exists(): layout.rename(args.out / f"race-{mode}-prior-editor-layout")
            run_stage(f"race_{mode}", ["--editor", "--", "--mj-tool-test=res://race_acceptance.gd", f"--race-case={mode}", f"--race-report={args.out}/race-{mode}.json"], args, project, env, results)
    if args.suite in {"all", "gui"}:
        gui_stage("gui", args, project, env, results)
        gui_stage("gui_reopen", args, project, env, results)
    # The staged native/source identity must stay pinned throughout every stage.
    final = hashes(project / "addons")
    assert final == manifest["source_hashes"], "staged addon changed during acceptance"
    print(f"ACTUATOR AUTHORING PASS: {args.out}")


if __name__ == "__main__":
    main()
