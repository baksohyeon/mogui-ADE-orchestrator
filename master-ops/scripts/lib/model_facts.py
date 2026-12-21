#!/usr/bin/env python3
"""Read Orca model facts and apply the operations policy."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any


_CACHE_VERSION = 1
_CLASSES = {"top", "efficient", "unknown"}
_INTEGER = re.compile(r"^\d+$")
_DOTTED_NUMBER = re.compile(r"^\d+(?:\.\d+)+$")
_DATE = re.compile(r"^\d{8}$")


class ModelFactsConfigError(ValueError):
    """Raised when the policy or master override file cannot be read."""


def family(model: str) -> str:
    """Return the stable family name for a model id."""

    tokens = []
    for token in str(model).casefold().split("-"):
        if not token or _INTEGER.fullmatch(token) or _DOTTED_NUMBER.fullmatch(token) or _DATE.fullmatch(token):
            continue
        tokens.append(token)
    return "-".join(tokens)


def _normalise_class(value: Any) -> str | None:
    if isinstance(value, dict):
        value = value.get("class")
    if not isinstance(value, str):
        return None
    value = value.casefold()
    return value if value in _CLASSES else None


def _override_class(model: str, override: Any) -> str:
    """Return an override's class, or raise: a typo must not move a pinned model."""

    override_class = _normalise_class(override)
    if override_class is None:
        raw = override.get("class") if isinstance(override, dict) else override
        raise ModelFactsConfigError(
            f"model facts override for {model} has unrecognized class {raw!r}; use one of {sorted(_CLASSES)}"
        )
    return override_class


def classify(model: str, policy: dict, overrides: dict) -> tuple[str, str]:
    """Classify a model by exact master override, then family rule."""

    model_key = str(model).casefold()
    for override_model, override in (overrides or {}).items():
        if str(override_model).casefold() != model_key:
            continue
        return _override_class(override_model, override), "override"

    model_family = family(model)
    for rule_family, rule_class in (policy.get("family_rules") or {}).items():
        if str(rule_family).casefold() != model_family:
            continue
        family_class = _normalise_class(rule_class)
        if family_class is not None:
            return family_class, f"family:{model_family}"
    return "unknown", "unknown"


def _repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def _policy_path() -> Path:
    configured = os.environ.get("MOGUI_MODEL_POLICY") or os.environ.get("MOGUI_TIER_POLICY")
    return Path(configured) if configured else _repo_root() / "model-tier-policy.json"


def _classes_path() -> Path:
    configured = os.environ.get("MOGUI_MODEL_CLASSES") or os.environ.get("MOGUI_MODEL_OVERRIDES")
    return Path(configured) if configured else _repo_root() / "config" / "model-classes.json"


def _read_required_json(path: Path, label: str) -> dict:
    try:
        with path.open(encoding="utf-8") as stream:
            value = json.load(stream)
    except (OSError, ValueError) as exc:
        raise ModelFactsConfigError(f"{label} is unreadable at {path}: {exc}") from exc
    if not isinstance(value, dict):
        raise ModelFactsConfigError(f"{label} must be a JSON object at {path}")
    return value


def _load_overrides(path: Path) -> dict:
    """Read the master overrides; an absent file means no overrides."""

    if not path.exists():
        return {}
    overrides = _read_required_json(path, "model facts overrides")
    for override_model, override in overrides.items():
        _override_class(override_model, override)
    return overrides


def _load_policy_and_overrides() -> tuple[dict, dict]:
    return _read_required_json(_policy_path(), "model facts policy"), _load_overrides(_classes_path())


def _orca_binary() -> str:
    return os.environ.get("MOGUI_ORCA_BIN") or os.environ.get("ORCA_BIN") or "orca"


def _orca_version(binary: str) -> str:
    """Return the running Orca's app version from `orca status --json`, or "".

    `orca status --json` is the documented readiness command (`orca status --help`);
    it carries the version at result.runtime.appVersion.
    """

    try:
        completed = subprocess.run(
            [binary, "status", "--json"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if completed.returncode != 0:
            return ""
        version = json.loads(completed.stdout)["result"]["runtime"]["appVersion"]
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError):
        return ""
    return version if isinstance(version, str) else ""


def _models_from_payload(payload: Any, runtime: str) -> tuple[list[str], str | None] | None:
    if not isinstance(payload, dict):
        return None
    result = payload.get("result")
    if not isinstance(result, dict):
        return None
    if runtime == "agy" and result.get("agent") not in (None, "antigravity"):
        return None
    models = result.get("models")
    if not isinstance(models, list):
        return None
    ids: list[str] = []
    default: str | None = None
    for model in models:
        if not isinstance(model, dict) or not isinstance(model.get("id"), str):
            continue
        model_id = model["id"]
        if model_id not in ids:
            ids.append(model_id)
        if model.get("isDefault") is True and default is None:
            default = model_id
    return ids, default


def _cache_entry(
    data: Any,
    runtime: str,
    now: float,
    window_seconds: int,
    expected_version: str,
    cache_path: Path,
) -> dict | None:
    if not isinstance(data, dict) or data.get("version") != _CACHE_VERSION:
        return None
    runtimes = data.get("runtimes")
    entry = runtimes.get(runtime) if isinstance(runtimes, dict) else None
    if not isinstance(entry, dict):
        return None
    captured_at = entry.get("captured_at")
    ids = entry.get("ids")
    if not isinstance(captured_at, (int, float)) or not isinstance(ids, list) or not all(isinstance(item, str) for item in ids):
        return None
    age = now - float(captured_at)
    if age < 0:
        return None
    cached_version = str(entry.get("orca_version") or "")
    if expected_version and cached_version != expected_version:
        return None
    if age > max(0, int(window_seconds)):
        print(
            f"WARNING: model facts cache stale at {cache_path}; using stale cache because Orca is unavailable",
            file=sys.stderr,
        )
    default = entry.get("default")
    return {
        "ids": ids,
        "default": default if isinstance(default, str) else None,
        "source": "cache",
        "captured_at": float(captured_at),
    }


def _read_cache_document(cache_path: Path) -> Any:
    try:
        with cache_path.open(encoding="utf-8") as stream:
            return json.load(stream)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as exc:  # ValueError covers JSONDecodeError and UnicodeDecodeError
        print(f"WARNING: model facts cache corrupt at {cache_path}: {exc}", file=sys.stderr)
        return None


def _write_cache(cache_path: Path, runtime: str, facts: dict, orca_version: str) -> None:
    try:
        existing: Any = {}
        if cache_path.exists():
            try:
                with cache_path.open(encoding="utf-8") as stream:
                    existing = json.load(stream)
            except (OSError, ValueError):
                existing = {}
        if not isinstance(existing, dict) or existing.get("version") != _CACHE_VERSION:
            existing = {"version": _CACHE_VERSION, "runtimes": {}}
        if not isinstance(existing.get("runtimes"), dict):
            existing["runtimes"] = {}
        existing["runtimes"][runtime] = {
            "ids": facts["ids"],
            "default": facts["default"],
            "captured_at": facts["captured_at"],
            "orca_version": orca_version,
        }
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=cache_path.parent, delete=False) as stream:
            json.dump(existing, stream, indent=2, sort_keys=True)
            stream.write("\n")
            replacement = Path(stream.name)
        replacement.replace(cache_path)
    except (OSError, ValueError, TypeError) as exc:
        print(f"WARNING: could not write model facts cache at {cache_path}: {exc}", file=sys.stderr)


def _live_facts(runtime: str, now: float, binary: str) -> tuple[dict, str] | None:
    agent = "antigravity" if runtime == "agy" else runtime
    try:
        completed = subprocess.run(
            [binary, "agent", "models", "--agent", agent, "--json"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except (FileNotFoundError, OSError, subprocess.TimeoutExpired):
        return None
    if completed.returncode != 0:
        return None
    try:
        payload = json.loads(completed.stdout)
    except json.JSONDecodeError:
        return None
    parsed = _models_from_payload(payload, runtime)
    if parsed is None:
        return None
    ids, default = parsed
    version = _orca_version(binary)
    return {
        "ids": ids,
        "default": default,
        "source": "live",
        "captured_at": float(now),
    }, version


def load_facts(runtime: str, *, cache_path: Path, window_seconds: int, now: float) -> dict:
    """Load live model facts, falling back to a fresh seat cache."""

    runtime = str(runtime).casefold()
    now = float(now)
    cache_path = Path(cache_path)
    cache_data = _read_cache_document(cache_path)
    binary = _orca_binary()
    live = _live_facts(runtime, now, binary)
    if live is not None:
        facts, version = live
        _write_cache(cache_path, runtime, facts, version)
        return facts
    cached = _cache_entry(cache_data, runtime, now, window_seconds, _orca_version(binary), cache_path)
    if cached is not None:
        return cached
    return {"ids": [], "default": None, "source": "none", "captured_at": None}


def _cache_path() -> Path:
    configured = os.environ.get("MOGUI_MODEL_FACTS_CACHE")
    return Path(configured) if configured else Path.home() / ".mogui" / "model-facts.json"


def _window_seconds() -> int:
    try:
        return int(os.environ.get("MOGUI_MODEL_FACTS_WINDOW_SECONDS", "86400"))
    except ValueError:
        return 86400


def _cli() -> int:
    if len(sys.argv) < 3:
        print("usage: model_facts.py classify <model> | accepts <runtime> <model> | offered <runtime> | listed <model>", file=sys.stderr)
        return 2
    command = sys.argv[1]
    if command == "offered" and len(sys.argv) == 3:
        # The offered list does not depend on the tier policy, so a broken policy cannot hide it.
        facts = load_facts(sys.argv[2], cache_path=_cache_path(), window_seconds=_window_seconds(), now=time.time())
        print(f"source={facts['source']}")
        print("\n".join(facts["ids"]))
        return 2 if facts["source"] == "none" else 0
    try:
        policy, overrides = _load_policy_and_overrides()
    except ModelFactsConfigError as exc:
        print(f"WARNING: {exc}", file=sys.stderr)
        return 2
    if command == "classify" and len(sys.argv) == 3:
        klass, basis = classify(sys.argv[2], policy, overrides)
        print(f"{klass} {basis}")
        return 0
    if command == "accepts" and len(sys.argv) == 4:
        runtime, model_id = sys.argv[2:]
        facts = load_facts(runtime, cache_path=_cache_path(), window_seconds=_window_seconds(), now=time.time())
        print(f"source={facts['source']}")
        if facts["source"] == "none":
            return 2
        return 0 if model_id.casefold() in {item.casefold() for item in facts["ids"]} else 1
    if command == "listed" and len(sys.argv) == 3:
        # Literal ids only: a family rule is a class, not a promise that a runtime offers the id.
        wanted = sys.argv[2].casefold()
        tiers = policy.get("tiers")
        if not isinstance(tiers, dict) or not all(isinstance(models, list) for models in tiers.values()):
            print("WARNING: model facts policy has no tiers object of id lists", file=sys.stderr)
            return 2
        return 0 if any(wanted == str(item).casefold() for models in tiers.values() for item in models) else 1
    print("invalid model facts command", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(_cli())
