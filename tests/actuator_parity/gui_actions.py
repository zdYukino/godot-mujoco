#!/usr/bin/env python3
"""Actual owned-window X11 input for aggregate list/marker selection parity."""
import argparse
import ctypes
import copy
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
    parser.add_argument("--reopen", action="store_true")
    parser.add_argument("--legacy-only",action="store_true")
    parser.add_argument("--alpha1-only",action="store_true")
    parser.add_argument("--current-boundary-only",action="store_true")
    args = parser.parse_args()
    checks = []
    observations = {}

    def check(ok, label):
        checks.append({"name":label, "passed":bool(ok)})
        assert ok, label

    def state():
        try: return json.loads((args.out / "state.json").read_text())
        except (FileNotFoundError, json.JSONDecodeError): return {}

    def wait(condition, label, seconds=35):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            os.kill(args.pid, 0)
            for log in (args.out.parent / "gui.log", args.out.parent / "gui_reopen.log"):
                if log.exists() and "SCRIPT ERROR:" in log.read_text(errors="replace"):
                    raise AssertionError("Graphical script failure; see " + str(log))
            value = state()
            if condition(value): return value
            time.sleep(.15)
        (args.out / "timeout-state.json").write_text(json.dumps(state(), indent=2))
        raise AssertionError(label)

    def request(**value):
        token = str(time.monotonic_ns())
        value["id"] = token
        temp = args.out / "request.tmp"
        temp.write_text(json.dumps(value)); temp.replace(args.out / "request.json")
        wait(lambda s: s.get("completed_request") == token, "observer-only request completes")

    def ready(s):
        return len(s.get("models", [])) == (3 if args.legacy_only else 6) and all(m["ready"] and not m["pending"] and not m["error"] for m in s["models"])

    wait(ready, "all transformed legacy/canonical models qualify")
    desktop = Desktop(args.pid, args.display)
    desktop.focus()

    def key(name, ctrl=False, shift=False, target=None):
        code = X.XKeysymToKeycode(desktop.d, X.XStringToKeysym(name.encode()))
        modifiers = (4 if ctrl else 0) | (1 if shift else 0) | (16 if name.startswith("KP_") else 0)
        for kind, mask in ((2,1), (3,2)):
            main_window = next(w["native"] for w in state()["windows"] if w["id"] == 0)
            candidates = []
            stack = desktop.children(desktop.root)
            expected = {main_window, target} if target else {main_window}
            while stack:
                window = stack.pop(); stack.extend(desktop.children(window))
                attributes = WindowAttributes()
                if window in expected and X.XGetWindowAttributes(desktop.d,window,ctypes.byref(attributes)) and attributes.map_state == 2:
                    candidates.append(window)
            assert candidates, "no mapped owned test Window"
            window = target if target in candidates else main_window
            X.XSetInputFocus(desktop.d,window,2,0); X.XSync(desktop.d,0)
            event = XEvent()
            event.mouse = MouseEvent(kind,0,1,desktop.d,window,desktop.root,0,0,0,0,0,0,modifiers,code,1)
            X.XSendEvent(desktop.d,window,0,mask,ctypes.byref(event)); X.XSync(desktop.d,0)
            with (args.out / "os-input.jsonl").open("a") as trace:
                trace.write(json.dumps({"kind":"key", "name":name, "event":kind,"modifiers":modifiers, "window":window, "pid":args.pid}) + "\n")
            time.sleep(.08)

    def click(rect):
        with (args.out / "os-input.jsonl").open("a") as trace:
            trace.write(json.dumps({"kind":"mouse", "rect":rect, "pid":args.pid, "windows":state().get("windows",[])}) + "\n")
        desktop.window_click(rect)

    def focus_viewport():
        viewport = state()["viewport"]
        x,y = viewport["origin"]; width,height = viewport["size"]
        # A stationary middle click focuses the editor view without selecting a
        # body or marker. F is then handled by the actual 3D viewport shortcut.
        rect = [x+width/2,y+height/2,2,2]
        window,lx,ly,gx,gy = desktop.enter(rect)
        for kind,mask,buttons in ((6,1<<6,0),(4,1<<2,0),(5,1<<3,1<<9)):
            event = XEvent()
            event.mouse = MouseEvent(kind,0,1,desktop.d,window,desktop.root,0,0,lx,ly,gx,gy,buttons,2,1)
            X.XSendEvent(desktop.d,window,0,mask,ctypes.byref(event)); X.XSync(desktop.d,0)
            with (args.out / "os-input.jsonl").open("a") as trace:
                trace.write(json.dumps({"kind":"viewport_focus", "event":kind, "button":2,"window":window,"pid":args.pid,"point":[gx,gy]}) + "\n")
            time.sleep(.1)
        wait(lambda s: s.get("focus",{}).get("class") == "Control", "stationary OS middle click focuses the 3D viewport")

    def front_view():
        if abs(state()["viewport"]["camera"]["basis"][2][2]-1) < 1e-5: return
        viewport = state()["viewport"]
        x,y = viewport["origin"]
        button = next(c for c in state()["controls"] if c.get("text") in ("Perspective","Orthogonal","透视","正交")
                      and x <= c["rect"][0] < x+120 and y <= c["rect"][1] < y+50)
        click(button["rect"])
        def menu(s):
            return next((p for p in s.get("popups",[]) if any(item["text"] in ("Front View","前视图","正视图") for item in p["items"])),None)
        wait(lambda s: menu(s) is not None,"actual viewport view menu exposes Front View")
        popup = menu(state())
        target = next(item["index"] for item in popup["items"] if item["text"] in ("Front View","前视图","正视图"))
        # PopupMenu handles ui_down from its initial -1 focus; Home is not a
        # menu-navigation action in this pinned editor.
        for _ in range(len(popup["items"])):
            previous = menu(state())["focused"]
            if previous == target: break
            key("Down",target=popup["native"])
            wait(lambda s: menu(s) is not None and menu(s)["focused"] >= 0 and menu(s)["focused"] != previous,
                 "each Down key advances the actual native view menu focus")
        check(menu(state())["focused"] == target,"native menu keyboard navigation reaches Front View")
        key("Return",target=popup["native"])
        wait(lambda s: not s.get("popups") and abs(s["viewport"]["camera"]["basis"][2][2]-1) < 1e-5,
             "actual Front View menu changes the editor camera")

    def row(path):
        request(scroll_path=path)
        def match(s):
            return next((r for r in s.get("rows",[]) if r.get("path",[])[-len(path):] == path), None)
        def visible(s):
            item = match(s)
            if not item: return False
            x,y,w,h = item["rect"]; tx,ty,tw,th = item["tree_rect"]
            return tx <= x+min(100,w/2) < tx+tw and ty <= y+h/2 < ty+th
        wait(visible, "SceneTree path settles inside its actual visible Tree: " + str(path))
        item = match(state())
        if not item["selected"]: click(item["rect"])
        for window in state()["windows"]:
            if window["id"] != 0 and window.get("focus_owner",{}).get("class") == "LineEdit":
                key("Escape", target=window["native"])
        wait(lambda s: bool(match(s) and match(s)["selected"]), "actual SceneTree selects " + str(path))

    def model(name, s=None): return next(m for m in (s or state())["models"] if m["name"] == name)
    def collection(name, s=None): return next(c for c in (s or state())["collections"] if c["model"] == name)
    def form(s=None): return (s or state())["forms"][0]
    def record(name, label, s=None):
        return next(r for r in model(name,s)["actuators"] if r["attrs"].get("name","").startswith(label))
    def selected_model(name):
        value = state(); row([name]); focus_viewport(); front_view(); focus_viewport(); key("f"); time.sleep(.5)
        wait(lambda s: abs(s["viewport"]["camera"]["basis"][2][2]-1) < 1e-5,
             "ordinary front-view shortcut establishes an unambiguous fixture ray")
        view = collection(name, value)
        path = view["path"].split("/"); path = path[path.index("GuiAuthor"):]
        row(path)
        wait(lambda s: len(s.get("forms",[])) == 1 and collection(name,s)["snapshot"].get("visible"), "selected-only native marker overlay: " + name)
        if not form()["controls"]["actuator_list"]["visible"]:
            inspector_tab = next(c for c in state()["controls"] if c.get("text") in ("Inspector","检查器"))
            click(inspector_tab["rect"])
        wait(lambda s: len(s.get("forms",[])) == 1 and form(s)["controls"]["actuator_list"]["visible"],
             "the selected model's actuator list is visible in the Inspector: " + name)
        return collection(name)
    def fingerprint(s=None):
        value = s or state()
        return ([(m["name"],m["digest"],m["compiler_requests"],m["candidate_requests"]) for m in value["models"]],value["history"]["version"])
    def select(identity):
        request(scroll_control=form()["controls"]["actuator_list"]["name"])
        items = form()["items"]
        index = next(i for i,item in enumerate(items) if item["id"] == identity)
        item = items[index]
        x,y,width,height = form()["controls"]["actuator_list"]["rect"]
        rx,ry,rw,rh = item["rect"]
        if x <= rx and y <= ry and rx+rw <= x+width and ry+rh <= y+height:
            click(item["rect"])
        else:
            # Native ItemList keyboard navigation also scrolls clipped overlap
            # rows into view. It never calls a selection/source API.
            click([x+4,y+4,max(2,width-16),min(18,height-8)])
            key("Home")
            for _ in range(index): key("Down")
        wait(lambda s: form(s)["binding"]["collection_selected_id"] == identity, "actual list selects exact source ID")
    def marker(name,label):
        point = next(p for p in collection(name)["points"] if p["name"].startswith(label))
        check(not point["behind"], "marker is in front of the actual editor camera")
        x,y = point["point"]
        viewport = state()["viewport"]
        ox,oy = viewport["origin"]; width,height = viewport["size"]
        check(ox+2 < x < ox+width-2 and oy+2 < y < oy+height-2, "actual marker click is inside editor 3D viewport")
        click([x-1,y-1,2,2])
    def text(item,value,submit=True):
        request(scroll_control=item["name"])
        controls = list(form()["fields"].values()) + list(form()["controls"].values())
        item = next(field for field in controls if field["name"] == item["name"])
        click(item["rect"]); key("a",ctrl=True); key("BackSpace")
        for char in value:
            key("minus",shift=True) if char == "_" else key({".":"period","-":"minus"}.get(char,char))
        if submit: key("Return")
    def shot(label):
        request(capture=label + ".png")
        (args.out / (label + ".json")).write_text(json.dumps(state(),indent=2) + "\n")

    def draft_selection_boundary(route):
        selected_model("VisualA")
        a = record("VisualA","motor_h")["id"]
        b = record("VisualA","velocity_s")["id"]
        original_a = copy.deepcopy(next(r for r in model("VisualA")["actuators"] if r["id"] == a))
        original_b = copy.deepcopy(next(r for r in model("VisualA")["actuators"] if r["id"] == b))
        select(a)
        before = fingerprint()
        action = state()["history"]["action"]
        changed_name = "draft_" + route + "_a"
        text(form()["fields"]["name"],changed_name,submit=False)
        time.sleep(.3)
        check(fingerprint() == before,"focused A draft is not yet a source/history/compiler mutation: " + route)
        marker("VisualA","velocity_s") if route == "marker" else select(b)
        wait(lambda s: ready(s) and any(r["id"] == a and r["attrs"].get("name") == changed_name for r in model("VisualA",s)["actuators"]),
             "normal focus exit commits draft to originally bound A: " + route)
        wait(lambda s: collection("VisualA",s)["selected_id"] == b and form(s)["binding"]["bound_id"] == b,
             "actual " + route + " click selects B through A draft commit")
        time.sleep(.8)
        check(next(r for r in model("VisualA")["actuators"] if r["id"] == b) == original_b,
              "B source stays unchanged across focused A draft: " + route)
        check(collection("VisualA")["selected_id"] == b and form()["binding"]["bound_id"] == b,
              "late A acknowledgement preserves selected B: " + route)
        check(state()["history"]["action"] == action + 1,"A focus-exit gesture adds exactly one Undo action: " + route)
        shot("draft-" + route + "-selection-boundary")
        row(["VisualA"]); key("z",ctrl=True)
        wait(lambda s: ready(s) and next(r for r in model("VisualA",s)["actuators"] if r["id"] == a) == original_a,
             "one ordinary Undo restores A draft only: " + route)
        check(next(r for r in model("VisualA")["actuators"] if r["id"] == b) == original_b,
              "one Undo leaves B unchanged: " + route)

    def toggle_foreground(visible,name="OpaqueForeground"):
        request(scroll_path=[name])
        item = next(r for r in state()["rows"] if r.get("path",[])[-1:] == [name])
        buttons = item["buttons"]
        candidates = [b for b in buttons if any(word in b["tooltip"].lower() for word in ("visib","可见","显示","隐藏"))]
        check(len(candidates) == 1 or len(buttons) == 1,"ordinary SceneTree eye button is uniquely observed")
        rect = (candidates or buttons)[0]["rect"]
        # Tree validates a button press against its live local pointer as well
        # as the event coordinates. Move the OS pointer inside this owned
        # Window before delivering the ordinary native button click.
        window,lx,ly,gx,gy = desktop.enter(rect)
        desktop.move(gx,gy)
        with (args.out / "os-input.jsonl").open("a") as trace:
            trace.write(json.dumps({"kind":"owned_pointer_motion","window":window,"pid":args.pid,"point":[gx,gy]}) + "\n")
        click(rect)
        wait(lambda s: s["foregrounds"][name]["visible"] == visible,"actual SceneTree eye changes foreground visibility")

    def opaque_occlusion_boundary():
        selected_model("VisualA")
        identity = record("VisualA","velocity_h")["id"]
        toggle_foreground(True)
        selected_model("VisualA"); select(identity)
        point = next(p for p in collection("VisualA")["points"] if p["source_id"] == identity)
        wall = state()["occluder"]
        center = wall["transform"]["origin"]; size = wall["size"]; world = point["world"]
        check(abs(world[0]-center[0]) < size[0]/2 and abs(world[1]-center[1]) < size[1]/2
              and center[2]-size[2]/2 > world[2]+.3,
              "front-view native marker ray is fully behind the authored opaque foreground mesh")
        before = fingerprint()
        request(boundary="opaque_occlusion.selection.begin")
        shot("opaque-foreground-before-click")
        marker("VisualA","velocity_h")
        wait(lambda s: any(path.endswith("/OpaqueForeground") for path in s["selected"])
             and all(not c["snapshot"].get("visible") for c in s["collections"]),
             "fully occluded marker click passes through to ordinary foreground body selection")
        check(fingerprint() == before,"occluded marker/body selection creates zero source/history/compiler work")
        request(boundary="opaque_occlusion.selection.end")
        shot("opaque-foreground-ordinary-selection")
        toggle_foreground(False)
        selected_model("VisualA")
        marker("VisualA","velocity_h")
        wait(lambda s: collection("VisualA",s)["selected_id"] == identity and form(s)["binding"]["bound_id"] == identity,
             "the same native marker is mouse-pickable after ordinary eye hiding of its occluder")
        for name in ("TransparentForeground","BackfaceForeground"):
            toggle_foreground(True,name)
            selected_model("VisualA")
            observed = state()["foregrounds"][name]
            check(observed["material"]["transparency"] == 1 and abs(observed["material"]["alpha"]-.2) < 1e-6
                  if name == "TransparentForeground" else
                  observed["material"]["cull_mode"] == 0 and observed["transform"]["basis"][2][2] < -.99999,
                  "actual transparent/backface foreground material and orientation are retained: " + name)
            before = fingerprint()
            request(boundary=name + ".selection.begin")
            marker("VisualA","velocity_h")
            wait(lambda s: collection("VisualA",s)["selected_id"] == identity and form(s)["binding"]["bound_id"] == identity,
                 "rendered transparent or culled foreground does not suppress visible native marker: " + name)
            check(fingerprint() == before,"visible marker selection through foreground creates zero source/history/compiler work: " + name)
            request(boundary=name + ".selection.end")
            shot(name + "-visible-marker")
            toggle_foreground(False,name)
        for name in ("OverlayForeground","NextPassForeground","CutoutForeground"):
            toggle_foreground(True,name)
            selected_model("VisualA")
            material = state()["foregrounds"][name]["material"]
            check(material["transparency"] == 2 and material["alpha"] == 1 if name == "CutoutForeground" else
                  material["transparency"] == 1 and material["overlay_transparency" if name == "OverlayForeground" else "next_pass_transparency"] == 0,
                  "actual opaque extra-pass/cutout material is retained: " + name)
            before = fingerprint()
            request(boundary=name + ".selection.begin")
            shot(name + "-before-click")
            marker("VisualA","velocity_h")
            wait(lambda s: any(path.endswith("/" + name) for path in s["selected"])
                 and all(not c["snapshot"].get("visible") for c in s["collections"]),
                 "opaque extra material pass rejects hidden marker and preserves ordinary node selection: " + name)
            check(fingerprint() == before,"extra-pass occluded selection creates zero source/history/compiler work: " + name)
            request(boundary=name + ".selection.end")
            shot(name + "-ordinary-selection")
            toggle_foreground(False,name)
        alpha1_occlusion_boundary()

    def alpha1_occlusion_boundary():
        identity = record("VisualA","velocity_h")["id"]
        # The pinned renderer's uniform ALPHA+alpha1 pass fully covers this
        # target. Keep its selection cue elsewhere so the RGB evidence is clear.
        name = "AlphaOneForeground"
        toggle_foreground(True,name)
        selected_model("VisualA"); select(record("VisualA","position_h")["id"])
        before = fingerprint()
        request(boundary=name + ".selection.begin")
        shot(name + "-before-click")
        marker("VisualA","velocity_h")
        wait(lambda s: any(path.endswith("/" + name) for path in s["selected"])
             and all(not c["snapshot"].get("visible") for c in s["collections"]),
             "uniform alpha1 transparent pass rejects the hidden marker and preserves ordinary node selection")
        observations["alpha1_transparent_pass"] = {"marker_selected":collection("VisualA")["selected_id"] == identity,
                                                    "selected_nodes":state()["selected"],"foreground":state()["foregrounds"][name],
                                                    "review":"Inspect before-click screenshot for native RGB visibility; target selection cue is on a different marker"}
        check(fingerprint() == before,"alpha1 foreground selection creates zero source/history/compiler work")
        request(boundary=name + ".selection.end")
        shot(name + "-actual-selection")
        toggle_foreground(False,name)

    def current_boundary_sample():
        for name in ("VisualA","CanonicalB"):
            selected_model(name)
            before = fingerprint()
            request(boundary=name + ".selection.begin")
            a = record(name,"position_h")["id"]
            b = record(name,"velocity_s")["id"]
            select(a)
            wait(lambda s: collection(name,s)["snapshot"].get("selected_id") == a and form(s)["binding"]["bound_id"] == a,
                 "current list selects the exact native/source marker and detail: " + name)
            marker(name,"velocity_s")
            wait(lambda s: collection(name,s)["selected_id"] == b and form(s)["binding"]["bound_id"] == b,
                 "current actual marker click selects matching source list/detail: " + name)
            view = collection(name); snapshot = view["snapshot"]; owner = model(name)
            native = next(r for r in snapshot["records"] if r["source_id"] == b)
            check(snapshot["generation"] and snapshot["model_id"] == owner["id"] and snapshot["instance_id"] == owner["instance"],
                  "current qualified marker generation belongs to the actual source instance: " + name)
            check(native["native_name"] == next(r["attrs"]["name"] for r in owner["actuators"] if r["id"] == b),
                  "current source ID joins exact native binding: " + name)
            check(ready(state()) and view["children"] == 0,"current readiness is settled with no per-record nodes: " + name)
            shot(name + "-current-boundary")
            time.sleep(.4)
            check(fingerprint() == before,"current settled list/click interval creates zero source/history/compiler work: " + name)
            request(boundary=name + ".selection.end")

    try:
        initial_models = copy.deepcopy(state()["models"])
        check(state()["marker_api_available"], "real registered actuator gizmo exposes read-only observations")
        check(len(state()["collections"]) == (3 if args.legacy_only else 6) and all(c["children"] == 0 for c in state()["collections"]), "one aggregate per duplicate/zero model and no per-actuator nodes")
        time.sleep(1.2)
        if args.current_boundary_only:
            if args.reopen:
                expected = json.loads((args.out.parent / "gui/expected.json").read_text())
                check([[m["name"],m["instance"],m["digest"]] for m in state()["models"]] == expected["models"],
                      "current fresh process retains normally saved source and instance identities")
            current_boundary_sample()
            if not args.reopen:
                key("s",ctrl=True); time.sleep(1.2); wait(ready,"ordinary current-editor Ctrl+S settles")
                shot("current-normal-saved-markers")
                expected = {"models":[[m["name"],m["instance"],m["digest"]] for m in state()["models"]]}
                (args.out / "expected.json").write_text(json.dumps(expected,indent=2) + "\n")
        elif args.alpha1_only:
            alpha1_occlusion_boundary()
            before = fingerprint()
            request(boundary="header_layout.selection.begin")
            selected_model("VisualA")
            sections = [c for c in state()["controls"] if c.get("section")]
            check(not [c for c in sections if not c.get("properties")],"collection Inspector contains no empty builtin group/subgroup sections")
            usage = collection("VisualA")["property_usage"]
            check(bool(usage["transform"] & 2) and bool(usage["position"] & 4),
                  "ordinary Node3D transform storage and position editor flags are retained")
            shot("actuators-header-layout")
            check(fingerprint() == before,"header/layout inspection creates zero source/history/compiler work")
            request(boundary="header_layout.selection.end")
        elif args.reopen:
            expected = json.loads((args.out.parent / "gui/expected.json").read_text())
            check([[m["name"],m["instance"],m["digest"]] for m in state()["models"]] == expected["models"], "fresh process retains normally saved author/instance identities")
            selected_model("VisualA")
            check(any(r["attrs"].get("name") == "renamed_marker" for r in model("VisualA")["actuators"]), "fresh process retains marker rename source")
            shot("independent-reopen-markers")
        else:
            check([a["id"] for a in model("VisualA")["actuators"]] == [a["id"] for a in model("VisualB")["actuators"]]
                  and model("VisualA")["instance"] != model("VisualB")["instance"],
                  "duplicated model source IDs remain independently qualified by instance identity")
            for name in (("VisualA","VisualB") if args.legacy_only else ("VisualA","VisualB","CanonicalA","CanonicalB")):
                selected_model(name)
                first = record(name,"motor_h")["id"]
                overlap = record(name,"overlap_h")["id"]
                distinct = record(name,"velocity_s")["id"]
                before = fingerprint()
                request(boundary=name + ".selection.begin")
                select(distinct)
                wait(lambda s: collection(name,s)["snapshot"].get("selected_id") == distinct, "list selection identifies matching marker")
                if name == "VisualA":
                    text(form()["controls"]["search_box"],"velocity")
                    wait(lambda s: len(form(s)["items"]) == 2,"actual search filters the two native velocity source entries")
                    text(form()["controls"]["search_box"],"")
                    wait(lambda s: len(form(s)["items"]) == 8,"actual search clear restores the source roster")
                    for opened in (True,False):
                        toggle = form()["controls"]["advanced_toggle"]
                        request(scroll_control=toggle["name"])
                        click(form()["controls"]["advanced_toggle"]["rect"])
                        wait(lambda s: form(s)["controls"]["advanced_toggle"]["pressed"] == opened,"actual advanced fold changes only presentation")
                shot(name + "-list-selection")
                select(overlap)
                check(collection(name)["selected_id"] == overlap, "overlapping marker remains exactly accessible through list")
                marker(name,"motor_h")
                wait(lambda s: collection(name,s)["selected_id"] == first, "real overlapping mouse hit uses stable source-order tie")
                marker(name,"velocity_s")
                wait(lambda s: collection(name,s)["selected_id"] == distinct and form(s)["binding"]["bound_id"] == distinct, "real marker click synchronizes list and selected detail")
                shot(name + "-mouse-selection")
                time.sleep(.8)
                check(fingerprint() == before, "settled list/marker selection creates zero source/history/compiler work: " + name)
                request(boundary=name + ".selection.end")
                row([name])
                wait(lambda s: all(not c["snapshot"].get("visible") for c in s["collections"]), "selecting another node hides every aggregate overlay")
            for name in (("ZeroModel",) if args.legacy_only else ("ZeroModel","CanonicalZero")):
                row([name]); view = collection(name)
                path = view["path"].split("/"); row(path[path.index("GuiAuthor"):])
                wait(lambda s: collection(name,s)["snapshot"].get("records",[]) == [], "selected zero-record model has no native markers")
            opaque_occlusion_boundary()
            request(boundary="source_edits.begin")
            draft_selection_boundary("marker")
            draft_selection_boundary("list")
            selected_model("VisualA")
            source = record("VisualA","position_h")["id"]
            select(source)
            old_generation = collection("VisualA")["snapshot"]["generation"]
            text(form()["fields"]["name"],"renamed_marker")
            wait(lambda s: ready(s) and any(r["id"] == source and r["attrs"].get("name") == "renamed_marker" for r in model("VisualA",s)["actuators"]), "actual Inspector rename preserves source ID")
            wait(lambda s: collection("VisualA",s)["snapshot"].get("generation") not in ("",old_generation), "rename retires obsolete marker generation")
            check(any(r["source_id"] == source and r["native_name"] == "renamed_marker" for r in collection("VisualA")["snapshot"]["records"]), "renamed source binds current native marker")
            shot("renamed-marker")
            old_point = next(point["point"] for point in collection("VisualA")["points"] if point["source_id"] == source)
            click(form()["controls"]["delete_button"]["rect"])
            wait(lambda s: ready(s) and all(r["id"] != source for r in model("VisualA",s)["actuators"]), "actual Delete control retires selected marker source")
            check(all(r["source_id"] != source for r in collection("VisualA")["snapshot"].get("records",[])), "deleted marker cannot remain in current hit map")
            after_delete = fingerprint()
            click([old_point[0]-1,old_point[1]-1,2,2])
            wait(lambda s: all(not c["snapshot"].get("visible") for c in s["collections"]), "real click on retired marker is an ordinary miss and releases aggregate selection")
            check(fingerprint() == after_delete,"stale marker mouse position creates no source/history/compiler work")
            row(["VisualA"])
            key("z",ctrl=True)
            wait(lambda s: ready(s) and any(r["id"] == source for r in model("VisualA",s)["actuators"]), "ordinary Undo restores marker source identity")
            selected_model("VisualA"); select(source)
            wait(lambda s: any(r["source_id"] == source for r in collection("VisualA",s)["snapshot"].get("records",[])), "Undo publishes a fresh marker mapping")
            key("s",ctrl=True); time.sleep(1.2); wait(ready,"ordinary Ctrl+S settles")
            request(boundary="source_edits.end")
            check(all(m["physical"] == next(old["physical"] for old in initial_models if old["name"] == m["name"]) for m in state()["models"]),
                  "marker author commands preserve every physical body/joint/geometry source record")
            check(all(m["digest"] == next(old["digest"] for old in initial_models if old["name"] == m["name"]) for m in state()["models"] if m["name"] != "VisualA"),
                  "source-ID marker edits remain confined to the selected model instance")
            shot("normal-saved-markers")
            expected = {"models":[[m["name"],m["instance"],m["digest"]] for m in state()["models"]]}
            (args.out / "expected.json").write_text(json.dumps(expected,indent=2) + "\n")
        (args.out / "results.json").write_text(json.dumps({"checks":checks,"observations":observations,"failed":0,"input":{"method":"PID-scoped OS XSendEvent mouse/key; no direct picker/selection/source APIs","display":args.display,"pid":args.pid,"windows":state()["windows"],"screenshots":"owned Godot Window viewport textures"}},indent=2) + "\n")
        print("ACTUATOR_VISUAL_GUI_PASS",len(checks))
    except BaseException:
        try: request(capture="failure.png")
        except BaseException: pass
        (args.out / "failure-state.json").write_text(json.dumps(state(),indent=2) + "\n")
        (args.out / "results.json").write_text(json.dumps({"checks":checks,"failed":1},indent=2) + "\n")
        raise


if __name__ == "__main__":
    main()
