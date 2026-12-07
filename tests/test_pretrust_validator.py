"""Every *-worker-pretrust script refuses the same unsafe worktree paths."""

from __future__ import annotations

import os
import tomllib
from pathlib import Path

import pytest

from pretrust_helpers import STORE_SETTINGS, run_pretrust
from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface

# name -> builder(home, work) -> worktree path argument
REFUSALS = {
    "empty": lambda home, work: "",
    "relative": lambda home, work: "relative/worktree",
    "root": lambda home, work: "/",
    "double-slash-root": lambda home, work: "//",
    "home": lambda home, work: str(home),
    "home-trailing-slash": lambda home, work: f"{home}/",
    "home-real-path": lambda home, work: str(work / "real-home"),
    "star": lambda home, work: f"{work}/worktree*",
    "question-mark": lambda home, work: f"{work}/worktree?",
    "bracket": lambda home, work: f"{work}/worktree[1]",
    "dot-segment": lambda home, work: f"{work}/./worktree",
    "dot-dot-segment": lambda home, work: f"{work}/../worktree",
    "trailing-dot": lambda home, work: f"{work}/worktree/.",
    "trailing-dot-dot": lambda home, work: f"{work}/worktree/..",
    "line-break": lambda home, work: f"{work}/work\ntree",
}


def tree_snapshot(root: Path) -> list[str]:
    return sorted(str(path) for path in root.rglob("*"))


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
@pytest.mark.parametrize("case", sorted(REFUSALS))
def test_unsafe_worktree_path_is_refused_without_writing(
    tmp_path: Path, name: str, case: str
) -> None:
    real_home = tmp_path / "real-home"
    real_home.mkdir()
    home = tmp_path / "home-link"
    home.symlink_to(real_home)
    (tmp_path / "worktree").mkdir()
    store = tmp_path / "store"
    env = {
        **os.environ,
        "HOME": str(home),
        "CODEX_HOME": str(tmp_path / "codex-home"),
    }
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, REFUSALS[case](home, tmp_path), store, env=env)

    assert result.returncode == 2, result.stderr
    assert result.stderr.startswith("ERROR worktree path "), result.stderr
    assert len(result.stderr.strip().splitlines()) == 1, result.stderr
    assert tree_snapshot(tmp_path) == before


def make_codex_config(accounts_dir: Path, account: str) -> Path:
    config = accounts_dir / account / "home" / "config.toml"
    config.parent.mkdir(parents=True)
    config.write_text('model = "gpt"\n', encoding="utf-8")
    return config


def trust_level(config: Path, worktree: str) -> str | None:
    document = tomllib.loads(config.read_text(encoding="utf-8"))
    return document.get("projects", {}).get(worktree, {}).get("trust_level")


def test_scoped_codex_run_writes_nothing_outside_accounts_dir(tmp_path: Path) -> None:
    accounts_dir = tmp_path / "accounts"
    account_config = make_codex_config(accounts_dir, "primary")
    codex_home = tmp_path / "other-codex-home"
    codex_home.mkdir()
    host_config = codex_home / "config.toml"
    host_config.write_text('model = "host"\n', encoding="utf-8")
    env = {**os.environ, "HOME": str(tmp_path / "home"), "CODEX_HOME": str(codex_home)}
    before = tree_snapshot(tmp_path)
    host_bytes = host_config.read_bytes()

    result = run_pretrust("codex", "/tmp/worktree", accounts_dir, env=env)

    assert result.returncode == 0, result.stderr
    assert trust_level(account_config, "/tmp/worktree") == "trusted"
    assert host_config.read_bytes() == host_bytes
    assert tree_snapshot(tmp_path) == before


def test_include_host_config_flag_adds_the_host_config(tmp_path: Path) -> None:
    accounts_dir = tmp_path / "accounts"
    account_config = make_codex_config(accounts_dir, "primary")
    codex_home = tmp_path / "other-codex-home"
    codex_home.mkdir()
    host_config = codex_home / "config.toml"
    host_config.write_text('model = "host"\n', encoding="utf-8")
    env = {**os.environ, "HOME": str(tmp_path / "home"), "CODEX_HOME": str(codex_home)}

    result = run_pretrust(
        "codex",
        "/tmp/worktree",
        accounts_dir,
        env=env,
        extra_args=("--include-host-config",),
    )

    assert result.returncode == 0, result.stderr
    assert trust_level(account_config, "/tmp/worktree") == "trusted"
    assert trust_level(host_config, "/tmp/worktree") == "trusted"
