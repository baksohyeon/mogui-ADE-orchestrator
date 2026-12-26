# Standing rules

Ten named rule blocks, each a `## <name>` heading. A contract's front matter
may name any subset of these under `standing_rules: [...]`; `scripts/dispatch`
reads the named blocks and appends their text to the dispatched spec, so a
worker receives the rule as part of its own task text instead of needing a
human to paste it in by hand. A seat may add further blocks in the overlay
`config/standing-rules.overlay.md`, which this file ships none of. This file
refreshes on every template re-stamp; the overlay, in the instance-owned
`config/` directory, never does.

`mail-before-done`, `required-infra`, and `merge-ready-before-done` are the
three exceptions to "named under `standing_rules`": `scripts/dispatch`
appends all three to every brief whether or not a contract's front matter
names them, the same way it always appends the worker token budget line
below the standing-rule blocks. Naming one explicitly in `standing_rules` is
harmless (the gate accepts it as a known block, same as the others) but has
no further effect, since the wrapper was going to add it anyway.
A fourth, `worker-shell`, ships the same way but only to a Claude brief, the
runtime whose write-root guard it describes.

## headless

You are headless. Do not background any command, do not use any
background-task facility, never start a watch and end your turn. Poll in the
foreground with a bounded loop.

## headless-browser-first

When checking a web page, use Orca's embedded browser first with `orca tab create`,
`orca snapshot`, `orca screenshot`, and page actions such as `orca click` or
`orca fill`. If that does not cover the check, use a headless Chrome screenshot
or an already-installed Playwright, and use `curl` for plain HTTP or HTML
structure. Use Computer Use or drive the owner's browser only when the work
requires a visible GUI these options cannot cover; ask the coordinator first and
name why.

## ack-token

The worker types the acknowledgement token bare in its completion message. The
token never appears in a commit, a pull request body, or a review reply.

## mail-before-done

Before `worker_done`, run `orca orchestration check` in a loop, up to 10
calls. Its default call returns and marks handled only the oldest unread
FIFO batch (`orca orchestration check --help`), so a single call can leave
newer mail unread. Apply each returned batch before reporting, or say in
the completion message why not, and keep calling until one returns no
mail. Stop at 10 calls even if mail remains and name that cap in the
completion message. If a check itself fails, name the failed check and
its error text in the completion message.

End the completion message with one line that starts with `Not done:`. Name each
requested part or check that you did not do, did not finish, or did not see the
result of. Write `Not done: none` when there is nothing to name.

## merge-ready-before-done

Skip this block if your task does not end in a pull request (a direct-to-`main` land, for
example). Otherwise, before `worker_done`: run an independent review pass over your own diff (a
review subagent or skill, never your own unverified opinion of it). Then run
`scripts/merge-ready --repo <owner/name> --pr <n>` on your own PR, adding `--contract <file>`
whenever this task delivered one (omit it only for a contractless task), and quote its one summary
line in your completion message. Exit `0` means the GitHub-state measurements passed; the command
does not attest to the master's independent review or separate head-tarball test. Before merging,
the master completes those separate steps and runs `gh pr merge --match-head-commit <sha>` with the
full head sha printed in the summary line. Exit `1` means fix the readiness failure named by the
summary and rerun. Exit `2` means stop and ask the coordinator rather than merge or keep iterating;
it is not yours to resolve by guessing. The ops repository's own
`docs/runbooks/merge-ready.md` (the checkout holding this rule's own `rules/` directory, not the
product repository you are dispatched into) has the exit codes and the separate master-step
procedure.
The command reads GitHub state and the checked-in gate configuration, and it does not execute
pull-request code.

## placement

The first action reports three lines and no absolute path: `in_expected_worktree:
yes|no`, `is_master_checkout: yes|no` (yes stops the task), and `branch: <git
branch --show-current>` next to the base sha the dispatching contract states.

## voice

Everything on the pull request is written in English, in the same voice in
every reply and commit message. Keep the PR body current with the branch as
it stands now. Point at the code line and include a concrete replacement a
reviewer can take as written. Write courteous, humble, and collaborative,
like a colleague who expects to be wrong sometimes. Fault the interface, the
system, or the architecture, never the person or the bot that read what was
there to be misread. State the kept option on its own, without first naming
the one left behind. No long dash anywhere, no stock opening line that
praises, flags, or pivots before the point lands, and no absolute home path
or username anywhere. The longer maintainer reference is
`docs/runbooks/review-voice.md`, beside this `rules/` directory in the template
tree and at the same relative path from an installed operations root.

## pr-house

Titles follow `<type>: <lowercase description>`, `<type>` one of feat, fix,
docs, refactor, test, chore, perf, or ci. The assignee is set at creation,
never after. The body fills every section the repository's pull request
template names, including the four narrative ones: Problem, Why this
approach, What this changes, Expected effect, plus a provenance line. A
review-bot thread gets a reply inside the thread and a resolve; a silent
batch resolve is never acceptable.

## required-infra

required-tool: bd runtimes=codex,claude,cursor,agy,grok,gemini,opencode,openclaude

Orca, beads, `ctx`, and code-review-graph are workspace infrastructure.
Prefer code-review-graph's tools (impact, cross-repo search) over reading
whole files with `rg` when a graph query answers the same question. Use
`bd` for tracking instead of ad hoc notes. Use `ctx` for questions about
past sessions instead of re-deriving them from transcripts. `bd` is the one tool `scripts/dispatch` checks on the master's PATH before a launch (the `required-tool:` line above). `ctx` is
useful, not launch-blocking, so an installation without it is not refused.
If `ctx`, or any other tool, is missing, disabled, or unreachable, say so
plainly in the completion message rather than working around its absence
silently.

Per runtime: `bd` and `ctx` are expected to work normally for claude,
cursor, agy, grok, gemini, opencode and openclaude workers, which share this host's
filesystem with no extra sandbox. Under a codex worker's workspace-write
sandbox, `bd` and `ctx` commonly cannot open their own lock files (the
beads Dolt `LOCK`, `ctx`'s read-lock coordinator; measured 2026-12-04:
"operation not permitted"), so treat them there as master-side tools and
report that in the completion message instead of treating a contract
clause naming them as silently unmet; the `required-tool:` line above still
checks codex for bd's binary presence on the master's own host, which is
measurable the same way regardless of runtime, but cannot measure the
sandbox's own lock-file gap. `code-review-graph` is unaffected on every
runtime measured so far. A contract that wants a skill's rules enforced in
a runtime whose session does not load skills by name should pass that
skill file's own path in the brief instead (`~/`-relative or
workspace-relative, never `/Users/<user>/`, so redaction does not fail the
contract closed).

## worker-shell

A guard checks every shell command and file edit against one write root, your
worktree. Reading is free everywhere.

- Write logs, copies, temporary files, proof copies and experiments to
  `.review/scratch/` in the worktree. `/tmp` and `/private/tmp` are outside
  the write root.
- Change files with the Edit or Write tool, whose target the guard checks
  against the write root. For a bulk change, write a script to
  `.review/scratch/` with the Write tool and run it.
- Stay in the worktree. The guard refuses a `cd` that leaves it, such as
  `cd ../../docs && cat a.md`, even though the command only reads. Read
  another checkout with `git -C <path>` or an absolute path in the command
  itself: `cat /full/path/docs/a.md`.
- Write paths out in full. A redirection or `mkdir` whose target the guard
  cannot resolve, such as `echo x > $UNSET/out.txt`, is refused.
- When the shell is zsh, quote globs, `[ ]` and `?` in arguments; an
  unmatched glob stops the command, and an unquoted variable does not split.
