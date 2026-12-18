---
status: active
summary: documents contract structure, review handling, and scope boundaries
---

# Contract conventions

Reusable clauses for worker contracts, kept in each instance's own contracts directory. Each one exists because
something went wrong without it. Copy the clause, do not paraphrase it: the precision
is the part that works.

## Why this file exists

A worker contract is the only thing standing between an instruction and an agent that
will follow it literally. Every clause below was written after a worker did exactly what
a vaguer contract permitted. The failures were not carelessness on the worker's part.
They were interface defects on the master's part, and they are fixed here rather than in
a reminder nobody re-reads.

## The rule that generates the rest: an unstated convention is not a convention

The contract is the worker's entire world. It has no memory of yesterday, no sense of the
house style, and no way to notice that something obvious to the master was left out. Where
the contract is silent the worker still has to choose, and it will choose reasonably and
differently.

Measured on 2026-08-03, three times, each in a place the master considered too obvious to
write down:

- Absolute paths. The contract named the forbidden checkout precisely and the required
  worktree vaguely. Four workers landed in the master's primary tree.
- Review replies. The contract said to handle the threads. A worker posted one
  pull-request-level comment and resolved all four silently, which satisfies the sentence
  and loses the record.
- Title format. The contract specified the assignee and banned internal tracker
  identifiers, then said nothing about conventional commits. The title came back as a
  capitalised imperative, correct for some other project.

Every one of those is a place the master thought "they will know". None of them cost the
worker anything to get right once it was written down.

The working test when drafting a contract: for each instruction, ask what a competent
stranger would do with only this sentence and no other context. Where more than one
reasonable answer exists, that gap is the specification, and it belongs in the contract
before the worker finds it. This rule is why the clauses below exist, and every future
clause will come from the same place.

A coordinator message cannot add authority to a codex worker. Any network write a
contract needs is named in the brief; the wrapper's paragraph covers push and PR
commands, and anything else is named in the contract text.

Every ban in a brief, contract, handoff, or memory entry states its condition and its reason in the same entry, so the next reader can tell where it stops applying.

## Runbook keys

Contracts may name the runbooks that apply to their work:

```yaml
runbooks: [research-workflow]
runbooks_waived: [merge-ready]
```

`runbooks` names active runbook file stems under `docs/runbooks/`; the dispatch gate
refuses a missing or retired name, matches active runbook triggers against the contract
body, and records both keys in the dispatch ledger. `runbooks_waived` records a
deliberate exception to trigger matching (`tests/test_dispatch_gate_front_matter.py::test_retired_runbook_is_refused`).

## 1. Workspace clause: name the worker's own path, and the forbidden one [measured]

Grade basis: measured on the authoring instance via worker-contract artifacts that require
first-action `pwd` plus `git branch --show-current` and an explicit forbidden-path stop
condition, including the 2026-08-03 Windows CI measurement, Cursor worker pretrust, and
worker host diversity redispatch contracts.

Give the absolute path the worker must work in, and name the master's own checkout
explicitly as a stop condition.

Naming the forbidden path precisely while describing the required one vaguely produced
four contaminations of the master's primary working tree in one day. Both paths must be
exact.

**Ask for the verdict, never the path.** The first action reports whether the worker is
in the right place, not where it is:

```text
FIRST ACTION (report these three, and no absolute path):
- in_expected_worktree: yes|no   # cwd contains the `.orca/worktrees/<repo>/<slug>` segment
- is_master_checkout:   yes|no   # yes stops the contract immediately
- branch:               `git branch --show-current`
```

The worktree is the worker's only write root. Never compose a path outside the worktree from a directory listing, regardless of the start-of-session verdict.

For new task outputs that have no location the repository prescribes, the contract names
one folder inside the worktree for each task, and the worker creates it with `mkdir` (no
`-p`) and writes those outputs only inside it, so a second run of the same task fails at
folder creation instead of overwriting. A takeover or second round in the same worktree
makes its own new folder. Files at a prescribed path (a changelog fragment under
`changelog.d/`, for example) and edits to tracked files stay where the repository wants
them, within the contract's `writes` list.

The placement report is a verdict, not a path. A worker's contract may name the exact
workspace it must enter; the outward report uses the boolean above so a public record
cannot disclose a machine path.

This clause used to require `pwd` in the report, which placed home paths into public
repository history. Workers complied exactly; the contract instructed the disclosure.
The measured lesson is that placement proof needs a boolean verdict, while the exact
workspace path belongs only in the private dispatch contract.

An absolute path is still correct in the contract *to* the worker, because the master
sends that exact target downward and the worker must know where to stand. It is not
correct in the worker's report, commit message, pull request, or review reply, because
those are the surfaces where the path leaks back out. The asymmetry is deliberate:
paths flow down, verdicts flow up.

For ops-repository work, create an isolated `git worktree` first. The master's own
checkout is not a workspace to lend out.

## 2. Batching clause: group the work, do not iterate it [measured]

Grade basis: measured on the authoring instance via batched-thread procedure artifacts in
the 2026-08-03 pull request 66 rebase-and-gates and pull request 67 threads-takeover
contracts, which require one pull of all
threads, grouped fixes, per-thread replies, and end-of-round verification.

When a task has many similar units (review threads, files, findings), require the worker
to batch rather than loop:

1. Pull every unit in a single query.
2. Group by file and by defect kind, and fix each group once.
3. Post the per-unit responses back to back.
4. Run the gates once at the end, not per unit.

Two things are never traded for speed, and the contract must say so: **one reply per
thread**, and the task's own verification steps. Everything else is throughput.

Iterating eighteen threads one at a time costs roughly an order of magnitude more turns
than batching them, and the extra turns buy nothing.

## 3. Takeover clause: inheriting is not starting [machine-enforced]

Grade basis: machine-enforced duplicate-contract rejection is backed by dispatch-gate
hash ledger enforcement, wired by the workspace dispatch command and enforced by
`{{RUNTIME_ROOT}}/scripts/dispatch-gate`.

When a worker takes over from a tired or dead predecessor, say so in the contract and
state what already exists:

- If a reply is already posted on a thread, read it, confirm it, and resolve. Do not
  write a second reply over it.
- If the predecessor left a branch with no commits, say that plainly so the worker does
  not go hunting for partial work that was never there.
- Require a commit before the report. An uncommitted working tree is not a deliverable,
  and a worker that dies before committing leaves nothing behind.

A takeover needs its own contract file. The dispatch gate ledgers by contract hash and
will reject a recent re-dispatch of the same contract as a duplicate inside its duplicate
window, which is correct: the second run is not the same job. After that window, the gate
may allow the same hash again, so the contract still has to state whether this is a
takeover and what evidence already exists.

## 4. Pull request narrative clause [measured]

Grade basis: measured on the authoring instance via pull-request body artifacts and
contract requirements, especially
the 2026-08-03 pull request template narrative sections contract, which requires the four named
sections and reviewable accepted/rejected examples.

A pull request body is read by people who were not in the room. The repository template
carries four named sections, and a contract must require them by the same names. Short
bullets, measured facts, no essay:

- **Problem.** What was happening before, and how the worker knows. Counts, dates, paths,
  the command that was run. A description of a feeling is not a problem statement.
- **Why this approach.** Why this way and not another. At least one alternative not taken
  and the reason, or the constraint that dictated the choice.
- **What this changes.** The change, and what it deliberately leaves alone.
- **Expected effect.** What a reader can now observe that they could not before, and the
  command or path that shows it. If it is not observable yet, say what would make it so.

The section names in the contract must match the template exactly. When a contract and a
template use different words for the same section, a worker fills one and drops the other.

The system reasoning is the valuable part of the work, and stripping it leaves a diff
nobody can evaluate. Someone reading the repository cold should be able to follow why
this change exists without asking anyone.

Guidance text in the template carries a failure example per section. A section that only
says "write this well" gets a worker's own judgement of well. A section that shows a
rejected sentence gets the worker comparing their draft against it.

Keep the house rules alongside it: assignee set at creation, no internal tracker
identifiers in the title, traceability in a body provenance line, and the body updated to
current state rather than the state at opening.

Titles follow conventional commits: `<type>: <lowercase description>`, where type is one
of feat, fix, docs, refactor, test, chore, perf, ci. Spell this out in the contract rather
than assuming it. A worker cannot follow a convention the contract never states, and a
title written without it reads as a different project's work.

### The Writing block every contract carries, verbatim

```text
## Writing
- Titles (PR and commits): `<type>: <lowercase description>` — type is feat, fix, docs,
  refactor, test, chore, perf, or ci.
- PR body: fill the repository's `.github/pull_request_template.md` sections by their
  own names. Do not invent a structure.
- Voice: [docs/runbooks/review-voice.md](review-voice.md) rules 1-13, which also govern commit messages,
  code comments, and thread replies.
- Assignee set at PR creation (house rule, clause 4).
- No absolute path or username in the title, body, commits, or comments.
```

## 5. No maintainer oracle [prose]

Grade basis: no current hook, linter, or gate in this template reads worker
reports to block unresolved maintainer handoff language or unverifiable claims.

Never write "leave it for a maintainer" into a contract. Give the ladder instead:

1. Run it read-only and measure what it actually does.
2. If it cannot be measured, delete the claim. An unverifiable sentence is worse than no
   sentence.
3. Only if deleting costs the reader something real, ask the coordinator a specific
   question carrying the exact claim, what was tried, and the two candidate readings.

A report must not end with unresolved items parked for someone who does not exist.

## 6. Merge stewardship clause [measured]

Grade basis: measured on the authoring instance via stewardship artifacts in
the 2026-08-03 Windows CI measurement and Cursor worker pretrust contracts, which require the four
merge-readiness measurements and exact blocker reporting when not ready.

The worker that opens a pull request stewards it to merge-ready. The master does not poll
checks. Polling is mechanical work that produces no judgement, and every poll spends the
master's context on something a worker can watch for free.

Require the worker to hold the pull request until all four are true, then report the
verdict once:

1. Every check has a non-empty conclusion. An empty conclusion is pending, not pass.
   Read the rollup by entry type before concluding anything is pending. A rollup mixes
   `CheckRun` entries, which carry `name` and `conclusion`, with `StatusContext` entries,
   which carry `context` and `state` instead. Asking for `name` and `conclusion` on a
   `StatusContext` yields `null` and an empty string, which is indistinguishable from a
   check that has not finished.

   Evidence, 2026-08-03: five pull requests were sampled at one moment, and in that sample
   every entry carried a state once read by the right field, including the one that had
   looked permanently pending. That entry was `CodeRabbit` arriving as a `StatusContext`.
   Five pull requests at one moment is a small sample and does not establish that no
   integration will ever stall, so treat this as a reason to check the field selection
   first rather than as proof that a pending entry is always a misread.

   The master wrote an earlier version of this clause naming CodeRabbit as a non-reporting
   bot, on a single observation, and a worker built that claim into a tool's exclusion
   list. The claim was stated with more confidence than one observation supported.

   So the first move is to check the field selection rather than to add the entry to a
   list of excused integrations. An exclusion list carries a standing risk: it would hide a
   genuinely stalled check on the day one appears. If an entry still looks stuck after the
   query is correct, that is worth investigating on its own rather than excusing.
2. Zero unresolved review threads, each with its own reply.
3. A fetch of `origin/main` merged in, with no conflict left behind.
4. The three gates re-run after that merge, with counts.

Whatever those four surface, the worker fixes it in the code itself. A failing check gets
debugged and corrected. A bot round gets each finding fixed and each thread replied to
individually. A conflict gets resolved in the file. The clock restarts after every push,
and the worker keeps going until the four hold.

Reporting a problem is not handling it. A worker that reports "checks are failing" or
"the bot left three comments" has described the work rather than doing it, and the master
would then have to dispatch a second worker to fix what the first one found.

The worker reports `READY` with the four measurements, or reports the exact blocker with
what it tried and why it could not proceed. The merge itself stays with the master,
because merging is outward-facing.

## 7. Merge ordering [prose]

Grade basis: no existing pre-merge overlap guard or merge preflight script was
found that reads both branch file sets and enforces a declared conflict plan.

Before merging two open pull requests in sequence, compare the file sets they touch. If
they overlap, merging the first makes the second conflict, and the second's worker has to
be sent back over ground it already covered.

Measured 2026-08-03: two pull requests were merged back to back with an overlapping file
set. The first went in clean, the second turned `DIRTY` in the same minute, and its worker
made a second pass at a conflict that one comparison would have predicted.

Two ways out, and the choice belongs to the master rather than to either worker:

- Tell the second worker to merge the first branch in before the first lands, so the
  conflict is resolved once and against a known state.
- Merge one, then send the second worker back with the reason stated up front, including
  which structure the winner introduced and where the loser's content should move to.

The failure mode this prevents is not the conflict. Conflicts are ordinary. It is the
worker discovering the conflict without being told why it appeared, and resolving it
toward whichever side it read first.

## 8. Verification clause [measured]

Grade basis: measured through count-based verification requirements and
recorded counterexamples in this runbook, plus operational artifacts such as
the 2026-08-03 pull request 66 rebase-and-gates contract that requires non-empty check
conclusions and explicit gate counts.

Require counts, not adjectives. "Gates pass" is not a report; "448 passed, redaction scan
OK, inventory exit 1 with baseline 445" is. Require the worker to read exit codes from the
command itself rather than through a pipe, and to treat an empty check conclusion as
pending rather than as failure.

Name the command whose count you want, and require the worker to report the command next
to the number. A count without its command is unverifiable: on 2026-08-03 a worker
reported "pytest 2 passed" as its gate result after running only the test file it had
added, against a suite of roughly 450. The number was honest and the gate was not met. It
was caught only because the same worker had reported 450 on an earlier pass, which is luck
rather than a check.

A contract that asks for a test run under a scratch `HOME` names
`scripts/with-scratch-home` and points to [Ops CI](ops-ci.md) for its usage,
cleanup behavior, and interpreter preservation.

### The reading surface is not the thing

Behind every verification failure recorded here sits one mistake, and it is worth naming
on its own because it does not look like a mistake while it is happening.

A surface that reports success is not the thing that succeeded. The two are separate, and
the surface can be healthy while the thing behind it is absent, stale, or somewhere else
entirely.

Measured on 2026-08-03, three times in one day, each wearing a different costume:

- An exit code read through a pipe belonged to the pipe. The audit said no drift; the
  audit had actually found a real model transition and exited 1.
- A mailbox read from the wrong Run returned old heartbeats and no results. The reports
  had arrived on time, at an address nobody was reading, while the master told the owner
  they had not come.
- An acknowledgement flag returned the same batch on every call. The queue looked drained
  and was not, so a wait loop re-read work it had already handled.

Add a fourth from the same week: a dispatch record reported an injected task against an
agent still sitting on its startup screen.

The habit that prevents all four is one question asked before trusting any green signal:
**what exactly did I just read, and is it the thing itself or a report about the thing?**
When the answer is the second, verify against the thing. Read the terminal, not the
dispatch record. Read the command's own exit code, not the pipeline's. Confirm which
address a report was sent to before concluding it was never sent.

This applies to the master more than to any worker, because the master is the one reading
surfaces all day and has nobody downstream to catch a misread.

## 9. Document reference clause [measured]

A reference from one document to another is written as a real markdown link:
`[readable title](target.md)`. A path wrapped in backticks is not a reference; it is a
string that happens to look like one.

The reason is navigation. An agent reading a document follows links. A backticked path
has to be recognised as a path, resolved against the reading agent's guess about which
directory the document lives in, and then opened on a hunch. Each of those steps is a
place to fail silently, and the failure looks like the reference was never there. Wiki
brackets have the same defect with a nicer face: they name a target without saying where
it is.

Backticks stay where they belong: code identifiers, flags, commands, literal values,
and file names being discussed as names rather than as destinations. The test is whether
a reader is meant to *go* there. If yes, it is a link.

Basis: owner instruction 2026-08-05, after measured runbooks were found carrying document
references in backticks, including a file written that same day whose whole subject was
making guidance reachable. The convention already existed in places and went unfollowed
elsewhere — an unstated form is not a convention. Those references were converted, each
checked against the file it claimed to point at. When a target lives in another
repository and no relative path resolves to it, say so in the sentence rather than
emitting a link that goes nowhere; that case stays described as a name, not linked.

Verify the links, do not assume them: resolve each target relative to the file that
contains it and confirm the file exists before committing.

## 10. Working directory clause [measured]

Every runnable command in a document states the directory it runs from, and a document
that contains more than one command uses one base for all of them. Prefer forms that do
not care where the shell is: `git -C <path>`, `gh --repo <owner/name>`, absolute paths.
A script that needs its own repository should anchor on its file location, not on the
invoking cwd, so that callers are free to stand anywhere.

A relative path is only half an instruction. The other half is the base it resolves
against, and when that half is unwritten the reader supplies it by guessing. This is the
same defect as a document reference in backticks, one layer down: the string looks
complete and silently means something different depending on where it is read.

Basis, measured 2026-08-05 on the authoring instance. A document's spawn and
duplicate-check steps were written against the workspace root while its seat-check step
was written against the ops repository, and nothing in the document said to move between
them. No single directory satisfied the document, so a successor following it in order
would hit a false failure at whichever step did not match, and the failure would look
like a broken tool rather than a broken path. The same day, a shell left inside a product
checkout made `git archive` resolve against the wrong repository and made a stale
worktree ref read as canonical — twice, in the space of one session.

The fix is in that order: make the tool location-independent, then state one base, then
write the commands. A self-check that needed its own repository was changed to anchor its
repo-relative paths on its own file location and verified to produce byte-identical
output and exit 0 from three different directories; its regression suite still passed.
Only after that could the document's two bases be merged into one. The document can name
a single base only once the tool no longer inherits the invoking cwd.

Never leave the shell parked somewhere other than the seat. Reaching a repository is not
a reason to move into it.

## 11. Public-surface redaction clause [measured]

Grade basis: measured incident (2026-08-04, second occurrence) — workers copied absolute
home paths (absolute paths under a user-home prefix) verbatim into PR bodies and review replies; repository
redaction CI scanned tracked content only, so conversation surfaces shipped the leak;
the owner swept public forge text by eye.

Worker-authored text on any public forge surface — PR bodies, comments, review replies,
commit messages — never contains absolute machine paths or identity-bearing strings.
Evidence quotes use placeholder form (`~/path`, `<home>`) instead of literals. Run the
body checker before `gh pr create` or `gh pr edit`; repository scanners do not read forge
conversation surfaces.

## 12. Context-injection policy [measured]

Grade basis: measured owner decision (2026-08-04) after instruction-stacking drift:
per-turn hook injection of the rules would make succession measurement less honest and
would spend prompt budget on an answer sheet.

Do not solve rule drift by injecting the whole constitution or contract-conventions
runbook into every turn. Context injection stays minimal: role-state and the smallest
active execution rule may be surfaced for boot or recovery, but canonical rule text lives
in Git and drift is handled through canon text plus post-hoc observation such as fire logs
and postmortems. A contract may require reading the relevant canon section; it must not require
building a per-turn rule bundle.

## 13. Chat-to-docs rule [prose]

Grade basis: owner directive (2026-08-04); no current hook decides whether an explanatory
chat answer should become documentation.

An explanation written in chat to resolve owner confusion is a documentation candidate by
default. The worker should judge in the same work cycle whether it belongs in public
template docs or operations guides and route it there when recurrence would cost more
than the doc change. Chat is not a documentation surface.

## 14. Merge-time re-measurement [measured]

Grade basis: one merged-with-unread-findings incident followed by four valid catches from
the same night's re-measurement duty.

At merge time, re-run the thread and review measurements instead of trusting the last
worker report. Record `review_measured_at` immediately after fetching `reviews[]`.
Any bot review with `submittedAt` after `review_measured_at` must be read in full
before merging. A clean worker report is stale the moment a later bot review exists,
and merging before reading that later review is a missed finding, not an accepted risk.

## 15. Front matter clause [machine-enforced]

Grade basis: machine-enforced by `src/master_runtime/core/dispatch_gate.py`'s front matter
parser and validator, backed by `tests/test_dispatch_gate_front_matter.py`.

A contract may open with a typed front matter block: a first line `---`, flat
`key: value` lines, and a closing `---`. A value is a bare scalar or a one-line list
`[a, b, c]`. Nothing nested; no quoting syntax exists, so a quote character typed
around a value stays in the value as literal content instead of being stripped.

Keys, all at top level:

- `tier` (required): must match the requested model's own tier in the tier policy.
- `runtime` (required): must be eligible for the declared tier, then match the gate's
  `--runtime`.
- `repo` (required): the repository the worker writes to.
- `budget` (optional): `[rounds=N, hours=N, cost_usd=N.N]`, recorded only.
- `writes` (optional): path globs the worker is expected to touch, recorded only.
- `standing_rules` (optional): a list of lowercase, hyphenated names, each
  declared in [rules/standing-rules.md](../../rules/standing-rules.md) or
  the seat's own `config/standing-rules.overlay.md` (which wins on a name
  both declare); the wrapper appends each named block's text to the
  dispatched spec.
- `runbooks` (optional): runbook file stems (the file name without `.md`) under
  `docs/runbooks/`; active names are validated and matched against the contract body.
- `runbooks_waived` (optional): runbook file stems recorded as trigger-match waivers.

Example head:

```
---
tier: efficient
runtime: claude
repo: mogui-ADE-orchestrator
standing_rules: [headless, ack-token, placement, voice, pr-house]
runbooks: [research-workflow]
runbooks_waived: [merge-ready]
---
```

An unknown key, a malformed line, or a name neither rules file declares refuses the
dispatch before any Orca call. A contract carrying no front matter block only warns
this release; a later release refuses it.

The verification list gains two manual lines, for a worker to check by hand rather
than something this gate enforces: the pull request's changed files match the globs
named in `writes`, and the worker tree holds no `.venv` or `site-packages` directory.

## 16. Read-proof token clause [measured]

Grade basis: measured on the authoring instance 2026-11-09; dispatch contract
`54cdc905-2026-11-09-template-read-token-not-a-secret.md`, delivered outside this
repository so no relative path resolves to it, allowlisted the token shape and
measured its behavior in two test cases.

A worker's read-proof token proves the worker opened its delivered contract. The
token is an acknowledgement string appended by the wrapper to the delivered
contract in the form `ack-<12 lowercase hex>`, and the full token is typed
bare in the completion message under the standing rule `ack-token`.
Committing it no longer fails the redaction gate: the token shape `ack-<12 hex>`
is globally allowlisted in `config/gitleaks.toml` as a non-secret, and the reason
is documented in the allowlist entry and in this clause.

The standing rule remains: type the token in the completion message only, never
in a commit, pull request body, or review reply. A committed token proves nothing
about reading the contract. It only proves the worker committed it. The token proves
that the worker opened the delivered copy, because it exists only there; a token
found in a commit proves only that it was committed, so the completion message is
where the proof belongs. The gate's closure is measured, not assumed.

## 17. Judgment evidence clause: evidence for each judgment in research and design work [prose]

Grade basis: no current hook, linter, or gate in this template reads research or
design verdict tables to check their evidence fields.

Measured on 2026-11-14 in the case recorded by issue #277: a research document's
"what to adopt and what to defer" table gave one reason per decision but omitted what
each item did, the source and retrieval date for each cell, and the relation to the
owner's work; three of four "defer" rows cited only a missing field in the
installation's tracker. The owner could not review the judgments until those details
were added.

Every judgment row ("adopt", "defer", "drop", or any verdict) in a research or
design deliverable carries:

- what the item does, in one sentence;
- the source of each cell and its retrieval date;
- how it relates to the owner's stated work, quoted from an owner record or marked
  "estimate" when inferred;
- the reason for the verdict.

When the only reason for a verdict is a tooling constraint, mark it "owner check
needed". A tooling constraint alone is a reason to ask the owner; defer or drop
requires an additional reason. When that constraint is a missing field in the
installation's own tooling, say so explicitly and name the field.

For example:

```text
- Item: Adds signed links to a visitor's saved report so the visitor can reopen the evidence trail.
- Sources: product brief section 2, retrieved 2026-11-14; prototype note section 4, retrieved 2026-11-14.
- Owner relation: "The visitor should be able to trace each answer to its source." (owner record, 2026-11-13).
- Verdict: adopt. Reason: the sources show that signed links fit the owner's stated traceability work.

- Item: Adds an evidence URI to the installation tracker so each judgment can link to its source.
- Sources: tracker schema, retrieved 2026-11-14; contract review record, retrieved 2026-11-14.
- Owner relation: estimate: the field would support the owner's requested evidence review.
- Verdict: owner check needed. Reason: the installation's tracker lacks the evidence_uri field, so the tooling constraint is the only basis for this verdict.
```

End every research or design deliverable with a short **Questions for the owner** list
that collects every judgment row marked "owner check needed" and states the decision
the owner must make.

Reviewer check for this clause:

- Every judgment row has all four required lines: what the item does, sources with retrieval dates, owner relation, and verdict reason.
- Every row marked "owner check needed" appears in the Questions for the owner list.
- No verdict is deferred or dropped when a tooling constraint is its only reason.
- Each tooling-only constraint names the missing field or capability.

## Grade distribution (2026-10-23, clause 15 added; 2026-11-09, clause 16 added; 2026-11-14, clause 17 added; 2026-12-01, clauses 18-24 added; 2026-12-07, clause 25 added)

- machine-enforced: 2
- measured: 15
- prose: 8

Distribution is non-uniform, so these grades are based on enforceability and
observable evidence rather than intent.

## Backlog: raise every prose clause

- Clause 5 (`No maintainer oracle`): add a worker-report oracle lint in the generated
  operations repository's `scripts/`; read each `worker_done` body artifact and fail when
  unresolved maintainer-handoff language appears without an escalation id and attempted
  measurement record.
- Clause 7 (`Merge ordering`): add a pre-merge overlap check in the generated operations
  repository's `scripts/`; read branch file sets from
  `git diff --name-only origin/main...<branch>` for both pending branches and require an
  explicit strategy token (`pre-merge` or `redispatch`) when overlap is non-zero.
- Clause 13 (`Chat-to-docs rule`): add a review checklist item that asks whether any
  owner-confusion answer in the run should land in docs before the PR is opened.
- Clause 17 (`Judgment evidence`): add a research and design deliverable check for the
  item description, source and retrieval date, owner relation, and verdict reason on
  every judgment row.
- Clause 22 (`Scope discipline`): add a fix-round check that requires the measured
  preservation table and separates owner words from master proposals.
- Clause 23 (`Acceptance checks`): add contract linting that checks acceptance commands
  and flags any missing live-input or gated-write measurement.
- Clause 24 (`Minor findings`): add a review check that records every in-scope Minor
  finding and names the follow-up and reason for any item deferred.
- Clause 25 (`Prior measurements`): add a measurement check that requires repository and
  tracker baseline citations with paths and dates before re-measuring, and names both
  values when a new measurement disagrees with a recorded one.
- Honest limit: these clauses remain prose today because no current gate in this repository
  reads those artifacts during dispatch or merge flow.

## 18. Headless worker clause [measured]

A headless worker ends its turn on its last text. A background wait or CI watch it starts is
never resumed and no completion message arrives. Until dispatch owns this rule, every headless
contract carries the following block verbatim:

```
You are headless. Do not background any command, do not use any background-task facility,
never start a watch and end your turn. Poll in the foreground with a bounded loop.
```

One rule should have one wording so a reader can distinguish a copy from a change.

## 19. Pin before you write [measured]

A contract names its source by commit SHA. Write the pin when that SHA exists. Until the pin
exists, the plan is a tracker line, not a contract file. Draft state lives in Git history and
the worker reads the title as its status.

Merge order is part of the pin. Concurrent template pull requests can conflict in a shared
changelog, so a fix contract states whether it must merge the current base before dispatch and
again before the final push. The queue is serialized when the merge order affects the result.

## 20. The standing gate list, and who runs which gate [measured]

Template pull requests run the CI test suite and redaction scan on each push. A worker's
pasted counts for those checks repeat what the green check proves. The contract asks for what CI
cannot produce:

- the manifest check and every failability mutant;
- live proofs against the seat's real configuration, hooks, or interpreter;
- an explanation for every removed line in the branch diff;
- the pushed SHA, after which the worker stops and the master measures mergeability and threads.

The master's clone verification remains necessary because a worker report is a claim. The
master measures clean merge, manifest state, removed lines, and public-surface redaction.

## 21. Research clause: verified sources carry their read date and method [measured]

A research contract's report records its work under `docs/research/` and lists every source
it relies on with a source URL or repository and ref, a read date in `YYYY-MM-DD` form, and
`read_how` set exactly to `fetched` or `search summary only`. Verified external sources go in
`docs/research/literature/index.csv`, one row per source with a stable key and title, source
URL, read date, `read_how`, topics, and a concise supported claim. Search plans go in
`investigations/<chain>/plans/`, search breadth and unverified hits go in
`investigations/<chain>/coverage/`, and result closeouts go in
`investigations/<chain>/conclusions/`.

A source named only by a search summary stays in `coverage/` until it is checked. A
search-summary-only record may enter the literature index only when the summary itself is the
verified source for the recorded claim. Unverified sources stay in `coverage/` and out of
conclusion claims until they are checked. The acceptance check counts the source rows,
confirms every read date and `read_how` value, and labels claims before they enter the report
body. The longer report format and required closeout fields are in
[Research workflow](research-workflow.md), including the boundary between verified literature
and unverified coverage.

## 22. Scope discipline for fix rounds [prose]

A preservation request such as "legacy unchanged" carries a table of the behavior measured on
the base: commands, refusal reasons, exit codes, and paths. A list of section names does not
replace that table. Owner words and master proposals stay on separate lines, with proposals
marked as proposals.

After two review rounds report Important findings on the same axis, the master asks about
scope before sending another round. A changed scope gets a fresh worker in the same worktree;
the new contract does not enter a session that still holds the earlier rounds.

## 23. Acceptance checks are written before dispatch [prose]

The contract names the checks the master will run after completion in the words the master will
use. When a task adds a gate for empty or unmeasurable input, that gate prints WARN; when a task
adds a classifier, it runs on one live input; when a task adds a gated artifact write, only the
artifact that passed its gate is written. The worker runs each applicable check before reporting.
The worker also performs one review pass on its final head and fixes Critical and Important
findings in the same round. The master's review pass after completion remains.

## 24. Minor findings are fixed in the same pull request [prose]

A final review fixes Critical, Important, and every Minor that fits within the pull request's
scope. A finding that needs another file family, design decision, or owner decision becomes a
follow-up. The pull request body lists each follow-up and the reason it could not land there.

## 25. Prior measurements clause: cite the baseline before measuring again [prose]

Measured on 2026-11-29 in the peer report described by issue #375: a worker re-measured tempo and
frame count already recorded in a song folder. The contract required a preservation-table
measurement but did not require a search for earlier measurements, so the new values could
contradict the recorded values without naming either one as the baseline.

Before measuring, search the repository and tracker for earlier measurements of the same thing.
Cite each earlier measurement by path and date as the baseline, then re-measure only what is
missing, stale, or in doubt. When a new measurement disagrees with a recorded one, name both
values and the evidence that supports the conclusion.
