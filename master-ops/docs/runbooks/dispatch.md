---
status: active
summary: executes supervised worker dispatch and completion gates
---

# Supervised dispatch wrapper

`scripts/dispatch` runs the checked and registered worker path. Every live
dispatch records tracker-card selection in its register row; an explicit reason
records a deliberate or measured gap.

The card flags are:

```text
--parent <id>           create a new child card under an open epic
--card <id>             use an existing tracker card and claim no new card
--no-card <reason>      dispatch with no card, recording why
```

When neither `--card` nor `--no-card` is supplied, pass `--parent <id>`. The
wrapper reads `bd show <id> --json` before creating a card and refuses a missing,
non-epic, or closed parent. It reads the contract SHA and worktree path into
the new card's notes, creates the child with `bd create --parent <id>`, and
claims the child with `bd update <id> --claim`. A claim failure retains the
created id with `card_reason: claim failed`; card creation failures record the
specific failure reason. `--check-only` validates an explicit parent and does
not create or claim a card.

A follow-up dispatched with `--terminal <pane>` and no card flag or parent
reuses the newest open card recorded for that pane. It records the
orchestration Task ID in appended notes after task creation. A pane without a
ledger card must use `--parent`, `--card <id>`, or `--no-card <reason>`.

New worker panes launch with `BEADS_ACTOR=worker-<runtime>-<orchestration-task>`.
Codex receives the same value through its measured
`shell_environment_policy.set.BEADS_ACTOR` configuration. The prepared prompt
also tells every worker to export the value in each shell before running `bd`.
`scripts/dispatch` puts `XERJ_DISABLE_FEEDBACK=true` on every worker launch; the machine-wide setting belongs in the user's own shell environment file for whatever shell they use, and an Orca plugin with an `agent.launch.before` hook covers Orca agent launches.

Dispatch and post-merge tracker writes use one dispatcher actor. Set
`tracker_dispatch_actor` in `config/instance-runtime.json` to a value matching
`[A-Za-z0-9._-]+`; the default is `dispatch`. Optional
`tracker_dispatch_actor_aliases` lists previous dispatcher actors eligible for
one migration retry when a card is held by one of those actors. The current
git-user fallback is read with `git config --get user.name`, and every tracker
write carries the configured dispatcher actor, except a migration retry uses
the eligible legacy holder. A worker's per-task
`BEADS_ACTOR` remains scoped to worker shells.

The prepared prompt includes `Tracker card: <id>` (or `none`) after the
contract and standing-rule material, so a worker can retain the association
through context compaction. The register milestone names the same card; the
ledger is the source of truth for later reconciliation.

After a merged pull request, `scripts/pr-done` closes every distinct card whose
ledger records both the pull request's head branch and the measured Git common
directory for the repository when no `--card` override is supplied. Already
closed cards are skipped. A branch without a matching ledger card is reported
and cleanup still succeeds.

## Required infrastructure for workers (#317 stage 2)

Every Claude and Codex worker gets the required-infra MCP server(s) pinned once in `templates/mcp-servers.json`
(`code-review-graph`, currently). A Claude worker gets them through `--mcp-config <that file>`, placed before the per-task
`--settings` flag so it is not swallowed as that flag's argument; this reads straight from `MCP_SERVERS_CONFIG`
(`DISPATCH_MCP_SERVERS_CONFIG` overrides it) rather than through the worktree's own `.mcp.json`, so a worker
never hits the untrusted-project-config approval prompt that auto-discovery would raise. A Codex worker gets
the same server(s) through one `-c mcp_servers.<name>={command=...,args=[...]}` inline TOML override per
server (`codex_mcp_servers_args`), built from the same JSON file; neither route writes anything to the
worker's own `config.toml` or `.mcp.json`, so it does not persist past that one launch. The matching
master-side wiring — the workspace-root `.mcp.json` merge, `enabledMcpjsonServers`, and multi-repo
registration — is onboarding's job (`08-settings-and-skills.md` Step 7), not this wrapper's.

## End of a round (#289, #464)

**Report bodies.** Every brief ends its reporting rules with one line telling the
worker to send `worker_done`, escalation and any long message with
`--body-file <path>` (or `--body-file -` with a quoted heredoc), and `ask` text
with single quotes. A `--body "..."` argument runs each backticked span as a
command in the worker's shell, so the commit, branch or token inside it never
reaches you. `orca orchestration send` takes `--body-file`; `ask` has only
`--question` (checked with `--help`, 2026-12-08). The delivered body is still
untouched by this change: a report that names a commit with no hash is the sign
to look for.

**Main checkout.** A worker belongs in its own worktree, yet open-PR code has
reached a repository's main checkout during a round (#289). Right after
it injects the brief, `scripts/dispatch` snapshots the main checkout of the
worker's repository, derived from git (a `--terminal` launch without
`--worktree` uses the terminal's own worktree): every dirty or untracked file,
one per line, with a content hash, in
`$STATE_DIR/main-checkout-baseline/<dispatch-id>`. `scripts/inbox-drain` calls
`dispatch --ledger-event worker_done --dispatch-id <id>` once for each
`worker_done` message it reads whose payload names a dispatch id; the same call
by hand records a round that did not come through the drain:

```sh
DISPATCH_ID=<dispatch-id>
DISPATCH_SCRIPT=<ops-repo>/scripts/dispatch
"$DISPATCH_SCRIPT" --ledger-event worker_done --dispatch-id "$DISPATCH_ID"
```

That is an endpoint check: it snapshots the dirty and untracked files of the
main checkout again and names every path whose status or content differs from
the launch snapshot, appeared or disappeared (a rewritten file that was already
dirty counts; so does a new file in an already untracked directory). A change
to a path that was clean at launch and is committed during the round leaves
both snapshots clean and is not named; a path that was dirty at launch and is
committed during the round is named, because it drops out of the end snapshot. It
prints `WARNING: main checkout changed during dispatch <id>`
with up to ten paths on stderr, keeps them in the ledger row as
`main_checkout_changed`, sets `main_checkout_check` to `ok`, and removes the
spent baseline. Git is run with `--no-optional-locks`, so reading the main
checkout never refreshes its index. When the check cannot run it says so:
`main checkout check skipped` on stderr and `main_checkout_check:
"skipped:<reason>"` in the row. A launch that could not take a baseline (a
worker inside the main checkout, no resolvable worktree) gives its specific
reason on the launch's stderr; the round-end row then says only
`skipped:no baseline recorded for this dispatch`. Files are hashed in one
`git hash-object --stdin-paths` process, and past 500 dirty or untracked paths
the snapshot is not taken: the check records `main_checkout_check:
"skipped:<n> paths over cap 500"` and prints one line, at launch or at the
event, whichever sees the count. An unreadable status at the event counts as
changed; at launch it is reported as an unavailable baseline. The event is
idempotent: a second `worker_done` for a dispatch already holding one appends
and settles nothing and prints that it was already recorded, and a `reap` after
a `worker_done` reports `main_checkout_check: "already-ran"` instead of a skip.
The check, the settle and the append run under one ledger lock hold, so
simultaneous callers for one dispatch leave one row and one settle. A
`worker_done` whose settle failed is recorded with `"settle_failed":true`,
prints the gate's original exit status and the reported status 4, exits 4,
and remains retryable: a retry settles and records again, and the baseline is kept for it, so the retry's
row carries the real main checkout check. A `worker_done` that finds its row already recorded
drops any baseline still on disk, so a crash between the append and the drop strands nothing. `scripts/inbox-drain`
gives each call 120 s (a healthy call takes a few seconds), stops the call's
whole process group on a timeout, and prints one line. The drain exits 2 when
any ledger call fails, times out or exits nonzero (exit 4 included) and when a
`worker_done` carries no dispatch id; 3 when `orca orchestration check` exits
nonzero, Orca's own 2 and 124 included. After SIGINT, SIGTERM or SIGHUP, it reaps
the Orca and ledger child process groups, restores the default signal action
and re-raises the signal. A shell reports 130, 143 or 129; callers that inspect
signal death see the signal itself (exit table in `worker-wait.md`). An
`INBOX_DRAIN_DISPATCH_TIMEOUT` that is not a positive number falls back to
120 s with one stderr line; the raw response is still
saved. Restore a stray file only after saving the patch.

## Abandoning a dispatch, and accepting output outside git

To abandon a dispatch, do these steps in order as one step and record each on the card (a `--no-card` dispatch opted out of the tracker when it was made and has no card: write each step into the Orca task's `--result` text instead, one entry per step, separated by `; `, on one line; each `task-update --result` replaces the previous text, so each one resends every entry so far, and once the last step is confirmed repeat the `task-update` with `--status completed` and the full text, which still starts with `Cancelled: <reason>`): fence the worker with `orca orchestration worker-abandon --dispatch <dispatch-id>`, run `orca orchestration task-update --id <task-id> --status completed --result "Cancelled: <reason>"`, close the pane, confirm `orca orchestration worker-show --dispatch <dispatch-id>` reads `exited` (it reads `exited` only after the pane is closed; if it reads `unverifiable`, read the pane, as [worker-wait](worker-wait.md) says for a dead worker), then re-read the task with `orca orchestration task-list --status completed` to confirm it still reads `completed`, because the fence can move a task back to `blocked`. Closing the pane alone ends only its process; the session file and the task stay, so a later session backfill can resume them. Orca's own help suggests `--status failed --result cancelled`; this template closes the task as `completed` with a result that starts with `Cancelled:` so a later reader does not mistake an abandoned task for an error, and a result starts with `Finished:` only when the work finished.

When an accepted output lives outside git, record each file's byte size and sha256 (`shasum -a 256`) on the card, or, for a `--no-card` dispatch, in the Orca task's `--result` text with `task-update`, one entry per file, separated by `; `, on one line; each `task-update --result` replaces the previous text, so each one resends every entry so far; the text starts with `Finished:` when the work finished.

## Owner memories on a gate-changing contract (mgm-2m2k)

The match looks for a gate word (gate, gating, block, refuse, stop, deny, reject, in any inflected form; a gate word joined to another word by `-` or `/`, such as `write-gate` or `block/refuse`, does not count) in the paragraphs of the contract text, leaving out the front matter, the `Runtime reason:` line and the "Gates and egress" section; it does not look at contract diffs. When it finds one, `scripts/dispatch` prints up to 5 lines `owner memory on this gate: <absolute memory dir>/<file stem>.md: <description>` to the master and appends the same lines to the worker's brief under "Owner memories on this change's subject", so the worker reads those memories before changing a gate and each path opens from its worktree; only memories that are not superseded are candidates, quoted or not; a name the contract already quotes is marked `(quoted)` and listed first, whatever its shared-word count. Any other memory is listed when it shares at least 6 content words with those paragraphs (4+ letters, trailing `s` dropped, a fixed list of function words never counted); when more than 5 match, the master sees one extra `... and N more` line, which does not enter the brief. The lines are facts from `memory/` frontmatter, never a refusal or a delay. A contract that holds a gate word also gets one `note:` line per detected problem, never a block, when `memory/` is missing, cannot be listed, holds at least one `*.md` file (other than the index) without a `name:` in a closed front matter (keys count only before the first blank line, and the first value of a key wins), even beside usable ones (the note gives the count), or holds unreadable files or entries named `*.md` that are not regular files (a FIFO, socket, directory or symlink, counted and never opened). A contract that cannot be read gets one `note:` line before any gate check, gate word or not. A matcher that fails prints one `note: gate memory match failed (exit <n>): <last stderr line>; brief unchanged` line and the dispatch goes on (`scripts/lib/gate_memory_match.py`, proof in `scripts/test-dispatch-gate-memory.sh`). An install whose `memory/` directory does not exist gets one `note:` line and an unchanged brief.

## Failed launch and rejected model

A failure between `task-create` and a successful inject cancels the Orca task, releases the tracker claim and closes a terminal this run created, except for the two stops that wait on the owner (the hooks-review report and the cloud-memory dialog below), which keep their pane open; a reused `--terminal` pane is never closed. The hooks-review report keeps its pane open so the owner can trust the hooks there. Claude Code's first-run dialog "Turn on cloud memory for local sessions?" stops a claude dispatch before inject with exit 3, cancels the task, releases the claim and keeps the pane open, like the hooks-review report; dispatch never answers the dialog and never writes a setting that answers or hides it. The title is searched as a whole line (boxed or unboxed, ANSI residue ignored) in the whole 40-line read, because a tall dialog can put it more than 8 lines above the bottom; it does not count when the last 8 lines show a running turn (`esc to interrupt`) or a prepared prompt. The pre-inject stop reads the pane once, and that one read serves both the dialog check and the pre-inject pane class, so a failed read is not retried into a different answer. No title line is excused because the spec or contract spells it out, before inject or after: only a running turn or a prepared prompt anywhere in the last 8 lines excludes it, so for a claude pane before inject a whole-line title is reported as the dialog unless those last 8 lines hold one of them; after inject a limit or approval marker in the last 8 lines is reported first, and a runtime other than claude gets the generic hook/trust report. The border strip runs in the C locale, so a read with an invalid UTF-8 byte above the dialog still stops. The shared pane classifier reports a matching limit or approval marker in the last 8 lines first; the pre-inject stop does not apply that ordering. Choose "Not now" in the pane, then dispatch again with `--terminal <handle>` plus the original `--card`, `--parent` or `--no-card` choice (the printed step fills it in, and names the card already opened under `--parent` as `--card <id>`). If that pane cannot be read before inject, dispatch prints one warning and continues. After inject a dialog is reported by name, with the same by-hand step and exit 5, only when a pane read classified the run, and it is reported from that read's text, so a failed later read does not hide it. With Orca `turn_started` no delivery-classifying pane read occurs (dispatch still reads a created claude pane for model rejection, and that read does not report the dialog), and a dialog that appears after the classifying read is not seen; the pane is already linked to its card then, so a `--parent` choice is left out of that retry. A missing or non-executable hooks-review report tool is an ordinary failure and closes the created pane.

An unoffered model only warns. When the CLI then rejects it, the pane read after inject, which dispatch takes only for a pane this run created (a rejection in a reused `--terminal` pane is not cleaned up, so the operator handles it by hand), reports `delivery FAILED · <runtime> rejected model <id>`, fences the worker (`orca orchestration worker-abandon`), cancels the task, closes the pane, releases the claim and exits 5. A failed fence prints `worker could not be fenced`, and the task is cancelled and the pane closed anyway. A failed cancel prints `task <id> could not be cancelled`, and the cleanup still closes the pane and releases the claim, so the task stays open in Orca: cancel it by hand the way dispatch does (it adds `--from <handle>` when `DISPATCH_FROM_TERMINAL` names a sender terminal, so add yours the same way), `orca orchestration task-update [--from <handle>] --id <id> --status completed --result "Cancelled: dispatch failed: <reason>"`, then confirm it with `task-list --status completed`. The rejection wording is matched only in the last 8 lines of that read. The cleanup is skipped when those lines show a turn running or an approval-prompt marker, or when the dispatch status, read again at that moment, is `completed`. It does not run the post-checks of the abandon procedure (re-read the task with `task-list --status completed`, confirm `worker-show` reads `exited`), so verify both by hand when it matters. The rejection wording lives in the `# model-rejected` lines of `scripts/approval-prompt-markers.txt`.

## Unverified delivery

When delivery reads `class=unknown`, `scripts/dispatch` reads `projection.stage.activity` once with `orca orchestration worker-show --dispatch <id> --json --full`. An activity of `working` or `done` keeps the `delivery UNVERIFIED` warning and exit 0. Any other activity, including `idle` after a short finished turn, exits 5 through the report-and-keep path (the worker is live, so the tracker claim is kept and the pane stays open) with `reason=delivery-unverified-no-turn`; an unreadable activity uses `reason=delivery-stage-unreadable`. The delivery line and the `dispatch_launched` ledger finding carry the reason. The pane stays open: read it before any re-dispatch, because a second inject could deliver the brief twice if the first arrives late. Model identity warnings are separate from this delivery check.

## Resume before re-dispatch

When a worker exits abnormally, inspect the dispatch ledger row for its
`worktree_selector` and `agent_session_id`. Find the recorded session with
`agent_session_id` or `job_id` as the search query. Set one variable for each
value before searching, then check the index and search by the recorded session
id, or by the dispatch id when the session id is unavailable:

```sh
DISPATCH_ID=<old-dispatch-id>
WORKTREE_SELECTOR=<recorded-worktree-selector>
WORKTREE_PATH=<recorded-worktree-path-or-empty>
SESSION_ID=<recorded-agent-session-id-or-empty>
SEARCH_QUERY="${SESSION_ID:-$DISPATCH_ID}"
DISPATCH_SCRIPT=<ops-repo>/scripts/dispatch
INDEX_STATUS=$(orca search --index-status --json)
INDEX_ENABLED=$(printf '%s' "$INDEX_STATUS" | jq -r '.result.enabled // false')
if [ "$INDEX_ENABLED" != true ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason index-disabled
  exit 1
fi
# Antigravity search results carry cwd=null. A recorded session id is the
# authoritative match and must not be narrowed by the path filter; only the
# no-recorded-id fallback uses selector/path matching.
search_resume() {
  if [ -z "$SESSION_ID" ] && [ -n "$WORKTREE_PATH" ]; then
    orca search "$SEARCH_QUERY" --scope conversation --sort newest --limit 50 \
      --path "$WORKTREE_PATH" --json
  else
    orca search "$SEARCH_QUERY" --scope conversation --sort newest --limit 50 --json
  fi
}
if ! SEARCH_RESULT=$(search_resume); then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason search-failed
  exit 1
fi
if [ -n "$SESSION_ID" ]; then
  SESSION_HIT=$(printf '%s' "$SEARCH_RESULT" | jq -e --arg session "$SESSION_ID" '
    [ .result.hits[]? | select(
        (.sessionId // .session_id // .conversationId // .conversation_id // "") == $session
      )
    ] | if length == 1 then .[0] else empty end') || {
    "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
      --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
      --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
      --result failed --reason no-recorded-session-match
    exit 1
  }
else
  SESSION_HIT=$(printf '%s' "$SEARCH_RESULT" | jq -e --arg selector "$WORKTREE_SELECTOR" \
    --arg path "$WORKTREE_PATH" '
    [ .result.hits[]? | select(
        ($path != "" and (.cwd // "") == $path) or
        ($selector != "" and (.worktree // .worktreeSelector // "") == $selector)
      )
    ] | if length == 1 then .[0] else empty end') || {
    "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
      --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
      --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
      --result failed --reason no-single-worktree-matched-session
    exit 1
  }
fi
if [ -z "$SESSION_HIT" ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason no-session-hit
  exit 1
fi
# A selector/path search can find a session without a ledger session id. The
# selected hit carries the id as data; do not recover it by parsing a command.
if [ -z "$SESSION_ID" ]; then
  SESSION_ID=$(printf '%s' "$SESSION_HIT" | jq -r '.sessionId // .session_id // .conversationId // .conversation_id // empty')
fi
if [ -z "$SESSION_ID" ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason resume-session-id-missing
  exit 1
fi
RESUME_COMMAND=$(printf '%s' "$SESSION_HIT" | jq -r '.resumeCommand // empty')
if [ -z "$RESUME_COMMAND" ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason resume-command-missing
  exit 1
fi
# The recorded command is input data only. The wrapper strictly checks its
# session id and optional working directory, then composes a fresh command from
# the selected session fields and its dispatch-owned settings file. No recorded
# executable path, environment assignment, or unapproved flag is submitted.
REATTACHED_COMMAND=$("$DISPATCH_SCRIPT" --resume-reattach-settings \
  --resume-command "$RESUME_COMMAND" --dispatch-id "$DISPATCH_ID" \
  --session-id "$SESSION_ID" --worktree-path "$WORKTREE_PATH") || {
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason resume-command-reattach-refused
  exit 1
}
RESUME_COMMAND="$REATTACHED_COMMAND"
# Open a shell pane in the measured worktree and submit the verified command
# there. The master shell never changes directory and never executes the
# resume command itself.
if [ -z "$WORKTREE_SELECTOR" ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason worktree-selector-missing
  exit 1
fi
RESUME_TERMINAL_RAW=$(orca terminal create --worktree "$WORKTREE_SELECTOR" \
  --command "${SHELL:-sh}" --json) || {
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason resume-terminal-create-failed
  exit 1
}
RESUME_TERMINAL=$(printf '%s' "$RESUME_TERMINAL_RAW" | jq -r \
  '.result.terminal.handle // .result.terminalHandle // .result.handle // .terminalHandle // .handle // empty')
if [ -z "$RESUME_TERMINAL" ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason resume-terminal-handle-missing
  exit 1
fi
RESUME_SEND=$(orca terminal send --terminal "$RESUME_TERMINAL" \
  --text "$RESUME_COMMAND" --enter --wait-submit 10 --json) || {
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason resume-command-submit-failed
  exit 1
}
RESUME_STAGE=$(printf '%s' "$RESUME_SEND" | jq -r '
  .result.send.prompt.stages // .result.prompt.stages // [] |
  if index("turn_started") then "turn_started"
  elif index("input_accepted") then "input_accepted"
  else "unknown" end')
if [ "$RESUME_STAGE" != turn_started ]; then
  "$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
    --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
    --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
    --result failed --reason "resume-turn-not-observed:$RESUME_STAGE"
  exit 1
fi
"$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
  --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
  --session-id "$SESSION_ID" --search-query "$SEARCH_QUERY" \
  --result resumed
```

If the index is disabled, the search fails, or there is no matching hit, record
`resume_attempt` with `resume_result=failed` and the measured reason. A recorded
session id is matched directly, including Antigravity results whose `cwd` is
null; only a missing recorded id falls back to selector/path matching. The
index and search output are data, so do not submit a command until its
`resumeCommand` belongs to the selected session, and until
`--resume-reattach-settings` has strictly matched the recorded session id and
working directory, then composed a new Claude command with the dispatch-owned
settings file. A non-Claude resume command is refused with a named reason and a
non-zero status because this writer composes only Claude commands. Any refusal
means the resume command could not be verified or its guard could not be
regenerated, which is itself a failed resume (`resume-command-reattach-refused`),
never a bare-command fallback. The supported writer is the
dispatch wrapper:

```sh
"$DISPATCH_SCRIPT" --ledger-event resume_attempt --dispatch-id "$DISPATCH_ID" \
  --worktree "$WORKTREE_SELECTOR" --worktree-path "$WORKTREE_PATH" \
  --session-id "$SESSION_ID" \
  --search-query "$SEARCH_QUERY" --result resumed
```

For a failed attempt, use `--result failed --reason <measured-reason>`. A
session that will be reused stays asleep until its resume command is ready;
closing its pane removes the resume record. Re-dispatch the same contract only
after the resume command fails, and before starting the new dispatch record
`redispatched_after_resume_failure` with the failure reason:

```sh
"$DISPATCH_SCRIPT" --ledger-event redispatched_after_resume_failure \
  --dispatch-id "$DISPATCH_ID" --worktree "$WORKTREE_SELECTOR" \
  --worktree-path "$WORKTREE_PATH" \
  --session-id "$SESSION_ID" --reason "$RESUME_FAILURE"
```

The event shape is append-only JSONL: `kind`, `job_id`, `ts`, and the event
fields (`resume_result`, `resume_query`, `failure_reason`,
`worktree_selector`, `worktree_path`, and `agent_session_id`) are written under
the dispatch ledger lock. The Orca CLI skill is the first routing point for
terminal close, session search, and resume operations.
