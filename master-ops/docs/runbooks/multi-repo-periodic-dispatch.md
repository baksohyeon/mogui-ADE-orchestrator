---
status: active
summary: documents workspace-root periodic dispatch across multiple repositories
---

# Multi-repo periodic dispatch

## Brief

Split multi-repository periodic work into one contract, worktree, and supervised dispatch per repository; register untracked Git repositories before creating their isolated worktrees.

A periodic job that updates more than one repository splits into one contract and one supervised dispatch per repository. Commands in this runbook use explicit `OPS_DIR` and repository paths, and the caller enters the workspace root before any dispatch so `bd` resolves to the operations tracker.

## Why multi-repository periodic jobs split per repository

[Supervised dispatch wrapper](dispatch.md) wires a claude worker's `MOGUI_WORKER_WRITE_ROOT` to its dispatched worktree's absolute path (through a per-task settings file), and in worker mode [Product Path Guard](product-path-guard.md) then denies file-tool writes and Bash writes outside that single root. A codex worker's default single root comes from the workspace-write sandbox, with the same root boundary described in [Product Path Guard](product-path-guard.md). A linked worktree shares a common Git directory; `dispatch` passes that directory to Codex with `--add-dir`, so the directory remains writable outside the worktree even when `codex_bypass_approvals_and_sandbox` is false. The bypass setting disables the sandbox, so the one-repository guarantee applies only when the bypass is false.

When a scheduled refresh, dependency sweep, or mirror sync touches multiple repositories, keep one parent epic in the tracker and issue one contract and one [Supervised dispatch wrapper](dispatch.md) call per target repository. Each worker commits, pushes, and reports inside its own write root, and the master verifies each pull request independently.

## Split-contract template

Write one contract file per repository (`contracts/<YYYY-MM-DD>-<job-slug>-<repo-slug>.md`) following [Contract conventions](contract-conventions.md), scoping `repo` and `writes` to that single repository:

```markdown
---
tier: efficient
runtime: codex
repo: <repo-name>
budget: [rounds=1, hours=1]
writes: [<repo-relative-path-1>, <repo-relative-path-2>]
standing_rules: [headless, ack-token, placement, voice]
---

# Contract: <periodic job> (<repo-name>)

Branch `<branch-name>` from `origin/main` (`<base-sha>`) in this worktree. This contract covers `<repo-name>` only; sibling repositories in the same periodic run have their own contracts and worktrees.

## Work

1. Run `<repo-scoped refresh or check command>` inside this worktree.
2. Update only the listed `writes` paths and run `<repo gate command>`.

## Writing

- Titles (PR and commits): `<type>: <lowercase description>`, where type is feat, fix, docs, refactor, test, chore, perf, or ci.
- PR body: fill the repository's `.github/pull_request_template.md` sections by their own names. Do not invent a structure.
- Voice: `docs/runbooks/review-voice.md` rules 1-14, governing commit messages, code comments, and thread replies.
- Assignee set at PR creation.
- No absolute path or username in the title, body, commits, or comments.
- Keep title, body, commits, and replies in English.
- Never push to `main`.

## Acceptance

1. `<repo gate command>` exits 0 (quote counts).
2. `git diff origin/main...HEAD --stat` touches only files in `writes`.

## Authorized egress

Commits on `<branch-name>`, a normal push (no force; never `main`), and one pull request on `<owner>/<repo-name>` with `--assignee <owner>`. Do not merge.

## FIRST ACTION

- Report `in_expected_worktree`, `is_master_checkout`, `branch`, and HEAD sha (no absolute path).
```

Both of the next two sections assume the calling shell already has the operations repository's absolute path set once:

```sh
OPS_DIR="<abs-ops-repo-path>"
```

## Workspace-root periodic dispatch loop

From the configured workspace root, where `bd` resolves to the operations tracker, dispatch one worker per repository against a shared open epic. `OPS_DIR` and every worktree path remain absolute. The per-repository invocation is `scripts/dispatch --contract <repo-contract-path> --spec "<task>" --worktree path:<abs-worktree> --runtime <runtime> --parent <epic>`:

```sh
EPIC_ID="<open-epic-id>"

failed=0
while IFS='|' read -r repo_contract abs_worktree task_spec repo_runtime <&3; do
  [ -n "$repo_contract" ] || continue
  if dispatch_output=$("$OPS_DIR/scripts/dispatch" \
    --contract "$repo_contract" \
    --spec "$task_spec" \
    --worktree "path:$abs_worktree" \
    --runtime "$repo_runtime" --parent "$EPIC_ID" </dev/null 2>&1); then
    dispatch_status=0
  else
    dispatch_status=$?
  fi
  printf '%s\n' "$dispatch_output"
  if [ "$dispatch_status" -ne 0 ]; then
    failed=1
  elif printf '%s\n' "$dispatch_output" | grep -Fq 'delivery UNVERIFIED'; then
    printf 'dispatch delivery UNVERIFIED for %s; inspect the worker pane before treating it as delivered\n' "$repo_contract" >&2
    failed=1
  fi
done 3<<EOF
$OPS_DIR/contracts/<date>-refresh-repo-a.md|<abs-worktree-repo-a>|Periodic refresh for repo-a|codex
$OPS_DIR/contracts/<date>-refresh-repo-b.md|<abs-worktree-repo-b>|Periodic refresh for repo-b|codex
EOF
[ "$failed" -eq 0 ]
```

Each iteration creates and claims its own child tracker card under `$EPIC_ID`, binds `MOGUI_WORKER_WRITE_ROOT` (or, for a Codex launch with the bypass disabled, the runtime's workspace sandbox) to that repository's worktree, and records a separate dispatch row in the ledger. A Codex launch with `codex_bypass_approvals_and_sandbox: true` has no sandbox write boundary.

A periodic job invoked from launchd or cron has no Orca terminal handle and may start
outside the workspace root. Set `WORKSPACE_ROOT` to the configured workspace root and
run this guard before any dispatch in this runbook so `bd` resolves to the operations
tracker:

```sh
if [ -z "${WORKSPACE_ROOT:-}" ]; then
  echo "WORKSPACE_ROOT is required before dispatch" >&2
  exit 1
fi
cd "$WORKSPACE_ROOT" || {
  echo "cannot enter WORKSPACE_ROOT before dispatch" >&2
  exit 1
}
```

Export `DISPATCH_FROM_TERMINAL=<handle>` first, naming the sender terminal, as
`scripts/dispatch --help` documents for callers with no `ORCA_TERMINAL_HANDLE`.

## Unregistered repositories

When a periodic or one-off job targets a local Git repository (such as a local mirror) that Orca does not yet track, run the workspace-root guard above, then register the repository and provision an isolated worktree before dispatching. Set the repository's absolute path once:

```sh
REPO_PATH="<abs-repo-path>"
RUNTIME=codex
```

The flags below match `orca repo add --help`, `orca repo list --help`, and `orca worktree create --help`:

1. Register the local Git repository:

   ```sh
   orca repo add --path "$REPO_PATH" --json
   ```

   This Git worktree flow uses a registered repository whose `.kind` is `"git"`.

2. Confirm registration:

   ```sh
   orca repo list --json
   ```

   Verify that `.result.repos[]` contains an entry whose `.path` matches `$REPO_PATH` and whose `.kind` is `"git"`.

3. Create an isolated worktree independent of the caller's current worktree lineage:

   ```sh
   CREATE_JSON=$(orca worktree create \
     --repo "path:$REPO_PATH" \
     --name <slug> \
     --base-branch <ref> \
     --branch <branch> \
     --no-parent \
     --json)
   WORKTREE_PATH=$(printf '%s' "$CREATE_JSON" | jq -re '.result.worktree.path | select(type == "string" and length > 0)')
   ```

4. Dispatch into that worktree with `scripts/dispatch --worktree path:<worktree-path> ...`:

   ```sh
   if [ -z "${WORKSPACE_ROOT:-}" ]; then
     echo "WORKSPACE_ROOT is required before dispatch" >&2
     exit 1
   fi
   cd "$WORKSPACE_ROOT" || {
     echo "cannot enter WORKSPACE_ROOT before dispatch" >&2
     exit 1
   }
   if dispatch_output=$("$OPS_DIR/scripts/dispatch" \
     --contract "<repo-contract-path>" \
     --spec "<task>" \
     --worktree "path:$WORKTREE_PATH" \
     --runtime "$RUNTIME" --parent "<epic>" 2>&1); then
     dispatch_status=0
   else
     dispatch_status=$?
   fi
   printf '%s\n' "$dispatch_output"
   if [ "$dispatch_status" -ne 0 ]; then
     echo "registration dispatch failed" >&2
     exit 1
   elif printf '%s\n' "$dispatch_output" | grep -Fq 'delivery UNVERIFIED'; then
     echo "dispatch delivery UNVERIFIED; inspect the worker pane before treating it as delivered" >&2
     exit 1
   fi
   ```
