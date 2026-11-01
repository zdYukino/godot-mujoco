# Selected actuator live-control acceptance

This isolated suite checks the committed source binding, atomic selected-entry
read/write boundary and the production editor/debugger control route. The fixture
contains two instances with identical local actuator names and all three scalar
shortcut families on hinge and slide joints. A retained unsupported entry remains
visible but is not admitted for the new scalar route.

The implementation handoff has focused verification only. The user requested
that full acceptance be run manually. Actual F5/Inspector GUI, compatibility
batches, the final node-authoring suite and G1 performance/trajectory acceptance
have **not** been run for child C. The GUI driver below is implemented and
parser-checked; its complete behavior remains a manual acceptance item.

Run against an explicitly frozen addon bundle and its matching staged native
output. The runner records exact source, binary, test and tool identities. Every
engine gets a fresh private project and XDG directories; strict script/native/
resource-leak log failures are fatal. Graphical tests require the current display
lease and operate only their explicitly owned process and native windows.

```sh
python3 tests/actuator_live_controls/run.py \
  --godot /absolute/pinned/godot --out /tmp/actuator-live-fresh \
  --addons-from /absolute/frozen/addons --native-from /absolute/private/native \
  --suite all --display :1
```

Use `--suite all` for the complete child C run when ready to perform full
acceptance. `--addons-from` must contain the source matching its extension
binary; `--native-from` is optional when that bundle already contains the
correct completed native build. Every `--out` must be fresh/empty.

| Suite | Scope |
| --- | --- |
| `protocol` | Shared normalization, value-only refusals, Object/Resource/alias negatives and source certificates |
| `runtime` | Two actual same-name native instances, six scalar combinations, identity/range/type negatives and reset/publication lifetimes |
| `transport` | Production reply resolver, removed/malformed World and native echo projection |
| `ownership` | Narrow staged-definition/returned-async-snapshot deep-ownership regression |
| `ui` | Real helper plus production capture/timeout components; deterministic transport, no graphical claim |
| `headless` | All preceding focused component/native scopes |
| `gui` | Ordinary owned-window F5, selected Inspector text/slider/ack/error, pause/exact-step and F8/restart |
| `compat` | Existing control/runtime-preset and consumed typed-control compatibility with the same frozen addons |

`--prepare-only` freezes inputs without starting an engine. The test driver and
desktop helper are copied into the immutable run folder before use. Original
addon bytes are checked unchanged; newly generated script UIDs and SVG import
metadata are recorded separately. A cold import-only placeholder scene is
replaced by the actual validated fixture before any runtime/GUI test.

The generic graphical fixture starts its editor with the default physics
provider because the minimal native provider does not implement editor class
probing. Before ordinary F5, the driver restores only the isolated project's
on-disk MuJoCo setting; it verifies the running editor did not reload its
provider and the spawned game publishes actual native MuJoCo bindings. The
original G1 configuration is untouched. The runtime observer writes no controls;
live values must pass through the production Inspector/debugger/native route.

Successful keyframe load remains unavailable in the current shared composer;
the native runtime suite verifies explicit refusal with unchanged generations.
Its successful discontinuity hook is source-reviewed only. Native Hinge rollback
is also source-reviewed here; this suite has not induced or suppressed a native
error to claim that path passed. Existing dedicated native-Hinge tests remain
available for manual validation.

The final broad node-authoring/G1 validation belongs to child D. Do not treat
this suite's two-instance fixture as the original free-base/gravity/contact G1
acceptance or a standing/balance controller.
