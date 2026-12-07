#!/usr/bin/env bash
# Focused regression rows for the uncapped SessionStart bd prime measurement.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODULE_PATH="$SCRIPT_DIR/memory-curate"
export MODULE_PATH

python3 - <<'PY'
import importlib.util
import os
import sys
from importlib.machinery import SourceFileLoader

loader = SourceFileLoader("memory_curate_i4", os.environ["MODULE_PATH"])
spec = importlib.util.spec_from_loader(loader.name, loader)
assert spec and spec.loader
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

budget = module.HOST_INLINE_BUDGET_CHARS
names = [f"item-{i:02d}" for i in range(25)]


class HookBd:
    def __init__(self, output: str):
        self.output = output

    def hook_prime(self) -> str:
        return self.output


def render(selected: list[str], payload: str = "x") -> str:
    return "\n".join(f"### {name}\n{payload}" for name in selected) + "\n"


rows = 0
output = render(names, "x")
assert module._budget_violations(dict.fromkeys(names, "x"), HookBd(output)) == []
rows += 1

output = render(names[:-1], "x")
violations = module._budget_violations(dict.fromkeys(names, "x"), HookBd(output))
assert any("item-24" in violation.message for violation in violations)
rows += 1

output = render(names, "x" * budget)
violations = module._budget_violations(dict.fromkeys(names, "x"), HookBd(output))
assert any("measured host inline size" in violation.message for violation in violations)
rows += 1

output = render(names, "x")
extra = budget - len(output.strip())
assert extra >= 0
output = output.replace("x\n", ("x" * (extra + 1)) + "\n", 1)
assert len(output.strip()) == budget
assert module._budget_violations(dict.fromkeys(names, "x"), HookBd(output)) == []
rows += 1

print(f"test-memory-curate-i4-hook: OK ({rows} rows)")
PY
