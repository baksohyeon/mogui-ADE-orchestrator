"""Every *-worker-pretrust script refuses the same unsafe worktree paths."""

from __future__ import annotations

import json
import os
import subprocess
import tomllib
from pathlib import Path

import pytest

from pretrust_helpers import SCRIPTS_DIR, STORE_SETTINGS, run_pretrust, script_path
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
    "relative-line-break": lambda home, work: "rel\nx",
    "double-slash-home": lambda home, work: f"/{home}",
    "double-slash-real-home": lambda home, work: f"/{work}/real-home",
    "symlink-to-root": lambda home, work: str(work / "root-link"),
    "symlink-to-home": lambda home, work: str(work / "home-alias"),
    "ancestor-of-home": lambda home, work: str(work),
    "ancestor-of-home-slash": lambda home, work: f"{work}/",
    "parent-ancestor-of-home": lambda home, work: str(work.parent),
    "top-level-ancestor": lambda home, work: f"/{work.parts[1]}",
}


def tree_snapshot(root: Path) -> list[tuple[str, bytes | None]]:
    # os.walk does not follow symlinks, so a link to "/" is listed, not crawled.
    # Regular files carry their bytes, so an in-place edit changes the snapshot.
    entries: list[tuple[str, bytes | None]] = []
    for directory, subdirs, files in os.walk(root):
        for entry in subdirs:
            entries.append((os.path.join(directory, entry), None))
        for entry in files:
            path = Path(directory, entry)
            entries.append((str(path), None if path.is_symlink() else path.read_bytes()))
    return sorted(entries, key=lambda item: item[0])


def seed_store(name: str, store: Path) -> None:
    """Give each script an existing trust store, so an edit in place is visible."""
    if name == "claude":
        store.write_text("{}\n", encoding="utf-8")
    elif name == "agy":
        settings = store / "antigravity-cli" / "settings.json"
        settings.parent.mkdir(parents=True)
        settings.write_text('{"trustedWorkspaces": []}\n', encoding="utf-8")
    elif name == "codex":
        make_codex_config(store, "primary")
    else:
        store.mkdir()


def test_every_pretrust_script_on_disk_is_covered() -> None:
    scripts = {path.name.removesuffix("-worker-pretrust") for path in SCRIPTS_DIR.glob("*-worker-pretrust")}
    assert scripts == set(STORE_SETTINGS)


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
    (tmp_path / "root-link").symlink_to("/")
    (tmp_path / "home-alias").symlink_to(real_home)
    store = tmp_path / "store"
    seed_store(name, store)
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
    # Only the account config under accounts_dir may differ from the snapshot.
    def outside_accounts(snapshot: list[tuple[str, bytes | None]]) -> list[tuple[str, bytes | None]]:
        return [e for e in snapshot if not Path(e[0]).is_relative_to(accounts_dir)]

    assert outside_accounts(tree_snapshot(tmp_path)) == outside_accounts(before)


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


def test_include_host_config_without_accounts_dir_is_refused(tmp_path: Path) -> None:
    env = {**os.environ, "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        [str(script_path("codex")), "/tmp/worktree", "--include-host-config"],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stdout == ""


def test_repeated_accounts_dir_is_refused(tmp_path: Path) -> None:
    accounts = str(tmp_path / "accounts")
    env = {**os.environ, "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        [str(script_path("codex")), "/tmp/worktree", "--accounts-dir", accounts, "--accounts-dir", accounts],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stdout == ""


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_script_run_by_bare_name_finds_its_helper(tmp_path: Path, name: str) -> None:
    env = {**os.environ, "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        ["bash", f"{name}-worker-pretrust", "/"],
        cwd=SCRIPTS_DIR, capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stderr.startswith("ERROR worktree path "), result.stderr


def test_codex_refuses_an_option_as_the_accounts_dir_value(tmp_path: Path) -> None:
    env = {**os.environ, "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        [str(script_path("codex")), "/tmp/worktree", "--accounts-dir", "--include-host-config"],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stdout == ""


def test_scoped_codex_run_skips_a_config_that_is_a_symlink_outside_accounts_dir(
    tmp_path: Path,
) -> None:
    accounts_dir = tmp_path / "accounts"
    outside = tmp_path / "outside.toml"
    outside.write_text('model = "outside"\n', encoding="utf-8")
    link = accounts_dir / "linked" / "home" / "config.toml"
    link.parent.mkdir(parents=True)
    link.symlink_to(outside)
    inside = make_codex_config(accounts_dir, "primary")
    outside_bytes = outside.read_bytes()

    result = run_pretrust("codex", "/tmp/worktree", accounts_dir)

    assert result.returncode == 0, result.stderr
    assert "resolves outside the accounts directory" in result.stderr
    assert outside.read_bytes() == outside_bytes
    assert trust_level(inside, "/tmp/worktree") == "trusted"


def test_codex_skips_an_account_whose_home_directory_is_a_symlink_outside(
    tmp_path: Path,
) -> None:
    accounts_dir = tmp_path / "accounts"
    outside_home = tmp_path / "outside-home"
    outside_home.mkdir()
    outside = outside_home / "config.toml"
    outside.write_text('model = "outside"\n', encoding="utf-8")
    (accounts_dir / "linked").mkdir(parents=True)
    (accounts_dir / "linked" / "home").symlink_to(outside_home)
    inside = make_codex_config(accounts_dir, "primary")
    outside_bytes = outside.read_bytes()

    result = run_pretrust("codex", "/tmp/worktree", accounts_dir)

    assert result.returncode == 0, result.stderr
    assert outside.read_bytes() == outside_bytes
    assert trust_level(inside, "/tmp/worktree") == "trusted"


def test_scoped_codex_run_trusts_a_symlinked_config_that_stays_inside(
    tmp_path: Path,
) -> None:
    accounts_dir = tmp_path / "accounts"
    shared = accounts_dir / "shared.toml"
    accounts_dir.mkdir()
    shared.write_text('model = "shared"\n', encoding="utf-8")
    link = accounts_dir / "linked" / "home" / "config.toml"
    link.parent.mkdir(parents=True)
    link.symlink_to(shared)

    result = run_pretrust("codex", "/tmp/worktree", accounts_dir)

    assert result.returncode == 0, result.stderr
    assert "SKIP" not in result.stderr
    assert link.is_symlink()
    assert trust_level(shared, "/tmp/worktree") == "trusted"


def test_unscoped_codex_run_follows_a_symlinked_account_config(tmp_path: Path) -> None:
    accounts_dir = tmp_path / "accounts"
    dotfiles = tmp_path / "dotfiles.toml"
    dotfiles.write_text('model = "dotfiles"\n', encoding="utf-8")
    link = accounts_dir / "linked" / "home" / "config.toml"
    link.parent.mkdir(parents=True)
    link.symlink_to(dotfiles)
    env = {
        **os.environ,
        "HOME": str(tmp_path / "home"),
        "CODEX_HOME": str(tmp_path / "absent-codex-home"),
        "CODEX_ACCOUNTS_DIR": str(accounts_dir),
    }

    result = subprocess.run(
        [str(script_path("codex")), "/tmp/worktree"],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 0, result.stderr
    assert trust_level(dotfiles, "/tmp/worktree") == "trusted"


@pytest.mark.parametrize("name", ["claude", "codex", "cursor"])
def test_trailing_slash_is_trusted_without_the_slash(tmp_path: Path, name: str) -> None:
    worktree = tmp_path / "wt"
    worktree.mkdir()
    store = tmp_path / "store"
    seed_store(name, store)

    result = run_pretrust(name, f"{worktree}/", store)

    assert result.returncode == 0, result.stderr
    if name == "claude":
        assert list(json.loads(store.read_text(encoding="utf-8"))["projects"]) == [str(worktree)]
    elif name == "codex":
        projects = tomllib.loads(
            (store / "primary" / "home" / "config.toml").read_text(encoding="utf-8")
        )["projects"]
        assert list(projects) == [str(worktree)]
    else:
        key = str(worktree).removeprefix("/").replace("/", "-").replace(".", "")
        assert [path.name for path in store.iterdir()] == [key]


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_unset_home_still_refuses_the_passwd_home_directory(
    tmp_path: Path, name: str
) -> None:
    import pwd  # POSIX only; this module is skipped on Windows

    passwd_home = Path(pwd.getpwuid(os.getuid()).pw_dir)
    if not passwd_home.is_absolute() or passwd_home == Path("/"):
        pytest.skip("no usable passwd home directory")
    env = {key: value for key, value in os.environ.items() if key != "HOME"}
    env["CODEX_HOME"] = str(tmp_path / "ch")

    result = run_pretrust(name, str(passwd_home), tmp_path / "store", env=env)

    assert result.returncode == 2, result.stderr
    assert "home directory" in result.stderr
