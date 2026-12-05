"""template-check and template-apply: report sets, refusals, clean apply."""

from __future__ import annotations

import json
import importlib.util
import importlib.machinery
import os
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
SKELETON = REPO_ROOT / "master-ops"
TEMPLATE_CHECK = SKELETON / "scripts" / "template-check"
TEMPLATE_APPLY = SKELETON / "scripts" / "template-apply"
MANIFEST = SKELETON / "MANIFEST.json"
LIVING_RECORDS = (
    "AGENTS.md",
    "CLAUDE.md",
    "docs/MASTER-OPERATIONS.md",
    "docs/decisions/closed-decisions-and-facts.md",
    "docs/runbooks/boot-comparison-set.md",
    "docs/runbooks/role-state.md",
    "docs/runbooks/succession-boot-card.md",
    "scripts/compaction-probe.sh",
    "scripts/harness-selfcheck.sh",
)


def _seed_living_records(ops: Path, marker: str = "keep") -> None:
    for rel in LIVING_RECORDS:
        dest = ops / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(f"{marker}:{rel}\n", encoding="utf-8")


def _run(cmd: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, **kwargs)


_TEMPLATE_COMMON_TEST_MODULE = None


def _template_common_for_tests():
    global _TEMPLATE_COMMON_TEST_MODULE
    if _TEMPLATE_COMMON_TEST_MODULE is None:
        loader = importlib.machinery.SourceFileLoader(
            "template_common_for_tests", str(SKELETON / "scripts" / "template_common.py")
        )
        spec = importlib.util.spec_from_loader(loader.name, loader)
        assert spec and spec.loader
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _TEMPLATE_COMMON_TEST_MODULE = module
    return _TEMPLATE_COMMON_TEST_MODULE


def _git_env() -> dict[str, str]:
    env = os.environ.copy()
    for name in _template_common_for_tests().GIT_REPOSITORY_ENV_VARS:
        env.pop(name, None)
    return env


def _git(cwd: Path, *args: str) -> str:
    result = subprocess.run(
        [
            "git",
            "-c",
            "commit.gpgsign=false",
            "-c",
            "tag.gpgSign=false",
            "-C",
            str(cwd),
            *args,
        ],
        capture_output=True,
        text=True,
        check=True,
        env=_git_env(),
    )
    return result.stdout.strip()


def _seed_version_template(root: Path, version: str = "v1.2.3") -> Path:
    template = root / "template"
    template.mkdir(parents=True)
    (template / "TEMPLATE-VERSION").write_text(version + "\n", encoding="utf-8")
    (template / "stamp.txt").write_text("stamp={{TEMPLATE_VERSION}}\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps(
            {
                "template_version": version,
                "files": ["MANIFEST.json", "stamp.txt"],
            }
        )
        + "\n",
        encoding="utf-8",
    )
    _git(template, "init", "--quiet")
    _git(template, "config", "user.email", "test@example.invalid")
    _git(template, "config", "user.name", "Template Test")
    _git(template, "add", "TEMPLATE-VERSION", "MANIFEST.json", "stamp.txt")
    _git(template, "commit", "--quiet", "-m", "release")
    _git(template, "tag", version)
    (template / "stamp.txt").write_text(
        "stamp={{TEMPLATE_VERSION}}\npost-release\n", encoding="utf-8"
    )
    _git(template, "add", "stamp.txt")
    _git(template, "commit", "--quiet", "-m", "post-release")
    return template


def _copy_skeleton_without_git(root: Path) -> Path:
    template = root / "template"
    shutil.copytree(SKELETON, template)
    return template


def _apply_version_template(
    template: Path, ops: Path, *, env: dict[str, str] | None = None
) -> subprocess.CompletedProcess:
    ops.mkdir()
    return _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--write",
            "--confirm-input",
            "apply",
            "--json",
        ],
        env=env,
    )


def _seed_ops_from_manifest(ops: Path, *, drop: list[str] | None = None) -> None:
    """Copy a minimal install from the real skeleton using the committed manifest."""
    data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    drop_set = set(drop or [])
    for rel in data["files"]:
        if rel in drop_set:
            continue
        src = SKELETON / rel
        if not src.is_file():
            continue
        dest = ops / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dest)
    # Always install the manifest itself with the listed version.
    if "MANIFEST.json" not in drop_set:
        shutil.copy2(MANIFEST, ops / "MANIFEST.json")


def _full_placeholders(ops: Path) -> list[str]:
    """--placeholder args for every documented key except TEMPLATE_VERSION,
    which template-apply defaults from the template's own TEMPLATE-VERSION."""
    pairs = {
        "WORKSPACE_NAME": "fixture",
        "WORKSPACE_ROOT": "/tmp/ws",
        "OPS_REPO": str(ops),
        "MONITOR_NS": "fixture",
        "MODEL_ID": "test-model",
        "REPO_LIST": "none",
        "RUNTIME_ROOT": str(REPO_ROOT),
    }
    args: list[str] = []
    for key, value in pairs.items():
        args.extend(["--placeholder", f"{key}={value}"])
    return args


def test_template_check_install_manifest_set_on_current_shape(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    result = _run(
        [sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"],
    )
    assert result.returncode == 0, result.stderr + result.stdout
    report = json.loads(result.stdout)
    assert report["report_set"] == "install-manifest"
    assert report["manifest_status"] == "ok"
    assert report["absent_required"] == []
    assert report["installed_version"] == json.loads(MANIFEST.read_text())["template_version"]


def test_template_check_template_compare_states_report_set(tmp_path: Path):
    template = _copy_skeleton_without_git(tmp_path)
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops, drop=["workspace-card/CLAUDE.md"])
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ],
    )
    assert result.returncode == 1, result.stdout
    report = json.loads(result.stdout)
    assert report["report_set"] == "template-compare"
    assert "workspace-card/CLAUDE.md" in report["absent_required"]
    assert report["template_version"] == (
        (SKELETON / "TEMPLATE-VERSION").read_text(encoding="utf-8").strip()
    )


def test_template_apply_stamps_git_distance_and_plain_tarball_versions(tmp_path: Path):
    template = _seed_version_template(tmp_path / "after")
    expected_distance = _git(template, "describe", "--tags", "--match", "v1.2.3")
    assert expected_distance.startswith("v1.2.3-1-g")

    after_ops = tmp_path / "after-ops"
    after = _apply_version_template(template, after_ops)
    assert after.returncode == 0, after.stderr + after.stdout
    assert json.loads((after_ops / "MANIFEST.json").read_text())["template_version"] == expected_distance
    assert (after_ops / "stamp.txt").read_text(encoding="utf-8") == (
        f"stamp={expected_distance}\npost-release\n"
    )

    tag_template = tmp_path / "at-tag"
    tag_template.mkdir()
    tag_source = _seed_version_template(tag_template)
    _git(tag_source, "checkout", "--quiet", "--detach", "v1.2.3")
    tag_ops = tmp_path / "tag-ops"
    tag = _apply_version_template(tag_source, tag_ops)
    assert tag.returncode == 0, tag.stderr + tag.stdout
    assert json.loads((tag_ops / "MANIFEST.json").read_text())["template_version"] == "v1.2.3"
    assert (tag_ops / "stamp.txt").read_text(encoding="utf-8") == "stamp=v1.2.3\n"

    tarball = tmp_path / "tarball"
    shutil.copytree(template, tarball, ignore=shutil.ignore_patterns(".git"))
    tarball_ops = tmp_path / "tarball-ops"
    tar = _apply_version_template(tarball, tarball_ops)
    assert tar.returncode == 0, tar.stderr + tar.stdout
    assert "warning:" not in tar.stderr
    assert json.loads((tarball_ops / "MANIFEST.json").read_text())["template_version"] == "v1.2.3"
    assert (tarball_ops / "stamp.txt").read_text(encoding="utf-8") == (
        "stamp=v1.2.3\npost-release\n"
    )


def test_template_apply_ignores_nearer_non_release_tag(tmp_path: Path):
    template = _seed_version_template(tmp_path / "source")
    _git(template, "tag", "v9.9.9")
    ops = tmp_path / "ops"
    result = _apply_version_template(template, ops)
    assert result.returncode == 0, result.stderr + result.stdout
    expected = _git(template, "describe", "--tags", "--match", "v1.2.3")
    assert expected.startswith("v1.2.3-1-g")
    assert json.loads((ops / "MANIFEST.json").read_text())["template_version"] == expected


def test_template_apply_accepts_leading_zero_release_tag(tmp_path: Path):
    version = "v01.002.003"
    template = _seed_version_template(tmp_path / "source", version)
    ops = tmp_path / "ops"
    result = _apply_version_template(template, ops)
    assert result.returncode == 0, result.stderr + result.stdout
    expected = _git(template, "describe", "--tags", "--match", version)
    assert expected.startswith(version + "-1-g")
    assert json.loads((ops / "MANIFEST.json").read_text())["template_version"] == expected


def test_template_apply_git_measurement_isolated_from_global_signing_and_env(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    global_config = tmp_path / "gitconfig"
    global_config.write_text(
        "[commit]\n\tgpgsign = true\n[tag]\n\tgpgSign = true\n",
        encoding="utf-8",
    )
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(global_config))
    monkeypatch.setenv("GIT_DIR", str(tmp_path / "inherited-git-dir"))
    monkeypatch.setenv("GIT_INDEX_FILE", str(tmp_path / "inherited-index"))
    template = _seed_version_template(tmp_path / "source")
    ops = tmp_path / "ops"
    result = _apply_version_template(template, ops)
    assert result.returncode == 0, result.stderr + result.stdout
    expected = _git(template, "describe", "--tags", "--match", "v1.2.3")
    assert json.loads((ops / "MANIFEST.json").read_text())["template_version"] == expected


@pytest.mark.parametrize(
    "variable",
    [
        "GIT_WORK_TREE",
        "GIT_COMMON_DIR",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    ],
)
def test_template_apply_git_measurement_ignores_inherited_repository_location(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, variable: str
):
    global_config = tmp_path / "gitconfig"
    global_config.write_text(
        "[commit]\n\tgpgsign = true\n[tag]\n\tgpgSign = true\n",
        encoding="utf-8",
    )
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(global_config))
    monkeypatch.setenv(variable, str(tmp_path / "redirected-repository"))
    template = _seed_version_template(tmp_path / "source")
    expected = _git(template, "describe", "--tags", "--match", "v1.2.3")
    ops = tmp_path / "ops"
    result = _apply_version_template(template, ops)
    assert result.returncode == 0, result.stderr + result.stdout
    assert json.loads((ops / "MANIFEST.json").read_text())["template_version"] == expected


def test_template_apply_uses_plain_version_for_archive_inside_other_checkout(
    tmp_path: Path,
):
    source = _seed_version_template(tmp_path / "source")
    outer = tmp_path / "outer"
    outer.mkdir()
    _git(outer, "init", "--quiet")
    archive = outer / "archive"
    shutil.copytree(source, archive, ignore=shutil.ignore_patterns(".git"))
    ops = tmp_path / "ops"
    result = _apply_version_template(archive, ops)
    assert result.returncode == 0, result.stderr + result.stdout
    assert "warning:" not in result.stderr
    assert json.loads((ops / "MANIFEST.json").read_text())["template_version"] == "v1.2.3"


def test_template_check_same_tag_distance_different_sha_is_unmeasurable(
    tmp_path: Path,
):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    stamp = "v1.2.3-1-gdeadbeef"
    (template / "TEMPLATE-VERSION").write_text(stamp + "\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": stamp, "files": []}) + "\n",
        encoding="utf-8",
    )
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.3-1-gcafebabe", "files": []}) + "\n",
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert result.returncode == 2, result.stdout + result.stderr
    assert "not measurable" in json.loads(result.stdout)["questions_unanswered"][-1]


def test_template_check_shallow_clone_without_release_tag_warns_but_keeps_exit_zero(
    tmp_path: Path,
):
    source = _seed_version_template(tmp_path / "source")
    shallow = tmp_path / "shallow"
    subprocess.run(
        ["git", "clone", "--quiet", "--depth", "1", source.as_uri(), str(shallow)],
        check=True,
        capture_output=True,
        text=True,
        env=_git_env(),
    )
    (shallow / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.3", "files": []}) + "\n",
        encoding="utf-8",
    )
    ops = tmp_path / "ops"
    ops.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.3", "files": []}) + "\n",
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(shallow),
            "--json",
        ]
    )
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["template_version"] == "v1.2.3"
    assert any("warning" in question for question in report["questions_unanswered"])


def test_template_apply_warns_and_falls_back_when_git_is_unavailable(tmp_path: Path):
    template = _seed_version_template(tmp_path / "source")
    empty_bin = tmp_path / "empty-bin"
    empty_bin.mkdir()
    env = os.environ.copy()
    env["PATH"] = str(empty_bin)
    ops = tmp_path / "ops"
    result = _apply_version_template(template, ops, env=env)
    assert result.returncode == 0, result.stderr + result.stdout
    assert "warning: git is unavailable" in result.stderr
    assert json.loads((ops / "MANIFEST.json").read_text())["template_version"] == "v1.2.3"


def test_template_check_treats_described_stamp_as_newer_than_release_tag(tmp_path: Path):
    ops = tmp_path / "ops"
    template = tmp_path / "template"
    ops.mkdir()
    template.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.3-1-gdeadbeef", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "TEMPLATE-VERSION").write_text("v1.2.3\n", encoding="utf-8")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["template_version"] == "v1.2.3"
    assert "installed is newer than the template source" in report["questions_unanswered"]


def test_template_check_manifest_absent(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    (ops / "AGENTS.md").write_text("x\n", encoding="utf-8")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--json",
        ],
    )
    assert result.returncode == 1
    report = json.loads(result.stdout)
    assert report["manifest_status"] == "absent"
    assert report["installed_version"] is None
    assert report["report_set"] == "template-compare"
    assert any("undeterminable" in q for q in report["questions_unanswered"])


def test_template_check_malformed_manifest_exit_2(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    (ops / "MANIFEST.json").write_text("{not-json", encoding="utf-8")
    result = _run(
        [sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"],
    )
    assert result.returncode == 2
    report = json.loads(result.stdout)
    assert report["manifest_status"] == "malformed"


def _write_retirements(ops: Path, entries: list[dict]) -> None:
    retirements = ops / "config" / "template-retirements.json"
    retirements.parent.mkdir(parents=True, exist_ok=True)
    retirements.write_text(json.dumps(entries), encoding="utf-8")


def test_template_check_retired_path_is_not_reported_absent(tmp_path: Path):
    # Failability mutant 1: a retired path is not absent.
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops, drop=["workspace-card/CLAUDE.md"])
    _write_retirements(
        ops,
        [{"path": "./workspace-card/CLAUDE.md", "since": "2026-08-05", "why": "retired by owner"}],
    )
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["absent_required"] == []
    assert report["retired"] == ["workspace-card/CLAUDE.md"]
    assert report["retirements_status"] == "ok"


def test_template_apply_skips_retired_path_in_dry_run_and_write_pass(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "removed.md").write_text("template\n", encoding="utf-8")
    manifest = {"template_version": "v0.0.0", "files": ["MANIFEST.json", "removed.md"]}
    (template / "MANIFEST.json").write_text(json.dumps(manifest) + "\n", encoding="utf-8")
    (ops / "MANIFEST.json").write_text(json.dumps(manifest) + "\n", encoding="utf-8")
    _write_retirements(
        ops,
        [{"path": "./removed.md", "since": "2026-11-20", "why": "removed on purpose"}],
    )

    dry = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert dry.returncode == 0, dry.stderr + dry.stdout
    dry_actions = {item["path"]: item for item in json.loads(dry.stdout)["actions"]}
    assert dry_actions["removed.md"]["action"] == "skipped-as-retired"
    assert "template-retirements.json" in dry_actions["removed.md"]["reason"]

    write = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--write",
            "--confirm-input",
            "apply",
            "--json",
        ]
    )
    assert write.returncode == 0, write.stderr + write.stdout
    write_actions = {item["path"]: item for item in json.loads(write.stdout)["actions"]}
    assert write_actions["removed.md"]["action"] == "skipped-as-retired"
    assert not (ops / "removed.md").exists()


def test_template_apply_refuses_write_for_malformed_retirements_file(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "card.md").write_text("template\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["card.md"]}) + "\n",
        encoding="utf-8",
    )
    retirements = ops / "config" / "template-retirements.json"
    retirements.parent.mkdir()
    retirements.write_text("{not-a-list", encoding="utf-8")
    dry = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert dry.returncode == 2, dry.stdout + dry.stderr
    assert str(retirements) in dry.stderr
    assert dry.stdout == ""
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--write",
            "--confirm-input",
            "apply",
        ]
    )
    assert result.returncode == 2, result.stdout + result.stderr
    assert str(retirements) in result.stderr
    assert not (ops / "card.md").exists()


def test_template_check_retirement_not_in_manifest_reported_not_failing(tmp_path: Path):
    # Failability mutant 2: a retirement not in the manifest is reported and
    # does not fail.
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    _write_retirements(
        ops,
        [{"path": "scripts/retired-tool.sh", "since": "2026-08-05", "why": "removed on purpose"}],
    )
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["retirements_unknown"] == ["scripts/retired-tool.sh"]
    assert report["retired"] == []


def test_template_check_genuinely_absent_path_still_fails(tmp_path: Path):
    # Failability mutant 4: a genuinely absent path (no retirement declared)
    # still gives exit 1.
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops, drop=["workspace-card/CLAUDE.md"])
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 1, result.stdout
    report = json.loads(result.stdout)
    assert report["absent_required"] == ["workspace-card/CLAUDE.md"]
    assert report["retired"] == []


def test_template_check_malformed_retirements_file(tmp_path: Path):
    # Failability mutant 5: a malformed retirements file gives manifest=ok
    # plus a retirements=malformed marker and exit 1.
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    retirements = ops / "config" / "template-retirements.json"
    retirements.parent.mkdir(parents=True, exist_ok=True)
    retirements.write_text("{not-a-list", encoding="utf-8")
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 1, result.stdout
    report = json.loads(result.stdout)
    assert report["manifest_status"] == "ok"
    assert report["retirements_status"] == "malformed"


def test_template_check_retired_path_passes_in_template_compare_mode(tmp_path: Path):
    # cubic finding on this contract's own PR: the install-manifest-mode
    # retirement tests above do not exercise build_report's template-compare
    # recompute (absent_required/retired/retirements_unknown against
    # t_required_set), which is a separate code path from the install-only one.
    template = _copy_skeleton_without_git(tmp_path)
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops, drop=["workspace-card/CLAUDE.md"])
    _write_retirements(
        ops,
        [{"path": "workspace-card/CLAUDE.md", "since": "2026-08-05", "why": "retired by owner"}],
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ],
    )
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["report_set"] == "template-compare"
    assert report["absent_required"] == []
    assert report["retired"] == ["workspace-card/CLAUDE.md"]


def test_template_check_malformed_retirements_fails_in_template_compare_mode(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    retirements = ops / "config" / "template-retirements.json"
    retirements.parent.mkdir(parents=True, exist_ok=True)
    retirements.write_text("{not-a-list", encoding="utf-8")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--json",
        ],
    )
    assert result.returncode == 1, result.stdout
    report = json.loads(result.stdout)
    assert report["report_set"] == "template-compare"
    assert report["manifest_status"] == "ok"
    assert report["retirements_status"] == "malformed"


def test_template_check_retirements_path_is_directory_is_malformed(tmp_path: Path):
    # CodeRabbit finding on this contract's own PR: a present non-file
    # retirements path (e.g. a directory) used to be treated the same as an
    # absent one. It must report malformed and fail instead.
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    (ops / "config" / "template-retirements.json").mkdir(parents=True)
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 1, result.stdout
    report = json.loads(result.stdout)
    assert report["manifest_status"] == "ok"
    assert report["retirements_status"] == "malformed"


def test_template_check_dangling_retirements_symlink_is_malformed(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    retirements = ops / "config" / "template-retirements.json"
    retirements.parent.mkdir(parents=True, exist_ok=True)
    try:
        retirements.symlink_to(ops / "missing-retirements.json")
    except OSError:
        pytest.skip("symlink creation is unavailable on this platform")
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 1, result.stdout
    report = json.loads(result.stdout)
    assert report["retirements_status"] == "malformed"


def test_template_check_retirements_file_itself_is_not_unknown(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    _write_retirements(ops, [])
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert "config/template-retirements.json" not in report["unknown_present"]
    assert report["retirements_status"] == "ok"


def test_template_check_retirements_path_overridable(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops, drop=["workspace-card/CLAUDE.md"])
    custom = tmp_path / "custom-retirements.json"
    custom.write_text(
        json.dumps(
            [{"path": "workspace-card/CLAUDE.md", "since": "2026-08-05", "why": "retired"}]
        ),
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--retirements",
            str(custom),
            "--json",
        ],
    )
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["retired"] == ["workspace-card/CLAUDE.md"]


def test_template_apply_refuses_instance_owned_and_unknown(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    # Pre-create instance-owned paths that must never be written.
    (ops / "docs" / "lineage").mkdir(parents=True)
    (ops / "docs" / "lineage" / "MASTER-LINEAGE.md").write_text("mine\n", encoding="utf-8")
    (ops / "docs" / "runbooks").mkdir(parents=True)
    (ops / "docs" / "runbooks" / "role-state.md").write_text("mine\n", encoding="utf-8")
    (ops / "config").mkdir()
    (ops / "config" / "local.json").write_text("{}\n", encoding="utf-8")
    (ops / "contracts").mkdir()
    (ops / "contracts" / "note.md").write_text("mine\n", encoding="utf-8")
    beads = ops / ".beads"
    beads.mkdir()
    (beads / "issues.jsonl").write_text("", encoding="utf-8")

    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--attempt",
            "docs/lineage/MASTER-LINEAGE.md",
            "--attempt",
            "docs/runbooks/role-state.md",
            "--attempt",
            "config/local.json",
            "--attempt",
            "contracts/note.md",
            "--attempt",
            ".beads/issues.jsonl",
            "--attempt",
            "not-in-manifest-ever.txt",
            "--json",
        ],
    )
    # Refusal on attempted instance-owned / unknown paths → exit 1
    assert result.returncode == 1, result.stdout + result.stderr
    payload = json.loads(result.stdout)
    actions = {a["path"]: a["action"] for a in payload["actions"]}
    assert actions["docs/lineage/MASTER-LINEAGE.md"] == "skipped-as-instance-owned"
    assert actions["docs/runbooks/role-state.md"] == "skipped-as-instance-owned"
    assert actions["config/local.json"] == "skipped-as-instance-owned"
    assert actions["contracts/note.md"] == "skipped-as-instance-owned"
    assert actions[".beads/issues.jsonl"] == "skipped-as-instance-owned"
    assert actions["not-in-manifest-ever.txt"] == "refused-not-in-manifest"
    # Instance-owned content unchanged.
    assert (ops / "docs" / "lineage" / "MASTER-LINEAGE.md").read_text() == "mine\n"
    assert (ops / "docs" / "runbooks" / "role-state.md").read_text() == "mine\n"


def test_template_apply_skips_living_records_even_when_claimed(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_living_records(ops, marker="mine")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--json",
            *_full_placeholders(ops),
        ],
    )
    assert result.returncode == 0, result.stderr + result.stdout
    payload = json.loads(result.stdout)
    actions = {a["path"]: a["action"] for a in payload["actions"]}
    for rel in LIVING_RECORDS:
        assert actions[rel] == "skipped-as-instance-owned", rel
        assert (ops / rel).read_text(encoding="utf-8") == f"mine:{rel}\n"

    write = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--write",
            "--confirm-input",
            "apply",
            "--json",
            *_full_placeholders(ops),
        ],
    )
    assert write.returncode == 0, write.stderr + write.stdout
    for rel in LIVING_RECORDS:
        assert (ops / rel).read_text(encoding="utf-8") == f"mine:{rel}\n"


def test_template_apply_seed_retirement_matches_dry_run_and_write(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    retired = "config/merge-ready-bots.txt"
    _write_retirements(
        ops,
        [{"path": "./" + retired, "since": "2026-11-21", "why": "removed on purpose"}],
    )
    command = [
        sys.executable,
        str(TEMPLATE_APPLY),
        "--ops",
        str(ops),
        "--template",
        str(SKELETON),
        "--json",
        *_full_placeholders(ops),
    ]
    dry = _run(command)
    assert dry.returncode == 0, dry.stderr + dry.stdout
    dry_actions = {item["path"]: item for item in json.loads(dry.stdout)["actions"]}
    assert dry_actions[retired]["action"] == "skipped-as-retired"

    write = _run([*command[:6], "--write", "--confirm-input", "apply", *command[6:]])
    assert write.returncode == 0, write.stderr + write.stdout
    write_actions = {item["path"]: item for item in json.loads(write.stdout)["actions"]}
    assert write_actions[retired]["action"] == "skipped-as-retired"
    assert not (ops / retired).exists()


def test_template_apply_clean_write_after_confirm(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    # Start nearly empty so the write pass has work to do. Instance-owned
    # skeleton files are present (as on a real founded install) and must stay
    # byte-identical through apply.
    (ops / "docs" / "lineage").mkdir(parents=True)
    (ops / "docs" / "lineage" / "MASTER-LINEAGE.md").write_text("keep-me\n", encoding="utf-8")
    # Instance-owned lineage dir may carry additional template files (e.g. README);
    # apply refuses the whole prefix, so a founded install must already hold them.
    (ops / "docs" / "lineage" / "README.md").write_text("lineage-readme\n", encoding="utf-8")
    (ops / "docs" / "runbooks").mkdir(parents=True)
    (ops / "docs" / "runbooks" / "role-state.md").write_text("role-keep\n", encoding="utf-8")
    _seed_living_records(ops, marker="founded")

    dry = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--json",
            *_full_placeholders(ops),
        ],
    )
    assert dry.returncode == 0, dry.stderr
    dry_payload = json.loads(dry.stdout)
    assert dry_payload["phase"] == "dry-run"
    assert dry_payload["missing_placeholders"] == {}
    planned = [a for a in dry_payload["actions"] if a["action"] == "planned"]
    assert planned, "expected at least one planned template-layer write"

    write = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--write",
            "--confirm-input",
            "apply",
            "--json",
            *_full_placeholders(ops),
        ],
    )
    assert write.returncode == 0, write.stderr + write.stdout
    payload = json.loads(write.stdout)
    assert payload["phase"] == "write"
    written = [a for a in payload["actions"] if a["action"] == "written"]
    assert written
    assert (ops / "MANIFEST.json").is_file()
    assert (ops / "scripts" / "template-check").is_file()
    # Instance-owned records preserved.
    assert (ops / "docs" / "lineage" / "MASTER-LINEAGE.md").read_text() == "keep-me\n"
    assert (ops / "docs" / "runbooks" / "role-state.md").read_text() == "founded:docs/runbooks/role-state.md\n"
    for rel in LIVING_RECORDS:
        assert (ops / rel).read_text(encoding="utf-8") == f"founded:{rel}\n"
    assert (ops / "scripts" / "template_common.py").read_bytes() == (
        SKELETON / "scripts" / "template_common.py"
    ).read_bytes()

    # Re-check is clean against template for claimed paths that were written.
    check = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--json",
        ],
    )
    report = json.loads(check.stdout)
    assert report["report_set"] == "template-compare"
    assert report["absent_required"] == []
    assert check.returncode == 0


def test_template_apply_declined_confirmation_writes_nothing(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--write",
            "--confirm-input",
            "nope",
            *_full_placeholders(ops),
        ],
    )
    assert result.returncode == 2
    assert "confirmation declined" in result.stderr
    assert list(ops.iterdir()) == []


def test_template_check_unreadable_template_version_exit_2(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    template = tmp_path / "template"
    template.mkdir()
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    # Invalid UTF-8 in TEMPLATE-VERSION must fail closed (exit 2), not look clean.
    (template / "TEMPLATE-VERSION").write_bytes(b"\xff\xfe not-utf8")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ],
    )
    assert result.returncode == 2, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert any("VERSION" in q for q in report["questions_unanswered"])


def test_template_check_adoption_notes_prepend_fragment_bodies(tmp_path: Path):
    ops = tmp_path / "ops"
    template = tmp_path / "template"
    ops.mkdir()
    template.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "TEMPLATE-VERSION").write_text("v0.1.0\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.1.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "CHANGELOG.md").write_text(
        "## Unreleased\n\nOld entry that predates fragments.\n", encoding="utf-8"
    )
    changelog_d = template / "changelog.d"
    changelog_d.mkdir()
    (changelog_d / "README.md").write_text("fragments live here\n", encoding="utf-8")
    (changelog_d / "2026-01-01-alpha.md").write_text(
        "Alpha (2026-01-01):\n\n- did alpha\n", encoding="utf-8"
    )
    (changelog_d / "2026-01-02-beta.md").write_text(
        "Beta (2026-01-02):\n\n- did beta\n", encoding="utf-8"
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    report = json.loads(result.stdout)
    notes = report["adoption_notes"]
    assert len(notes) == 1
    assert notes[0]["version"] == "Unreleased"
    body = notes[0]["body"]
    assert "fragments live here" not in body
    beta_at = body.find("Beta (2026-01-02)")
    alpha_at = body.find("Alpha (2026-01-01)")
    old_at = body.find("Old entry that predates fragments.")
    assert 0 <= beta_at < alpha_at < old_at


def test_template_check_adoption_notes_use_comparator_equality(tmp_path: Path):
    ops = tmp_path / "ops"
    template = tmp_path / "template"
    ops.mkdir()
    template.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v01.002.003", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "TEMPLATE-VERSION").write_text("v1.2.3\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.3", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "CHANGELOG.md").write_text(
        "## Unreleased\n\n- current note\n\n## v1.2.3\n\n- baseline\n",
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert [note["version"] for note in report["adoption_notes"]] == ["Unreleased"]


def test_template_check_newer_install_ignores_older_adoption_notes(tmp_path: Path):
    ops = tmp_path / "ops"
    template = tmp_path / "template"
    ops.mkdir()
    template.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.4-2-gdeadbeef", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "TEMPLATE-VERSION").write_text("v1.2.3\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v1.2.3", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "CHANGELOG.md").write_text(
        "## v1.2.3\n\n- source release\n\n"
        "## v1.2.2\n\n- older release\n",
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert result.returncode == 0, result.stdout + result.stderr
    report = json.loads(result.stdout)
    assert report["adoption_notes"] == []
    assert "installed is newer than the template source" in report["questions_unanswered"]


def test_template_apply_rejects_path_escape_and_missing_manifest_file(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    template = tmp_path / "template"
    template.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "ok.md").write_text("ok\n", encoding="utf-8")
    # Claim a missing file and a path-escape entry.
    (template / "MANIFEST.json").write_text(
        json.dumps(
            {
                "template_version": "v0.0.0",
                "files": ["ok.md", "missing.md", "../escape.md"],
            }
        )
        + "\n",
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ],
    )
    assert result.returncode == 1, result.stdout + result.stderr
    payload = json.loads(result.stdout)
    actions = {a["path"]: a["action"] for a in payload["actions"]}
    assert actions["missing.md"] == "error-missing-template-file"
    assert actions["../escape.md"] == "error-invalid-path"
    assert not (ops / "ok.md").exists()


def test_template_check_empty_manifest_reports_unknown_paths_without_failing(tmp_path: Path):
    # Failability mutant 3: unknown files alone give exit 0. Installs add files
    # by design; drift the template cares about is a required file missing or
    # changed, not a file the install wrote.
    ops = tmp_path / "ops"
    ops.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    (ops / "unexpected.txt").write_text("x\n", encoding="utf-8")
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    report = json.loads(result.stdout)
    assert result.returncode == 0, result.stdout + result.stderr
    assert report["unknown_present"] == ["unexpected.txt"]
    assert report["absent_required"] == []


def test_template_check_rejects_symlink_and_bad_changelog(tmp_path: Path):
    ops = tmp_path / "ops"
    template = tmp_path / "template"
    ops.mkdir()
    template.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["required.md"]}) + "\n",
        encoding="utf-8",
    )
    outside = tmp_path / "outside.md"
    outside.write_text("outside\n", encoding="utf-8")
    (ops / "required.md").symlink_to(outside)
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["required.md"]}) + "\n",
        encoding="utf-8",
    )
    (template / "CHANGELOG.md").write_bytes(b"\xff")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    report = json.loads(result.stdout)
    assert result.returncode == 2
    assert report["invalid_paths"] == ["required.md"]
    assert any("CHANGELOG" in item for item in report["questions_unanswered"])


def test_template_check_compares_version_without_template_manifest(tmp_path: Path):
    ops = tmp_path / "ops"
    template = tmp_path / "template"
    ops.mkdir()
    template.mkdir()
    (ops / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    (template / "TEMPLATE-VERSION").write_text("v1.0.0\n", encoding="utf-8")
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_CHECK),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert result.returncode == 1


def test_template_apply_rejects_overlap_and_invalid_destinations(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "file.txt").write_text("new\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["file.txt", "dir"]}) + "\n",
        encoding="utf-8",
    )
    (ops / "dir").mkdir()
    external = tmp_path / "external.txt"
    external.write_text("keep\n", encoding="utf-8")
    (ops / "file.txt").symlink_to(external)

    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ]
    )
    assert result.returncode == 1
    actions = {item["path"]: item["action"] for item in json.loads(result.stdout)["actions"]}
    assert actions["file.txt"] == "error-invalid-path"
    assert actions["dir"] == "error-invalid-path"
    assert external.read_text(encoding="utf-8") == "keep\n"

    overlap = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(template),
            "--template",
            str(template),
        ]
    )
    assert overlap.returncode == 2


def test_template_apply_preflight_rechecks_destination_after_plan(tmp_path: Path):
    loader = importlib.machinery.SourceFileLoader("template_apply_under_test", str(TEMPLATE_APPLY))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "file.txt").write_text("new\n", encoding="utf-8")
    manifest = {"template_version": "v0.0.0", "files": ["file.txt"]}
    actions = module.plan_actions(template, ops, manifest, None)
    external = tmp_path / "external.txt"
    external.write_text("keep\n", encoding="utf-8")
    (ops / "file.txt").symlink_to(external)

    with pytest.raises(RuntimeError, match="preflight failed"):
        module.apply_planned(template, ops, actions, {})
    assert external.read_text(encoding="utf-8") == "keep\n"


def test_template_apply_seed_publish_rejects_replaced_parent(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    loader = importlib.machinery.SourceFileLoader(
        "template_apply_seed_under_test", str(TEMPLATE_APPLY)
    )
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    if not module._secure_seed_publish_supported():
        pytest.skip("Python lacks descriptor-relative no-follow operations")

    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "config").mkdir()
    (template / "config" / "merge-ready-stop-paths.txt").write_text(
        "docs/charter/\n", encoding="utf-8"
    )
    (template / "config" / "merge-ready-bots.txt").write_text(
        "cubic-dev-ai\n", encoding="utf-8"
    )
    actions = module.plan_actions(template, ops, {"files": []}, None)
    calls = iter([True, False])
    monkeypatch.setattr(module, "_same_directory", lambda _path, _fd: next(calls))

    with pytest.raises(RuntimeError, match="seed destination parent changed"):
        module.apply_planned(template, ops, actions, {}, {"files": []})


def test_template_apply_invalid_template_version_is_controlled_error(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_bytes(b"\xff")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": []}) + "\n",
        encoding="utf-8",
    )
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
        ]
    )
    assert result.returncode == 2
    assert "Traceback" not in result.stderr


def test_frame_hygiene_guards_use_explicit_template_and_shared_skeleton_name():
    harness = (SKELETON / "scripts" / "harness-selfcheck.sh").read_text(encoding="utf-8")
    spawn = (SKELETON / "scripts" / "spawn-test").read_text(encoding="utf-8")
    assert "OPS_DIR/../mogui-ADE-orchestrator" not in harness
    assert "Fallback text match" not in harness
    assert "while IFS= read -r tracker_line" in harness
    assert 'if [ ! -d "$tracker_candidate" ]' in harness
    assert '*:[[:space:]]*) tracker_candidate="${tracker_candidate#*:}"' in harness
    assert "basename" not in harness[harness.index("# --- Tracker check ---") : harness.index("# --- Template currency check ---")]
    assert 'SKELETON_DIR="master"$\'-\'"ops"' in spawn
    assert 'local ade_clone_path="$sandbox_dir/$ADE_REPO_NAME"' in spawn


def test_harness_stamp_pattern_matches_shared_template_pattern():
    common = (SKELETON / "scripts" / "template_common.py").read_text(encoding="utf-8")
    harness = (SKELETON / "scripts" / "harness-selfcheck.sh").read_text(encoding="utf-8")
    common_pattern = re.search(r'TEMPLATE_VERSION_PATTERN = r"([^"]+)"', common)
    harness_pattern = re.search(r're\.fullmatch\(r"([^"]+)", manifest_version', harness)
    assert common_pattern and harness_pattern
    assert common_pattern.group(1) == harness_pattern.group(1)


def test_template_apply_comments_keep_placeholder_descriptions_literal_free(tmp_path: Path):
    ops = tmp_path / "ops"
    ops.mkdir()
    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(SKELETON),
            "--write",
            "--confirm-input",
            "apply",
            "--json",
            *_full_placeholders(ops),
        ]
    )
    assert result.returncode == 0, result.stderr + result.stdout
    expected = {
        "scripts/test-dispatch-required-infra.sh": "# The dispatch script carries unrendered RUNTIME_ROOT and OPS_REPO template tokens, so it cannot run directly.",
        "scripts/test-dispatch-merge-ready-before-done.sh": "# The dispatch script carries unrendered RUNTIME_ROOT and OPS_REPO template tokens, so it cannot run directly.",
    }
    for rel, expected_line in expected.items():
        for line in (SKELETON / rel).read_text(encoding="utf-8").splitlines():
            if line.lstrip().startswith("#"):
                assert "{{RUNTIME_ROOT}}" not in line
                assert "{{OPS_REPO}}" not in line
        line = (ops / rel).read_text(encoding="utf-8").splitlines()[4 if "required-infra" in rel else 5]
        assert line == expected_line
        assert "{{RUNTIME_ROOT}}" not in line
        assert "{{OPS_REPO}}" not in line


def test_template_apply_missing_placeholder_blocks_dry_run_and_write(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "scripts").mkdir()
    (template / "scripts" / "dispatch").write_text("OPS={{OPS_REPO}}\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["scripts/dispatch"]}) + "\n",
        encoding="utf-8",
    )

    dry = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--json",
        ],
    )
    assert dry.returncode == 2, dry.stdout + dry.stderr
    payload = json.loads(dry.stdout)
    assert payload["missing_placeholders"] == {"OPS_REPO": ["scripts/dispatch"]}

    write = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--write",
            "--confirm-input",
            "apply",
        ],
    )
    assert write.returncode == 2, write.stdout + write.stderr
    assert "OPS_REPO" in write.stderr
    assert "scripts/dispatch" in write.stderr
    assert not (ops / "scripts" / "dispatch").exists()

    # Empty stdin, no --confirm-input: proves the missing-key refusal fires
    # before confirmation is read at all.
    unconfirmed = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--write",
        ],
        input="",
    )
    assert unconfirmed.returncode == 2, unconfirmed.stdout + unconfirmed.stderr
    assert "OPS_REPO" in unconfirmed.stderr
    assert "scripts/dispatch" in unconfirmed.stderr
    assert "Type " not in unconfirmed.stderr
    assert "no confirmation (EOF)" not in unconfirmed.stderr
    assert not (ops / "scripts" / "dispatch").exists()


def test_template_apply_rejects_single_quote_in_placeholder_value(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "card.md").write_text("ops={{OPS_REPO}}\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["card.md"]}) + "\n",
        encoding="utf-8",
    )

    result = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--placeholder",
            "OPS_REPO=/tmp/owner's-ops",
        ]
    )
    assert result.returncode == 2
    assert "placeholder 'OPS_REPO' contains a single quote" in result.stderr
    assert not (ops / "card.md").exists()


def test_template_apply_missing_placeholder_catches_token_reintroduced_by_a_value(
    tmp_path: Path,
):
    # A supplied value can itself carry a documented token. substitute()
    # replaces placeholders in a fixed key order, so a value equal to a
    # not-yet-supplied key's token survives into the rendered text.
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "card.md").write_text("name={{WORKSPACE_NAME}}\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["card.md"]}) + "\n",
        encoding="utf-8",
    )

    dry = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--placeholder",
            "WORKSPACE_NAME={{OPS_REPO}}",
            "--json",
        ],
    )
    assert dry.returncode == 2, dry.stdout + dry.stderr
    payload = json.loads(dry.stdout)
    assert payload["missing_placeholders"] == {"OPS_REPO": ["card.md"]}


def test_template_apply_missing_placeholder_reports_only_unsupplied_keys(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "card.md").write_text(
        "name={{WORKSPACE_NAME}} ops={{OPS_REPO}}\n", encoding="utf-8"
    )
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["card.md"]}) + "\n",
        encoding="utf-8",
    )

    dry = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--placeholder",
            "WORKSPACE_NAME=fixture",
            "--json",
        ],
    )
    assert dry.returncode == 2, dry.stdout + dry.stderr
    payload = json.loads(dry.stdout)
    assert payload["missing_placeholders"] == {"OPS_REPO": ["card.md"]}


def test_template_apply_full_placeholder_set_writes_clean(tmp_path: Path):
    template = tmp_path / "template"
    ops = tmp_path / "ops"
    template.mkdir()
    ops.mkdir()
    (template / "TEMPLATE-VERSION").write_text("v0.0.0\n", encoding="utf-8")
    (template / "card.md").write_text(
        "name={{WORKSPACE_NAME}} ops={{OPS_REPO}}\n", encoding="utf-8"
    )
    (template / "MANIFEST.json").write_text(
        json.dumps({"template_version": "v0.0.0", "files": ["card.md"]}) + "\n",
        encoding="utf-8",
    )

    write = _run(
        [
            sys.executable,
            str(TEMPLATE_APPLY),
            "--ops",
            str(ops),
            "--template",
            str(template),
            "--write",
            "--confirm-input",
            "apply",
            "--placeholder",
            "WORKSPACE_NAME=fixture",
            "--placeholder",
            f"OPS_REPO={ops}",
            "--json",
        ],
    )
    assert write.returncode == 0, write.stdout + write.stderr
    payload = json.loads(write.stdout)
    assert payload["phase"] == "write"
    written_text = (ops / "card.md").read_text(encoding="utf-8")
    assert "{{" not in written_text
    assert written_text == f"name=fixture ops={ops}\n"


def test_onboarding_docs_name_template_root_and_placeholder_flags():
    upgrade = (SKELETON / "onboarding" / "upgrade.md").read_text(encoding="utf-8")
    reverify = (SKELETON / "onboarding" / "reverify.md").read_text(encoding="utf-8")
    assert "--placeholder WORKSPACE_NAME" in upgrade
    assert "ops-side" in upgrade
    assert '"{{RUNTIME_ROOT}}/master-ops/scripts/template-check"' in reverify
    assert "do not guess a sibling directory" in reverify
    assert "The ops-side" in upgrade and "{{REPO_LIST}}" in upgrade


def _load_template_apply():
    loader = importlib.machinery.SourceFileLoader("template_apply_by_data", str(TEMPLATE_APPLY))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_template_common_rejects_rooted_windows_paths():
    _load_template_apply()
    common = sys.modules["template_common"]
    assert common.normalize_template_rel(r"\\server\share") is None
    assert common.normalize_template_rel(r"\rooted\file") is None


def _scratch_template(root: Path, manifest: dict) -> Path:
    template = root / "template"
    for rel in manifest["files"]:
        (template / rel).parent.mkdir(parents=True, exist_ok=True)
        (template / rel).write_text(f"template:{rel}\n", encoding="utf-8")
    (template / "MANIFEST.json").write_text(json.dumps(manifest), encoding="utf-8")
    return template


def test_template_apply_skips_instance_owned_by_manifest_data(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture
):
    module = _load_template_apply()
    # Empty the built-in list: any skip below can only come from the manifest.
    common = sys.modules["template_common"]
    monkeypatch.setattr(common, "INSTANCE_OWNED_PREFIXES", ())
    monkeypatch.setattr(common, "INSTANCE_OWNED_EXACT", frozenset())
    template = _scratch_template(
        tmp_path,
        {
            "template_version": "v0.0.0",
            "files": ["notes/owned.md", "kept.md", "AGENTS.md"],
            "instance_owned": ["notes/", "kept.md"],
        },
    )
    ops = tmp_path / "ops"
    (ops / "notes").mkdir(parents=True)
    (ops / "notes" / "owned.md").write_text("mine\n", encoding="utf-8")

    code = module.main(["--ops", str(ops), "--template", str(template), "--json"])
    payload = json.loads(capsys.readouterr().out)
    actions = {a["path"]: a for a in payload["actions"]}
    assert code == 0
    for rel in ("notes/owned.md", "kept.md"):
        assert actions[rel]["action"] == "skipped-as-instance-owned", rel
        assert actions[rel]["reason"].endswith("(manifest)"), actions[rel]
    # Not in the manifest's list, and the built-in list is empty: it applies.
    assert actions["AGENTS.md"]["action"] == "planned"

    code = module.main(
        ["--ops", str(ops), "--template", str(template), "--write", "--confirm-input", "apply"]
    )
    capsys.readouterr()
    assert code == 0
    assert (ops / "notes" / "owned.md").read_text(encoding="utf-8") == "mine\n"
    assert not (ops / "kept.md").exists()
    assert (ops / "AGENTS.md").read_text(encoding="utf-8") == "template:AGENTS.md\n"


def test_template_apply_falls_back_to_built_in_list_without_the_key(tmp_path: Path):
    template = _scratch_template(
        tmp_path, {"template_version": "v0.0.0", "files": ["AGENTS.md", "plain.md"]}
    )
    ops = tmp_path / "ops"
    ops.mkdir()
    result = _run(
        [sys.executable, str(TEMPLATE_APPLY), "--ops", str(ops), "--template", str(template), "--json"]
    )
    assert result.returncode == 0, result.stderr + result.stdout
    actions = {a["path"]: a for a in json.loads(result.stdout)["actions"]}
    assert actions["AGENTS.md"]["action"] == "skipped-as-instance-owned"
    assert actions["AGENTS.md"]["reason"].endswith("(built-in list)")
    assert actions["plain.md"]["action"] == "planned"


def test_template_apply_and_check_refuse_malformed_instance_owned(tmp_path: Path):
    template = _scratch_template(
        tmp_path, {"template_version": "v0.0.0", "files": ["a.md"], "instance_owned": "notes/"}
    )
    ops = tmp_path / "ops"
    ops.mkdir()
    apply = _run([sys.executable, str(TEMPLATE_APPLY), "--ops", str(ops), "--template", str(template)])
    assert apply.returncode == 2
    assert "instance_owned" in apply.stderr
    shutil.copy2(template / "MANIFEST.json", ops / "MANIFEST.json")
    check = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert check.returncode == 2
    assert json.loads(check.stdout)["manifest_status"] == "malformed"


def test_template_check_reports_instance_owned_apart_from_required_and_unknown(tmp_path: Path):
    template = _copy_skeleton_without_git(tmp_path)
    ops = tmp_path / "ops"
    ops.mkdir()
    # AGENTS.md is claimed and instance-owned; leave it absent.
    _seed_ops_from_manifest(ops, drop=["AGENTS.md"])
    record = ops / "docs" / "blame" / "BLAME-2026-11-09-example.md"
    record.parent.mkdir(parents=True)
    record.write_text("an install's own record\n", encoding="utf-8")

    for extra in ([], ["--template", str(template)]):
        result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json", *extra])
        report = json.loads(result.stdout)
        assert "AGENTS.md" not in report["absent_required"], extra
        assert report["absent_required"] == [], extra
        rel = "docs/blame/BLAME-2026-11-09-example.md"
        assert rel in report["instance_owned"], extra
        assert rel not in report["unknown_present"], extra
    assert result.returncode == 0, result.stdout

    human = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops)])
    assert "instance_owned: " in human.stdout


def test_template_check_reads_instance_owned_from_install_manifest(tmp_path: Path):
    ops = tmp_path / "ops"
    (ops / "notes").mkdir(parents=True)
    (ops / "notes" / "mine.md").write_text("x\n", encoding="utf-8")
    (ops / "MANIFEST.json").write_text(
        json.dumps(
            {"template_version": "v0.0.0", "files": ["notes/gone.md"], "instance_owned": ["notes/"]}
        ),
        encoding="utf-8",
    )
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    report = json.loads(result.stdout)
    assert result.returncode == 0, result.stdout
    assert report["absent_required"] == []
    assert report["unknown_present"] == []
    assert report["instance_owned"] == ["notes/mine.md"]


@pytest.mark.parametrize(
    "entry",
    [
        "./config/",
        "config//",
        "a//b",
        "a\\b",
        "",
        ".",
        "a/./b",
        "../x",
        "/abs",
        "/",
        "a\x00b",
    ],
)
def test_instance_owned_rejects_non_normalized_entries(entry: str):
    sys.path.insert(0, str(SKELETON / "scripts"))
    try:
        import template_manifest
    finally:
        sys.path.pop(0)
    with pytest.raises(ValueError, match="normalized"):
        template_manifest.instance_owned_entries({"files": [], "instance_owned": [entry]})
    entries, source = template_manifest.instance_owned_entries(
        {"files": [], "instance_owned": ["config/", "docs/blame/", "AGENTS.md"]}
    )
    assert source == "manifest" and entries == ("config/", "docs/blame/", "AGENTS.md")


def _ops_with_gitleaks_toml(tmp_path: Path, toml_text: str) -> Path:
    ops = tmp_path / "ops"
    ops.mkdir()
    _seed_ops_from_manifest(ops)
    config_dir = ops / "config"
    config_dir.mkdir(exist_ok=True)
    (config_dir / "gitleaks.toml").write_text(toml_text, encoding="utf-8")
    return ops


def _advisories(ops: Path) -> list[str]:
    result = _run([sys.executable, str(TEMPLATE_CHECK), "--ops", str(ops), "--json"])
    assert result.returncode == 0, result.stderr + result.stdout
    report = json.loads(result.stdout)
    return report["advisories"]


ANCHORED_ENTRY = """
[[allowlists]]
regexTarget = "secret"
regexes = ['''^ack-[0-9a-f]{12}$''']
"""

LEGACY_ENTRY = """
[[allowlists]]
regexTarget = "match"
regexes = ['''ack-[0-9a-f]{12}''']
"""

UNRELATED_ENTRY = """
[[allowlists]]
regexTarget = "line"
regexes = ['''example\\.com''']
"""


def test_gitleaks_advisory_fires_on_legacy_entry(tmp_path: Path):
    ops = _ops_with_gitleaks_toml(tmp_path, LEGACY_ENTRY)
    advisories = _advisories(ops)
    assert advisories, "legacy unanchored read-token entry must yield an advisory"
    assert "replace" in advisories[0].lower()


def test_gitleaks_advisory_silent_on_anchored_entry_only(tmp_path: Path):
    ops = _ops_with_gitleaks_toml(tmp_path, ANCHORED_ENTRY)
    assert _advisories(ops) == []


def test_gitleaks_advisory_fires_when_legacy_and_anchored_both_present(tmp_path: Path):
    ops = _ops_with_gitleaks_toml(tmp_path, LEGACY_ENTRY + ANCHORED_ENTRY)
    advisories = _advisories(ops)
    assert advisories, "a surviving legacy entry must still be flagged for replacement"
    assert "replace" in advisories[0].lower()


def test_gitleaks_advisory_missing_entry_with_unrelated_allowlists(tmp_path: Path):
    ops = _ops_with_gitleaks_toml(tmp_path, UNRELATED_ENTRY)
    advisories = _advisories(ops)
    assert advisories, "no read-token entry at all must still advise pasting one"
    assert "no [[allowlists]] entry" in advisories[0]


def test_gitleaks_advisory_non_failing_on_malformed_toml(tmp_path: Path):
    ops = _ops_with_gitleaks_toml(tmp_path, "not valid toml [[[")
    advisories = _advisories(ops)
    assert advisories, "malformed gitleaks.toml must still produce a non-failing advisory"
    assert "could not be inspected" in advisories[0]


def test_gitleaks_advisory_non_list_allowlists_does_not_crash(tmp_path: Path):
    ops = _ops_with_gitleaks_toml(tmp_path, 'allowlists = "oops"\n')
    advisories = _advisories(ops)
    assert advisories, "a non-list allowlists value must be treated as no entries, not crash"
    assert "no [[allowlists]] entry" in advisories[0]
