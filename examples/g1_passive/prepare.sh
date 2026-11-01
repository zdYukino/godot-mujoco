#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
: "${GODOT_BIN:=godot}"
: "${OUT:=$(mktemp -d /tmp/gmj-passive-g1.XXXXXX)}"
mkdir -p "$OUT/project"
# Exclude the shared addon symlink and editor cache from isolated fixtures.
python3 - "$ROOT/examples/shape_gallery" "$OUT/project" <<'PYCOPY'
import shutil, sys
shutil.copytree(sys.argv[1], sys.argv[2], dirs_exist_ok=True,
                ignore=shutil.ignore_patterns("addons", ".godot", ".godot.*"))
PYCOPY
cp -a "$ROOT/addons" "$OUT/project/"
cp -a "$ROOT/examples/g1_passive/models/". "$OUT/project/models/"
# The canonical saved scene references its own qualified Mesh resources.
cp -a "$ROOT/examples/g1_passive/mujoco_models/". "$OUT/project/mujoco_models/"
cp "$ROOT/examples/g1_passive/G1.tscn" "$ROOT/examples/g1_passive/g1_collision_previews.res" "$OUT/project/"
cp "$ROOT/examples/g1_passive/project.godot" "$OUT/project/project.godot"
if [[ "${REBUILD:-0}" == 1 ]]; then
 python3 - "$ROOT/assets/robots/unitree_g1/g1_29dof_mode_18" <<'PYHASH'
import hashlib,json,pathlib,sys
p=pathlib.Path(sys.argv[1]);m=json.loads((p/'upstream-manifest.json').read_text())
for f in m['files']:
 assert hashlib.sha256((p/f['path']).read_bytes()).hexdigest()==f['sha256'],f['path']
print('Verified pinned Unitree source manifest',m['commit'])
PYHASH
 mkdir -p "$OUT/project/assets/robots"
 cp -a "$ROOT/assets/robots/unitree_g1" "$OUT/project/assets/robots/"
fi
cp "$ROOT/examples/g1_passive/"*.gd "$OUT/project/"
cp "$ROOT/examples/g1_passive/UPSTREAM_LICENSE" "$ROOT/examples/g1_passive/upstream-manifest.json" "$ROOT/examples/g1_passive/README.md" "$OUT/project/"
timeout --kill-after=5 150 bash "$ROOT/scripts/import_headless.sh" "$OUT/project" > "$OUT/import.log" 2>&1
if [[ "${REBUILD:-0}" == 1 ]]; then
 timeout --kill-after=5 180 "$GODOT_BIN" --headless --path "$OUT/project" --script res://prepare_g1.gd > "$OUT/prepare.log" 2>&1
fi
echo "G1 project: $OUT/project (run GODOT_BIN --path this-directory)"
