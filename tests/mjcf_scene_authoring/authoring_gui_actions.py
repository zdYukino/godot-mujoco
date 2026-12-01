#!/usr/bin/env python3
"""PID-scoped normal editor input for canonical author edit/Undo/save/reopen."""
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
    parser.add_argument("--display", required=True)
    parser.add_argument("--stage", choices=("gui", "gui_reopen", "g1_gui", "g1_gui_reopen"), required=True)
    args = parser.parse_args()
    checks = []
    completion_observations = []
    g1_mode = args.stage.startswith("g1_")

    def check(ok, label):
        checks.append({"name":label, "passed":bool(ok)})
        assert ok, label

    def state():
        try:
            return json.loads((args.out / "state.json").read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            return {}

    def wait(condition, label, seconds=50):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            os.kill(args.pid, 0)
            log = args.out.parent / (args.stage + ".log")
            if log.exists() and "SCRIPT ERROR:" in log.read_text(errors="replace"):
                raise AssertionError("Graphical script failed; see " + str(log))
            value = state()
            if condition(value):
                return value
            time.sleep(.15)
        (args.out / "timeout-state.json").write_text(json.dumps(state(), indent=2))
        raise AssertionError(label)

    def request(**values):
        token = str(time.monotonic_ns())
        values["id"] = token
        path = args.out / "request.tmp"
        path.write_text(json.dumps(values))
        path.replace(args.out / "request.json")
        wait(lambda value: value.get("completed_request") == token, "read-only observer request completes")

    def ready(value):
        return len(value.get("worlds", [])) == (1 if g1_mode else 2) and all(world["ready"] and not world["pending"] for world in value["worlds"])

    wait(ready, "canonical graphical source fixture reaches document readiness")
    desktop = Desktop(args.pid, args.display)
    desktop.focus()

    def key(name, ctrl=False, shift=False, target=None):
        code = X.XKeysymToKeycode(desktop.d, X.XStringToKeysym(name.encode()))
        modifiers = (4 if ctrl else 0) | (1 if shift else 0)
        first_sent = None
        for kind, mask in ((2, 1), (3, 2)):
            preparation_started = time.monotonic_ns()
            current = state()
            main_window = next(window["native"] for window in current["windows"] if window["id"] == 0)
            desired = target or next((window["native"] for window in current["windows"] if window.get("focus")), main_window)
            mapped = set()
            pending = desktop.children(desktop.root)
            while pending:
                candidate = pending.pop()
                pending.extend(desktop.children(candidate))
                if candidate not in {desired,main_window}:
                    continue
                attributes = WindowAttributes()
                if X.XGetWindowAttributes(desktop.d, candidate, ctypes.byref(attributes)) and attributes.map_state == 2:
                    mapped.add(candidate)
            window = desired if desired in mapped else main_window
            assert window in mapped and desktop.window_pid(window) == args.pid, "key target must be a mapped window owned by the editor PID"
            X.XSetInputFocus(desktop.d, window, 2, 0)
            event = XEvent()
            event.mouse = MouseEvent(kind, 0, 1, desktop.d, window, desktop.root, 0, 0, 0, 0, 0, 0, modifiers, code, 1)
            sent_monotonic_ns = time.monotonic_ns()
            if first_sent is None:
                first_sent = sent_monotonic_ns
            X.XSendEvent(desktop.d, window, 0, mask, ctypes.byref(event))
            X.XSync(desktop.d, 0)
            with (args.out / "key-events.jsonl").open("a") as trace:
                trace.write(json.dumps({"key":name, "kind":kind, "window":window, "sent_monotonic_ns":sent_monotonic_ns,
                    "preparation_ns":sent_monotonic_ns - preparation_started,
                    "observer_previous_usec":current.get("previous_observation_usec"),
                    "history":current.get("history"), "focus":current.get("focus"), "windows":current["windows"]}) + "\n")
            time.sleep(.08)
        return first_sent

    def text(rect, value, commit=True):
        desktop.window_click(rect)
        key("a", ctrl=True)
        mapping = {".":"period", "-":"minus", " ":"space"}
        for char in value:
            if char == "_":
                key("minus", shift=True)
            else:
                key(mapping.get(char, char))
        if commit:
            key("Return")

    def row(path):
        request(scroll_path=path)
        def visible(item):
            x,y,width,height = item["rect"]
            tx,ty,tw,th = item["tree_rect"]
            return ty <= y and y + height <= ty + th
        current = wait(lambda value: any(item.get("path", [])[-len(path):] == path and visible(item) for item in value.get("rows", [])),
                       "native SceneTree path appears: " + "/".join(path))
        item = next(item for item in current["rows"] if item.get("path", [])[-len(path):] == path and visible(item))
        if not item["selected"] or current.get("focus", {}).get("class") != "Tree":
            item["native_click_monotonic_ns"] = time.monotonic_ns()
            item["focus_before_native_click"] = current.get("focus", {})
            desktop.window_click(item["rect"])
            time.sleep(.65)
        for window in state()["windows"]:
            if window["id"] != 0 and window.get("focus_owner", {}).get("class") == "LineEdit":
                key("Escape", target=window["native"])
        wait(lambda value: all(window["id"] == 0 or window.get("focus_owner", {}).get("class") != "LineEdit" for window in value["windows"]),
             "inline SceneTree rename draft closes before native shortcuts")
        wait(lambda value: value.get("focus", {}).get("class") == "Tree" and any(candidate.get("path", [])[-len(path):] == path and candidate["selected"] for candidate in value["rows"]),
             "the requested SceneTree path receives native focus")
        return item

    def inspector():
        for item in state().get("controls", []):
            if item.get("text") in {"Inspector", "检查器"}:
                desktop.window_click(item["rect"])
                return

    def group(identity, world="WorldA", value=None):
        return next(item for item in (value or state())["groups"] if item["group_id"] == identity and item["world"] == world)

    def entity(identity, kind, prefix, value=None):
        return next(item for item in group(identity, value=value)["entities"] if item["kind"] == kind and item["name"].startswith(prefix))

    def world(name, value=None):
        return next(item for item in (value or state())["worlds"] if item["name"] == name)

    def shot(label):
        request(capture=label + ".png")
        (args.out / (label + ".json")).write_text(json.dumps(state(), indent=2) + "\n")

    def name_field(path, identity):
        row(path)
        inspector()
        wait(lambda value: value.get("inspected", {}).get("id") == identity, "normal scene selection inspects the source identity")
        request(scroll_property="mjcf/name")
        current = wait(lambda value: any("mjcf/name" in item.get("properties", []) for item in value.get("controls", [])),
                       "native Inspector source section is constructed")
        if not any(item["class"] == "LineEdit" for item in current.get("fields", {}).get("mjcf/name", [])):
            section = next(item for item in current["controls"] if "mjcf/name" in item.get("properties", []))
            x, y, width, height = section["rect"]
            desktop.window_click([x,y,width,min(height,18)])
        value = wait(lambda value: any(item["class"] == "LineEdit" for item in value.get("fields", {}).get("mjcf/name", [])),
                     "actual source name Inspector field appears")
        field = next(item for item in value["fields"]["mjcf/name"] if item["class"] == "LineEdit")
        return field

    def rename(path, identity, new_name):
        draft_name(path, identity, new_name)
        completed = key("Return")
        wait(lambda value: ready(value) and any(item["id"] == identity and item["name"] == new_name
             for candidate in value["groups"] for item in candidate["entities"]), "normal Inspector input commits a canonical source rename")
        observe_completion("Enter:" + new_name, completed)

    def observe_completion(gesture, started):
        completion_observations.append({"gesture":gesture,
            "completion_to_observed_ready_ms":(time.monotonic_ns()-started)/1e6,
            "measurement":"native key press or click start to observer readiness; includes input handling, polling and observer ticks, not isolated CPU time"})

    def draft_name(path, identity, value):
        field = name_field(path, identity)
        before = {item["name"]:item["snapshot"] for item in state()["worlds"]}
        history = state()["history"]
        compiles = {item["name"]:item["compiler_requests"] for item in state()["worlds"]}
        text(field["rect"], value, commit=False)
        wait(lambda current: any(item.get("text") == value for item in current.get("fields", {}).get("mjcf/name", [])
                                 if item.get("class") == "LineEdit"), "native typing remains visible as a local name draft")
        check({item["name"]:item["snapshot"] for item in state()["worlds"]} == before
              and state()["history"] == history
              and {item["name"]:item["compiler_requests"] for item in state()["worlds"]} == compiles,
              "actual local name typing changes no document, native history or compiler job")
        return before, history

    def one_new_action(before):
        current = state()["history"]
        return current["current"] == before["current"] + 1 and current["count"] == before["current"] + 2

    def completed_name_gestures():
        target = entity("group_a", "body", "root")
        other_target = entity("group_b", "body", "root")
        before, history = draft_name(["WorldA", "GroupA", target["node"]], target["id"], "entered_root")
        completed = key("Return")
        wait(lambda value: ready(value) and any(item["id"] == target["id"] and item["name"] == "entered_root"
             for item in group("group_a", value=value)["entities"]), "one actual Enter commits the completed source name")
        observe_completion("Enter draft", completed)
        check(one_new_action(history), "actual completed Enter owns one native action after any redo-branch truncation")
        row(["WorldA", "GroupA", "entered_root"])
        key("z", ctrl=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == before["WorldA"],
             "one native Undo restores the complete Enter transaction")
        before, history = draft_name(["WorldA", "GroupA", target["node"]], target["id"], "focus_exit_root")
        clicked = row(["WorldA", "GroupB", other_target["node"]])
        check(clicked["focus_before_native_click"].get("class") == "LineEdit"
              and "MjcfSourceName" in clicked["focus_before_native_click"].get("path", ""),
              "the actual SceneTree click moves focus from the still-active production name editor")
        wait(lambda value: ready(value) and any(item["id"] == target["id"] and item["name"] == "focus_exit_root"
             for item in group("group_a", value=value)["entities"]), "real focus exit commits the old valid source target before selection changes")
        observe_completion("focus exit", clicked["native_click_monotonic_ns"])
        check(one_new_action(history) and world("WorldB")["snapshot"] == before["WorldB"]
              and next(item for item in group("group_b")["entities"] if item["id"] == other_target["id"])["name"] == other_target["name"],
              "focus exit records one action for the original body and preserves the newly selected target")
        key("z", ctrl=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == before["WorldA"],
             "one native Undo restores the complete focus-exit transaction")
        before, history = draft_name(["WorldA", "GroupA", target["node"]], target["id"], "discarded_root_draft")
        key("Escape")
        wait(lambda value: any(item.get("text") == target["name"] for item in value.get("fields", {}).get("mjcf/name", [])
                               if item.get("class") == "LineEdit"), "actual Escape restores the authored text")
        check({item["name"]:item["snapshot"] for item in state()["worlds"]} == before and state()["history"] == history,
              "actual Escape discards the local draft without a source transaction or native action")

    def canonical_identity(value):
        for item in value["worlds"]:
            children = [candidate for candidate in value["groups"] if candidate["world"] == item["name"]]
            check(all(candidate["resource"] == item["resource"] and candidate["manager"] == item["manager"] for candidate in children),
                  item["name"] + " groups share one actual Resource and preview manager")
            ids = [entity["id"] for candidate in children for entity in candidate["entities"]]
            check(len(ids) == len(set(ids)), item["name"] + " has disjoint visible group entity rosters")

    def export_dialog(path):
        row(path)
        wait(lambda value: value.get("panel_target") == "WorldA", "selection resolves the existing panel target to WorldA")
        if not any(item["text"] == "导出 MJCF 与依赖" and item["visible"] for item in state()["panel_buttons"]):
            tab = next(item for item in state()["controls"] if item.get("text") == "MuJoCo")
            desktop.window_click(tab["rect"])
        visible = wait(lambda value: any(item["text"] == "导出 MJCF 与依赖" and item["visible"] for item in value["panel_buttons"]),
                       "normal MuJoCo dock tab exposes the existing export action")
        button = next(item for item in visible["panel_buttons"] if item["text"] == "导出 MJCF 与依赖" and item["visible"])
        desktop.window_click(button["rect"])
        wait(lambda value: bool(value.get("dialogs")), "existing export button opens its actual directory dialog")
        check(state()["panel_target"] == "WorldA", "existing export dialog retains the selected owning World")
        desktop.window_click(state()["dialogs"][-1]["cancel"])
        wait(lambda value: not value.get("dialogs"), "native export dialog cancels normally")

    def native_group_gestures():
        original = world("WorldA")["snapshot"]
        other_original = world("WorldB")["snapshot"]
        original_group = group("group_a")
        original_ids = {item["id"] for item in original_group["entities"]}
        original_groups = {item["group_id"] for item in state()["groups"] if item["world"] == "WorldA"}
        row(["WorldA", original_group["name"]])
        count = state()["history"]["count"]
        key("d", ctrl=True)
        wait(lambda value: ready(value) and len([item for item in value["groups"] if item["world"] == "WorldA"]) == 3,
             "actual group-root Ctrl+D produces a qualified third group")
        duplicate = next(item for item in state()["groups"] if item["world"] == "WorldA" and item["group_id"] not in original_groups)
        copy_id, copy_node = duplicate["group_id"], duplicate["node_instance"]
        copied_snapshot = world("WorldA")["snapshot"]
        check(state()["history"]["count"] == count + 1, "native group duplication owns one complete Undo action")
        check(group("group_a")["node_instance"] == original_group["node_instance"] and duplicate["resource"] == original_group["resource"],
              "Ctrl+D retains the original root and one shared World Resource")
        check(original_group["manual_count"] == 1 and duplicate["manual_count"] == 1
              and original_group["manual"] and duplicate["manual"]
              and original_group["manual"]["node"] != duplicate["manual"]["node"]
              and original_group["manual"]["owner"] == state()["scene_root_instance"]
              and duplicate["manual"]["owner"] == state()["scene_root_instance"]
              and all(original_group["manual"][key] == duplicate["manual"][key] for key in ("pose","script","payload")),
              "native Ctrl+D preserves manual-child scene ownership, transform, attached script and payload")
        copy_manual = duplicate["manual"]["node"]
        check(duplicate["pose"] == original_group["pose"] and duplicate["source_group"]["placement"] == original_group["source_group"]["placement"],
              "native duplicated group preserves placement exactly once")
        root_before = next(item for item in original_group["entities"] if item["kind"] == "body"
                           and original_group["source_group"]["local_names"].get(item["id"]) == "root")
        root_copy = next(item for item in duplicate["entities"] if item["kind"] == "body"
                         and duplicate["source_group"]["local_names"].get(item["id"]) == "root")
        check(max(abs(a-b) for a,b in zip(root_before["world_pose"],root_copy["world_pose"])) <= 2e-5,
              "native Ctrl+D displays the duplicated body at its original canonical physical pose")
        check(len(duplicate["entities"]) == len(original_group["entities"]) and len(duplicate["actuators"]) == len(original_group["actuators"])
              and original_ids.isdisjoint({item["id"] for item in duplicate["entities"]})
              and duplicate["source_group"]["frame_id"] != original_group["source_group"]["frame_id"],
              "native duplicate remaps complete entity/Actuator/frame membership")
        copied_controls = copied_snapshot["initial_controls"]
        original_controls = original["initial_controls"]
        controls_match = True
        for actuator in original_group["actuators"]:
            alias = original_group["source_group"]["local_names"][actuator["id"]]
            copied_actor = next(item for item in duplicate["actuators"] if duplicate["source_group"]["local_names"][item["id"]] == alias)
            controls_match &= (copied_actor["id"] in copied_controls and actuator["id"] in original_controls
                               and copied_controls[copied_actor["id"]] == original_controls[actuator["id"]])
        check(controls_match, "native group duplication remaps independent initial controls by source identity")
        row(["WorldA", duplicate["name"]])
        key("z", ctrl=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == original,
             "one native duplicate Undo restores the exact complete document")
        key("z", ctrl=True, shift=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == copied_snapshot,
             "one native duplicate Redo restores the same complete document")
        check(group(copy_id)["node_instance"] == copy_node and group("group_a")["node_instance"] == original_group["node_instance"],
              "duplicate Undo/Redo retains the exact native root Node identities")
        check(group(copy_id)["manual"]["node"] == copy_manual and group(copy_id)["manual"]["owner"] == state()["scene_root_instance"]
              and group("group_a")["manual"] == original_group["manual"],
              "duplicate Undo/Redo retains exact manual/script child Nodes and scene ownership")
        duplicate = group(copy_id)
        row(["WorldA", duplicate["name"]])
        count = state()["history"]["count"]
        key("Delete")
        transition = wait(lambda value: value.get("confirmations") or len([item for item in value["groups"] if item["world"] == "WorldA"]) == 2,
                          "native group Delete is received")
        if transition.get("confirmations"):
            desktop.window_click(transition["confirmations"][-1]["ok"])
        wait(lambda value: ready(value) and len([item for item in value["groups"] if item["world"] == "WorldA"]) == 2,
             "normal native Delete removes the selected group and source membership")
        deleted_snapshot = world("WorldA")["snapshot"]
        check(state()["history"]["count"] == count + 1 and group("group_a")["node_instance"] == original_group["node_instance"],
              "native group deletion records one action and preserves unrelated root identity")
        row(["WorldA", original_group["name"]])
        key("z", ctrl=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == copied_snapshot,
             "one native Delete Undo restores source and all group memberships")
        check(group(copy_id)["node_instance"] == copy_node, "Delete Undo restores the exact history-owned group root Node")
        check(group(copy_id)["manual"]["node"] == copy_manual and group(copy_id)["manual"]["owner"] == state()["scene_root_instance"],
              "Delete Undo restores the exact manual/script child Node and saved-scene ownership")
        key("z", ctrl=True, shift=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == deleted_snapshot,
             "one native Delete Redo removes the same source group again")
        key("z", ctrl=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == copied_snapshot, "restore deleted group before undoing its duplication")
        key("z", ctrl=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == original,
             "undoing both native group gestures returns the original document and memberships")
        check(world("WorldB")["snapshot"] == other_original and group("group_a")["pose"] == original_group["pose"],
              "native group gestures preserve another World and original group placement")
        key("z", ctrl=True, shift=True)
        wait(lambda value: ready(value) and world("WorldA", value)["snapshot"] == copied_snapshot,
             "restore the native duplicate for ordinary save and independent-process reopen")
        check(group(copy_id)["node_instance"] == copy_node and group(copy_id)["manual"]["node"] == copy_manual
              and group(copy_id)["manual"]["owner"] == state()["scene_root_instance"],
              "the saved duplicate retains the actual history root and manual/script child with its owner")
        canonical_identity(state())

    try:
        canonical_identity(state())
        if g1_mode:
            identity = json.loads((args.out.parent / "g1-source-identity.json").read_text())["group_id"]
            current_group = group(identity, world="G1World")
            group_path = ["G1World", current_group["name"]]
            check(len(current_group["entities"]) > 100 and len(current_group["actuators"]) == 29,
                  "graphical fixture contains the actual G1 hierarchy and all 29 scoped drives")
            expected = json.loads((args.out.parent / "g1_gui/expected.json").read_text()) if args.stage == "g1_gui_reopen" else {}
            body = next(item for item in current_group["entities"] if item["kind"] == "body" and item["name"] == expected.get("body_name", "pelvis"))
            if args.stage == "g1_gui_reopen":
                check(world("G1World")["snapshot"] == expected["snapshot"], "fresh graphical process reopens exact saved G1 author source and memberships")
                check(body["id"] == expected["body_id"], "fresh G1 editor retains stable selected-body source identity")
                shot("01-g1-reopened")
            else:
                original = world("G1World")["snapshot"]
                visual = next(item for item in current_group["entities"] if item.get("visual", {}).get("mesh"))
                visual_before = visual["visual"]
                shot("00-g1-open")
                history_before = state()["history"]
                started = time.monotonic()
                rename(group_path + [body["node"]], body["id"], "g1_pelvis_edit")
                selection_edit_seconds = time.monotonic() - started
                shot("01-g1-edited")
                check(one_new_action(history_before), "actual G1 body Inspector gesture records one document Undo action")
                row(group_path + ["g1_pelvis_edit"])
                key("z", ctrl=True)
                wait(lambda value: ready(value) and world("G1World", value)["snapshot"] == original,
                     "one actual Ctrl+Z restores the entire G1 author snapshot")
                check(next(item for item in group(identity, world="G1World")["entities"] if item["id"] == visual["id"])["visual"] == visual_before,
                      "ordinary G1 body rename/Undo preserves compatible visual Mesh and material identities")
                before, history_before = draft_name(group_path + ["pelvis"], body["id"], "g1_focus_exit")
                completed = key("Tab")
                wait(lambda value: ready(value) and any(item["id"] == body["id"] and item["name"] == "g1_focus_exit"
                     for item in group(identity, world="G1World", value=value)["entities"]), "actual G1 Tab focus exit commits the completed name")
                observe_completion("G1 Tab focus exit", completed)
                check(one_new_action(history_before), "G1 focus exit owns one native source action")
                row(group_path + ["g1_focus_exit"])
                key("z", ctrl=True)
                wait(lambda value: ready(value) and world("G1World", value)["snapshot"] == original,
                     "one actual native Undo restores the complete G1 focus-exit transaction")
                before, history_before = draft_name(group_path + ["pelvis"], body["id"], "g1_discarded_draft")
                key("Escape")
                wait(lambda value: any(item.get("text") == "pelvis" for item in value.get("fields", {}).get("mjcf/name", [])
                                       if item.get("class") == "LineEdit"), "actual G1 Escape restores the authored name")
                check(world("G1World")["snapshot"] == original and state()["history"] == history_before,
                      "G1 Escape discards the draft without source or native history changes")
                _, history_before = draft_name(group_path + ["pelvis"], body["id"], "g1_saved_pelvis")
                completed = key("s", ctrl=True)
                wait(lambda value: ready(value) and any(item["id"] == body["id"] and item["name"] == "g1_saved_pelvis"
                     for item in group(identity, world="G1World", value=value)["entities"]), "actual G1 focused Ctrl+S flushes its valid source-name draft")
                observe_completion("G1 focused Ctrl+S flush", completed)
                check(one_new_action(history_before), "G1 focused Ctrl+S flush owns one native source action")
                wait(lambda value: "g1_saved_pelvis" in (args.out.parent / "project/CanonicalG1.tscn").read_text(),
                     "normal G1 Ctrl+S saves the newly flushed name")
                scene = (args.out.parent / "project/CanonicalG1.tscn").read_text()
                check(scene.count("canonical_authoring = true") == 1 and scene.count("\ndocument_id = ") == 1
                      and scene.count("\ngroup_id = ") == len(original["groups"]) and "\ndesign = " not in scene,
                      "ordinary G1 Ctrl+S persists exactly one World authority")
                check(next(item for item in group(identity, world="G1World")["entities"] if item["id"] == visual["id"])["visual"] == visual_before,
                      "G1 completed edits/Undo/save preserve compatible visual Mesh and material identities")
                (args.out / "expected.json").write_text(json.dumps({"snapshot":world("G1World")["snapshot"],"body_id":body["id"],"body_name":"g1_saved_pelvis"},indent=2)+"\n")
                (args.out / "usability.json").write_text(json.dumps({"selection_and_edit_seconds":selection_edit_seconds,
                    "includes":"normal input pacing, field expansion, compilation and readiness; no CPU speedup claim",
                    "entities":len(current_group["entities"]),"document_managers":1},indent=2)+"\n")
                shot("02-g1-undone-saved")
            (args.out / "results.json").write_text(json.dumps({"checks":checks,"failed":0,
                "completion_observations":completion_observations,
                "input":{"method":"PID-owned native X11 keyboard/mouse; read-only observation/scroll/capture",
                         "pid":args.pid,"display":args.display}},indent=2)+"\n")
            return
        check(len(group("group_a")["actuators"]) == 2 and len(group("group_b")["actuators"]) == 2,
              "graphical source/Actuator rosters remain scoped after open")
        shot("00-open")
        if args.stage == "gui_reopen":
            expected = json.loads((args.out.parent / "gui/expected.json").read_text())
            for name, snapshot in expected["worlds"].items():
                check(world(name)["snapshot"] == snapshot, "fresh process reopens exact saved canonical source and memberships: " + name)
            check(group("group_a")["document"] == expected["document"], "fresh process retains the World document identity")
            for identity, saved in expected["groups"].items():
                current = group(identity)
                check({key:current[key] for key in ("instance","pose","source_group")} == saved["binding"],
                      "fresh process retains the original group binding, instance, pose and memberships: " + identity)
                if saved["manual"]:
                    check(current["manual_count"] == 1 and current["manual"]["owner"] == state()["scene_root_instance"]
                          and {key:current["manual"][key] for key in ("pose","script","payload","owner_name")} == saved["manual"],
                          "fresh process retains history-restored manual/script child and owner: " + identity)
            manual = group("group_a")["manual"]
            check(manual["owner"] == state()["scene_root_instance"]
                  and {key:manual[key] for key in ("pose","script","payload","owner_name")} == expected["manual"],
                  "fresh process retains the original manual/script child, saved-scene owner and values")
            check(any(item["id"] == expected["root_id"] and item["name"] == expected["root_name"] for item in group("group_a")["entities"]),
                  "fresh process retains the actual GUI body edit")
            check(any(item["id"] == expected["joint_id"] and item["name"] == "gui_joint" for item in group("group_b")["entities"]),
                  "fresh process retains the actual other-group joint edit")
            shot("01-reopened")
        else:
            native_group_gestures()
            completed_name_gestures()
            other_before = world("WorldB")["snapshot"]
            root = entity("group_a", "body", "root")
            joint = entity("group_b", "joint", "hinge")
            history_before = state()["history"]
            rename(["WorldA", "GroupA", root["node"]], root["id"], "gui_root")
            check(one_new_action(history_before), "actual Inspector gesture creates one document Undo action")
            row(["WorldA", "GroupA", "gui_root"])
            key("z", ctrl=True)
            wait(lambda value: ready(value) and any(item["id"] == root["id"] and item["name"] == root["name"] for item in group("group_a", value=value)["entities"]),
                 "one actual Ctrl+Z restores the source rename")
            key("z", ctrl=True, shift=True)
            wait(lambda value: ready(value) and any(item["id"] == root["id"] and item["name"] == "gui_root" for item in group("group_a", value=value)["entities"]),
                 "one actual Redo reapplies the source rename")
            root_b = entity("group_b", "body", "root")
            rename(["WorldA", "GroupB", root_b["node"], joint["node"]], joint["id"], "gui_joint")
            check(world("WorldB")["snapshot"] == other_before, "graphical edits to two groups leave another World exact")
            shot("01-two-groups-edited")
            row(["WorldA", "GroupA", "Actuators"])
            inspector()
            wait(lambda value: any(form["group_id"] == "group_a" and form["world"] == "WorldA" for form in value.get("forms", [])),
                 "actual aggregate Inspector binds the selected group")
            form = next(form for form in state()["forms"] if form["group_id"] == "group_a" and form["world"] == "WorldA")
            local_joints = set(group("group_a")["joint_ids"])
            check({item["id"] for item in form["joint_choices"]} == local_joints,
                  "actual Inspector target picker excludes the other group's joints")
            request(scroll_control=form["add_button"]["name"])
            form = next(item for item in state()["forms"] if item["group_id"] == "group_a" and item["world"] == "WorldA")
            desktop.window_click(form["add_button"]["rect"])
            wait(lambda value: value.get("forms") and value["forms"][0]["new_visible"], "actual Add button opens its parameter form")
            form = state()["forms"][0]
            check({item["id"] for item in form["new_joint_choices"]} == local_joints,
                  "actual new-Actuator form uses the same scoped target roster")
            # Changing native selection retires the draft without a source command.
            row(["WorldA", "GroupA", "gui_root"])
            export_dialog(["WorldA"])
            export_dialog(["WorldA", "GroupA", "gui_root"])
            _, history_before = draft_name(["WorldA", "GroupA", "gui_root"], root["id"], "gui_saved_root")
            completed = key("s", ctrl=True)
            wait(lambda value: ready(value) and any(item["id"] == root["id"] and item["name"] == "gui_saved_root"
                 for item in group("group_a", value=value)["entities"]), "ordinary focused Ctrl+S flushes the valid completed-name draft")
            observe_completion("focused Ctrl+S flush", completed)
            check(one_new_action(history_before), "focused Ctrl+S flush records exactly one native source action")
            wait(lambda value: "gui_saved_root" in (args.out.parent / "project/CanonicalAuthor.tscn").read_text(),
                 "ordinary Ctrl+S writes the newly flushed source name to the scene")
            scene = (args.out.parent / "project/CanonicalAuthor.tscn").read_text()
            check("gui_saved_root" in scene and "gui_joint" in scene and "\ndesign = " not in scene,
                  "actual Ctrl+S persists both edits without model-level writable designs")
            check(scene.count("canonical_authoring = true") == 2 and scene.count("\ngroup_id = ") == 4,
                  "ordinary saved scene retains two Worlds, three original groups and the native duplicated group")
            expected = {"document":group("group_a")["document"], "root_id":root["id"], "root_name":"gui_saved_root", "joint_id":joint["id"],
                        "worlds":{item["name"]:item["snapshot"] for item in state()["worlds"]},
                        "manual":{key:group("group_a")["manual"][key] for key in ("pose","script","payload","owner_name")},
                        "groups":{item["group_id"]:{"binding":{key:item[key] for key in ("instance","pose","source_group")},
                            "manual":{key:item["manual"][key] for key in ("pose","script","payload","owner_name")} if item["manual"] else {}}
                                  for item in state()["groups"] if item["world"] == "WorldA"}}
            (args.out / "expected.json").write_text(json.dumps(expected, indent=2) + "\n")
            shot("02-saved")
        (args.out / "results.json").write_text(json.dumps({"checks":checks, "failed":0,
            "completion_observations":completion_observations,
            "input":{"method":"PID-owned X11 keyboard/mouse input; read-only observer scroll/capture", "pid":args.pid,
                     "display":args.display}}, indent=2) + "\n")
    except BaseException:
        (args.out / "failure-state.json").write_text(json.dumps(state(), indent=2) + "\n")
        (args.out / "results.json").write_text(json.dumps({"checks":checks,"failed":1,"completion_observations":completion_observations}, indent=2) + "\n")
        raise


if __name__ == "__main__":
    main()
