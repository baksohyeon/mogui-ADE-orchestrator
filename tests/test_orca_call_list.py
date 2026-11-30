from __future__ import annotations

import importlib.util
from importlib.machinery import SourceFileLoader
import json
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]
CALL_LIST = REPO_ROOT / "master-ops" / "scripts" / "orca-call-list"


def _module():
    loader = SourceFileLoader("orca_call_list", str(CALL_LIST))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_extracts_two_word_commands_and_flags(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.sh").write_text(
        """#!/usr/bin/env bash
orca orchestration send --to run:x --type status
orca_command=\"${ORCA_BIN:-orca}\"
\"$orca_command\" terminal read --terminal \"$h\" --json
""",
        encoding="utf-8",
    )

    calls = _module().extract_calls(tmp_path)

    by_command = {item["command"]: item for item in calls}
    assert by_command["orchestration send"]["flags"] == ["--to", "--type"]
    assert by_command["terminal read"]["flags"] == ["--json", "--terminal"]
    assert all(item["sites"] for item in calls)


def test_ignores_comments_and_markdown(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.sh").write_text(
        """#!/usr/bin/env bash
# orca terminal close --force
""",
        encoding="utf-8",
    )
    (tmp_path / "README.md").write_text(
        "orca terminal close --force\n",
        encoding="utf-8",
    )

    assert _module().extract_calls(tmp_path) == []


def test_does_not_treat_orca_prefixed_variable_as_a_command(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.sh").write_text(
        "#!/usr/bin/env bash\n"
        "orca_status_json=$(printf '{}')\n",
        encoding="utf-8",
    )

    assert _module().extract_calls(tmp_path) == []


def test_does_not_treat_quoted_orca_value_in_array_assignment_as_a_command(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.sh").write_text(
        "#!/usr/bin/env bash\n"
        "orca_args=(\"orca status --json\")\n",
        encoding="utf-8",
    )

    assert _module().extract_calls(tmp_path) == []


def test_extracts_orca_invoked_in_prefixed_variable_assignment(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.sh").write_text(
        "#!/usr/bin/env bash\n"
        "orca_status_json=$(orca status --json)\n",
        encoding="utf-8",
    )

    calls = _module().extract_calls(tmp_path)

    assert calls == [{"command": "status", "flags": ["--json"], "sites": ["scripts/a.sh:2"]}]


def test_extracts_python_subprocess_argument_list(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.py").write_text(
        "import subprocess\n"
        "subprocess.run([\"orca\", \"status\", \"--json\"], check=True)\n",
        encoding="utf-8",
    )

    calls = _module().extract_calls(tmp_path)

    assert calls == [{"command": "status", "flags": ["--json"], "sites": ["scripts/a.py:2"]}]


def test_extracts_indented_multiline_python_subprocess_argument_list(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.py").write_text(
        "import subprocess\n"
        "def check():\n"
        "    subprocess.run(\n"
        "        [\"orca\", \"status\", \"--json\"],\n"
        "        check=True,\n"
        "    )\n",
        encoding="utf-8",
    )

    calls = _module().extract_calls(tmp_path)

    assert calls == [{"command": "status", "flags": ["--json"], "sites": ["scripts/a.py:3"]}]


def test_extracts_python_subprocess_args_keyword(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.py").write_text(
        "import subprocess\n"
        "subprocess.run(args=[\"orca\", \"status\", \"--json\"], check=True)\n",
        encoding="utf-8",
    )

    calls = _module().extract_calls(tmp_path)

    assert calls == [{"command": "status", "flags": ["--json"], "sites": ["scripts/a.py:2"]}]


def test_extracts_python_subprocess_literal_parts_around_dynamic_argument(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.py").write_text(
        "import subprocess\n"
        "subprocess.run([\"orca\", \"terminal\", \"read\", terminal_id, \"--json\"], check=True)\n",
        encoding="utf-8",
    )

    calls = _module().extract_calls(tmp_path)

    assert calls == [{"command": "terminal read", "flags": ["--json"], "sites": ["scripts/a.py:2"]}]


def test_ignores_python_subprocess_dynamic_second_command_word(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.py").write_text(
        "import subprocess\n"
        "subprocess.run([\"orca\", \"terminal\", command_name, \"--json\"], check=True)\n",
        encoding="utf-8",
    )

    assert _module().extract_calls(tmp_path) == []


def test_ignores_python_helpers_with_orca_argument_lists(tmp_path: Path) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.py").write_text(
        "def record(value):\n"
        "    return value\n"
        "record([\"orca\", \"status\", \"--json\"])\n",
        encoding="utf-8",
    )

    assert _module().extract_calls(tmp_path) == []


def test_cli_prints_json(tmp_path: Path, capsys) -> None:
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "a.sh").write_text("orca status --json\n", encoding="utf-8")

    module = _module()
    assert module.main(["--root", str(tmp_path), "--json"]) == 0
    assert json.loads(capsys.readouterr().out)["calls"][0]["command"] == "status"
