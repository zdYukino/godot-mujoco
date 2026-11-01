Run against the pinned Godot after building the current native addon:

```sh
python3 tests/actuator_authoring/run.py --godot /absolute/path/to/Godot_v4.7.2-stable_mono_linux.x86_64 --out /tmp/actuator-authoring-fresh --display :CURRENT
```

The output directory must be fresh. The runner copies the addon and fixtures,
uses private XDG directories, validates imported scripts, exercises source
commands and the editor's asynchronous native candidate boundary, and runs
actual graphical CRUD/Undo/Ctrl+S followed by an independent editor process.
The display must be the current accessible owned graphical session; no display
number is assumed. Only the isolated editors started by this runner are closed.

`manifest.json` pins the Godot binary and actual staged addon/test hashes.
For an explicitly coordinated immutable acceptance bundle, pass
`--addons-from /absolute/path/to/captured/addons`. The manifest records that
bundle's path and labels it `explicit_frozen_bundle`; such a result covers that
captured input rather than later changes in the shared workspace.
`results.json`, strict logs, per-gesture state JSON and rendered screenshots are
kept under the output directory. `--suite source`, `--suite editor` and
`--suite gui` support focused diagnosis; `--suite lifecycle` isolates native
collection history/retirement/save boundaries, `--suite retirement` covers late
Inspector delivery, and `--suite race` checks native rename/reparent/pose during
an actuator candidate. `--suite publication` isolates identical generated-resource
bytes/stamps across independent native producers and two-model idle stability.
`--suite units` checks family-specific control-unit labels without starting the
editor or compiling a model; these checks also run in `source` and `all`.
Full acceptance uses default `all`.
`--prepare-only` copies the project without invoking the engine. After import,
six fast `--check-only --script` preflights catch test parser failures before
runtime stages. They use the imported tools build's editor symbol context without
starting EditorNode; pinned Godot's `--editor --check-only` early return leaks
startup RIDs. Actual editor/GUI execution still supplies runtime acceptance.

The GUI observer extends the existing node-authoring observer, and its driver
uses the same PID-scoped X11 adapter. It does not submit source commands or
change author properties. Source edits come from ordinary rendered widgets.
The SceneTree collection checks use actual Ctrl+D/Delete and Undo/Redo before
actuator CRUD, and saved scenes must exclude retired history placeholders.
Mouse input uses its `window_click` XSendEvent method. Native key events resolve
the currently mapped window owned by the test PID for each press/release, so
closing a popup cannot send release to a retired window. Screenshots come from that Godot
Window's rendered viewport; a desktop lock stays untouched. Observer requests
only scroll the view, capture state/images or close the isolated test.
SceneTree selection avoids re-clicking an already selected label and closes any
inline name-edit draft through Escape. Focus is observed per Window because the
inline editor has a separate viewport. Native shortcuts are checked against
observed key events and the active built-in Shortcut definitions. Collection
identity follows its typed ObjectID and owner; Godot's unique name suffix is
allowed after history restoration.

Headless/native acceptance keeps `3d/physics_engine="MuJoCo"`. GUI stages remove
that line only in the copied project and use Godot's default editor physics.
The pre-existing minimal MuJoCo backend rejects editor class-probing shapes
(`_separation_ray_shape_create` / `_shape_set_data`); the erroring source is
unchanged from the frozen baseline. This environment adjustment does not
suppress errors or replace the native author compiler: GUI source gestures
still validate through the identical native `MjEditorDocument` and isolated
workers. `gui-editor-environment.json` records the exact setting delta and native
library hashes. Original G1 runtime acceptance remains a later integrated gate
with its actual runtime setup.

Compile request counts prove browsing does not schedule work; native compile
instrumentation and G1 CPU/numerical acceptance belong to the later integrated
actuator validation suite.
