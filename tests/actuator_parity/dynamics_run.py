"""Human-run D matrices, sharing B's immutable inputs, process/audit and oracle."""
import copy
import json
import os
from pathlib import Path
import shutil
import sys

from dynamics_compare import compare_case, scalar_intent, write_bindings, write_input
from fixture_data import prepare_dynamics
from g1_intent import build_intent
from g1_staging import stage_g1


def stage(args, runner):
    if args.dynamics_mode not in ('g1', 'all'):
        project, env, inputs = runner.stage(args)
        return project, env, inputs
    tests_before = runner.hashes(runner.TESTS)
    args.test_source = args.out / 'test-source/tests/actuator_parity'
    shutil.copytree(runner.TESTS, args.test_source, ignore=shutil.ignore_patterns('*.uid', '__pycache__'))
    assert runner.hashes(runner.TESTS) == tests_before == runner.hashes(args.test_source)
    desktop = args.test_source.parent / 'node_authoring'
    desktop.mkdir()
    shutil.copyfile(runner.ROOT / 'tests/node_authoring/desktop.py', desktop / 'desktop.py')
    project = args.out / 'project'
    inputs = stage_g1(project, args.addons_from, repo_root=runner.ROOT, with_upstream=True)
    inputs['source'] = runner.hashes(args.addons_from)
    inputs['overlay'] = runner.hashes(args.overlay_from) if args.overlay_from else {}
    inputs['native'] = ({key: runner.hashes(args.native_from / key) for key in ('addon', 'native_view')}
                        if args.native_from else {})
    if args.overlay_from:
        shutil.copytree(args.overlay_from, project / 'addons', dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns('*.uid', '__pycache__'))
    if args.native_from:
        shutil.copytree(args.native_from / 'addon', project / 'addons/godot_mujoco/bin', dirs_exist_ok=True)
        shutil.copytree(args.native_from / 'native_view', project / 'addons/godot_mujoco/native_view/bin', dirs_exist_ok=True)
    expected = inputs['source'] | inputs['overlay']
    for key, values in inputs['native'].items():
        prefix = 'godot_mujoco/bin/' if key == 'addon' else 'godot_mujoco/native_view/bin/'
        expected.update({prefix + path: digest for path, digest in values.items()})
    assert runner.hashes(project / 'addons') == expected
    shutil.copyfile(args.test_source / 'dynamics_probe.gd', project / 'dynamics_probe.gd')
    env = os.environ.copy()
    env.pop('LD_AUDIT', None)
    env.pop('LD_PRELOAD', None)
    for key in ('XDG_DATA_HOME', 'XDG_CONFIG_HOME', 'XDG_CACHE_HOME', 'DOTNET_CLI_HOME'):
        path = args.out / key.lower()
        path.mkdir()
        env[key] = str(path)
    env['LD_LIBRARY_PATH'] = str(project / 'addons/godot_mujoco/bin') + (':' + env['LD_LIBRARY_PATH'] if env.get('LD_LIBRARY_PATH') else '')
    env['GMJ_TEST_PYTHON'] = sys.executable
    return project, env, inputs


def run(args, runner):
    args.out.mkdir(parents=True, exist_ok=True)
    results = {}
    try:
        project, env, inputs = stage(args, runner)
        expected_cases = prepare_dynamics(project, args.dynamics_mode)
        staged = runner.hashes(project / 'addons')
        test_hashes = runner.hashes(args.test_source)
        manifest = {'schema': 2, 'suite': 'dynamics', 'mode': args.dynamics_mode,
                    'scope': 'D exact production queue/state/force/frozen CPU frame; graphical/performance/regression acceptance remains user-owned',
                    'godot': args.godot, 'sdk': str(args.sdk), 'inputs': inputs,
                    'staged_addon_hashes': staged, 'test_hashes': test_hashes,
                    'test_source_freeze': str(args.test_source),
                    'sdk_library_sha256': runner.authoring.digest(args.sdk / 'lib/libmujoco.so.3.16.0'),
                    'sdk_header_hashes': runner.hashes(args.sdk / 'include/mujoco'),
                    'native_stage': str(args.native_from) if args.native_from else None,
                    'native_manifest': json.loads((args.native_from / 'manifest.json').read_text())
                        if args.native_from and (args.native_from / 'manifest.json').is_file() else None,
                    'prepared_only': args.prepare_only}
        if Path(args.godot).is_file():
            manifest['godot_sha256'] = runner.authoring.digest(Path(args.godot))
        runner.save(args.out / 'manifest.json', manifest)
        if args.prepare_only:
            print('Prepared D inputs only: ' + str(project))
            return {'status': 'prepared_only', 'numerical_complete': False}
        godot = [args.godot, '--headless', '--path', str(project)]
        runner.process('import', godot + ['--editor', '--import', '--frame-delay', '50'], args, env, results)
        runner.process('parse_dynamics', godot + ['--check-only', '--script', 'res://dynamics_probe.gd'], args, env, results)
        oracle = runner.compile_oracle(args, env, results)
        modes = ('small', 'g1') if args.dynamics_mode == 'all' else (args.dynamics_mode,)
        summaries = {}
        for mode in modes:
            captures = args.out / mode
            report = runner.process('capture_' + mode, godot + ['--script', 'res://dynamics_probe.gd', '--',
                '--capture-dir=' + str(captures), '--mode=' + mode], args, env, results, 'ACTUATOR_DYNAMICS_RESULT ')
            expected = 61 if mode == 'g1' else 0 if mode == 'lease' else len(expected_cases)
            assert len(report['completed']) == expected, 'incomplete D capture case set'
            paths = sorted(captures.glob('*/capture.json'))
            assert len(paths) == expected
            case_summaries = []
            for index, path in enumerate(paths):
                capture = json.loads(path.read_text())
                intent = (build_intent(capture, project / 'assets/robots/unitree_g1/g1_29dof_mode_18/g1_29dof_mode_18.urdf')
                          if mode == 'g1' else scalar_intent(capture))
                runner.save(path.parent / 'intent.json', intent)
                write_input(capture, path.parent / 'inputs.txt')
                write_bindings(intent, path.parent / 'bindings.txt')
                command = [str(oracle), '--mjb', str(path.parent / 'actual.mjb'), '--input', str(path.parent / 'inputs.txt'),
                           '--bindings', str(path.parent / 'bindings.txt'), '--steps', str(capture['steps']),
                           '--visual', str(path.parent / 'scene_visual.bin'), '--stat', str(path.parent / 'scene_stat.bin'),
                           '--raw-geoms', str(path.parent / 'scene_geoms.bin'), '--raw-out', str(path.parent / 'raw-native.json'),
                           '--out', str(path.parent / 'native.json')]
                runner.process('oracle_' + mode + '_' + path.parent.name, command, args, env, results)
                native = json.loads((path.parent / 'native.json').read_text())
                raw = json.loads((path.parent / 'raw-native.json').read_text())
                comparison = compare_case(capture, native, raw, intent, g1=mode == 'g1')
                runner.save(path.parent / 'comparison.json', comparison)
                summary = {'case': path.parent.name, 'checks': len(comparison['checks']), 'failed': comparison['failed'],
                           'mjb_sha256': runner.authoring.digest(path.parent / 'actual.mjb')}
                case_summaries.append(summary)
                runner.save(captures / 'comparison.json', case_summaries)
                assert comparison['failed'] == 0, 'D parity gate failed; see ' + str(path.parent / 'comparison.json')
                if index == 0:
                    wrong = copy.deepcopy(capture)
                    wrong['terminal']['actuator_force'][0] += 1
                    assert compare_case(wrong, native, raw, intent, g1=mode == 'g1')['failed'] > 0, 'force comparator negative control'
                    wrong = copy.deepcopy(capture)
                    wrong['terminal']['phase'] = 'fresh_forward_substitution'
                    assert compare_case(wrong, native, raw, intent, g1=mode == 'g1')['failed'] > 0, 'phase comparator negative control'
            summaries[mode] = {'cases': case_summaries, 'probe_checks': len(report['checks']),
                               'numerical_complete': mode in ('small', 'g1')}
        manifest['generated_svg_import_hashes'] = runner.audit_staged_addons(project / 'addons', staged)
        runner.save(args.out / 'manifest.json', manifest)
        assert runner.hashes(args.test_source) == test_hashes, 'frozen test source changed'
        assert runner.hashes(args.addons_from) == inputs['source'], 'source addon input changed'
        if args.overlay_from:
            assert runner.hashes(args.overlay_from) == inputs['overlay'], 'source overlay changed'
        if args.native_from:
            assert {key: runner.hashes(args.native_from / key) for key in inputs['native']} == inputs['native'], 'native stage changed'
        complete = args.dynamics_mode == 'all'
        completion = {'status': 'passed', 'scope': args.dynamics_mode, 'summaries': summaries,
                      'numerical_complete': complete, 'integrated_acceptance_complete': False,
                      'limitations': ['G1 editor/live GUI, native GL, performance, compatibility and broad regressions are user-owned and unrun by this mode']}
        runner.save(args.out / 'completion.json', completion)
        print('ACTUATOR D ' + ('NUMERICAL PASS: ' if complete else 'DIAGNOSTIC PASS: ') + str(args.out), flush=True)
        return completion
    except Exception as error:
        runner.save(args.out / 'completion.json', {'status': 'failed', 'numerical_complete': False,
                    'integrated_acceptance_complete': False, 'error': str(error)})
        raise
