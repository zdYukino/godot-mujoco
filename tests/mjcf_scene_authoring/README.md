# Canonical MJCF scene authoring acceptance

Run child A's implemented suite in a fresh output directory:

```bash
python3 tests/mjcf_scene_authoring/run.py \
  --out /tmp/mjcf-canonical-merge \
  --godot /absolute/path/to/Godot_v4.7.2-stable_mono_linux.x86_64 \
  --suite merge
```

The runner copies the current addon and fixtures into its output project. It
builds `native_probe.cpp` against the pinned MuJoCo 3.16.0 SDK, verifies that the
SDK and staged addon libraries have identical SHA-256 hashes, and records the
actual tested source and engine identities. `--mujoco-root` (or
`GMJ_MUJOCO_ROOT`) overrides the default `build-linux/_deps/mujoco-src` SDK.
A C++17 compiler is required.

The source tests cover immutable plans/candidates, deterministic ID/name/class
maps, source-presence conflicts and mixed choices, group membership/current
names, independent initial pose/controls/mesh settings, provenance, shared-file
dependencies, stale target/source/context/generation, cancellation by abandoning
a plan, dependency races, invalid sky-source mixtures, incompatible compiler
settings and existing unsupported import cases.

The standalone native process loads each original source, an independently
placed incoming reference and the merged XML. It compares complete inventories,
resolved typed references, body mass/inertia, body/geom/site/camera/light poses,
joint ranges/reference/spring/initial values, actuator gains/transmissions/
controls, sensor targets, tendon paths, contact/equality/tuple references and
material/mesh/texture data. A separate case proves repeated main-default
inheritance. An explicit native compile failure remains a failure to validate a
source-ready candidate.

The independently placed reference retains the original compiler/defaults and
places its worldbody under one standard frame. Free initial qpos is transformed
once into canonical MJCF world coordinates. This also lets native MuJoCo
evaluate tracking cameras' global-up behavior rather than assuming their final
rotation is the placement times their unplaced rotation.

`identity.json`, `fixture-sha256.json`, `source-results.json`,
`native-results.json`, logs and the standalone XML/state/native observations
under `project/evidence/` are retained. Pose comparisons allow `2e-6` for Godot's
Vector3/Quaternion storage; other compiled numeric comparisons use `2e-9`.
Literal visual expectations are first represented as the native float32 type.
Source conflict equality itself uses exact parsed doubles.

Run the World authoring suite in another fresh directory:

```bash
python3 tests/mjcf_scene_authoring/run.py \
  --out /tmp/mjcf-world-authoring \
  --godot /absolute/path/to/Godot_v4.7.2-stable_mono_linux.x86_64 \
  --suite authoring --display :1
```

It tests scoped source commands, strict group membership/history,
one World manager, cross-group native Undo/candidate races, independent World
duplication, and existing full-document export from World/group/descendant and
minimal World targets. Exported XML/assets are loaded independently by MuJoCo.
The focused production Inspector widget stage checks completed-name drafting,
Enter/focus-exit/save flushing, Escape, invalid text and stale target/source/
history fences. It uses ordinary Control signals headlessly and makes no native
keyboard or graphical-save claim.
The actual graphical editor stage uses PID-owned keyboard/mouse input for source
Inspector edits, Model group-root Ctrl+D/Delete and Undo/Redo, scoped Actuator
pickers, existing export dialogs and ordinary Ctrl+S, followed by a separate
process reopening the saved scene. Root history checks compare exact document
snapshots, native Node identities, placement, membership and initial controls.
Real name input must leave source/history/compiler jobs unchanged while typing;
Enter/focus exit commits once, Escape discards, and focused Ctrl+S flushes a valid
draft before fresh-process reopen. Native completion-to-observed-readiness times
include input handling and observer ticks; they are not isolated CPU timings.
An ordinary scripted child under an authored body must retain its scene owner,
script and payload through native history and the independent saved reopen.

The authoring suite also reads the actual G1 source Resource and its declared
dependencies into an isolated canonical World. It prepares the complete preview,
records settled source-query/native-intent-scan timings, and exercises a real
selected-body Inspector edit, Undo, Ctrl+S and a fresh graphical reopen. The
original example scene and dependency files are never modified. This is an
editor usability observation; it does not enable legacy migration or canonical
F5, and its paced input duration is not a CPU performance comparison.

`--native-seed /absolute/path/to/seed` optionally takes frozen addon `bin/` and
`native_view/bin/` directories. Their staged hashes are recorded independently
of current root binaries. This permits a coherent source test while another
task builds native code privately. The seeded MuJoCo library must still match
the selected SDK exactly.

The development flag `--authoring-headless-only` runs source/editor/export gates
and G1 prepare/query gates, and explicitly reports graphical edit/save/reopen
as not run. Normal `--suite authoring` requires all four graphical stages.
Shared displays require an
exclusive input window while those stages run.

Run the focused canonical native-runtime suite after building the current native
extension:

```bash
python3 tests/mjcf_scene_authoring/run.py \
  --out /tmp/mjcf-native-focused \
  --godot /absolute/path/to/Godot_v4.7.2-stable_mono_linux.x86_64 \
  --suite native
```

This suite uses a real headless runtime and worker. It covers exactly-once
composition, independent group handles/aliases and checked controls, World/group
placement, source-free ordinary-body augmentation, state-preserving live changes,
failed-candidate retention, scoped presets, native scene values and the display
preference policy. It explicitly reports native images, GUI, GL-OFF and the full
regression matrix as user-owned checks. A focused pass is not a rendered-image
or full acceptance result. `--native-seed` can select a coherent private build as
described above.

The `import`, `scene`, `migration` and `all` selections remain unimplemented and
fail explicitly; do not use `--suite all` as a full acceptance command. C/D and
fresh-import probes are staged-editor checks with source/native receipts under
the corresponding Trellis task research. `fresh_import_editor_acceptance.gd`
uses the real editor transaction and native history; it is not a standalone
SceneTree script.

Current examples are upgraded in place. There is no generic old-project upgrade
entry point. The development converter is `scripts/dev/canonicalize_examples.py`;
it defaults to private candidates and requires `--apply` to change example scenes.
Use the [scene-authoring guide](../../docs/mjcf-scene-authoring.zh-CN.md) for the
user-owned full GUI/render/persistence/regression checklist.
