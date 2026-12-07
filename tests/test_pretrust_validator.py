"""Every *-worker-pretrust script refuses the same unsafe worktree paths."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

import pytest

from pretrust_helpers import (
    SCRIPTS_DIR,
    STORE_SETTINGS,
    WORKTREE as WT,
    shared_worktree,  # noqa: F401  (autouse fixture)
    git_worktree,
    linked_worktree,
    run_pretrust,
    script_path,
)
from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface

# Variables that point a pretrust script at a trust store. A direct script call
# (one that does not go through run_pretrust) must not inherit them.
STORE_VARIABLES = (
    "CODEX_ACCOUNTS_DIR",
    "CLAUDE_CONFIG_PATH",
    "AGY_CONFIG_HOME",
    "AGY_SETTINGS_PATH",
    "CURSOR_PROJECTS_DIR",
)


def clean_environ() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if k not in STORE_VARIABLES}


def _plain_home(tmp: Path) -> Path:
    home = tmp / "plain-home"
    home.mkdir()
    return home


def _repo_target(name: str, rewrite=lambda repo, tmp: str(repo)):
    """A refusal target that IS a git work tree top level, so only its own rule stops it."""

    def build(tmp: Path) -> tuple[str, Path]:
        repo = Path(git_worktree(tmp / name))
        return rewrite(repo, tmp), _plain_home(tmp)

    return build


def _home_target(rewrite, home_is_link: bool = False):
    """HOME is a git work tree top level, so the home rule is the only guard."""

    def build(tmp: Path) -> tuple[str, Path]:
        repo = Path(git_worktree(tmp / "home-repo"))
        link = tmp / "home-link"
        link.symlink_to(repo)
        (tmp / "alias").symlink_to(repo)
        return rewrite(repo, link, tmp), (link if home_is_link else repo)

    return build


def _ancestor_target(top_is_tmp: bool, rewrite=lambda top: str(top)):
    """The target is a git top level that contains HOME."""

    def build(tmp: Path) -> tuple[str, Path]:
        top = Path(git_worktree(tmp if top_is_tmp else tmp / "base"))
        home = top / "sub" / "home"
        home.mkdir(parents=True)
        return rewrite(top), home

    return build


def _plain(arg: str):
    return lambda tmp: (arg, _plain_home(tmp))


def _root_link(tmp: Path) -> tuple[str, Path]:
    (tmp / "root-link").symlink_to("/")
    return str(tmp / "root-link"), _plain_home(tmp)



def _dot_dot(repo: Path, tmp: Path) -> str:
    (tmp / "sub").mkdir()
    return f"{tmp}/sub/../{repo.name}"


def _trailing_dot_dot(repo: Path, tmp: Path) -> str:
    (repo / "sub").mkdir()
    return f"{repo}/sub/.."


# case -> (builder(tmp) -> (path argument, HOME), the rule's own stderr text).
# A case whose rule could be masked by the git work tree check targets a real
# top level, so removing that one rule lets the path through and the row fails.
REFUSALS = {
    "empty": (_plain(""), "must not be empty"),
    "relative": (_plain("relative/worktree"), "must be absolute"),
    "relative-line-break": (_plain("rel\nx"), "line break"),
    "root": (_plain("/"), "filesystem root"),
    "double-slash-root": (_plain("//"), "filesystem root"),
    "symlink-to-root": (_root_link, "filesystem root"),
    "star": (_repo_target("wt*"), "glob characters"),
    "question-mark": (_repo_target("wt?"), "glob characters"),
    "bracket": (_repo_target("wt[1]"), "glob characters"),
    "line-break": (_repo_target("wor\nktree"), "line break"),
    "dot-segment": (_repo_target("repo", lambda r, t: f"{t}/./{r.name}"), ". or .. components"),
    "dot-dot-segment": (_repo_target("repo", _dot_dot), ". or .. components"),
    "trailing-dot": (_repo_target("repo", lambda r, t: f"{r}/."), ". or .. components"),
    "trailing-dot-dot": (_repo_target("repo", _trailing_dot_dot), ". or .. components"),
    "home": (_home_target(lambda r, link, t: str(r)), "home directory"),
    "home-trailing-slash": (_home_target(lambda r, link, t: f"{r}/"), "home directory"),
    "home-typed-link": (_home_target(lambda r, link, t: str(link), True), "home directory"),
    "home-real-path": (_home_target(lambda r, link, t: str(r), True), "home directory"),
    "symlink-to-home": (_home_target(lambda r, link, t: str(t / "alias")), "home directory"),
    "double-slash-home": (_home_target(lambda r, link, t: f"/{r}"), "home directory"),
    "double-slash-real-home": (_home_target(lambda r, link, t: f"/{r}", True), "home directory"),
    "ancestor-of-home": (_ancestor_target(False), "home directory"),
    "ancestor-of-home-slash": (_ancestor_target(False, lambda top: f"{top}/"), "home directory"),
    "parent-ancestor-of-home": (_ancestor_target(True), "home directory"),
    "top-level-ancestor": (
        lambda tmp: (f"/{tmp.parts[1]}", _plain_home(tmp)),
        "home directory",
    ),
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
    build, message = REFUSALS[case]
    worktree_arg, home = build(tmp_path)
    store = tmp_path / "store"
    seed_store(name, store)
    env = {
        **clean_environ(),
        "HOME": str(home),
        "CODEX_HOME": str(tmp_path / "codex-home"),
    }
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, worktree_arg, store, env=env)

    assert result.returncode == 2, result.stderr
    assert result.stderr.startswith("ERROR worktree path "), result.stderr
    assert message in result.stderr, result.stderr
    assert len(result.stderr.strip().splitlines()) == 1, result.stderr
    assert tree_snapshot(tmp_path) == before


def store_files(store: Path) -> dict[str, bytes | None]:
    # Cursor's marker carries a trustedAt timestamp; mask it so two runs compare.
    stamp = re.compile(rb'"trustedAt": "[^"]*"')
    if store.is_file():  # claude's store is one JSON file; os.walk would yield nothing
        return {"": stamp.sub(b'"trustedAt": "<time>"', store.read_bytes())}
    return {
        path[len(str(store)):]: None if data is None else stamp.sub(b'"trustedAt": "<time>"', data)
        for path, data in tree_snapshot(store)
    }


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_double_slash_prefix_is_stored_under_the_single_slash_key(
    tmp_path: Path, name: str
) -> None:
    repo = git_worktree(tmp_path / "repo")
    env = {**clean_environ(), "HOME": str(tmp_path / "home")}
    stores = {"single": (tmp_path / "single", repo), "double": (tmp_path / "double", f"/{repo}")}

    for store, worktree_arg in stores.values():
        seed_store(name, store)
        result = run_pretrust(name, worktree_arg, store, env=env)
        assert result.returncode == 0, result.stderr

    assert store_files(stores["double"][0]) == store_files(stores["single"][0])


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_missing_git_is_named_as_the_cause(tmp_path: Path, name: str) -> None:
    repo = git_worktree(tmp_path / "repo")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "bash").symlink_to(shutil.which("bash"))
    env = {**clean_environ(), "PATH": str(bin_dir), "HOME": str(tmp_path / "home")}
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, repo, store, env=env)

    assert result.returncode == 2, result.stderr
    assert "git was not found" in result.stderr, result.stderr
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
    env = {**clean_environ(), "HOME": str(tmp_path / "home"), "CODEX_HOME": str(codex_home)}
    before = tree_snapshot(tmp_path)
    host_bytes = host_config.read_bytes()

    result = run_pretrust("codex", WT, accounts_dir, env=env)

    assert result.returncode == 0, result.stderr
    assert trust_level(account_config, WT) == "trusted"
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
    env = {**clean_environ(), "HOME": str(tmp_path / "home"), "CODEX_HOME": str(codex_home)}

    result = run_pretrust(
        "codex",
        WT,
        accounts_dir,
        env=env,
        extra_args=("--include-host-config",),
    )

    assert result.returncode == 0, result.stderr
    assert trust_level(account_config, WT) == "trusted"
    assert trust_level(host_config, WT) == "trusted"


def test_include_host_config_without_accounts_dir_is_refused(tmp_path: Path) -> None:
    env = {**clean_environ(), "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        [str(script_path("codex")), WT, "--include-host-config"],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stdout == ""


def test_repeated_accounts_dir_is_refused(tmp_path: Path) -> None:
    accounts = str(tmp_path / "accounts")
    env = {**clean_environ(), "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        [str(script_path("codex")), WT, "--accounts-dir", accounts, "--accounts-dir", accounts],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stdout == ""


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_script_run_by_bare_name_finds_its_helper(tmp_path: Path, name: str) -> None:
    env = {**clean_environ(), "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        ["bash", f"{name}-worker-pretrust", "/"],
        cwd=SCRIPTS_DIR, capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 2
    assert result.stderr.startswith("ERROR worktree path "), result.stderr


def test_codex_refuses_an_option_as_the_accounts_dir_value(tmp_path: Path) -> None:
    env = {**clean_environ(), "HOME": str(tmp_path / "home"), "CODEX_HOME": str(tmp_path / "ch")}
    result = subprocess.run(
        [str(script_path("codex")), WT, "--accounts-dir", "--include-host-config"],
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

    result = run_pretrust("codex", WT, accounts_dir)

    assert result.returncode == 0, result.stderr
    assert "resolves outside the accounts directory" in result.stderr
    assert outside.read_bytes() == outside_bytes
    assert trust_level(inside, WT) == "trusted"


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

    result = run_pretrust("codex", WT, accounts_dir)

    assert result.returncode == 0, result.stderr
    assert outside.read_bytes() == outside_bytes
    assert trust_level(inside, WT) == "trusted"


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

    result = run_pretrust("codex", WT, accounts_dir)

    assert result.returncode == 0, result.stderr
    assert "SKIP" not in result.stderr
    assert link.is_symlink()
    assert trust_level(shared, WT) == "trusted"


def test_unscoped_codex_run_follows_a_symlinked_account_config(tmp_path: Path) -> None:
    accounts_dir = tmp_path / "accounts"
    dotfiles = tmp_path / "dotfiles.toml"
    dotfiles.write_text('model = "dotfiles"\n', encoding="utf-8")
    link = accounts_dir / "linked" / "home" / "config.toml"
    link.parent.mkdir(parents=True)
    link.symlink_to(dotfiles)
    env = {
        **clean_environ(),
        "HOME": str(tmp_path / "home"),
        "CODEX_HOME": str(tmp_path / "absent-codex-home"),
        "CODEX_ACCOUNTS_DIR": str(accounts_dir),
    }

    result = subprocess.run(
        [str(script_path("codex")), WT],
        capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 0, result.stderr
    assert trust_level(dotfiles, WT) == "trusted"


@pytest.mark.parametrize("name", ["claude", "codex", "cursor"])
def test_trailing_slash_is_trusted_without_the_slash(tmp_path: Path, name: str) -> None:
    worktree = tmp_path / "wt"
    git_worktree(worktree)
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
    env = {key: value for key, value in clean_environ().items() if key != "HOME"}
    env["CODEX_HOME"] = str(tmp_path / "ch")

    result = run_pretrust(name, str(passwd_home), tmp_path / "store", env=env)

    assert result.returncode == 2, result.stderr
    assert "home directory" in result.stderr


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_plain_directory_is_refused_as_not_a_git_work_tree(
    tmp_path: Path, name: str
) -> None:
    plain = tmp_path / "plain"
    plain.mkdir()
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, str(plain), store)

    assert result.returncode == 2, result.stderr
    assert "top level of a git work tree" in result.stderr
    assert len(result.stderr.strip().splitlines()) == 1, result.stderr
    assert tree_snapshot(tmp_path) == before


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_subdirectory_of_a_repository_is_refused(tmp_path: Path, name: str) -> None:
    repo = Path(git_worktree(tmp_path / "repo"))
    subdirectory = repo / "src" / "pkg"
    subdirectory.mkdir(parents=True)
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, str(subdirectory), store)

    assert result.returncode == 2, result.stderr
    assert "top level of a git work tree" in result.stderr
    assert len(result.stderr.strip().splitlines()) == 1, result.stderr
    assert tree_snapshot(tmp_path) == before


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_repository_top_level_is_trusted(tmp_path: Path, name: str) -> None:
    repo = git_worktree(tmp_path / "repo")
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, repo, store)

    assert result.returncode == 0, result.stderr
    assert tree_snapshot(tmp_path) != before


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_linked_worktree_is_trusted(tmp_path: Path, name: str) -> None:
    repo = Path(git_worktree(tmp_path / "repo"))
    linked = linked_worktree(repo, "linked")
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, linked, store)

    assert result.returncode == 0, result.stderr
    assert tree_snapshot(tmp_path) != before


def test_scoped_codex_run_resolves_a_symlink_target_ending_in_a_newline(
    tmp_path: Path,
) -> None:
    accounts_dir = tmp_path / "accounts"
    outside = tmp_path / "outside.toml"
    outside.write_text('model = "outside"\n', encoding="utf-8")
    accounts_dir.mkdir()
    # accounts/shared.toml is a regular file, but the link below points at the
    # name "shared.toml\n", which is a symlink to a file outside accounts/.
    (accounts_dir / "shared.toml").write_text('model = "shared"\n', encoding="utf-8")
    (accounts_dir / "shared.toml\n").symlink_to(outside)
    link = accounts_dir / "linked" / "home" / "config.toml"
    link.parent.mkdir(parents=True)
    link.symlink_to("../../shared.toml\n")
    outside_bytes = outside.read_bytes()

    result = run_pretrust("codex", WT, accounts_dir)

    assert result.returncode == 0, result.stderr
    assert "resolves outside the accounts directory" in result.stderr
    assert outside.read_bytes() == outside_bytes


def test_scoped_codex_run_ignores_cdpath_for_a_relative_accounts_dir(
    tmp_path: Path,
) -> None:
    config = make_codex_config(tmp_path / "accounts", "primary")
    env = {
        **clean_environ(),
        "HOME": str(tmp_path / "home"),
        "CODEX_HOME": str(tmp_path / "absent-codex-home"),
        "CDPATH": ".",
    }

    result = subprocess.run(
        [str(script_path("codex")), WT, "--accounts-dir", "accounts"],
        cwd=tmp_path, capture_output=True, text=True, check=False, env=env,
    )

    assert result.returncode == 0, result.stderr
    assert "SKIP" not in result.stderr
    assert trust_level(config, WT) == "trusted"


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
@pytest.mark.parametrize("kind", ["missing", "other_repository"])
def test_inherited_git_common_dir_does_not_change_the_verdict(
    tmp_path: Path, name: str, kind: str
) -> None:
    repo = Path(git_worktree(tmp_path / "repo"))
    linked = linked_worktree(repo, "linked")
    other = Path(git_worktree(tmp_path / "other"))
    common = tmp_path / "no-such-dir" if kind == "missing" else other / ".git"
    env = {**clean_environ(), "GIT_COMMON_DIR": str(common)}

    for worktree in (str(repo), linked):
        store = tmp_path / f"store-{Path(worktree).name}"
        result = run_pretrust(name, worktree, store, env=env)

        assert result.returncode == 0, result.stderr


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
@pytest.mark.parametrize("variable", ["GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES"])
def test_inherited_git_object_directory_does_not_change_the_verdict(
    tmp_path: Path, name: str, variable: str
) -> None:
    repo = Path(git_worktree(tmp_path / "repo"))
    linked = linked_worktree(repo, "linked")
    env = {**clean_environ(), variable: str(tmp_path / "no-such-dir")}

    for worktree in (str(repo), linked):
        store = tmp_path / f"store-{Path(worktree).name}"
        result = run_pretrust(name, worktree, store, env=env)

        assert result.returncode == 0, result.stderr


def test_importing_the_helpers_creates_no_repository_or_temp_directory(
    tmp_path: Path,
) -> None:
    scratch = tmp_path / "tmp"
    scratch.mkdir()

    result = subprocess.run(
        [sys.executable, "-c", "import pretrust_helpers"],
        cwd=Path(__file__).parent,
        capture_output=True,
        text=True,
        check=False,
        env={**clean_environ(), "TMPDIR": str(scratch), "TEMP": str(scratch), "TMP": str(scratch)},
    )

    assert result.returncode == 0, result.stderr
    assert list(scratch.iterdir()) == []


def _case_insensitive(tmp: Path) -> bool:
    probe = tmp / "CaseProbe"
    probe.mkdir()
    return (tmp / "caseprobe").exists()


def _case_swapped_repos(tmp_path: Path) -> tuple[Path, Path]:
    if not _case_insensitive(tmp_path):
        pytest.skip("the temp volume is case-sensitive, so a case-swapped path names another directory")
    repo = Path(git_worktree(tmp_path / "HomeRepo"))
    return repo, repo.parent / "homerepo"


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
@pytest.mark.parametrize("home_below", [False, True])
def test_home_in_another_case_is_still_refused(
    tmp_path: Path, name: str, home_below: bool
) -> None:
    repo, lower = _case_swapped_repos(tmp_path)
    home = lower / "sub" if home_below else lower
    home.mkdir(exist_ok=True)
    env = {**clean_environ(), "HOME": str(home)}
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, str(repo), store, env=env)

    assert result.returncode == 2, result.stderr
    assert "home directory" in result.stderr, result.stderr
    assert tree_snapshot(tmp_path) == before


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
@pytest.mark.parametrize("kind", ["other-case", "through-link"])
@pytest.mark.parametrize("missing", ["nonexist", "a/b"])
def test_home_that_does_not_exist_is_resolved_through_its_existing_parent(
    tmp_path: Path, name: str, kind: str, missing: str
) -> None:
    if kind == "other-case":
        repo, parent = _case_swapped_repos(tmp_path)
    else:
        repo = Path(git_worktree(tmp_path / "HomeRepo"))
        parent = tmp_path / "home-link"
        parent.symlink_to(repo)
    home = parent / missing
    assert not home.exists()
    env = {**clean_environ(), "HOME": str(home)}
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, str(repo), store, env=env)

    assert result.returncode == 2, result.stderr
    assert "home directory" in result.stderr, result.stderr
    assert tree_snapshot(tmp_path) == before


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_valid_repository_typed_in_another_case_is_trusted(tmp_path: Path, name: str) -> None:
    repo, lower = _case_swapped_repos(tmp_path)
    plain_home = tmp_path / "plain-home"
    plain_home.mkdir()
    env = {**clean_environ(), "HOME": str(plain_home)}
    store = tmp_path / "store"
    seed_store(name, store)

    result = run_pretrust(name, str(lower), store, env=env)

    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_link_to_a_double_slash_repository_is_trusted_without_an_external_pwd(
    tmp_path: Path, name: str
) -> None:
    # With only bash and git on PATH the resolver falls back to the builtin pwd,
    # which keeps a leading "//" that the resolver's own collapse must remove.
    repo = git_worktree(tmp_path / "repo")
    link = tmp_path / "link"
    link.symlink_to(f"/{repo}")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "bash").symlink_to(shutil.which("bash"))
    (bin_dir / "git").symlink_to(shutil.which("git"))
    env = {**clean_environ(), "PATH": str(bin_dir), "HOME": str(tmp_path / "home")}
    store = tmp_path / "store"
    seed_store(name, store)

    result = run_pretrust(name, str(link), store, env=env)

    # Past the validator some scripts need python3, which this PATH lacks, so
    # only the validator's own verdict is checked here.
    assert "ERROR worktree path" not in result.stderr, result.stderr


@pytest.mark.parametrize("name", sorted(STORE_SETTINGS))
def test_a_git_refusal_that_is_not_about_the_path_carries_gits_first_line(
    tmp_path: Path, name: str
) -> None:
    repo = git_worktree(tmp_path / "repo")
    env = {
        **clean_environ(),
        "HOME": str(tmp_path / "home"),
        "GIT_TEST_ASSUME_DIFFERENT_OWNER": "1",  # git's switch to simulate another owner
    }
    probe = subprocess.run(
        ["git", "-C", repo, "rev-parse", "--show-toplevel"],
        capture_output=True, text=True, check=False, env=env,
    )
    if "dubious ownership" not in probe.stderr:
        pytest.skip("this git does not simulate another owner")
    store = tmp_path / "store"
    seed_store(name, store)
    before = tree_snapshot(tmp_path)

    result = run_pretrust(name, repo, store, env=env)

    assert result.returncode == 2, result.stderr
    assert "dubious ownership" in result.stderr, result.stderr
    assert len(result.stderr.strip().splitlines()) == 1, result.stderr
    assert tree_snapshot(tmp_path) == before
