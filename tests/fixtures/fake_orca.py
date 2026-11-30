#!/usr/bin/env python3
"""Small fixture Orca CLI driven by the FAKE_ORCA_FIXTURE JSON file."""

from __future__ import annotations

import json
import os
import sys


def main() -> int:
    fixture_path = os.environ.get("FAKE_ORCA_FIXTURE")
    if not fixture_path:
        return 127
    fixture = json.loads(open(fixture_path, encoding="utf-8").read())
    argv = sys.argv[1:]
    if fixture.get("unreachable"):
        return 127
    if argv == ["--version"]:
        print(fixture.get("version", "1.4.258"))
        return 0
    if argv == ["status", "--json"]:
        print(json.dumps({"result": {"runtime": {"appVersion": fixture.get("version")}}}))
        return 0
    if argv == ["agent-context", "--json"]:
        print(json.dumps(fixture.get("context", {"schemaVersion": 1, "commandCount": 0, "commands": []})))
        return 0

    is_help = "--help" in argv
    is_json = "--json" in argv
    if not (is_help or is_json):
        return 1
    marker = "--help" if is_help else "--json"
    command = " ".join(argv[: argv.index(marker)])
    if is_help:
        value = fixture.get("help", {}).get(command)
        if value is None:
            return 1
        print(value if isinstance(value, str) else " ".join(value))
        return 0
    value = fixture.get("json", {}).get(command)
    if value is None:
        return 1
    print(json.dumps(value))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
