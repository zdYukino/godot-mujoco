#!/usr/bin/env python3
"""Actual PID-scoped X11 keyboard/mouse probes; no author setters or commands."""
import argparse
import ctypes
import json
import os
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "node_authoring"))
from desktop import Desktop, X, XEvent, MouseEvent, WindowAttributes


def axis_inside(rect, bounds, axis):
    start, length = rect[axis], rect[axis + 2]
    return bounds[axis] <= start < start + length <= bounds[axis] + bounds[axis + 2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", required=True, type=int)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--display", required=True)
    parser.add_argument("--stage", choices=("gui", "gui_reopen"), required=True)
    args = parser.parse_args()
    checks = []

    def check(ok, label):
        checks.append({"name": label, "passed": bool(ok)})
        assert ok, label

    def state():
        try: return json.loads((args.out / "state.json").read_text())
        except (FileNotFoundError, json.JSONDecodeError): return {}

    def wait(condition, label, seconds=40):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            os.kill(args.pid, 0)
            log = args.out.parent / (args.stage + ".log")
            if log.exists() and "SCRIPT ERROR:" in log.read_text(errors="replace"):
                raise AssertionError("Graphical script failed; see " + str(log))
            value = state()
            if condition(value): return value
            time.sleep(.15)
        (args.out / "timeout-state.json").write_text(json.dumps(state(), indent=2))
        raise AssertionError(label + "; see timeout-state.json")

    wait(lambda s: s.get("models"), "graphical editor opens the source fixture")
    desktop = Desktop(args.pid, args.display)
    desktop.focus()

    def key(name, ctrl=False, shift=False, target=None):
        # Enter can destroy a native PopupMenu on press. Resolve the live owned
        # window again for release, as normal native focus routing does.
        code = X.XKeysymToKeycode(desktop.d, X.XStringToKeysym(name.encode()))
        modifiers = (4 if ctrl else 0) | (1 if shift else 0)
        for kind, mask in ((2, 1), (3, 2)):
            main = next(w["native"] for w in state()["windows"] if w["id"] == 0)
            expected = {main, target} if target else {main}
            candidates = []
            stack = desktop.children(desktop.root)
            while stack:
                window = stack.pop(); stack.extend(desktop.children(window))
                attributes = WindowAttributes()
                if window in expected and X.XGetWindowAttributes(desktop.d, window, ctypes.byref(attributes)) and attributes.map_state == 2:
                    candidates.append(window)
            assert candidates, "No mapped window owned by the test editor PID"
            window = target if target in candidates else main
            X.XSetInputFocus(desktop.d, window, 2, 0); X.XSync(desktop.d, 0)
            with (args.out / "key-events.jsonl").open("a") as trace:
                trace.write(json.dumps({"key":name, "kind":kind, "window":window, "expected":list(expected), "candidates":candidates, "godot_windows":state().get("windows", []), "binding":form().get("binding") if state().get("forms") else None}) + "\n")
            event = XEvent()
            event.mouse = MouseEvent(kind, 0, 1, desktop.d, window, desktop.root, 0, 0, 0, 0, 0, 0, modifiers, code, 1)
            X.XSendEvent(desktop.d, window, 0, mask, ctypes.byref(event)); X.XSync(desktop.d, 0)
            time.sleep(.08)

    def model(s=None): return (s or state())["models"][0]
    def form(s=None): return (s or state())["forms"][0]
    def records(s=None): return model(s)["actuators"]
    def named(name, s=None): return next(r for r in records(s) if r["attrs"].get("name") == name)
    def accepted(s): return bool(s.get("models")) and all(m["ready"] and not m["pending"] and not m["validation_error"] for m in s["models"])
    def fingerprint(s=None):
        value = s or state()
        return (model(value)["author_digest"], value["history"]["version"], model(value)["compiler_requests"], model(value)["candidate_requests"])

    def request(**value):
        if "input" in value:
            with (args.out / "godot-input-events.jsonl").open("a") as trace:
                trace.write(json.dumps({"pid":args.pid, "method":"existing window-scoped Input.parse_input_event adapter", "events":value["input"], "focus":state().get("focus"), "windows":state().get("windows")}) + "\n")
        token = str(time.monotonic_ns())
        value["id"] = token
        temp = args.out / "request.tmp"
        temp.write_text(json.dumps(value)); temp.replace(args.out / "request.json")
        wait(lambda s: s.get("completed_request") == token, "observer request completes")

    def shot(name):
        request(capture=name + ".png")
        (args.out / (name + ".json")).write_text(json.dumps(state(), indent=2) + "\n")

    def click(rect):
        desktop.window_click(rect)

    def row(name):
        request(scroll=name)
        match = wait(lambda s: next((r for r in s.get("rows", []) if r["text"] == name), None), "scene-tree row exists: " + name)
        if name not in match.get("selected", []) or match.get("focus", {}).get("class") != "Tree":
            click(next(r["rect"] for r in match["rows"] if r["text"] == name))
            time.sleep(.75)
        # A second click on the selected label can open Tree's separate native
        # inline-name editor. Its viewport focus differs from the main Tree.
        for window in state()["windows"]:
            if window["id"] != 0 and window.get("focus_owner", {}).get("class") == "LineEdit":
                key("Escape", target=window["native"])
        wait(lambda s: all(w["id"] == 0 or w.get("focus_owner", {}).get("class") != "LineEdit" for w in s["windows"]), "inline SceneTree name draft is closed")
        wait(lambda s: name in s.get("selected", []) and s.get("focus", {}).get("class") == "Tree", "actual SceneTree receives focus: " + name)

    def visible(getter):
        for _ in range(8):
            item = getter()
            inspector = state()["inspector_rect"]
            if item.get("visible", True) and axis_inside(item["rect"], inspector, 1):
                return item
            request(scroll_control=item["name"])
            time.sleep(.3)
        raise AssertionError("rendered control cannot be scrolled into the narrow Inspector: " + str(getter()))

    def control(key): return visible(lambda: form()["controls"][key])
    def field(key): return visible(lambda: form()["fields"][key])
    def extra(name): return visible(lambda: next(c for c in form()["extra"] if c["name"] == name))
    def button(key): click(control(key)["rect"])
    def extra_button(name): click(extra(name)["rect"])
    def text(item, value, submit=True):
        click(item["rect"]); key("a", ctrl=True)
        mapping = {".": "period", "-": "minus", " ": "space", "/": "slash"}
        for char in value:
            key("minus", shift=True) if char == "_" else key(mapping.get(char, char))
        if not value: key("BackSpace")
        if submit: key("Return")
        time.sleep(.3)

    def select(identity):
        # The list remains the exact selector when display labels overlap.
        for _ in range(30):
            observation = state()
            current = form(observation)
            item = next(i for i in current["items"] if i["id"] == identity)
            roster = current["controls"]["actuator_list"]
            if (roster["visible"] and axis_inside(item["rect"], roster["rect"], 1)
                    and axis_inside(item["rect"], observation["inspector_rect"], 1)):
                click(item["rect"]); break
            request(scroll_control=roster["name"])
        else:
            raise AssertionError("rendered actuator row cannot be scrolled into the Inspector: " + identity)
        wait(lambda s: s.get("collections") and s["collections"][0]["selected_id"] == identity, "list selects the stable source identity")

    def option(item, index):
        click(item["rect"])
        def current_option(s=None):
            current = form(s)
            controls = list(current["controls"].values()) + list(current["fields"].values()) + current["extra"]
            return next(c for c in controls if c["name"] == item["name"])
        wait(lambda s: current_option(s).get("popup_visible"), "native option menu opens: " + item["name"], 5)
        time.sleep(.65)
        check(current_option().get("popup_visible"), "native option popup survives unchanged periodic detail reads: " + item["name"])
        if item["name"] == "ActuatorJoint": shot("03-joint-popup")
        native_menu = current_option()["popup_native"]
        # PopupMenu does not promise Home will focus its first item. Observe its
        # actual focus and use the ordinary arrow actions from that position.
        if current_option()["popup_focused"] < 0:
            key("Down", target=native_menu)
            wait(lambda s: current_option(s)["popup_focused"] >= 0, "native popup receives arrow focus", 5)
        for _ in range(len(item["items"]) + 2):
            focused = current_option()["popup_focused"]
            if focused == index: break
            key("Down" if focused < index else "Up", target=native_menu)
            wait(lambda s: current_option(s)["popup_focused"] != focused, "native popup focus moves", 5)
        check(current_option()["popup_focused"] == index, "native popup focuses the requested row: " + item["name"])
        key("Return", target=native_menu); time.sleep(.4)

    def settled(label): return wait(accepted, label)
    def history_count(): return state()["history"]["count"]

    def native_collection_action(action):
        row(state()["collections"][0]["name"])
        before = model()["author_digest"]
        initial = model()["initial_controls"].copy()
        previous_action = state()["history"]["action"]
        version = state()["history"]["version"]
        key("d", ctrl=True) if action == "duplicate" else key("Delete")
        transition = wait(lambda s: s["history"]["version"] != version or s.get("dialogs"), "native SceneTree " + action + " is received")
        if transition.get("dialogs"):
            dialog = transition["dialogs"][0]
            check(dialog["title"] not in ("确认关联对象修改", "删除关联对象"), "collection presentation delete never requests source-dependency consent")
            click(dialog["ok"])
        wait(lambda s: accepted(s) and s["history"]["version"] != version and len(s["collections"]) == 1, "native SceneTree " + action + " normalizes")
        check(model()["author_digest"] == before and model()["initial_controls"] == initial, "native SceneTree " + action + " preserves source roster and initial controls")
        for redo in (False, True):
            row(state()["collections"][0]["name"])
            shot("native-" + action + ("-before-redo" if redo else "-before-undo"))
            version = state()["history"]["version"]
            key("z", ctrl=True, shift=redo)
            target_action = previous_action + (1 if redo else 0)
            wait(lambda s: accepted(s) and s["history"]["version"] != version and s["history"]["action"] == target_action and len(s["collections"]) == 1, "native " + action + (" Redo" if redo else " Undo") + " normalizes")
            collection = state()["collections"][0]
            check(model()["author_digest"] == before and model()["initial_controls"] == initial and collection["owner_id"] == state()["edited"]["id"] and sum(r["text"] == collection["name"] for r in state()["rows"]) == 1, "native " + action + (" Redo" if redo else " Undo") + " retains one visible owned source collection")
        row(state()["collections"][0]["name"])
        wait(lambda s: len(s.get("forms", [])) == 1, "canonical Inspector remains usable after native " + action)

    try:
        settled("opening compilation settles")
        check(len(state()["collections"]) == 1 and state()["collections"][0]["children"] == 0, "graphical open has exactly one collection and no record nodes")
        shot("00-before-selection")
        row(state()["collections"][0]["name"])
        inspector_tab = next(c for c in state()["controls"] if c.get("text") == "Inspector")
        click(inspector_tab["rect"])
        observation = wait(lambda s: len(s.get("forms", [])) == 1, "native Inspector renders the aggregate form")
        inspector = observation["inspector_rect"]
        editor = next(w for w in observation["windows"] if w["id"] == 0)
        check(form(observation)["selected_detail_visible"] and 0 < inspector[2] <= 512
              and axis_inside(form(observation)["rect"], inspector, 0)
              and axis_inside(inspector, editor["position"] + editor["size"], 0),
              "selected detail fits the narrow rendered Inspector")
        shot("01-collection")
        if args.stage == "gui_reopen":
            expected = json.loads((args.out.parent / "gui/expected.json").read_text())
            check(records() == expected["actuators"] and model()["initial_controls"] == expected["initial_controls"], "new process reopens all authored records, retained attributes and initial controls")
            check(model()["document"] == expected["document"] and model()["instance"] == expected["instance"], "normal Ctrl+S preserves document and model instance identities")
            check(model()["physical"] == expected["physical"], "new process retains the physical inventory")
            check(state()["collections"][0]["selected_id"] != expected["selected_id"], "editor-only selected source ID is not serialized")
            select(expected["position_id"])
            check(named("renamed_position")["id"] == expected["position_id"], "reopened list still addresses the renamed source ID")
            shot("02-independent-reopen")
        else:
            initial_physical = model()["physical"]
            native_collection_action("duplicate")
            native_collection_action("delete")
            shot("01-native-collection-history")
            position_id = named("position_h")["id"]
            motor_id = named("motor_h")["id"]
            velocity_id = named("velocity_s")["id"]
            before = fingerprint()
            check(not form()["controls"]["advanced_toggle"]["pressed"], "advanced fields are collapsed initially")
            select(position_id); select(motor_id); select(velocity_id); select(position_id)
            text(control("search_box"), "velocity")
            wait(lambda s: len(form(s)["items"]) == 1, "search filters name/type/joint roster")
            check(state()["collections"][0]["selected_id"] == position_id, "filtering a selected row retains its source selection")
            text(control("search_box"), "")
            wait(lambda s: len(form(s)["items"]) == 3, "clearing search restores the roster")
            button("advanced_toggle"); button("advanced_toggle")
            time.sleep(.75)
            check(fingerprint() == before and len(state()["forms"]) == 1, "GUI search/list/fold/read cause zero author/history/compile requests")
            shot("02-browsing")

            name_instance = form()["fields"]["name"]["instance"]
            text(field("name"), "cancelled_draft", submit=False)
            time.sleep(.6)
            check(fingerprint() == before, "typing a name is a draft")
            key("Escape")
            wait(lambda s: form(s)["fields"]["name"]["text"] == "position_h", "Escape restores accepted field text")
            check(fingerprint() == before, "cancelled text draft creates no source command")

            count = history_count()
            text(field("name"), "renamed_position")
            wait(lambda s: accepted(s) and any(r["attrs"].get("name") == "renamed_position" for r in records(s)), "rename commits through actual Inspector input")
            select(position_id); time.sleep(.6)
            check(history_count() == count + 1 and named("renamed_position")["id"] == position_id, "Enter and later focus exit create exactly one rename Undo action")
            check(form()["fields"]["name"]["instance"] == name_instance, "same-schema edit retains the active detail controls")
            key("z", ctrl=True)
            wait(lambda s: accepted(s) and any(r["attrs"].get("name") == "position_h" for r in records(s)), "one actual Ctrl+Z restores rename")
            key("z", ctrl=True, shift=True)
            wait(lambda s: accepted(s) and any(r["attrs"].get("name") == "renamed_position" for r in records(s)), "one actual Redo restores rename")
            shot("03-renamed-redone")

            picker = control("joint_picker")
            target = next(i for i, item in enumerate(picker["items"]) if item["text"].startswith("slide "))
            option(picker, target)
            wait(lambda s: accepted(s) and named("renamed_position", s)["attrs"]["joint"] == "slide", "actual joint picker rebinds to slide")
            text(field("initial_control"), "0.125")
            wait(lambda s: accepted(s) and model(s)["initial_controls"].get(position_id) == .125, "initial control is saved by source ID")
            button("advanced_toggle")
            text(field("gear"), "-4")
            wait(lambda s: accepted(s) and [float(v) for v in named("renamed_position", s)["attrs"].get("gear", "").split()] == [-4, 3, 4, 5, 6, 7], "actual gear field preserves six source components")
            check(named("renamed_position")["attrs"]["group"] == "2", "advanced edit retains hidden common attributes")
            shot("04-advanced-gear")

            # First author an ascending range, then explicitly enable it. The
            # later reversed replacement is invalid under native semantics.
            text(field("ctrlrange"), "-1 1")
            wait(lambda s: accepted(s) and [float(v) for v in named("renamed_position", s)["attrs"].get("ctrlrange", "").split()] == [-1, 1], "ascending GUI control range is accepted")
            option(field("ctrllimited"), 2)
            wait(lambda s: accepted(s) and named("renamed_position", s)["attrs"].get("ctrllimited") == "true", "range negative starts with an explicitly enabled valid range")
            before_invalid = fingerprint()
            text(field("ctrlrange"), "1 -1")
            wait(lambda s: bool(model(s)["error"]) and not model(s)["pending"], "invalid range produces visible editor feedback")
            check(model()["ready"] and model()["author_digest"] == before_invalid[0] and state()["history"]["version"] == before_invalid[1], "invalid GUI edit preserves accepted source/history/readiness")
            shot("05-invalid-range")

            # Merely choosing a new family does not reinterpret the old control.
            before_type = model()["author_digest"]
            type_count = history_count()
            picker = control("type_picker")
            option(picker, next(i for i, item in enumerate(picker["items"]) if item["text"] == "velocity"))
            check(model()["author_digest"] == before_type, "type selection waits for explicit new-unit initial control")
            preview = next(item["text"] for item in form()["labels"] if item["name"] == "ActuatorTypePreview")
            check("/s" in preview and "kv" in preview, "conversion previews the new control units and family gains")
            check(not form()["advanced_visible"], "conversion draft hides accepted-family advanced values")
            extra_button("ActuatorTypeCancel")
            wait(lambda s: form(s)["controls"]["type_picker"]["items"][form(s)["controls"]["type_picker"]["selected"]]["text"] == "position", "conversion cancel restores the accepted family")
            check(model()["author_digest"] == before_type and form()["controls"]["advanced_toggle"]["visible"], "cancel restores the accepted controls without source changes")
            picker = control("type_picker")
            option(picker, next(i for i, item in enumerate(picker["items"]) if item["text"] == "velocity"))
            text(extra("NewTypeInitialControl"), "0.25", submit=False)
            extra_button("ActuatorTypeApply")
            wait(lambda s: accepted(s) and named("renamed_position", s)["tag"] == "velocity", "type conversion is committed through its explicit form")
            check(model()["initial_controls"][position_id] == .25 and not named("renamed_position")["attrs"].get("kp") and not named("renamed_position")["attrs"].get("kv"), "conversion replaces family gains and initial control atomically")
            check(history_count() == type_count + 1, "type conversion creates one completed-gesture Undo action")
            check([float(v) for v in named("renamed_position")["attrs"]["gear"].split()] == [-4, 3, 4, 5, 6, 7] and named("renamed_position")["attrs"]["group"] == "2", "conversion retains legal common source attributes")
            shot("06-converted")

            button("add_button")
            wait(lambda s: form(s)["new_form_visible"], "new-actuator form opens")
            check(not form()["selected_detail_visible"], "Add displays one parameter form at a time")
            text(extra("NewActuatorName"), "gui_added", submit=False)
            text(extra("NewActuatorInitial"), "0.125", submit=False)
            extra_button("CreateActuator")
            wait(lambda s: accepted(s) and len(records(s)) == 4, "Add form creates a supported actuator")
            added_id = named("gui_added")["id"]
            check(state()["collections"][0]["selected_id"] == added_id, "new record selection uses its source identity")
            button("delete_button")
            wait(lambda s: accepted(s) and len(records(s)) == 3, "Delete button removes selected record")
            check(added_id not in model()["initial_controls"], "GUI delete retires saved initial control")
            key("z", ctrl=True)
            wait(lambda s: accepted(s) and any(r["id"] == added_id for r in records(s)), "one actual Undo restores deleted source record")
            key("z", ctrl=True, shift=True)
            wait(lambda s: accepted(s) and len(records(s)) == 3, "one actual Redo removes deleted record again")
            check(model()["physical"] == initial_physical and len(state()["collections"]) == 1, "graphical CRUD changes no physical inventory or collection count")
            # Save a non-first selection to prove it is transient on reopen.
            select(position_id)
            key("s", ctrl=True)
            time.sleep(1.0); settled("normal save settles")
            scene = (args.out.parent / "project/GuiAuthor.tscn").read_text()
            check("renamed_position" in scene and "selected_id =" not in scene, "actual Ctrl+S persists source while selection stays transient")
            check("_MjActuatorHistory_" not in scene and "_mj_actuators_retired" not in scene, "actual Ctrl+S omits all native-history projection placeholders")
            expected = {"actuators": records(), "initial_controls": model()["initial_controls"], "physical": model()["physical"], "document": model()["document"], "instance": model()["instance"], "selected_id": position_id, "position_id": position_id}
            (args.out / "expected.json").write_text(json.dumps(expected, indent=2) + "\n")
            shot("07-saved")
        (args.out / "results.json").write_text(json.dumps({"checks": checks, "failed": 0, "input": {"method": "PID-scoped X11 XSendEvent through existing Desktop.window_click and exact mapped-owned-window keys; per-Window focus excludes inline SceneTree name drafts", "pid": args.pid, "display": args.display, "windows": state()["windows"], "screenshots": "owned Godot Window viewport textures", "scroll": "observer-only inspector viewport scrolling"}}, indent=2) + "\n")
        print("ACTUATOR_GUI_PASS", args.stage, len(checks), flush=True)
    except BaseException:
        try: request(capture="failure.png")
        except BaseException: pass
        (args.out / "failure-state.json").write_text(json.dumps(state(), indent=2) + "\n")
        (args.out / "results.json").write_text(json.dumps({"checks": checks, "failed": 1}, indent=2) + "\n")
        raise


if __name__ == "__main__":
    main()
