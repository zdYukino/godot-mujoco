#!/usr/bin/env python3
"""Ordinary F5/Inspector input delivered only to the owned editor X11 Window."""
import argparse
import ctypes
import json
import os
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "node_authoring"))
from desktop import Desktop, X, XEvent, MouseEvent, WindowAttributes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", required=True, type=int)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--project", required=True, type=Path)
    parser.add_argument("--display", required=True)
    args = parser.parse_args()
    checks = []
    evidence = {}

    def check(ok, label):
        checks.append({"name": label, "passed": bool(ok)})
        assert ok, label

    def read(path):
        try:
            return json.loads(path.read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            return {}

    def state():
        return read(args.out / "state.json")

    def game():
        return read(args.out / "game/game-state.json")

    def wait(condition, label, seconds=45):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            os.kill(args.pid, 0)
            log = args.out.parent / "gui.log"
            if log.exists() and "SCRIPT ERROR:" in log.read_text(errors="replace"):
                raise AssertionError("real editor script failure; see " + str(log))
            value = state()
            if condition(value):
                return value
            time.sleep(.1)
        (args.out / "timeout-state.json").write_text(json.dumps({"editor": state(), "game": game()}, indent=2))
        raise AssertionError(label)

    def request(**value):
        token = str(time.monotonic_ns())
        value["id"] = token
        temporary = args.out / "request.tmp"
        temporary.write_text(json.dumps(value))
        temporary.replace(args.out / "request.json")
        wait(lambda s: s.get("completed_request") == token, "read-only observer operation completes")

    wait(lambda s: len(s.get("models", [])) == 2 and all(m["ready"] and not m["pending"] and not m["error"] for m in s["models"]),
         "actual editor validates both saved source instances")
    desktop = Desktop(args.pid, args.display)
    desktop.focus()

    def key(name, ctrl=False, shift=False, target=None):
        code = X.XKeysymToKeycode(desktop.d, X.XStringToKeysym(name.encode()))
        modifiers = (4 if ctrl else 0) | (1 if shift else 0)
        main_window = next(window["native"] for window in state()["windows"] if window["id"] == 0)
        window = target or main_window
        attributes = WindowAttributes()
        assert X.XGetWindowAttributes(desktop.d, window, ctypes.byref(attributes)) and attributes.map_state == 2, "owned Window is mapped"
        assert window == main_window or desktop.window_pid(window) == args.pid, "keyboard target belongs to the explicitly owned editor"
        X.XSetInputFocus(desktop.d, window, 2, 0)
        X.XSync(desktop.d, 0)
        for kind, mask in ((2, 1), (3, 2)):
            event = XEvent()
            event.mouse = MouseEvent(kind, 0, 1, desktop.d, window, desktop.root, 0, 0, 0, 0, 0, 0, modifiers, code, 1)
            X.XSendEvent(desktop.d, window, 0, mask, ctypes.byref(event))
            X.XSync(desktop.d, 0)
            with (args.out / "os-input.jsonl").open("a") as trace:
                trace.write(json.dumps({"kind": "key", "name": name, "event": kind, "window": window, "pid": args.pid}) + "\n")
            time.sleep(.08)

    def click(rect):
        with (args.out / "os-input.jsonl").open("a") as trace:
            trace.write(json.dumps({"kind": "mouse", "rect": rect, "pid": args.pid}) + "\n")
        desktop.window_click(rect)

    def row(path):
        request(scroll_path=path)

        def item(s):
            return next((r for r in s.get("rows", []) if r.get("path", [])[-len(path):] == path), None)

        def visible(s):
            value = item(s)
            if not value:
                return False
            x, y, width, height = value["rect"]
            tx, ty, tw, th = value["tree_rect"]
            return tx <= x + min(width / 2, 100) < tx + tw and ty <= y + height / 2 < ty + th

        wait(visible, "SceneTree row is actually visible: " + str(path))
        if not item(state())["selected"]:
            click(item(state())["rect"])
        wait(lambda s: bool(item(s) and item(s)["selected"]), "ordinary SceneTree selection: " + str(path))

    def form(s=None):
        return (s or state())["forms"][0]

    def live(s=None):
        return form(s)["live"]

    def select_model(label):
        row([label, "Actuators"])
        wait(lambda s: len(s.get("forms", [])) == 1 and any(c["model"] == label and c["path"] in s["selected"] for c in s["collections"]),
             "one selected collection owns the live details: " + label)
        if not form()["controls"]["actuator_list"]["visible"]:
            inspector = next(c for c in state()["controls"] if c.get("text") in ("Inspector", "检查器"))
            click(inspector["rect"])
        wait(lambda s: len(s.get("forms", [])) == 1 and form(s)["controls"]["actuator_list"]["visible"],
             "the selected model's actuator list is visible in the Inspector: " + label)
        source = next(m for m in state()["models"] if m["name"] == label)
        identity = next(r["id"] for r in source["actuators"] if r["attrs"].get("name") == "motor_h")
        select(identity)
        return identity

    def select(identity):
        request(scroll_control=form()["controls"]["actuator_list"]["name"])
        index = next(i for i, item in enumerate(form()["items"]) if item["id"] == identity)
        value = form()["items"][index]
        x, y, width, height = form()["controls"]["actuator_list"]["rect"]
        rx, ry, rw, rh = value["rect"]
        if x <= rx and y <= ry and rx + rw <= x + width and ry + rh <= y + height:
            click(value["rect"])
        else:
            click([x + 4, y + 4, max(2, width - 16), min(18, height - 8)])
            key("Home")
            for _ in range(index):
                key("Down")
        wait(lambda s: form(s)["binding"]["bound_id"] == identity and live(s)["source_id"] == identity, "actual list selects the source-bound detail")

    def control(which):
        request(scroll_control=live()["controls"][which]["name"])
        wait(lambda s: bool(live(s)["controls"][which]["visible"]), "live control is visible")
        return live()["controls"][which]

    def text(value):
        item = control("value_edit")
        click(item["rect"])
        wait(lambda s: live(s)["controls"]["value_edit"]["focus"], "ordinary click focuses the live value editor", 10)
        key("a", ctrl=True)
        key("BackSpace")
        for character in value:
            key({".": "period", "-": "minus"}.get(character, character))
        wait(lambda s: live(s)["controls"]["value_edit"]["text"] == value, "ordinary keys enter the exact live value draft", 10)
        key("Return")

    def actual_control(model, label="motor_h"):
        return next(m for m in game()["models"] if m["name"] == model)["state"]["controls"][label]

    def fingerprint():
        value = state()
        return {"sources": [(m["name"], m["source_digest"], m["initial_controls"], m["compiler_requests"], m["candidate_requests"]) for m in value["models"]],
                "history": value["history"]}

    def shot(label):
        request(capture=label + ".png")
        (args.out / (label + ".json")).write_text(json.dumps({"editor": state(), "game": game()}, indent=2) + "\n")

    def game_ready(s=None):
        value = game()
        return bool(value.get("ready") and value.get("connected") and value.get("info", {}).get("compile_status") == "ready"
                    and len(value.get("models", [])) == 2 and all(m["binding"].get("ready") for m in value["models"]))

    def auxiliary(operation, count=1):
        token = str(time.monotonic_ns())
        packet = {"sequence": token, "operation": operation, "count": count}
        path = args.out / "game/game-request.tmp"
        path.write_text(json.dumps(packet))
        path.replace(path.with_name("game-request.json"))
        wait(lambda s: token in game().get("commands", {}), "auxiliary simulation command completes " + operation)
        result = game()["commands"][token]
        check(result.get("success"), "actual simulation " + operation + " success")
        return result

    try:
        select_model("First")
        check(not live()["controls"]["value_edit"]["editable"] and live()["confirmed_value"] is None, "stopped Inspector retains design editing with no live value")
        initial = fingerprint()
        editor_provider = (state()["editor_physics_setting"], state()["editor_checked_native_api"])
        evidence["editor_provider_at_start"] = editor_provider
        check(editor_provider == ("MuJoCo", True), "real editor starts with the selected native MuJoCo provider")
        evidence["on_disk_runtime_config"] = (args.project / "project.godot").read_text()
        check('3d/physics_engine="MuJoCo"' in evidence["on_disk_runtime_config"], "on-disk project selects MuJoCo for ordinary F5")
        key("F5")
        wait(game_ready, "ordinary F5 starts the actual MuJoCo game and production debugger handshake", 90)
        wait(lambda s: len(s["runtime_targets"]) == 2 and live(s)["controls"]["value_edit"]["editable"] and live(s)["confirmed_value"] is not None,
             "production debugger read confirms selected runtime instance")
        first_pid = game()["pid"]
        evidence["first_run_pid"] = first_pid
        check(all(m["binding"]["identity"]["space_id"] > 0 and m["binding"]["identity"]["object_id"] > 0 for m in game()["models"]),
              "spawned game advertises actual committed MuJoCo native bindings")
        check(abs(actual_control("First") - .1) <= 1e-12 and abs(actual_control("Second") - .1) <= 1e-12, "both actual instances begin from saved initial control")
        slider = control("control_slider")
        check(slider["visible"] and slider["min"] == -1 and slider["max"] == 1, "native confirmed control limits expose the bounded slider")
        x, y, width, height = slider["rect"]
        click([x + width * .63, y, 2, height])
        wait(lambda s: live(s)["last_result"].get("success") and live(s)["write_request"] == 0
             and abs(actual_control("First") - float(live(s)["confirmed_value"])) <= 1e-12
             and abs(actual_control("First") - .1) > .01, "ordinary native slider click reaches the production acknowledged control route")
        check(abs(actual_control("Second") - .1) <= 1e-12 and fingerprint() == initial, "slider changes only the chosen runtime instance and creates no source/history/compiler work")
        text("0.31")
        wait(lambda s: live(s)["last_result"].get("success") and abs(float(live(s)["confirmed_value"]) - .31) <= 1e-12
             and abs(actual_control("First") - .31) <= 1e-12, "ordinary selected-detail Enter is acknowledged by native First")
        check(abs(actual_control("Second") - .1) <= 1e-12 and all(m["edit_request"] == 0 for m in game()["models"]),
              "First live edit leaves same-name Second control and preset pending untouched")
        check(fingerprint() == initial, "live control/readback changes no source, initial value, Undo or editor compile count")
        shot("first-live-ack")
        select_model("Second")
        wait(lambda s: live(s)["controls"]["value_edit"]["editable"] and live(s)["confirmed_value"] is not None, "Second selected detail binds its own confirmed state")
        text("-0.27")
        wait(lambda s: live(s)["last_result"].get("success") and abs(float(live(s)["confirmed_value"]) + .27) <= 1e-12
             and abs(actual_control("Second") + .27) <= 1e-12, "ordinary same-name Second control has its own native acknowledgement")
        check(abs(actual_control("First") - .31) <= 1e-12, "Second live edit cannot write First")
        text("1000000")
        wait(lambda s: live(s)["last_result"] and not live(s)["last_result"].get("success", True)
             and bool(live(s)["controls"]["status_label"].get("text")), "out-of-range control receives explicit native rejection feedback")
        check(abs(actual_control("Second") + .27) <= 1e-12 and abs(float(live()["confirmed_value"]) + .27) <= 1e-12,
              "rejected GUI control leaves actual and confirmed values unchanged")
        shot("second-live-refusal")
        check(game()["info"]["paused"], "fixture remains paused while applying temporary controls")
        before_step = game()["info"]["time"]
        auxiliary("step", 3)
        check(abs(game()["info"]["time"] - before_step - .006) <= 1e-10 and abs(actual_control("First") - .31) <= 1e-12
              and abs(actual_control("Second") + .27) <= 1e-12, "actual exact stepping while paused retains both temporary instance controls")
        check(fingerprint() == initial, "pause/step/readback preserve saved source and one existing history")
        row(["First"])
        wait(lambda s: not s.get("forms") and not s["actuator_requests"], "selecting an ordinary model retires selected-only live reads")
        shot("ordinary-node-no-live-details")
        select_model("Second")
        wait(lambda s: live(s)["controls"]["value_edit"]["editable"] and live(s)["confirmed_value"] is not None, "reselected aggregate resumes one bounded detail subscription")
        key("F8")
        wait(lambda s: not s["playing"] and not s["debugger_worlds"] and not s["runtime_targets"] and not s["actuator_requests"], "ordinary F8 stop clears production debugger lifetimes")
        wait(lambda s: live(s)["confirmed_value"] is None and not live(s)["controls"]["value_edit"]["editable"], "stop removes temporary value from selected detail")
        check(fingerprint() == initial, "stopping never writes temporary controls into saved design")
        shot("stopped-cleared-details")
        key("F5")
        wait(lambda s: game_ready(s) and game()["pid"] != first_pid, "ordinary F5 restart creates a fresh actual game process", 90)
        wait(lambda s: live(s)["controls"]["value_edit"]["editable"] and live(s)["confirmed_value"] is not None, "restart rebinds current source to a new live instance")
        check(abs(actual_control("First") - .1) <= 1e-12 and abs(actual_control("Second") - .1) <= 1e-12
              and abs(float(live()["confirmed_value"]) - .1) <= 1e-12, "F5 restart restores authored initial values for both instances and confirmed detail")
        check(fingerprint() == initial and game()["info"].get("warning_count", 0) == 0, "full GUI lifecycle retains source/history/compiler state and introduces no native warning")
        shot("restart-saved-initial")
        key("F8")
        wait(lambda s: not s["playing"] and not s["debugger_worlds"] and not s["actuator_requests"], "final ordinary stop leaves no debugger control subscription")
        evidence["final_editor"] = state()
        evidence["final_game"] = game()
    except BaseException:
        try:
            shot("failure")
        except BaseException:
            pass
        raise
    finally:
        report = {"checks": checks, "failed": sum(not check["passed"] for check in checks), "evidence": evidence}
        (args.out / "results.json").write_text(json.dumps(report, indent=2) + "\n")
    print("ACTUATOR LIVE GUI PASS", len(checks), "checks")


if __name__ == "__main__":
    main()
