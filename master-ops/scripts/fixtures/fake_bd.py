#!/usr/bin/env python3
"""Small JSON-backed bd double used by the installed memory self-check."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path


def state_path() -> Path:
    return Path(os.environ["FAKE_BD_STATE"])


def load() -> dict:
    path = state_path()
    if not path.exists():
        return {"memories": {}, "kv": {}, "audit": {}}
    return json.loads(path.read_text(encoding="utf-8"))


def save(state: dict) -> None:
    path = state_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(state, ensure_ascii=False, sort_keys=True), encoding="utf-8")


def main(argv: list[str]) -> int:
    state = load()
    if not argv:
        return 2
    command = argv[0]
    if argv[:3] == ["dolt", "remote", "list"]:
        remote = os.environ.get("FAKE_BD_DOLT_REMOTE", "")
        print(f"origin               {remote}" if remote else "No remotes configured.")
        return 0
    if command == "show" and len(argv) >= 2 and "--json" in argv:
        issue = state.get("issues", {}).get(argv[1])
        if not isinstance(issue, dict):
            print(f'issue {argv[1]} not found', file=sys.stderr)
            return 1
        print(json.dumps([issue], ensure_ascii=False, indent=2))
        return 0
    if command == "memories":
        if "--json" in argv:
            print(json.dumps({"memories": state.get("memories", {})}, ensure_ascii=False, indent=2))
        else:
            for key in sorted(state.get("memories", {})):
                print(key)
        return 0
    if command == "recall" and len(argv) >= 2:
        value = state.get("memories", {}).get(argv[1])
        if value is None:
            print(f'No memory with key "{argv[1]}"', file=sys.stderr)
            return 1
        print(value)
        return 0
    if command == "remember":
        key = None
        if "--key" in argv:
            index = argv.index("--key")
            key = argv[index + 1]
            content = " ".join(argv[1:index])
        else:
            content = " ".join(argv[1:])
            key = content[:40].replace(" ", "-")
        state.setdefault("memories", {})[key] = content
        save(state)
        return 0
    if command == "forget" and len(argv) >= 2:
        state.setdefault("memories", {}).pop(argv[1], None)
        save(state)
        return 0
    if command == "kv" and len(argv) >= 2:
        subcommand = argv[1]
        if subcommand == "get" and len(argv) >= 3:
            if os.environ.get("FAKE_BD_KV_ERROR"):
                print("kv store unavailable", file=sys.stderr)
                return 1
            value = state.setdefault("kv", {}).get(argv[2])
            if value is None:
                print(f"{argv[2]} (not set)", file=sys.stderr)
                return 1
            print(value, end="")
            return 0
        if subcommand == "set" and len(argv) >= 4:
            state.setdefault("kv", {})[argv[2]] = " ".join(argv[3:])
            save(state)
            return 0
    if command == "config" and len(argv) >= 3 and argv[1] == "get":
        config = state.get("config", {})
        if argv[2] not in config:
            print(f"{argv[2]} (not set in config.yaml)")
        else:
            print(config[argv[2]])
        return 0
    if command == "rules" and len(argv) >= 2 and argv[1] == "audit":
        print(json.dumps(state.get("audit", {}), ensure_ascii=False))
        return 0
    if command == "prime":
        for key, value in state.get("memories", {}).items():
            print(f"### {key}\n{value}")
        return 0
    if command == "where":
        print(state_path().parent)
        return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
