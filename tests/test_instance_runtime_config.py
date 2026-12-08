"""Instance runtime config: parsing and env → file → unconfigured fallback."""

from __future__ import annotations

import json
import os
import subprocess
import sys
from datetime import date
from pathlib import Path

import pytest

from master_runtime.core import instance_runtime_config
from master_runtime.core.instance_runtime_config import (
    CONFIG_PATH_ENV,
    CONFIG_PATH_ENV_ALT,
    OPS_REPO_ENV,
    MASTER_HOST_RUNTIME_ENV,
    MASTER_HOST_RUNTIME_ENV_ALT,
    MASTER_SEAT_PATH_ENV,
    PRODUCT_REPO_ENV,
    TRANSCRIPT_GLOB_ENV,
    InstanceRuntimeConfigError,
    UnavailableRuntime,
    load_instance_runtime_config,
)

ROOT = Path(__file__).resolve().parents[1]
PROBE = ROOT / "scripts" / "model-identity-probe"
FIXTURES = ROOT / "tests" / "fixtures"
EXAMPLE = ROOT / "config" / "instance-runtime.example.json"


def _write_config(path: Path, payload: dict) -> Path:
    path.write_text(json.dumps(payload), encoding="utf-8")
    return path


def _abs_repo_path(name: str) -> str:
    """Build a path absolute under os.path.isabs on POSIX and on Windows.

    A bare POSIX-style path such as "/repo-one" is rooted but has no drive,
    so ntpath.isabs (what os.path.isabs is on Windows) stopped treating it
    as absolute under Python 3.13. os.path.abspath anchors it to the
    platform's own root instead.
    """
    return os.path.abspath(os.sep + name)


def test_example_file_is_valid_json_with_documented_keys() -> None:
    payload = json.loads(EXAMPLE.read_text(encoding="utf-8"))
    assert "master_host_runtime" in payload
    assert "master_seat_path" in payload
    assert "transcript_globs" in payload
    docs = payload.get("_docs")
    assert isinstance(docs, dict)
    for key in (
        "master_host_runtime",
        "master_seat_path",
        "transcript_globs",
        "product_repositories",
    ):
        assert key in docs
        assert docs[key].strip()


def test_env_overrides_file_for_master_host_runtime(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "master_host_runtime": "codex",
            "transcript_globs": {"codex": "/tmp/codex/*.jsonl"},
        },
    )
    loaded = load_instance_runtime_config(
        config_path,
        environ={MASTER_HOST_RUNTIME_ENV: "claude"},
    )
    assert loaded.require_master_host_runtime() == "claude"


def test_file_value_used_when_env_absent(tmp_path: Path) -> None:
    product_repo = _abs_repo_path("product")
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "master_host_runtime": "grok",
            "master_seat_path": str(tmp_path / "workspace"),
            "transcript_globs": {"grok": "/tmp/grok/*.jsonl"},
            "product_repo": product_repo,
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.require_master_host_runtime() == "grok"
    assert loaded.require_master_seat_path() == str(tmp_path / "workspace")
    assert loaded.require_transcript_glob("grok") == "/tmp/grok/*.jsonl"
    assert loaded.require_product_repositories() == (product_repo,)


def test_missing_file_and_env_is_honest_unconfigured(tmp_path: Path) -> None:
    loaded = load_instance_runtime_config(repo_root=tmp_path, environ={})
    with pytest.raises(InstanceRuntimeConfigError, match="unconfigured"):
        loaded.require_master_host_runtime()
    with pytest.raises(InstanceRuntimeConfigError, match="unconfigured"):
        loaded.require_master_seat_path()
    with pytest.raises(InstanceRuntimeConfigError, match="unconfigured"):
        loaded.require_transcript_glob("claude")
    with pytest.raises(InstanceRuntimeConfigError, match="unconfigured"):
        loaded.require_product_repositories()


@pytest.mark.parametrize("selector", ["argument", CONFIG_PATH_ENV, CONFIG_PATH_ENV_ALT])
def test_explicit_missing_config_raises_named_error(
    tmp_path: Path,
    selector: str,
) -> None:
    missing = tmp_path / "absent.json"
    environ = {} if selector == "argument" else {selector: str(missing)}
    argument = missing if selector == "argument" else None
    with pytest.raises(InstanceRuntimeConfigError, match="does not exist"):
        load_instance_runtime_config(argument, environ=environ)


@pytest.mark.parametrize("selector", ["argument", CONFIG_PATH_ENV, CONFIG_PATH_ENV_ALT])
def test_explicit_directory_config_raises_not_a_file_error(
    tmp_path: Path,
    selector: str,
) -> None:
    directory = tmp_path / "config-dir"
    directory.mkdir()
    environ = {} if selector == "argument" else {selector: str(directory)}
    argument = directory if selector == "argument" else None
    with pytest.raises(InstanceRuntimeConfigError, match="is not a file"):
        load_instance_runtime_config(argument, environ=environ)


def test_unreadable_explicit_config_wraps_oserror_with_selection(
    tmp_path: Path, monkeypatch
) -> None:
    config_path = _write_config(tmp_path / "unreadable.json", {})
    original_read_text = Path.read_text

    def denied_read_text(path: Path, *args, **kwargs) -> str:
        if path == config_path:
            raise PermissionError("permission denied")
        return original_read_text(path, *args, **kwargs)

    monkeypatch.setattr(Path, "read_text", denied_read_text)
    with pytest.raises(InstanceRuntimeConfigError, match="selected by argument") as exc:
        load_instance_runtime_config(config_path, environ={})
    assert str(config_path) in str(exc.value)
    assert "permission denied" in str(exc.value)


def test_config_aliases_share_resolution_precedence(tmp_path: Path) -> None:
    bare = _write_config(tmp_path / "bare.json", {"master_host_runtime": "codex"})
    prefixed = _write_config(
        tmp_path / "prefixed.json", {"master_host_runtime": "claude"}
    )
    loaded = load_instance_runtime_config(
        environ={
            CONFIG_PATH_ENV: str(bare),
            CONFIG_PATH_ENV_ALT: str(prefixed),
        }
    )
    assert loaded.source_path == bare.resolve()
    assert loaded.require_master_host_runtime() == "codex"


def test_transcript_glob_env_overrides_file(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "master_host_runtime": "claude",
            "transcript_globs": {"claude": "/from-file/*.jsonl"},
        },
    )
    loaded = load_instance_runtime_config(
        config_path,
        environ={TRANSCRIPT_GLOB_ENV: "/from-env/*.jsonl"},
    )
    assert loaded.require_transcript_glob("claude") == "/from-env/*.jsonl"


def test_seat_path_env_overrides_file(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"master_seat_path": str(tmp_path / "from-file")},
    )
    loaded = load_instance_runtime_config(
        config_path,
        environ={MASTER_SEAT_PATH_ENV: str(tmp_path / "from-env")},
    )
    assert loaded.require_master_seat_path() == str(tmp_path / "from-env")


def test_relative_seat_path_is_rejected(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"master_seat_path": "relative/workspace"},
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    with pytest.raises(InstanceRuntimeConfigError, match="absolute paths"):
        loaded.require_master_seat_path()


def test_product_repo_env_overrides_file(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repo": "/from-file"},
    )
    from_env = _abs_repo_path("from-env")
    loaded = load_instance_runtime_config(
        config_path,
        environ={PRODUCT_REPO_ENV: from_env},
    )
    assert loaded.require_product_repositories() == (from_env,)


def test_product_repositories_array_is_canonical(tmp_path: Path) -> None:
    repo_one = _abs_repo_path("repo-one")
    repo_two = _abs_repo_path("repo-two")
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repositories": [repo_one, repo_two]},
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.require_product_repositories() == (repo_one, repo_two)
    assert loaded.warnings == ()


def test_product_repo_string_is_one_entry_form(tmp_path: Path) -> None:
    solo_repo = _abs_repo_path("solo-repo")
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repo": solo_repo},
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.require_product_repositories() == (solo_repo,)


def test_product_repositories_wins_over_product_repo_with_warning(tmp_path: Path) -> None:
    repo_one = _abs_repo_path("repo-one")
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "product_repositories": [repo_one],
            "product_repo": "/legacy-repo",
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.require_product_repositories() == (repo_one,)
    assert len(loaded.warnings) == 1
    assert "product_repositories" in loaded.warnings[0]
    assert "product_repo" in loaded.warnings[0]


def test_product_repositories_empty_array_is_malformed(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repositories": []},
    )
    with pytest.raises(InstanceRuntimeConfigError, match="non-empty array"):
        load_instance_runtime_config(config_path, environ={})


def test_product_repositories_relative_path_is_malformed(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repositories": ["relative/product"]},
    )
    with pytest.raises(InstanceRuntimeConfigError, match="absolute paths"):
        load_instance_runtime_config(config_path, environ={})


def test_product_repo_relative_path_is_malformed(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repo": "relative/product"},
    )
    with pytest.raises(InstanceRuntimeConfigError, match="absolute path"):
        load_instance_runtime_config(config_path, environ={})


def test_malformed_product_repo_does_not_block_valid_array(tmp_path: Path) -> None:
    repo_one = _abs_repo_path("repo-one")
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repositories": [repo_one], "product_repo": 123},
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.require_product_repositories() == (repo_one,)
    assert len(loaded.warnings) == 1


def test_product_repo_env_relative_path_is_malformed(tmp_path: Path) -> None:
    config_path = _write_config(tmp_path / "instance-runtime.json", {})
    loaded = load_instance_runtime_config(
        config_path, environ={PRODUCT_REPO_ENV: "relative/env-path"}
    )
    with pytest.raises(InstanceRuntimeConfigError, match="absolute path"):
        loaded.require_product_repositories()


def test_product_repo_env_with_slug_semantics_does_not_crash_unrelated_load(
    tmp_path: Path,
) -> None:
    # MOGUI_PRODUCT_REPO is also used elsewhere (dispatch-collision-check) as an
    # owner/repo slug, not an absolute path. A caller that loads the config for
    # something else entirely (e.g. model-identity-probe, which never calls
    # require_product_repositories()) must not crash just because that env var
    # happens to be set with slug semantics.
    config_path = _write_config(
        tmp_path / "instance-runtime.json", {"master_host_runtime": "claude"}
    )
    loaded = load_instance_runtime_config(
        config_path, environ={PRODUCT_REPO_ENV: "owner/repo"}
    )
    assert loaded.require_master_host_runtime() == "claude"


def test_product_repo_tilde_is_expanded(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("USERPROFILE", str(tmp_path))
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"product_repo": "~/solo-repo"},
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    expected = os.path.expanduser("~/solo-repo")
    assert expected != "~/solo-repo"
    assert loaded.require_product_repositories() == (expected,)


def test_underscore_doc_keys_are_ignored(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "_docs": {"master_host_runtime": "documentation only"},
            "master_host_runtime": "cursor-agent",
            "transcript_globs": {
                "_note": "ignore me",
                "cursor-agent": "/tmp/cursor/*.jsonl",
            },
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.require_master_host_runtime() == "cursor-agent"
    assert loaded.transcript_globs == {"cursor-agent": "/tmp/cursor/*.jsonl"}


def test_absent_unavailable_runtimes_key_gives_empty_mapping(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"master_host_runtime": "claude"},
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.unavailable_runtimes == {}


def test_valid_unavailable_runtimes_entry_parses(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {
                    "since": "2026-08-07",
                    "why": "free usage limit hit; no paid plan on this account",
                    "until": "2999-12-31",
                }
            }
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.unavailable_runtimes == {
        "grok": UnavailableRuntime(
            since="2026-08-07",
            why="free usage limit hit; no paid plan on this account",
            until="2999-12-31",
        )
    }


def test_agy_is_a_known_unavailable_runtime(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "agy": {
                    "since": "2026-11-14",
                    "why": "test fixture",
                    "until": "2999-12-31",
                }
            }
        },
    )

    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.unavailable_runtimes["agy"] == UnavailableRuntime(
        since="2026-11-14",
        why="test fixture",
        until="2999-12-31",
    )


def test_malformed_unavailable_runtimes_entry_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"unavailable_runtimes": {"grok": {"why": "missing since"}}},
    )
    with pytest.raises(InstanceRuntimeConfigError, match="since"):
        load_instance_runtime_config(config_path, environ={})


def test_unavailable_runtimes_missing_until_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"unavailable_runtimes": {"grok": {"since": "2026-08-07", "why": "x"}}},
    )
    with pytest.raises(InstanceRuntimeConfigError, match="until must be a non-empty string"):
        load_instance_runtime_config(config_path, environ={})


def test_unavailable_runtimes_malformed_until_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2026-08-07", "why": "x", "until": "not-a-date"}
            }
        },
    )
    with pytest.raises(InstanceRuntimeConfigError, match="until must be a YYYY-MM-DD date"):
        load_instance_runtime_config(config_path, environ={})


def test_unavailable_runtimes_until_future_is_not_expired(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2026-08-07", "why": "x", "until": "2999-12-31"}
            }
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.unavailable_runtimes["grok"].expired is False


def test_unavailable_runtimes_until_past_is_expired_not_an_error(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2020-01-01", "why": "x", "until": "2020-01-02"}
            }
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.unavailable_runtimes["grok"].expired is True


def test_unavailable_runtimes_compact_until_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2026-08-07", "why": "x", "until": "20261008"}
            }
        },
    )
    with pytest.raises(InstanceRuntimeConfigError, match="until must be a YYYY-MM-DD date"):
        load_instance_runtime_config(config_path, environ={})


def test_unavailable_runtimes_until_same_day_is_not_expired(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    fixed_today = date(2026, 10, 8)

    class FixedDate(date):
        @classmethod
        def today(cls) -> "FixedDate":
            return fixed_today

    monkeypatch.setattr(instance_runtime_config, "date", FixedDate)
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2026-08-07", "why": "x", "until": fixed_today.isoformat()}
            }
        },
    )
    loaded = load_instance_runtime_config(config_path, environ={})
    assert loaded.unavailable_runtimes["grok"].expired is False


def test_unavailable_runtimes_since_with_lf_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2026-08-07\nfake", "why": "x", "until": "2999-12-31"}
            }
        },
    )
    with pytest.raises(InstanceRuntimeConfigError, match="since must not contain CR or LF"):
        load_instance_runtime_config(config_path, environ={})


def test_unavailable_runtimes_why_with_cr_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {"since": "2026-08-07", "why": "x\ry", "until": "2999-12-31"}
            }
        },
    )
    with pytest.raises(InstanceRuntimeConfigError, match="why must not contain CR or LF"):
        load_instance_runtime_config(config_path, environ={})


def test_duplicate_unavailable_runtimes_key_after_normalization_raises(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "unavailable_runtimes": {
                "grok": {
                    "since": "2026-08-07",
                    "why": "free usage limit hit",
                    "until": "2999-12-31",
                },
                " grok ": {
                    "since": "2026-08-07",
                    "why": "duplicate entry",
                    "until": "2999-12-31",
                },
            }
        },
    )
    with pytest.raises(InstanceRuntimeConfigError, match="duplicates another key"):
        load_instance_runtime_config(config_path, environ={})


def test_duplicate_json_member_name_raises(tmp_path: Path) -> None:
    # json.loads keeps only the last of two identical member names, so this
    # must be written as raw text: a Python dict literal cannot carry a
    # duplicate key for _write_config to serialize.
    path = tmp_path / "instance-runtime.json"
    path.write_text(
        """{"unavailable_runtimes": {"claude": {"since": "2026-08-07", "why": "a"},"""
        """ "claude": {"since": "2026-08-08", "why": "b"}}}""",
        encoding="utf-8",
    )
    with pytest.raises(InstanceRuntimeConfigError, match="duplicate JSON member name"):
        load_instance_runtime_config(path, environ={})


def test_invalid_json_raises(tmp_path: Path) -> None:
    path = tmp_path / "bad.json"
    path.write_text("{not-json", encoding="utf-8")
    with pytest.raises(InstanceRuntimeConfigError, match="valid JSON"):
        load_instance_runtime_config(path, environ={})


def test_invalid_utf8_explicit_config_raises_named_error(tmp_path: Path) -> None:
    path = tmp_path / "invalid-utf8.json"
    path.write_bytes(b"{\xff")
    with pytest.raises(InstanceRuntimeConfigError, match="valid UTF-8") as error:
        load_instance_runtime_config(path, environ={})
    assert "selected by argument" in str(error.value)
    assert str(path) in str(error.value)


def test_config_path_env_selects_file(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "elsewhere.json",
        {"master_host_runtime": "codex"},
    )
    loaded = load_instance_runtime_config(
        environ={CONFIG_PATH_ENV: str(config_path)},
    )
    assert loaded.require_master_host_runtime() == "codex"


def test_probe_resolves_transcript_from_config(tmp_path: Path) -> None:
    transcript_dir = tmp_path / "sessions"
    transcript_dir.mkdir()
    older = transcript_dir / "old.jsonl"
    newer = transcript_dir / "new.jsonl"
    older.write_text(
        json.dumps({"role": "assistant", "model": "stale-model"}) + "\n",
        encoding="utf-8",
    )
    newer.write_text(
        (FIXTURES / "model_identity_probe_ok.jsonl").read_text(encoding="utf-8"),
        encoding="utf-8",
    )
    os.utime(older, (1_000_000, 1_000_000))
    os.utime(newer, (2_000_000, 2_000_000))

    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {
            "master_host_runtime": "claude",
            "transcript_globs": {"claude": str(transcript_dir / "*.jsonl")},
        },
    )
    env = os.environ.copy()
    env.pop("MODEL_IDENTITY_EXPECT", None)
    env.pop(TRANSCRIPT_GLOB_ENV, None)
    env.pop(MASTER_HOST_RUNTIME_ENV, None)

    result = subprocess.run(
        [
            sys.executable,
            str(PROBE),
            "--config",
            str(config_path),
            "--expect",
            "claude-fable-5",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
        cwd=str(ROOT),
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "MODEL-PROBE OK claude-fable-5" in result.stdout


def test_probe_reports_unconfigured_without_transcript_or_config(tmp_path: Path) -> None:
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        CONFIG_PATH_ENV: str(tmp_path / "missing.json"),
    }
    result = subprocess.run(
        [sys.executable, str(PROBE)],
        check=False,
        capture_output=True,
        text=True,
        env=env,
        cwd=str(ROOT),
    )
    assert result.returncode == 2
    assert "unconfigured" in result.stdout


def test_probe_uses_transcript_glob_env_without_master_host(tmp_path: Path) -> None:
    transcript = tmp_path / "session.jsonl"
    transcript.write_text(
        (FIXTURES / "model_identity_probe_ok.jsonl").read_text(encoding="utf-8"),
        encoding="utf-8",
    )
    env = os.environ.copy()
    env.pop("MODEL_IDENTITY_EXPECT", None)
    env.pop(MASTER_HOST_RUNTIME_ENV, None)
    env.pop(MASTER_HOST_RUNTIME_ENV_ALT, None)
    env[TRANSCRIPT_GLOB_ENV] = str(transcript)
    env[CONFIG_PATH_ENV] = str(tmp_path / "missing.json")

    result = subprocess.run(
        [
            sys.executable,
            str(PROBE),
            "--expect",
            "claude-fable-5",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
        cwd=str(tmp_path),  # not the repo root
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "MODEL-PROBE OK claude-fable-5" in result.stdout


def test_wrong_type_for_master_host_runtime_is_hard_error(tmp_path: Path) -> None:
    config_path = _write_config(
        tmp_path / "instance-runtime.json",
        {"master_host_runtime": ["claude"]},
    )
    with pytest.raises(InstanceRuntimeConfigError, match="must be a string"):
        load_instance_runtime_config(config_path, environ={})


def test_default_config_path_is_repo_relative_not_cwd(tmp_path: Path, monkeypatch) -> None:
    from master_runtime.core import instance_runtime_config as mod

    monkeypatch.chdir(tmp_path)
    path = mod.default_config_path()
    assert path == (ROOT / "config" / "instance-runtime.json").resolve()


def test_ops_repo_default_wins_when_orchestrator_and_ops_roots_differ(tmp_path: Path) -> None:
    orchestrator = tmp_path / "orchestrator"
    ops_repo = tmp_path / "ops"
    (orchestrator / "config").mkdir(parents=True)
    (ops_repo / "config").mkdir(parents=True)
    _write_config(
        orchestrator / "config" / "instance-runtime.json",
        {"master_host_runtime": "wrong-root"},
    )
    ops_config = _write_config(
        ops_repo / "config" / "instance-runtime.json",
        {"master_host_runtime": "claude"},
    )

    loaded = load_instance_runtime_config(
        repo_root=orchestrator,
        environ={OPS_REPO_ENV: f"  {ops_repo}  "},
    )

    assert loaded.source_path == ops_config.resolve()
    assert loaded.require_master_host_runtime() == "claude"


def test_ops_repo_default_falls_back_to_orchestrator_when_missing(tmp_path: Path) -> None:
    orchestrator = tmp_path / "orchestrator"
    ops_repo = tmp_path / "ops"
    (orchestrator / "config").mkdir(parents=True)
    orchestrator_config = _write_config(
        orchestrator / "config" / "instance-runtime.json",
        {"master_host_runtime": "claude"},
    )

    loaded = load_instance_runtime_config(
        repo_root=orchestrator,
        environ={OPS_REPO_ENV: str(ops_repo)},
    )

    assert loaded.source_path == orchestrator_config.resolve()
    assert loaded.require_master_host_runtime() == "claude"


def test_ops_repo_default_warns_when_config_is_missing(tmp_path: Path, capsys) -> None:
    orchestrator = tmp_path / "orchestrator"
    ops_repo = tmp_path / "ops"
    (orchestrator / "config").mkdir(parents=True)
    orchestrator_config = _write_config(
        orchestrator / "config" / "instance-runtime.json",
        {"master_host_runtime": "claude"},
    )

    loaded = load_instance_runtime_config(
        repo_root=orchestrator,
        environ={OPS_REPO_ENV: str(ops_repo)},
    )

    assert loaded.source_path == orchestrator_config.resolve()
    warning = capsys.readouterr().err
    assert warning == (
        f"WARNING: {OPS_REPO_ENV} config is missing at "
        f"{ops_repo / 'config' / 'instance-runtime.json'}; "
        f"falling back to orchestrator config at {orchestrator_config}\n"
    )
    assert loaded.source_path == orchestrator_config.resolve()


def test_relative_ops_repo_does_not_depend_on_cwd(tmp_path: Path, monkeypatch) -> None:
    orchestrator = tmp_path / "orchestrator"
    cwd = tmp_path / "caller"
    relative_ops = cwd / "ops"
    (orchestrator / "config").mkdir(parents=True)
    cwd.mkdir()
    (relative_ops / "config").mkdir(parents=True)
    orchestrator_config = _write_config(
        orchestrator / "config" / "instance-runtime.json",
        {"master_host_runtime": "claude"},
    )
    _write_config(
        relative_ops / "config" / "instance-runtime.json",
        {"master_host_runtime": "codex"},
    )
    monkeypatch.chdir(cwd)

    loaded = load_instance_runtime_config(
        repo_root=orchestrator,
        environ={OPS_REPO_ENV: "ops"},
    )

    assert loaded.source_path == orchestrator_config.resolve()
    assert loaded.require_master_host_runtime() == "claude"
