# Actuator and original G1 validation

The implementation is ready for user-owned full validation. Necessary agent
checks are recorded in the task handoff; they do not certify the full numerical,
GUI, native-GL, performance, compatibility or regression gates below.

## Private numerical native build

`GMJ_ACTUATOR_PARITY` defaults **OFF**. Ordinary builds expose no lease method or
capture hooks. Build the test-enabled addon in a private build/output directory;
keep both native output directories private. Do not install this library into
the repository's addon, a production export or an unmodified performance run.

From the repository root, with the pinned dependencies already in `build-linux`:

```sh
PARITY_BUILD=$(mktemp -d /tmp/gmj-actuator-build.XXXXXX)
cmake -S . -B "$PARITY_BUILD/build" \
  -DFETCHCONTENT_SOURCE_DIR_GODOT-CPP:PATH="$PWD/build-linux/_deps/godot-cpp-src" \
  -DFETCHCONTENT_SOURCE_DIR_MUJOCO:PATH="$PWD/build-linux/_deps/mujoco-src" \
  -DFETCHCONTENT_UPDATES_DISCONNECTED:BOOL=ON \
  -DGMJ_ACTUATOR_PARITY:BOOL=ON \
  -DGMJ_NATIVE_VIEW_EXPERIMENTAL:BOOL=ON \
  -DGMJ_ADDON_BIN:PATH="$PARITY_BUILD/native/addon" \
  -DGMJ_NATIVE_VIEW_BIN:PATH="$PARITY_BUILD/native/native_view"
cmake --build "$PARITY_BUILD/build" --parallel 8
```

This creates a separate CMake cache. Reusing an existing build directory requires
saving and restoring **all original typed cache values**, including both output
paths and the test flag, after the private build. Production and test-enabled
native libraries must not be exchanged while another process is using them.

## Runnable numerical modes

Every `--out` must be new or empty. Supply the pinned Godot 4.7.2 Mono binary and
a complete coherent addon bundle. `--native-from` overlays only the explicitly
chosen private native stage; no repository library is changed.

```sh
GODOT_BIN="$PWD/third_party/godot/Godot_v4.7.2-stable_mono_linux.x86_64"

# One N=1 numerical case plus checked-IO and bounded lease/lifetime checks.
python3 tests/actuator_parity/run.py --suite dynamics --dynamics-mode smoke \
  --godot "$GODOT_BIN" --native-from "$PARITY_BUILD/native" \
  --out "$(mktemp -d /tmp/gmj-actuator-smoke.XXXXXX)"

# Complete six-family small matrix, or only the original canonical G1 matrix.
python3 tests/actuator_parity/run.py --suite dynamics --dynamics-mode small \
  --godot "$GODOT_BIN" --native-from "$PARITY_BUILD/native" \
  --out "$(mktemp -d /tmp/gmj-actuator-small.XXXXXX)"
python3 tests/actuator_parity/run.py --suite dynamics --dynamics-mode g1 \
  --godot "$GODOT_BIN" --native-from "$PARITY_BUILD/native" \
  --out "$(mktemp -d /tmp/gmj-actuator-g1.XXXXXX)"

# Both numerical matrices; no GUI/performance claim.
python3 tests/actuator_parity/run.py --suite dynamics --dynamics-mode all \
  --godot "$GODOT_BIN" --native-from "$PARITY_BUILD/native" \
  --out "$(mktemp -d /tmp/gmj-actuator-dynamics.XXXXXX)"
```

`--dynamics-mode lease` runs only bounded lease/invalid-input checks and leaves
`numerical_complete: false`. `--prepare-only` freezes/stages files without engine
execution. The normal `--suite visual` modes are unchanged; see [README](README.md).
`--suite all --display <owned-display>` runs full B visual acceptance followed by
D's `all` numerical mode. It requires graphical authorization and does not
replace the original-G1 manual/CPU/regression gates. Visual scope flags are
rejected with the dynamics suite and with the complete combined suite.

The small matrix contains two canonical groups with the same local actuator
names and different gains/controls. Each contains motor/position/velocity on
hinge/slide joints, unit/nonunit/negative gears and scalar force/control limits.
The 25 independent reset cases cover zero, positive, negative, lower-bound and
upper-bound controls at N=0,1,10,100,500. Group B receives the opposite control;
its position and velocity gains differ independently. Range/NaN/Inf/missing and
stale checked-IO rejections must retain the prior value. N=1 limit cases require
actual signed output-force saturation as well as cap metadata.

The 61 original-G1 cases are reset N=0; positive and negative 25-step probes for
each of the 29 joints; one alternating 100-step case; and one unchanged-initial
500-step case. Each signed delta is at most .02 rad and remains inside the
source control range. The runner copies the actual saved G1 scene and all its
physical/source resources. Only interactive viewer components are quiesced in
the private test instance. Free base, gravity, contact, floor, heightfields,
manual geometry and placements remain part of its actual native composed MJB.
No standing, balance, walking or target-convergence result is claimed.

## Exact observations and oracle

The test bridge only acquires a main-thread, active, paused, committed world.
It rejects pending source/preset/world/viewer commands, native worker threads,
plugins, mocap, activation state, control noise, perturbation, history replay,
MuJoCo callbacks and independent Godot rigid-body/native-joint force producers.
Ordinary static collision terrain remains allowed. Lease identity fences the
World/Space lifetime, committed native revision, design revision, mapping and
state generations. Full integration equality detects undeclared state writes.

A monotonic 1..10000 ms deadline is checked before queued work and on paused or
inactive ticks. Tagged queued commands cannot execute after lease expiry or
release. Rejected owned operations, cancellation, independent resets, pending
source/replacement, close/free, timeout and completed capture retire the lease.
The lease stores only owned values, never an `mjData` pointer. Automatic paused
`mj_forward` is suppressed only during a valid lease; `pause_update=false` alone
continues to have its ordinary warm-start meaning.

Every case uses the real production `reset_initial`, source-ID checked scalar
access and exact-step queue. Capture schema 2 records:

| Record | Actual native boundary |
| --- | --- |
| `initial` | `initial_after_reset`, after production candidate forward and warm-start zero |
| `input` | `input_after_control`, after accepted checked writes, with no forward |
| `trajectory` | `after_exact_step`, after every actual `mj_step` and existing after-step hook |
| `terminal` | `terminal_pre_batch_forward`, before the production final forward |
| `post` | `post_batch_forward`, after the unchanged production final forward |
| `display` + `packet` | Actual `mjv_copyData` → `mjv_updateScene` frozen CPU frame from that post boundary |

N=0 has no step or final forward; `post.phase` is `zero_step_no_forward`.
Each native snapshot includes the full `mjSTATE_INTEGRATION`, time, raw
qpos/qvel/ctrl/activation, warm start, actual actuator/output/generalized and
constraint forces, applied forces, contacts and every native warning counter.
`nactuator`, `nu`, `nout`, per-record control/output addresses and counts remain
separate. The frame is explicitly retired as a test-owned CPU frame, never
acknowledged as displayed. Graphical presentation is covered separately by B.

The standalone oracle links only MuJoCo 3.16.0. It loads the exported actual MJB,
reconstructs the reset's declared derived caches, restores the captured complete
initial integration state, assigns the declared controls, performs the exact
integer steps and existing final forward, and independently generates native
markers. It never substitutes a fresh-forward force measurement or captured
anchor/axis arrays for dynamic terminal/display parity. `scene_geoms.bin` is
also independently decoded using the pinned ABI, then compared with both the
Godot projection and the independently generated same-schedule native frame.

Expected source IDs, names, targets, shortcut family, gear, gains and limits
come from independent source parsing. G1 intent additionally validates its
pinned URDF/effort manifest, all 29 original joint aliases and source IDs,
kp10/kv5/unit gear, and the actual saved posture targets. A shared wrong native
binding therefore cannot pass merely because both simulators load its MJB.
Full named initial pose/controls, physical inventory, collision masks, complete
native options and source/input/library/test hashes are retained for diagnosis.

## Gates and results

No threshold is widened by the runner:

| Quantity | Gate |
| --- | --- |
| IDs, mapping, enums, counts, limiter flags | Exact |
| Controls, authored gain/gear/range fields | abs 1e-12 + rel 1e-10 |
| Exact native time | abs 1e-10 s |
| Small qpos/qvel | abs 1e-9 + rel 1e-8 |
| G1 qpos | abs 1e-6 + rel 1e-6 |
| G1 qvel | abs 1e-5 + rel 1e-6 |
| Same-phase actual forces | abs 1e-8 + rel 1e-7; cap plus at most 1e-8 |
| Marker centre/size | abs 1e-5 m + rel 1e-6 |
| Marker normalized axis | angle ≤1e-4 rad |
| Native CPU RGBA | abs 1e-6 |

Free/ball quaternion comparisons accept q and -q. All observed numbers must be
finite and native warning counters must stay zero. Investigate model/input/
phase differences before altering any condition.

`manifest.json` freezes inputs; `results.json` records exact commands, owned
process IDs and strict logs. Each case contains `capture.json`, `intent.json`,
actual MJB, native option/stat/geometry ABI files, native replay and raw-native
JSON, and `comparison.json` with pointwise trajectory/phase gates. Completed
modes produce `completion.json`. Limited modes cannot claim the full numerical
matrix, and even `numerical_complete: true` leaves
`integrated_acceptance_complete: false` until the following gates are executed.

## User-owned original-G1 and regression checklist

Use the normal **OFF** addon for editor/CPU acceptance. The source/preparation
check is runnable separately as `python3 tests/actuator_parity/g1_check.py
--godot <pinned-binary> --out <fresh-directory>`; it does not run trajectories.

1. Open the original prepared G1. Confirm one collection per Model, 29 robot
   drives and retained free base/floor/terrain/layout. With the actual Inspector,
   create/edit/rebind/rename/delete all three scalar families on a small fixture,
   use Undo/Redo, save normally and reopen in a new process. Check stable source
   IDs, initial controls, inherited values and one history action per gesture.
2. On the original G1, select a leg and an arm drive, bind the explicit running
   instance, send temporary targets, pause and single-step, then stop/restart.
   Confirm acknowledged native readback, no author writeback, saved initial
   controls restored on restart, and stale/unloaded/duplicate-instance routing
   rejected. Use actual mouse/keyboard list/marker selection; a headless source
   assertion is not graphical acceptance.
3. Run B's full graphical visual suite and the focused A/C suites from their
   READMEs. Native/Godot presentation must share one authority, retain native
   colors and retire aggregate/pick/detail resources on source/frame/world loss.
4. Run the new current-G1 CPU entrypoint with a complete normal addon bundle:
   `python3 tests/actuator_parity/g1_profile.py --godot <pinned-binary>
   --addons-from <complete-normal-addons> --out <fresh-directory>`.
   It rejects test-enabled native libraries. Omit `--display` for headless editor
   CPU sampling, or provide an explicitly owned display for graphical editor
   CPU sampling. The 25 scans,5 refreshes,30 warmups plus1001 getter samples,
   ordinary edit, actual Inspector list/filter and selected actuator edit retain
   the current canonical World/G1 workload. Inspect `profile-result.json` and
   `cpu-budgets.json`: open≤3000 ms; settled scan median≤5 ms/max≤10 ms;
   refresh/edit≤40 ms; existing getter medians≤.1 ms. Source mutation/submission
   CPU and asynchronous native-ready wall time are reported separately. Stop
   unrelated build/test processes before measurement. Separately use the existing
   positive-controlled native observer for zero-compilation warm independent
   reopen, selection and idle; CPU timing alone does not prove compilation counts.
5. Run the focused control/runtime-preset/typed-control cases and one final
   `python3 tests/node_authoring/run.py --godot <pinned-binary> --out <fresh>`
   integration pass. Follow each runner's private-XDG/strict-log/display rules.
   Report exact source/native identities, commands and failures; older fixed-base
   G1 or prior-task GUI/performance evidence is not a result for this scene.
