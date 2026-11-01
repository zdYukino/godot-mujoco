#!/usr/bin/env python3
"""Identity-safe actuator control acceptance with immutable isolated inputs."""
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
TESTS = ROOT / "tests/actuator_live_controls"
BAD_LOG = ("SCRIPT ERROR:", "ERROR:", "leaked", "still in use at exit", "signal 11")


def digest(path):
    with path.open("rb") as source:
        result = hashlib.sha256()
        for block in iter(lambda: source.read(1024 * 1024), b""):
            result.update(block)
        return result.hexdigest()


def hashes(folder):
    return {str(path.relative_to(folder)): digest(path) for path in sorted(folder.rglob("*"))
            if path.is_file() and "__pycache__" not in path.parts}


def save(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n")


def retire(process):
    """Stop only the exact process group created by this runner."""
    if process.poll() is not None:
        return
    os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=10)


def audit(log, code, marker=None):
    content = log.read_text(errors="replace")
    assert code == 0, f"{log}: exit {code}\n{content[-7000:]}"
    assert not any(token in content for token in BAD_LOG), f"{log}: strict failure\n{content[-7000:]}"
    if not marker:
        return {"strict_log": "pass"}
    rows = [json.loads(line[len(marker):]) for line in content.splitlines() if line.startswith(marker)]
    assert len(rows) == 1, f"{log}: expected one result {marker}"
    result = rows[0]
    assert result["failed"] == 0, result
    checks = result.get("checks", result.get("passed", 0))
    assert checks if isinstance(checks, int) else checks and all(item["passed"] for item in checks)
    return result


def process(name, command, args, env, results, marker=None, timeout=None):
    log = args.out / (name + ".log")
    started = time.monotonic()
    results[name] = {"command": command, "status": "running"}
    save(args.out / "results.json", results)
    with log.open("w") as stream:
        child = subprocess.Popen(command, env=env, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        results[name]["pid"] = child.pid
        try:
            deadline = time.monotonic() + (timeout or args.timeout)
            while child.poll() is None:
                if time.monotonic() >= deadline:
                    raise subprocess.TimeoutExpired(command, timeout or args.timeout)
                if "SCRIPT ERROR:" in log.read_text(errors="replace"):
                    raise AssertionError(f"{name}: script failure; see {log}")
                time.sleep(.1)
        finally:
            retire(child)
            results[name].update(seconds=time.monotonic() - started, exit_code=child.returncode,
                                 log_sha256=digest(log), status="completed" if child.returncode == 0 else "failed")
            save(args.out / "results.json", results)
    result = audit(log, child.returncode, marker)
    results[name]["report"] = result
    save(args.out / "results.json", results)
    print(name + ": PASS", flush=True)
    return result


def stage(args, addon_source):
    before = hashes(addon_source)
    project = args.out / "project"
    project.mkdir()
    shutil.copytree(addon_source, project / "addons")
    assert hashes(project / "addons") == before, "copy does not match source addon map"
    assert hashes(addon_source) == before, "source addon changed while staging"
    if args.native_from:
        for kind, target in (("addon", "addons/godot_mujoco/bin"),
                             ("native_view", "addons/godot_mujoco/native_view/bin")):
            source = args.native_from / kind
            assert source.is_dir(), "missing private native output: " + str(source)
            shutil.copytree(source, project / target, dirs_exist_ok=True)
    args.test_source = args.out / "test-source/actuator_live_controls"
    test_before = hashes(TESTS)
    shutil.copytree(TESTS, args.test_source, ignore=shutil.ignore_patterns("__pycache__"))
    assert hashes(args.test_source) == test_before and hashes(TESTS) == test_before, "test source changed while freezing"
    desktop = args.test_source.parent / "node_authoring"
    desktop.mkdir()
    shutil.copyfile(ROOT / "tests/node_authoring/desktop.py", desktop / "desktop.py")
    for path in args.test_source.iterdir():
        if path.suffix in {".gd", ".godot", ".tscn"}:
            shutil.copyfile(path, project / path.name)
    for source, name in ((ROOT / "tests/node_authoring/gui_probe.gd", "author_gui_probe.gd"),
                         (ROOT / "tests/actuator_authoring/gui_probe.gd", "actuator_authoring_gui_probe.gd")):
        shutil.copyfile(source, project / name)
    env = os.environ.copy()
    env["GMJ_TEST_PYTHON"] = sys.executable
    for key in ("XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME"):
        folder = args.out / key.lower()
        folder.mkdir()
        env[key] = str(folder)
    env["LD_LIBRARY_PATH"] = str(project / "addons/godot_mujoco/bin") + (":" + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
    return project, env, before


def gui(args, project, env, results):
    assert args.display, "GUI requires an explicitly leased --display"
    config = project / "project.godot"
    runtime_config = config.read_text()
    editor_config = runtime_config.replace('3d/physics_engine="MuJoCo"\n', "")
    config.write_text(editor_config)
    save(args.out / "gui-editor-environment.json", {
        "reason": "Pinned minimal provider does not implement generic editor class probing; game retains actual MuJoCo authority",
        "editor_config": editor_config, "runtime_config": runtime_config,
        "runtime_config_restore": "driver restores the isolated file after editor startup and before ordinary F5; already loaded editor keeps its default physics provider"})
    prior_layout = project / ".godot/editor"
    if prior_layout.exists():
        prior_layout.rename(args.out / "gui-prior-editor-layout")
    folder = args.out / "gui"
    folder.mkdir()
    channel = folder / "game"
    channel.mkdir()
    live_env = env | {"DISPLAY": args.display, "GMJ_ACTUATOR_LIVE_CHANNEL": str(channel)}
    command = [args.godot, "--path", str(project), "--editor", "--resolution", "1024x768", "--position", "0,0",
               "--", "--mj-tool-test=res://gui_probe.gd", "--probe-dir=" + str(folder)]
    log = args.out / "gui.log"
    started = time.monotonic()
    with log.open("w") as stream:
        child = subprocess.Popen(command, env=live_env, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        results["gui"] = {"command": command, "pid": child.pid, "status": "running"}
        save(args.out / "results.json", results)
        try:
            driver = [sys.executable, str(args.test_source / "gui_actions.py"), "--pid", str(child.pid),
                      "--out", str(folder), "--project", str(project), "--display", args.display]
            driven = subprocess.run(driver, env=live_env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=args.timeout)
            (folder / "driver.log").write_text(driven.stdout)
            assert driven.returncode == 0, driven.stdout
            save(folder / "request.tmp", {"quit": True})
            (folder / "request.tmp").replace(folder / "request.json")
            child.wait(timeout=30)
        finally:
            if child.poll() is None:
                save(folder / "request.tmp", {"quit": True})
                (folder / "request.tmp").replace(folder / "request.json")
                try:
                    child.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    pass
            retire(child)
            config.write_text(runtime_config)
            results["gui"].update(exit_code=child.returncode, seconds=time.monotonic() - started,
                                  log_sha256=digest(log), status="completed" if child.returncode == 0 else "failed")
            save(args.out / "results.json", results)
    audit(log, child.returncode)
    result = json.loads((folder / "results.json").read_text())
    assert result["failed"] == 0 and result["checks"], result
    results["gui"]["report"] = result
    save(args.out / "results.json", results)
    print("gui: PASS", flush=True)


def compatibility(args, addons, env, results):
    for suite in ("control_presets", "runtime_presets", "typed_control"):
        output = args.out / suite
        project = output / "project"
        project.mkdir(parents=True)
        shutil.copytree(ROOT / "tests" / suite, project, dirs_exist_ok=True)
        shutil.copytree(addons, project / "addons")
        local_env = env.copy()
        for key in ("XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME"):
            folder = output / key.lower()
            folder.mkdir()
            local_env[key] = str(folder)
        local_env["LD_LIBRARY_PATH"] = str(project / "addons/godot_mujoco/bin")
        godot = [args.godot, "--headless", "--path", str(project)]
        process(suite + "_import", godot + ["--editor", "--import", "--frame-delay", "50"], args, local_env, results)
        if suite == "control_presets":
            result_file = output / "preset-results.json"
            process(suite, godot + ["--editor", "--", "--mj-author-presets-test", "--report=" + str(result_file)], args, local_env, results)
            report = json.loads(result_file.read_text())
            assert report["failed"] == 0 and report["passed"] > 0, report
            results[suite]["report"] = report
        else:
            process(suite + "_prepare", godot + ["--script", "res://prepare.gd"], args, local_env, results)
            if suite == "typed_control":
                process(suite + "_build", ["dotnet", "build", str(project / "TypedControl.csproj"), "-c", "Debug"], args, local_env, results)
                process(suite, godot + ["res://TypedControl.tscn"], args, local_env, results, "TYPED_CONTROL_RESULT ")
            else:
                process(suite, godot + ["--script", "res://acceptance.gd"], args, local_env, results, "RUNTIME_PRESET_RESULT ")
        assert hashes(project / "addons") == hashes(addons), suite + " altered staged addon bytes"
        save(args.out / "results.json", results)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT_BIN", "godot"))
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--addons-from", type=Path)
    parser.add_argument("--native-from", type=Path)
    parser.add_argument("--display", default=os.environ.get("DISPLAY"))
    parser.add_argument("--suite", choices=("all", "headless", "runtime", "protocol", "transport", "ownership", "ui", "gui", "compat"), default="all")
    parser.add_argument("--timeout", type=float, default=300)
    parser.add_argument("--prepare-only", action="store_true")
    args = parser.parse_args()
    args.out = args.out.resolve()
    assert not args.out.exists() or not any(args.out.iterdir()), "--out must be fresh"
    args.out.mkdir(parents=True, exist_ok=True)
    if args.native_from:
        args.native_from = args.native_from.resolve()
    source = (args.addons_from or ROOT / "addons").resolve()
    project, env, source_before = stage(args, source)
    manifest = {"source_root": str(ROOT), "addon_source": str(source), "source_hashes": source_before,
                "staged_addon_hashes": hashes(project / "addons"), "test_hashes": hashes(TESTS),
                "helper_hashes": {str(path.relative_to(ROOT)): digest(path) for path in
                                  (ROOT / "tests/node_authoring/gui_probe.gd", ROOT / "tests/actuator_authoring/gui_probe.gd", ROOT / "tests/node_authoring/desktop.py")},
                "native_from": str(args.native_from) if args.native_from else None,
                "native_hashes": hashes(args.native_from) if args.native_from else None,
                "godot": args.godot, "godot_sha256": digest(Path(args.godot).resolve()) if Path(args.godot).is_file() else None,
                "suite": args.suite, "prepared_only": args.prepare_only}
    save(args.out / "manifest.json", manifest)
    if args.prepare_only:
        print("Prepared; no engine launched: " + str(project))
        return
    version = subprocess.run([args.godot, "--version"], env=env, text=True, capture_output=True, timeout=20)
    assert version.returncode == 0 and "4.7.2.stable" in version.stdout, version.stdout + version.stderr
    manifest["godot_version"] = version.stdout.strip()
    save(args.out / "manifest.json", manifest)
    results = {}
    godot = [args.godot, "--headless", "--path", str(project)]
    process("import", godot + ["--editor", "--import", "--frame-delay", "50"], args, env, results)
    for name in ("fixtures", "prepare", "protocol_acceptance", "runtime_acceptance", "transport_acceptance", "ownership_acceptance", "ui_acceptance", "gui_probe", "runtime_observer"):
        process("parse_" + name, godot + ["--check-only", "--script", "res://" + name + ".gd"], args, env, results)
    if args.suite in {"all", "headless", "protocol", "transport"}:
        process("protocol", godot + ["--script", "res://protocol_acceptance.gd"], args, env, results, "ACTUATOR_LIVE_PROTOCOL_RESULT ")
    if args.suite in {"all", "headless", "runtime", "transport", "ownership", "gui"}:
        process("prepare", godot + ["--script", "res://prepare.gd"], args, env, results, "ACTUATOR_LIVE_PREPARE_RESULT ")
    if args.suite in {"all", "headless", "runtime"}:
        process("runtime", godot + ["--script", "res://runtime_acceptance.gd"], args, env, results, "ACTUATOR_LIVE_RUNTIME_RESULT ")
    if args.suite in {"all", "headless", "transport"}:
        process("transport", godot + ["--script", "res://transport_acceptance.gd"], args, env, results, "ACTUATOR_LIVE_TRANSPORT_RESULT ")
    if args.suite in {"all", "headless", "ownership"}:
        process("ownership", godot + ["--script", "res://ownership_acceptance.gd"], args, env, results, "ACTUATOR_LIVE_OWNERSHIP_RESULT ")
    if args.suite in {"all", "headless", "ui"}:
        process("ui", godot + ["--editor", "--", "--mj-tool-test=res://ui_acceptance.gd"], args, env, results, "ACTUATOR_LIVE_UI_RESULT ")
    if args.suite in {"all", "gui"}:
        gui(args, project, env, results)
    if args.suite in {"all", "compat"}:
        compatibility(args, project / "addons", env, results)
    final = hashes(project / "addons")
    original = manifest["staged_addon_hashes"]
    assert all(final.get(key) == value for key, value in original.items()), "pre-existing frozen addon bytes changed"
    additions = {key: value for key, value in final.items() if key not in original}
    assert all((key.endswith(".gd.uid") and (project / "addons" / key.removesuffix(".uid")).is_file())
               or (key.endswith(".svg.import") and (project / "addons" / key.removesuffix(".import")).is_file())
               for key in additions), "unexpected addon generation: " + str(additions)
    manifest["generated_uid_hashes"] = additions
    manifest["final_addon_hashes"] = final
    manifest["frozen_test_source"] = str(args.test_source)
    assert hashes(args.test_source) == manifest["test_hashes"], "frozen tests changed during execution"
    save(args.out / "manifest.json", manifest)
    print("ACTUATOR LIVE PASS: " + str(args.out), flush=True)


if __name__ == "__main__":
    main()
