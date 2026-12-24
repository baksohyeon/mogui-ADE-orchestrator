#!/usr/bin/env python3
"""Guard ladder, unit 1: a shadow transition over hook fire-log rows. It never blocks.

States per (session_id, rule, target): warn (default), violation, relaxed.
Policy names follow fail2ban: maxretry warns inside findtime raise a violation; a clean
bantime relaxes it; a relapse from relaxed needs only relapse_maxretry warns; a pass row of
the same rule and target is the correction. Entries idle past forgettime are dropped.

`transition` is pure. `run_shadow` loads the small state file, applies one fire-log row,
saves the state, and appends would-escalate / would-relax rows to the fire log. Nothing
here prints to stdout or stderr and nothing raises into a hook: every failure is one note
in the state directory's ladder-notes file.
"""
import contextlib
import json
import os
import sys
import time
from dataclasses import dataclass, replace
from typing import NamedTuple, Optional

WARN, VIOLATION, RELAXED = "warn", "violation", "relaxed"
ESCALATE, RELAX = "would-escalate", "would-relax"


@dataclass(frozen=True)
class Policy:
    maxretry: int = 3          # warns inside findtime that raise a violation
    findtime: int = 900        # seconds; a warn exactly findtime old is outside the window
    bantime: int = 3600        # seconds of silence that relax a violation
    relapse_maxretry: int = 2  # warns needed to raise again from relaxed
    forgettime: int = 86400    # seconds of silence after which an entry is dropped


@dataclass(frozen=True)
class Entry:
    state: str = WARN
    fires: tuple = ()          # warn timestamps still inside findtime
    last_ts: int = 0


class Result(NamedTuple):
    entry: Optional[Entry]     # None means forget the key
    verdict: Optional[str]     # would-escalate, would-relax, or None


def decay(entry: Entry, now: int, policy: Policy) -> Result:
    """Clock-only transitions: idle entries are forgotten first (a violation closes with one
    would-relax row), then a violation relaxes after bantime."""
    idle = now - entry.last_ts
    if idle >= policy.forgettime:
        return Result(None, RELAX if entry.state == VIOLATION else None)
    if entry.state == VIOLATION and idle >= policy.bantime:
        return Result(replace(entry, state=RELAXED, fires=()), RELAX)
    return Result(entry, None)


def transition(entry: Optional[Entry], now: int, outcome: str, policy: Policy = Policy()) -> Result:
    """Apply one row (outcome 'warn' or 'pass') to an entry. Pure."""
    entry = entry or Entry()
    decayed = decay(entry, now, policy)
    entry, verdict = decayed.entry or Entry(), decayed.verdict
    if outcome == "pass":
        if entry.state == VIOLATION:
            return Result(Entry(RELAXED, (), now), RELAX)
        return Result(replace(entry, fires=(), last_ts=now), verdict)
    if outcome != "warn":
        return Result(entry, verdict)
    fires = tuple(t for t in entry.fires if now - t < policy.findtime) + (now,)
    if entry.state == VIOLATION:
        return Result(Entry(VIOLATION, fires, now), verdict)
    need = policy.relapse_maxretry if entry.state == RELAXED else policy.maxretry
    if len(fires) >= need:
        return Result(Entry(VIOLATION, fires, now), ESCALATE)
    return Result(Entry(entry.state, fires, now), verdict)


def _key(session: str, rule: str, target: str) -> str:
    return "\x1f".join((session, rule, target))


def _note(state_dir: str, text: str) -> None:
    try:
        with open(os.path.join(state_dir, "ladder-notes"), "a", encoding="utf-8") as fh:
            fh.write(f"{int(time.time())} {text}\n")
    except OSError:
        pass


LOCK_WAIT = 2.0    # seconds to wait for another shadow run before giving up
LOCK_STALE = 5.0   # a lock older than this was left by a dead run


@contextlib.contextmanager
def state_lock(path: str):
    """mkdir is atomic on every filesystem here; no flock on macOS."""
    lock = path + ".lock"
    deadline = time.time() + LOCK_WAIT
    while True:
        try:
            os.mkdir(lock)
            break
        except FileExistsError:
            with contextlib.suppress(OSError):
                if time.time() - os.path.getmtime(lock) > LOCK_STALE:
                    os.rmdir(lock)
                    continue
            if time.time() > deadline:
                raise TimeoutError("state lock busy")
            time.sleep(0.01)
    try:
        yield
    finally:
        with contextlib.suppress(OSError):
            os.rmdir(lock)


def load_state(path: str, state_dir: str) -> dict:
    """Missing file: empty. Corrupt file: one note, empty. Never raises."""
    try:
        with open(path, encoding="utf-8") as fh:
            raw = json.load(fh)
        return {k: Entry(v["state"], tuple(int(t) for t in v["fires"]), int(v["last_ts"])) for k, v in raw.items()}
    except FileNotFoundError:
        return {}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        _note(state_dir, f"corrupt state file {os.path.basename(path)}; starting empty")
        return {}


def save_state(path: str, state: dict) -> None:
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump({k: {"state": e.state, "fires": list(e.fires), "last_ts": e.last_ts} for k, e in state.items()}, fh)
    os.replace(tmp, path)


def apply_row(state: dict, row: dict, now: int, policy: Policy = Policy()) -> tuple:
    """Returns (new_state, [(session, rule, target, verdict)]). Pure: `state` is not mutated."""
    session, rule, target = row["session_id"], row["rule"], row["target"]
    outcome = row.get("verdict", "")
    new_state, emitted = dict(state), []
    own = _key(session, rule, target)
    for key, entry in state.items():          # sweep idle keys: this session's fully, any other session's only to forget
        if key == own:
            continue
        mine = key.startswith(session + "\x1f")
        if not mine and now - entry.last_ts < policy.forgettime:
            continue                          # an ended session's entries are forgotten, not relaxed, by a later session's row
        result = decay(entry, now, policy)
        if result.entry is None:
            new_state.pop(key)
        else:
            new_state[key] = result.entry
        if result.verdict:
            s, r, t = key.split("\x1f", 2)
            emitted.append((s, r, t, result.verdict))
    if outcome in ("warn", "pass") and (outcome == "warn" or own in state):
        result = transition(state.get(own), now, outcome, policy)
        if result.entry is None:
            new_state.pop(own, None)
        else:
            new_state[own] = result.entry
        if result.verdict:
            emitted.append((session, rule, target, result.verdict))
    return new_state, emitted


def run_shadow(row: dict, fire_log: str, state_path: str, now: Optional[int] = None) -> int:
    """Apply one fire-log row and append would-* rows. Returns the number appended."""
    state_dir = os.path.dirname(state_path) or "."
    try:
        if not row.get("session_id") or not row.get("rule"):
            return 0                         # nothing to scope the repeat to
        now = int(time.time()) if now is None else now
        os.makedirs(state_dir, exist_ok=True)
        with state_lock(state_path):
            new_state, emitted = apply_row(load_state(state_path, state_dir), row, now)
            save_state(state_path, new_state)
        with open(fire_log, "a", encoding="utf-8") as fh:
            for session, rule, target, verdict in emitted:
                out = {"ts": now, "hook": "guard-ladder", "event": "shadow", "cwd": row.get("cwd", ""),
                       "runtime_hint": row.get("runtime_hint", "unknown"),
                       "session_kind": row.get("session_kind", "unknown"), "verdict": verdict,
                       "rule": rule, "target": target, "session_id": session,
                       "source_hook": row.get("hook", "")}
                fh.write(json.dumps(out, ensure_ascii=False) + "\n")
        return len(emitted)
    except Exception as exc:  # a shadow must never be why a hook fails
        _note(state_dir, f"shadow skipped ({type(exc).__name__})")
        return 0


ROW_FIELDS = ("hook", "event", "cwd", "runtime_hint", "session_kind", "verdict", "rule", "target", "session_id")


def main(argv: list) -> int:
    """argv: fire-log path, state path, then the row's fields in ROW_FIELDS order (no JSON escaping in the caller)."""
    try:
        row = dict(zip(ROW_FIELDS, argv[3:]))
        run_shadow(row, argv[1], argv[2])
    except Exception:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
