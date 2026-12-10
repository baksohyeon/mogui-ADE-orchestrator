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
expected = {
    "skills/agent-security-hardening/SOURCE.md": "skills/agent-security-hardening/SKILL.md",
    "skills/growth-log/SOURCE.md": "skills/growth-log/SKILL.md",
    "skills/learn-eval/SOURCE.md": "skills/learn-eval/SKILL.md",
    "skills/loop-design-check/SOURCE.md": "skills/loop-design-check/SKILL.md",
    "skills/skill-host-compat/SOURCE.md": "skills/skill-host-compat/SKILL.md",
}
failed = False
for source_rel, skill_rel in expected.items():
    source = root / source_rel
    skill = root / skill_rel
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
