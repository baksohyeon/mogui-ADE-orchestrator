#!/usr/bin/env bash
# Verify the full SHA-256 recorded in each vendored skill SOURCE.md matches
# the adjacent SKILL.md bytes.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
import hashlib
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
# Authoritative set of vendored skills. Add a name here when a skill is vendored;
# a SOURCE.md that is missing or not listed fails, so neither a deletion nor an
# unregistered addition can pass silently. Skills the template wrote itself carry no SOURCE.md.
VENDORED = (
    "agent-security-hardening",
    "growth-log",
    "learn-eval",
    "loop-design-check",
    "skill-host-compat",
)
failed = False
found = {path.parent.name for path in root.glob("skills/*/SOURCE.md")}
for name in sorted(set(VENDORED) - found):
    print(f"FAIL: skills/{name}/SOURCE.md is listed as vendored but missing")
    failed = True
for name in sorted(found - set(VENDORED)):
    print(f"FAIL: skills/{name}/SOURCE.md exists but {name} is not in the vendored list")
    failed = True
expected = {
    f"skills/{name}/SOURCE.md": f"skills/{name}/SKILL.md" for name in VENDORED
}
for source_rel, skill_rel in expected.items():
    source = root / source_rel
    skill = root / skill_rel
    if not source.is_file():
        continue  # already reported above
    match = re.search(r"^- sha256: `([0-9a-f]{64})`$", source.read_text(encoding="utf-8"), re.MULTILINE)
    actual = hashlib.sha256(skill.read_bytes()).hexdigest() if skill.is_file() else ""
    if match is None:
        print(f"FAIL: {source_rel} has no full sha256 record")
        failed = True
    elif match.group(1) != actual:
        print(f"FAIL: {source_rel} records {match.group(1)} but {skill_rel} hashes to {actual}")
        failed = True
    else:
        print(f"PASS: {source_rel} matches {skill_rel}")
if failed:
    raise SystemExit(1)
PY
