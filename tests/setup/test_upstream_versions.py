import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
TOOLCHAIN = json.loads((ROOT / 'scripts/ci/toolchain.json').read_text(encoding='utf-8'))
GODOT_TAG = TOOLCHAIN['godot_url'].split('/releases/download/', 1)[1].split('/', 1)[0]

CURL = r"""#!/bin/sh
case "$*" in
    */mujoco/releases/latest) tag=$TEST_MUJOCO_TAG ;;
    */godot/releases/latest) tag=$TEST_GODOT_TAG ;;
    *) exit 64 ;;
esac
printf '{"tag_name": "%s"}\n' "$tag"
"""

GIT = r"""#!/bin/sh
test "$1" = ls-remote || exit 64
printf 'abc\trefs/tags/%s\n' "$TEST_GODOT_CPP_TAG"
"""


class UpstreamVersionTests(unittest.TestCase):
    def check_report(self, latest_godot, has_updates):
        with tempfile.TemporaryDirectory(prefix='gmj upstream versions ') as temp:
            directory = Path(temp)
            for name, script in (('curl', CURL), ('git', GIT)):
                executable = directory / name
                executable.write_text(script, encoding='utf-8')
                executable.chmod(0o755)
            body = directory / 'body.md'
            summary = directory / 'summary.md'
            output = directory / 'github-output'
            summary.write_text('Previous summary\n', encoding='utf-8')
            env = dict(
                os.environ,
                PATH=os.pathsep.join((temp, os.environ.get('PATH', os.defpath))),
                GH_TOKEN='',
                TEST_MUJOCO_TAG=TOOLCHAIN['mujoco_version'],
                TEST_GODOT_TAG=latest_godot,
                TEST_GODOT_CPP_TAG=TOOLCHAIN['godot_cpp_tag'],
                GMJ_BODY_FILE=str(body),
                GITHUB_STEP_SUMMARY=str(summary),
                GITHUB_OUTPUT=str(output),
            )
            result = subprocess.run(
                ['bash', str(ROOT / 'scripts/check_upstream_versions.sh')],
                cwd=directory,
                env=env,
                capture_output=True,
                encoding='utf-8',
                check=True,
            )
            self.assertEqual(output.read_text(encoding='utf-8'), f'has_updates={has_updates}\n')
            self.assertIn(f'| Godot | `{GODOT_TAG}` | `{latest_godot}` |', result.stdout)
            self.assertEqual(body.read_text(encoding='utf-8'), result.stdout)
            self.assertEqual(summary.read_text(encoding='utf-8'), 'Previous summary\n' + result.stdout)

    def test_identical_release_tags_need_no_update(self):
        self.check_report(GODOT_TAG, 'false')

    def test_different_godot_release_tag_reports_an_update(self):
        self.check_report('99.0-stable', 'true')
