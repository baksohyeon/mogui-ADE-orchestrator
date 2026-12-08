"""Shared path and configuration resolution for the runtime core.

This module is the only owner of the mutable state directory, the dispatch
ledger default, repository-root discovery, and instance-owned config path
selection. Callers may supply a path or an environment override; an implicit
default is allowed to be absent so the caller can report an honest
unconfigured state.
"""

from __future__ import annotations

import os
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping


STATE_DIR_ENV = "MOGUI_STATE_DIR"
DISPATCH_LEDGER_ENV = "DISPATCH_GATE_LEDGER"
INSTANCE_RUNTIME_CONFIG_ENV = "INSTANCE_RUNTIME_CONFIG"
INSTANCE_RUNTIME_CONFIG_ENV_ALT = "MOGUI_INSTANCE_RUNTIME_CONFIG"
OPS_REPO_ENV = "MOGUI_OPS_REPO"
INSTANCE_RUNTIME_CONFIG_RELATIVE_PATH = Path("config") / "instance-runtime.json"
WORKSPACE_DESCRIPTOR_CONFIG_ENV = "WORKSPACE_DESCRIPTOR"
WORKSPACE_DESCRIPTOR_CONFIG_ENV_ALT = "MOGUI_WORKSPACE_DESCRIPTOR"
WORKSPACE_DESCRIPTOR_CONFIG_RELATIVE_PATH = (
    Path("config") / "workspace-descriptor.json"
)


class ConfigPathError(FileNotFoundError):
    """Raised when an explicitly selected configuration file is missing."""


class StateDirectoryError(ValueError):
    """Raised when ``MOGUI_STATE_DIR`` is not an existing absolute directory."""


@dataclass(frozen=True)
class ResolvedConfigPath:
    """A config path plus whether the caller explicitly selected it."""

    path: Path
    explicit: bool
    source: str


def repository_root(repo_root: Path | str | None = None) -> Path:
    """Return the repository root used by core defaults.

    The source checkout is located from this module, so callers do not need
    to duplicate a module-relative ancestor walk. Tests and installed callers
    may provide an explicit root.
    """

    if repo_root is not None:
        return Path(repo_root).expanduser().resolve()
    return Path(__file__).resolve().parents[3]


def resolve_repository_path(
    path: Path | str,
    *,
    repo_root: Path | str | None = None,
) -> Path:
    """Resolve an absolute path or a relative path under an explicit root.

    Relative paths retain their caller-relative meaning when no root is
    supplied. Core defaults pass an explicit root when they need checkout
    resolution.
    """

    candidate = Path(path).expanduser()
    if candidate.is_absolute():
        return candidate
    if repo_root is None:
        return candidate
    return repository_root(repo_root) / candidate


def state_dir(environ: Mapping[str, str] | None = None) -> Path:
    """Return and validate the shared mutable state directory.

    An unset or empty ``MOGUI_STATE_DIR`` keeps the historical
    ``Path.home() / '.mogui'`` default. A supplied value must be an absolute,
    existing directory; invalid values raise ``StateDirectoryError`` so
    library callers can handle the refusal without a process exit.
    """

    env = environ if environ is not None else os.environ
    value = env.get(STATE_DIR_ENV)
    if not value:
        return Path.home() / ".mogui"
    path = Path(value)
    if not path.is_absolute() or not path.is_dir():
        raise StateDirectoryError(
            f"{STATE_DIR_ENV} must be an absolute path to an existing directory: {value}"
        )
    return path


def default_ledger_path(environ: Mapping[str, str] | None = None) -> Path:
    """Return the dispatch ledger path, honoring the gate override."""

    env = environ if environ is not None else os.environ
    value = env.get(DISPATCH_LEDGER_ENV)
    if value:
        return Path(value)
    return state_dir(env) / "dispatch-ledger.jsonl"


def default_event_log_path(environ: Mapping[str, str] | None = None) -> Path:
    """Return the event log path below the shared state directory."""

    env = environ if environ is not None else os.environ
    return state_dir(env) / "event-log.jsonl"


def _default_instance_runtime_config_path(
    repo_root: Path | str | None,
    environ: Mapping[str, str],
) -> Path:
    fallback = repository_root(repo_root) / INSTANCE_RUNTIME_CONFIG_RELATIVE_PATH
    ops_repo = environ.get(OPS_REPO_ENV)
    if ops_repo is not None and ops_repo.strip():
        ops_root = Path(ops_repo.strip()).expanduser()
        ops_config = ops_root / INSTANCE_RUNTIME_CONFIG_RELATIVE_PATH
        if ops_root.is_absolute() and ops_config.is_file():
            return ops_config.resolve()
        print(
            f"WARNING: {OPS_REPO_ENV} config is missing at {ops_config}; "
            f"falling back to orchestrator config at {fallback}",
            file=sys.stderr,
        )
    return fallback.resolve()


def default_instance_runtime_config_path(
    repo_root: Path | str | None = None,
    *,
    environ: Mapping[str, str] | None = None,
) -> Path:
    """Return the implicit config path selected by an ops repository.

    ``MOGUI_OPS_REPO`` selects a repository, not a config file. When its
    config is absent, the orchestrator checkout remains the fallback.
    """

    env = environ if environ is not None else os.environ
    return _default_instance_runtime_config_path(repo_root, env)


def resolve_instance_runtime_config_path(
    explicit: Path | str | None = None,
    *,
    repo_root: Path | str | None = None,
    environ: Mapping[str, str] | None = None,
) -> ResolvedConfigPath:
    """Resolve the instance-runtime config path and record its source.

    Precedence is explicit argument, ``INSTANCE_RUNTIME_CONFIG``,
    ``MOGUI_INSTANCE_RUNTIME_CONFIG``, then the implicit instance default.
    The bare name keeps the existing Python caller contract; the ``MOGUI_``
    name is its wrapper-facing alias. Both names resolve here so callers do
    not need to bridge them independently.
    """

    env = environ if environ is not None else os.environ
    if explicit is not None:
        return ResolvedConfigPath(
            Path(explicit).expanduser().resolve(), True, "argument"
        )
    for name in (INSTANCE_RUNTIME_CONFIG_ENV, INSTANCE_RUNTIME_CONFIG_ENV_ALT):
        value = env.get(name)
        if value is not None and value.strip():
            return ResolvedConfigPath(
                Path(value).expanduser().resolve(), True, name
            )
    return ResolvedConfigPath(
        _default_instance_runtime_config_path(repo_root, env),
        False,
        "default",
    )


def resolve_workspace_descriptor_config_path(
    explicit: Path | str | None = None,
    *,
    repo_root: Path | str | None = None,
    environ: Mapping[str, str] | None = None,
) -> ResolvedConfigPath:
    """Resolve the workspace descriptor path and record its source."""

    env = environ if environ is not None else os.environ
    if explicit is not None:
        return ResolvedConfigPath(
            Path(explicit).expanduser().resolve(), True, "argument"
        )
    for name in (
        WORKSPACE_DESCRIPTOR_CONFIG_ENV,
        WORKSPACE_DESCRIPTOR_CONFIG_ENV_ALT,
    ):
        value = env.get(name)
        if value is not None and value.strip():
            return ResolvedConfigPath(
                Path(value).expanduser().resolve(), True, name
            )
    return ResolvedConfigPath(
        repository_root(repo_root) / WORKSPACE_DESCRIPTOR_CONFIG_RELATIVE_PATH,
        False,
        "default",
    )


def default_workspace_descriptor_config_path(
    repo_root: Path | str | None = None,
) -> Path:
    """Return the implicit workspace descriptor path."""

    return repository_root(repo_root) / WORKSPACE_DESCRIPTOR_CONFIG_RELATIVE_PATH


def require_config_file(
    resolved: ResolvedConfigPath,
    *,
    label: str,
) -> Path:
    """Return a config path, refusing an explicitly missing or non-file path."""

    if resolved.explicit:
        if not resolved.path.exists():
            raise ConfigPathError(
                f"{label} config selected by {resolved.source} does not exist: "
                f"{resolved.path}"
            )
        if not resolved.path.is_file():
            raise ConfigPathError(
                f"{label} config selected by {resolved.source} is not a file: "
                f"{resolved.path}"
            )
    return resolved.path
