# PR 433 round 9 review replies

## 4798933335

The pre-skip stub scan at `master-ops/scripts/test-bd-fakes-match-real.sh:219-228` now checks that `rg` is available and records a failure when the scan cannot run. That failure reaches the final result, so a missing scanner cannot produce a successful skip.

```suggestion
if ! command -v rg >/dev/null 2>&1; then
  fail "stub scan requires rg"
  pre_stub_candidates=""
elif ! pre_stub_candidates="$(rg -l --glob '*.sh' --glob '*.py' 'cat >.*bin/bd|BD_STUB=|cat >.*[/]bd' scripts)"; then
  fail "stub scan failed"
  pre_stub_candidates=""
fi
```

Fixed in `799aca7e18c42138c1ec70a424e1262dc3dfe049`.

## 4798933349

The branch-safety assertion at `master-ops/scripts/test-pr-done.sh:330-334` now matches the captured runtime output in `$T/branch-race.out`. The expression checks the complete `FAIL branch safety: worktree was removed, but ... branch was retained` line and keeps the assertion tied to observed behavior.

```suggestion
if grep -Eq '^FAIL branch safety: worktree was removed, but .*branch was retained$' "$T/branch-race.out"; then
  ok "branch safety message names the removed worktree and retained branch"
else
  fail "branch safety message does not describe the post-removal outcome"
fi
```

Fixed in `799aca7e18c42138c1ec70a424e1262dc3dfe049`.

## 4797836550

The complete local Git environment list is covered at `master-ops/scripts/test-pr-done.sh:283-287`; the test sets `GIT_COMMON_DIR` with the other selectors and verifies cleanup. This keeps the environment isolation check aligned with the path-based Git calls used by `pr-done`.

The coverage is present in `799aca7e18c42138c1ec70a424e1262dc3dfe049`.

## 4798350936

The post-removal branch handling at `master-ops/scripts/pr-done:610-659` checks for a recreated branch, preserves branch configuration when the branch remains, and removes the section when it is absent. The regression at `master-ops/scripts/test-pr-done.sh:320-328` sets branch configuration and verifies that cleanup removes it.

The coverage is present in `799aca7e18c42138c1ec70a424e1262dc3dfe049`.
