"""Same-schedule dynamics gates; tolerances are the approved parent contract."""
import copy
import json
import math
from pathlib import Path
import xml.etree.ElementTree as ET

from compare import (Checks, all_finite, check_record, POSITION_ABS, POSITION_REL,
                     COLOR_ABS, AXIS_RAD, VALUE_ABS, VALUE_REL)
from fixture_data import source_intent


def walk(element):
    yield element
    for child in element.get('children', []):
        yield from walk(child)


def scalar_intent(capture):
    """Expected source fields never come from committed/native binding DTOs."""
    intent = source_intent(capture['source_xml'])['actuators']
    elements = list(walk(capture['author']['tree']))
    sources = {e['attrs']['name']: e for e in elements
               if e['tag'] in ('motor', 'position', 'velocity') and e.get('attrs', {}).get('name')}
    assert len(intent) == len(sources) == 12
    for item in intent:
        item['source_id'] = sources[item['name']]['id']
        item['initial_control'] = capture['author']['initial_controls'][item['source_id']]
    return intent


def write_input(capture, path):
    values = {'integration': capture['initial']['integration'], 'ctrl': capture['input']['ctrl'],
              'flags': [int(v) for v in capture['packet']['settings']['vis']],
              'groups': [int(v) for v in capture['packet']['settings']['groups']['actuator']]}
    assert all_finite(values)
    path.write_text('GMJ_ACTUATOR_ORACLE_INPUT 1\n' + ''.join(
        f'{key} {len(value)} ' + ' '.join(format(v, '.17g') for v in value) + '\n'
        for key, value in values.items()))


def write_bindings(intent, path):
    lines = ['GMJ_ACTUATOR_BINDINGS 2']
    for item in intent:
        fields = ' '.join(json.dumps(item[key]) for key in ('source_id', 'name', 'target_joint', 'family'))
        values = [dict(hinge=3, slide=2)[item['target_joint_type']], *item['gear'],
                  item['gain0'], item['bias1'], item['bias2'], int(item['ctrl_limited']),
                  *item['ctrl_range'], int(item['force_limited']), *item['force_range']]
        lines.append(fields + ' ' + ' '.join(format(value, '.17g') for value in values))
    path.write_text('\n'.join(lines) + '\n')


def vector(checks, actual, expected, label, absolute, relative):
    ok = len(actual) == len(expected)
    worst = None
    for index, (a, b) in enumerate(zip(actual, expected)):
        finite = isinstance(a, (float, int)) and isinstance(b, (float, int)) and math.isfinite(a) and math.isfinite(b)
        error = abs(a-b) if finite else math.inf
        bound = absolute + relative * max(abs(a), abs(b)) if finite else 0
        if not finite or error > bound:
            ok = False
            if worst is None or error > worst['error']:
                worst = {'index': index, 'actual': a, 'expected': b, 'error': error, 'bound': bound}
    checks.check(ok, label, worst)


def quaternion_equivalent(actual, expected, joints, offset=0):
    actual = list(actual)
    for joint in joints:
        if joint['type'] not in (0, 1):
            continue
        start = offset + joint['qpos_address'] + (3 if joint['type'] == 0 else 0)
        a, b = actual[start:start+4], expected[start:start+4]
        if sum(x*y for x, y in zip(a, b)) < 0:
            actual[start:start+4] = [-v for v in a]
    return actual


def snapshot(checks, actual, expected, label, g1, joints):
    checks.check(actual['phase'] == expected['phase'], label + ' exact phase')
    checks.check(actual['mask'] == expected['mask'], label + ' full integration mask')
    checks.near(actual['time'], expected['time'], label + ' time', 1e-10, 0)
    qpos = quaternion_equivalent(actual['qpos'], expected['qpos'], joints)
    vector(checks, qpos, expected['qpos'], label + ' native qpos', 1e-6 if g1 else 1e-9, 1e-6 if g1 else 1e-8)
    vector(checks, actual['qvel'], expected['qvel'], label + ' native qvel', 1e-5 if g1 else 1e-9, 1e-6 if g1 else 1e-8)
    for key in ('ctrl', 'act', 'qfrc_applied', 'xfrc_applied'):
        vector(checks, actual[key], expected[key], label + ' ' + key, VALUE_ABS, VALUE_REL)
    for key in ('actuator_force', 'qfrc_actuator', 'qfrc_constraint', 'qacc_warmstart'):
        vector(checks, actual[key], expected[key], label + ' actual same-phase ' + key, 1e-8, 1e-7)
    state = quaternion_equivalent(actual['integration'], expected['integration'], joints, 1)
    vector(checks, state, expected['integration'], label + ' complete integration', 1e-8, 1e-7)
    checks.check(actual['ncon'] == expected['ncon'], label + ' contacts')
    checks.check(actual['warnings'] == expected['warnings'] == [0]*len(actual['warnings']), label + ' zero warning counters')


def axis_angle(a, b):
    cross = (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])
    return math.atan2(math.sqrt(sum(x*x for x in cross)), sum(x*y for x, y in zip(a, b)))


def compare_case(capture, native, raw, intent, *, g1=False):
    checks = Checks()
    label = capture['label']
    checks.check(all_finite(capture) and all_finite(native) and all_finite(raw), label + ' all observed values finite')
    checks.check(capture['schema'] == native['schema'] == 2 and capture['version'] == native['version'] == '3.16.0', label + ' pinned state schema/version')
    checks.check(capture['steps'] == native['steps'] == capture['scenario']['steps'], label + ' exact production/native step counts')
    checks.check(capture['released'], label + ' terminal capture releases lease')
    inventory = native['display']['inventory']
    source_option = ET.fromstring(capture['source_xml']).find('option')
    attrs = source_option.attrib if source_option is not None else {}
    checks.near(native['display']['physics']['timestep'], float(attrs.get('timestep', '.002')),
                label + ' independent authored timestep')
    vector(checks, native['display']['physics']['gravity'],
           [float(v) for v in attrs.get('gravity', '0 0 -9.81').split()],
           label + ' independent authored gravity', VALUE_ABS, VALUE_REL)
    checks.check(native['display']['physics']['integrator'] ==
                 {'euler': 0, 'rk4': 1, 'implicit': 2, 'implicitfast': 3}[attrs.get('integrator', 'Euler').lower()],
                 label + ' independent authored integrator')
    checks.check(native['display']['physics']['solver'] ==
                 {'pgs': 0, 'cg': 1, 'newton': 2}[attrs.get('solver', 'Newton').lower()],
                 label + ' independent authored solver')
    for key, value in capture['inventory'].items():
        checks.check(inventory[key] == value, label + ' actual MJB inventory ' + key)
    checks.check(inventory['na'] == 0 and inventory['nactuator'] == inventory['nu'] == inventory['nout'] == len(intent), label + ' stateless scalar records/input/output counts')
    if not g1:
        checks.check(inventory['nbody'] == 13 and inventory['njnt'] == inventory['ngeom'] == inventory['nq'] == inventory['nv'] == 12,
                     label + ' independent authored scalar physical inventory')
    joints = native['display']['joints']
    for phase in ('initial', 'input', 'terminal', 'post'):
        snapshot(checks, capture[phase], native[phase], label + ' ' + phase, g1, joints)
    checks.check(len(capture['trajectory']) == len(native['trajectory']) == capture['steps'], label + ' every actual substep archived')
    for index, (actual, expected) in enumerate(zip(capture['trajectory'], native['trajectory'])):
        snapshot(checks, actual, expected, f'{label} step{index+1}', g1, joints)
    for key in ('qvel', 'qacc_warmstart', 'qfrc_applied', 'xfrc_applied'):
        checks.check(all(v == 0 for v in capture['initial'][key]), label + ' reset has zero ' + key)
    checks.near(capture['initial']['time'], 0, label + ' reset time zero', 0, 0)
    checks.near(capture['terminal']['time'], capture['steps']*capture['timestep'], label + ' exact elapsed native time', 1e-10, 0)
    expected = {item['name']: item for item in intent}
    actuators = native['display']['actuators']
    checks.check(set(expected) == {a['name'] for a in actuators}, label + ' independently intended actuator names')
    for actuator in actuators:
        item = expected[actuator['name']]
        c, o = actuator['control_address'], actuator['output_address']
        checks.check(actuator['control_count'] == actuator['output_count'] == 1 and 0 <= c < inventory['nu'] and 0 <= o < inventory['nout'], label + ' explicit scalar addresses ' + item['name'])
        checks.near(capture['initial']['ctrl'][c], item['initial_control'], label + ' authored initial ctrl ' + item['name'])
        for observed in [capture['terminal'], capture['post'], *capture['trajectory']]:
            force = observed['actuator_force'][o]
            checks.check(not item['force_limited'] or item['force_range'][0]-1e-8 <= force <= item['force_range'][1]+1e-8,
                         label + ' actual output force within source cap ' + item['name'])
        if label in ('upper_limit_N1', 'lower_limit_N1'):
            checks.near(abs(capture['terminal']['actuator_force'][o]), .15, label + ' actual signed saturation ' + item['name'], 1e-8, 0)
        requested = capture['scenario'].get('values', {}).get(item['source_id'], item['initial_control'])
        if 'control' in capture['scenario']:
            # Independent canonical group local aliases identify the second
            # instance; no runtime binding/output supplies the expected command.
            group = next(group for group in capture['author']['groups'].values() if item['source_id'] in group['actuator_ids'])
            requested = capture['scenario']['control'] * (-1 if group['label'] == 'DriveB' else 1)
        checks.near(capture['input']['ctrl'][c], requested, label + ' independently commanded ctrl ' + item['name'])
    by_joint = {joint['name']: joint for joint in joints}
    if g1:
        for item in intent:
            joint = by_joint[item['target_joint']]
            checks.check(joint['actuator_force_limited'] == 1,
                         label + ' retained native joint force limiter ' + item['target_joint'])
            vector(checks, joint['actuator_force_range'], item['force_range'],
                   label + ' independent native joint aggregate cap ' + item['target_joint'], VALUE_ABS, VALUE_REL)
            vector(checks, joint['range'], item['ctrl_range'],
                   label + ' native joint/control range correspondence ' + item['target_joint'], VALUE_ABS, VALUE_REL)
    by_id = {e['id']: e for e in walk(capture['author']['tree']) if 'id' in e}
    identity_transform = {'origin': [0, 0, 0], 'basis': [[1, 0, 0], [0, 1, 0], [0, 0, 1]]}
    for identity, pose in capture['author']['initial_pose'].items():
        entity = by_id[identity]
        if entity['tag'] not in ('joint', 'freejoint'):
            continue
        joint = by_joint[entity['attrs']['name']]
        # The original G1 has identity World placement. Other fixtures have only scalar joints.
        if joint['type'] == 0 and capture['world_transform'] != identity_transform:
            continue
        start = joint['qpos_address']
        actual = capture['initial']['qpos'][start:start + len(pose)]
        expected = pose
        if joint['type'] in (0, 1):
            # MuJoCo normalizes the saved free or ball quaternion at initialization.
            rotation_start = 3 if joint['type'] == 0 else 0
            rotation = pose[rotation_start:]
            norm = math.hypot(*rotation)
            if norm > 0:
                expected = [*pose[:rotation_start], *(value / norm for value in rotation)]
            actual = quaternion_equivalent(actual, expected, [dict(joint, qpos_address=0)])
        vector(checks, actual, expected, label + ' complete named initial posture ' + entity['attrs']['name'], VALUE_ABS, VALUE_REL)
    packet = capture['packet']
    checks.check(packet['retirement'] == 'test_owned_cpu_frame_not_presented', label + ' explicit test frame retirement, no presentation claim')
    checks.check(packet['revision'] == capture['post']['world_revision'] and packet['time'] == capture['post']['time'] and packet['paused'], label + ' real frame equals terminal committed boundary')
    for key in ('integration', 'qpos', 'qvel', 'ctrl', 'actuator_force'):
        vector(checks, capture['display'][key], capture['post'][key], label + ' no intervening state/forward ' + key, 0, 0)
    checks.check(native['display']['phase'] == 'same_schedule_frozen_display' and raw['phase'] == 'actual_frozen_scene_bytes', label + ' independent replay and real frozen bytes are separately tagged')
    markers, decoded, reference = packet['actuator_markers'], raw['records'], native['display']['records']
    checks.check(len(markers) == len(decoded) == len(reference) == len(intent), label + ' exact intended/raw/reference marker counts')
    for actual, observed, independent in zip(markers, decoded, reference):
        name = label + ' ' + independent['native_name']
        check_record(checks, actual, observed, name + ' actual raw-to-Godot')
        for key in ('type', 'objtype', 'objid', 'category', 'segid', 'native_name', 'target_joint', 'scene_index'):
            checks.check(observed[key] == independent[key], name + ' independent native ' + key)
        for key in ('position_native', 'size'):
            vector(checks, observed[key], independent[key], name + ' native ' + key, POSITION_ABS, POSITION_REL)
        vector(checks, observed['color'], independent['color'], name + ' CPU RGBA', COLOR_ABS, 0)
        for axis in range(3):
            a = [observed['matrix_native'][3*r+axis] for r in range(3)]
            b = [independent['matrix_native'][3*r+axis] for r in range(3)]
            checks.check(axis_angle(a, b) <= AXIS_RAD, name + ' native axis ' + str(axis))
    if g1:
        checks.check(len(intent) == 29 and any(j['type'] == 0 for j in joints), label + ' actual 29-drive free-base G1')
        gravity = native['display']['physics']['gravity']
        checks.check(gravity[2] < 0 and sum(g*g for g in gravity) > 90, label + ' authored gravity retained')
        checks.check(capture['world_info']['ngeom'] == inventory['ngeom'] and inventory['ngeom'] > 50, label + ' actual composed robot/floor/terrain inventory')
        checks.check(not (native['display']['physics_options']['disableflags'][0] & (1 << 4)), label + ' authored contact remains enabled')
        checks.check(any(g['contype'] and g['conaffinity'] for g in native['display']['geoms']), label + ' actual colliding geoms retained')
    return checks.report()
