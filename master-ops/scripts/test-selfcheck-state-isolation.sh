#!/bin/bash
# Exercise the self-check state root and each test's isolation exports.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$TMP/home"
export MOGUI_STATE_DIR="$TMP/state"
export STATE_DIR="$MOGUI_STATE_DIR"
export ORCA_RELEASE_STATE="$STATE_DIR/orca-release-state.json"
export ORCA_RELEASE_REPORT="$STATE_DIR/orca-release-report.md"
mkdir -p "$HOME" "$STATE_DIR"
python3 - "$ROOT" "$TMP" <<'PY'
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

root, work = map(Path, sys.argv[1:])
rows = 0


def expect(condition, label):
    global rows
    if not condition:
        raise SystemExit('FAIL: ' + label)
    rows += 1
    print('PASS: ' + label, flush=True)


names = (
    'test-seat-check.sh', 'test-hook-paths.sh', 'test-template-currency-line.sh',
    'test-harness-selfcheck-boot-integrity.sh', 'test-harness-selfcheck-grading.sh',
    'test-harness-selfcheck-infra.sh', 'test-harness-selfcheck-memory.sh',
    'test-harness-selfcheck-orca-release.sh', 'test-orca-release-check-isolation.sh',
)
keys = ('HOME', 'MOGUI_STATE_DIR', 'STATE_DIR', 'ORCA_RELEASE_STATE', 'ORCA_RELEASE_REPORT')
probe = '''import json, os
from pathlib import Path
keys = %r
base = Path(os.environ['HOME']).parent
values = {key: Path(os.environ[key]) for key in keys}
print(json.dumps({
    'owned': all(base in path.parents for path in values.values()),
    'home': values['HOME'].is_dir(),
    'state': values['STATE_DIR'].is_dir(),
    'separate': values['STATE_DIR'] != values['HOME'] / '.mogui',
}))
''' % (keys,)


def owns_paths(block):
    env = os.environ.copy()
    env.update({key: str(work / ('inherited-' + key)) for key in keys})
    command = block + '\n' + shlex.quote(sys.executable) + ' -c ' + shlex.quote(probe)
    result = subprocess.run(['bash', '-eu', '-c', command], env=env, capture_output=True, text=True)
    if result.returncode:
        return False
    try:
        return all(json.loads(result.stdout).values())
    except (ValueError, AttributeError):
        return False


for name in names:
    source = (root / 'scripts' / name).read_text()
    start = re.search(r'^(TMP|WORK)=.*mktemp.*\n', source, re.M)
    if not start:
        raise SystemExit('FAIL: missing scratch allocation in ' + name)
    end = source.index('mkdir -p "$HOME" "$STATE_DIR"\n', start.start())
    end += len('mkdir -p "$HOME" "$STATE_DIR"\n')
    block = source[start.start():end]
    expect(owns_paths(block), name + ' owns home, state and report paths')
    for key in keys:
        mutant, count = re.subn(r'^export ' + key + r'=.*\n', '', block, count=1, flags=re.M)
        expect(count == 1 and not owns_paths(mutant), name + ' catches missing ' + key + ' export')

# The product-path guard also exercises the default hook event-log path.
product_source = (root / 'scripts/test-product-path-guard.sh').read_text()
product_start = re.search(r'^TMP=.*mktemp.*\n', product_source, re.M)
assert product_start is not None
product_end = product_source.index('mkdir -p "$HOME"\n', product_start.start())
product_end += len('mkdir -p "$HOME"\n')
product_block = product_source[product_start.start():product_end]


def owns_hook_home(block):
    inherited = str(work / 'inherited-hook-home')
    env = os.environ.copy()
    env['HOME'] = inherited
    result = subprocess.run(['bash', '-eu', '-c', block +
                             '\nprintf "%s\\n%s\\n" "$TMP" "$HOME"'],
                            env=env, capture_output=True, text=True)
    lines = result.stdout.splitlines()
    return result.returncode == 0 and len(lines) == 2 and lines[1] == lines[0] + '/test-home'


expect(owns_hook_home(product_block), 'product-path guard owns the default hook event-log home')
product_mutant, count = re.subn(r'^export HOME=.*\n', '', product_block, count=1, flags=re.M)
expect(count == 1 and not owns_hook_home(product_mutant),
       'product-path guard catches missing HOME export')

# The self-check is instance-owned. CI provides the template source beside
# the rendered install through GITHUB_WORKSPACE, as its other boot tests do.
candidates = [root / 'scripts/harness-selfcheck.sh']
for key in ('ORCA_TEMPLATE_ROOT', 'GITHUB_WORKSPACE'):
    if os.environ.get(key):
        candidates.append(Path(os.environ[key]) / ('master-' + 'ops') / 'scripts/harness-selfcheck.sh')
source_path = next((path for path in candidates if path.is_file()), None)
if source_path is None:
    print('SKIP: instance-owned self-check source is unavailable')
else:
    source = source_path.read_text()
    source = source[:source.index("# --- Seat's template-adoption check ---")]
    fixture = work / 'fixture'
    scripts = fixture / 'scripts'
    scripts.mkdir(parents=True)
    (scripts / 'orca').write_text('#!/bin/bash\necho 1.5.0\n')
    (scripts / 'orca').chmod(0o755)
    (scripts / 'orca-release-check').write_text('''#!/bin/bash
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in
    --state) state="$2"; shift 2 ;;
    --report) report="$2"; shift 2 ;;
    *) shift ;;
  esac
done
mkdir -p "$(dirname "$state")" "$(dirname "$report")"
printf 'state\n' > "$state"
printf 'report\n' > "$report"
echo 'Orca release: R2'
''')
    (scripts / 'orca-release-check').chmod(0o755)
    serial = 0

    def state_paths_ok(text, mode):
        global serial
        serial += 1
        case = work / ('state-case-' + str(serial))
        home = case / 'home'
        home.mkdir(parents=True)
        env = os.environ.copy()
        for key in keys[1:]:
            env.pop(key, None)
        env.update(HOME=str(home), OPS_DIR=str(fixture), WORKSPACE_ROOT=str(case),
                   OPS_REPO=str(fixture), MOGUI_PYTHON=sys.executable,
                   PATH=str(scripts) + os.pathsep + env['PATH'])
        target = home / '.mogui'
        if mode in ('state', 'both', 'overrides'):
            env['STATE_DIR'] = str(case / 'legacy-state')
            target = Path(env['STATE_DIR'])
        if mode in ('mogui', 'both', 'overrides'):
            env['MOGUI_STATE_DIR'] = str(case / 'mogui-state')
            target = Path(env['MOGUI_STATE_DIR'])
        state, report = target / 'orca-release-state.json', target / 'orca-release-report.md'
        if mode == 'overrides':
            state, report = case / 'custom-state.json', case / 'custom-report.md'
            env.update(ORCA_RELEASE_STATE=str(state), ORCA_RELEASE_REPORT=str(report))
        result = subprocess.run(['bash', '-e', '-c', text], env=env, capture_output=True, text=True)
        expected = {target / 'orca-version.txt', state, report}
        actual = {path for path in case.rglob('*') if path.is_file()}
        return result.returncode == 0 and actual == expected

    for mode in ('default', 'state', 'mogui', 'both', 'overrides'):
        expect(state_paths_ok(source, mode), 'self-check state paths: ' + mode)
    mutants = (
        ('MOGUI_STATE_DIR precedence', 'both',
         'STATE_DIR="${MOGUI_STATE_DIR:-${STATE_DIR:-$HOME/.mogui}}"',
         'STATE_DIR="${STATE_DIR:-$HOME/.mogui}"'),
        ('STATE_DIR compatibility', 'state',
         'STATE_DIR="${MOGUI_STATE_DIR:-${STATE_DIR:-$HOME/.mogui}}"',
         'STATE_DIR="${MOGUI_STATE_DIR:-$HOME/.mogui}"'),
        ('version state root', 'mogui', 'orca_version_state="$STATE_DIR/orca-version.txt"',
         'orca_version_state="$HOME/.mogui/orca-version.txt"'),
        ('state directory creation', 'mogui', 'mkdir -p "$STATE_DIR"', 'mkdir -p "$HOME/.mogui"'),
        ('release state root', 'mogui', '${ORCA_RELEASE_STATE:-$STATE_DIR/orca-release-state.json}',
         '${ORCA_RELEASE_STATE:-$HOME/.mogui/orca-release-state.json}'),
        ('release report root', 'mogui', '${ORCA_RELEASE_REPORT:-$STATE_DIR/orca-release-report.md}',
         '${ORCA_RELEASE_REPORT:-$HOME/.mogui/orca-release-report.md}'),
        ('explicit state override', 'overrides', '${ORCA_RELEASE_STATE:-$STATE_DIR/orca-release-state.json}',
         '$STATE_DIR/orca-release-state.json'),
        ('explicit report override', 'overrides', '${ORCA_RELEASE_REPORT:-$STATE_DIR/orca-release-report.md}',
         '$STATE_DIR/orca-release-report.md'),
    )
    for label, mode, before, after in mutants:
        expect(before in source and not state_paths_ok(source.replace(before, after), mode),
               'self-check mutant caught: ' + label)
print('test-selfcheck-state-isolation: %d rows passed' % rows)
PY
