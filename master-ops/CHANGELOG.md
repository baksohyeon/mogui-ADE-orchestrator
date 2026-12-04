# master-ops template changelog

The version in `TEMPLATE-VERSION` is the version of this template. Onboarding
copies it into the operations repository it generates, so an installation can
say which version it came from.

A generated operations repository is a copy. It does not update when this
template does. To bring an existing installation forward, read the entries
between its version and the current one and apply what applies. Local edits win
where they conflict; that is the point of a copy.

Check what an installation is on, from the root of the generated operations
repository:

```console
$ python3 scripts/template-check --json
```

That reads installed `MANIFEST.json` (version plus required paths). Compare
against a live template with `--template <path-to-skeleton>`. This changelog
file is not in the generated repository — Step 3 keeps it on the template side.

When a change touches `master-ops/`, add a fragment under
`master-ops/changelog.d/<YYYY-MM-DD>-<slug>.md` in the same change (a change touching only
`changelog.d/` or only `CHANGELOG.md` is exempt), holding what
would have been the `## Unreleased` entry: concurrent pull requests would
otherwise all edit the same lines under that heading and re-conflict on every
squash. `scripts/changelog-release` folds every fragment into `## Unreleased`,
newest first, when the owner cuts a release; nothing folds them at merge time.
`TEMPLATE-VERSION` moves only when a release is cut, and it holds that
release's tag string. The repository's existing scheme continues, so the
release after `v0.1.0` is `v0.2.0`. Merging a change is not releasing it, and
between releases this file keeps whatever the last release left in it.

Skew is decided by comparing that string with the latest release tag for
equality, never by comparing magnitudes. The integers 3 through 6 in the entries
below are transitional numbers from before this file tracked releases, and
`0.2.0` without the `v` is one more: the v0.2.0 release wrote the number instead
of the tag string, so an installation reporting it is caught the same way as any
other mismatch, by not equalling the latest tag. From v0.3.0 the file holds the
tag string exactly.

One consequence to keep in mind while reading an installation's version line: an
installation onboarded between releases carries unreleased entries while
reporting the last released tag, so that value names the release it came from and
not the exact body it received. When the difference matters, record the commit the
installation was taken from alongside the tag.

## Unreleased

## v0.5.355

Release v0.5.355 (2026-12-04): folded 5 pending master-ops changelog fragments and rolled the root CHANGELOG.md Unreleased section into 0.5.355.

Verified with Orca 1.4.288.

- Thanks to @Sn-Kinos for contributing #415, which keeps Claude's auto-mode question off new worker panes.

# master-succeed spawn records the measured spawn time

`master-succeed spawn` now measures the local-offset spawn time in `spawned_at` and appends the same value to a real kickoff file. Dry runs remain side-effect free.

# memory-curate claims ownership only after the write is confirmed

- `scripts/memory-curate --apply` writes curator-rendered Beads values before recording ownership, re-reads the values, and claims only values that still match. A regression test covers an interruption between the write and ownership claim so an intervening owner value remains preserved.

# redaction-scan priority and range preflight

Range redaction scans now preflight merge-aware touched file counts and distinct blob bytes, stop oversized ranges with documented exit code 3, and accept `--allow-large` or `REDACTION_ALLOW_LARGE=1` for an explicit continuation. The scan engine runs at background priority where the platform supports it, with a stderr fallback when priority tools are unavailable.

# Release runbook guards tag metadata and recovery

Updated the release runbook to require the verified Orca line, document resume
after a pushed tag, centralize the notes path, brace shell version expansions,
and provide an API tag alternative.

# Claude's auto-mode question stays off new worker panes

- `scripts/dispatch` writes `permissions.defaultMode: bypassPermissions` into the per-task worker
  settings file it already passes to claude with `--settings`. claude 2.1.335 shows its
  "Make auto mode your default permission mode?" question once per config dir when the user
  settings set a default mode other than `auto` and no project, local, flag or policy settings
  source sets one; on a config dir that had not seen it, the question opened about 3 s after
  launch, read as idle, and swallowed the injected spec. Measured with real claude on throwaway
  config dirs: with the setting the worker comes up on its input prompt with bypass permissions on
  and the guard hooks loaded, and the question does not open within 30 s. The mode is the one
  `--dangerously-skip-permissions` already gives the worker, and no claude config or state file is
  written. A pane reused with `--terminal` keeps the settings it was started with, so a claude
  started by hand there can still have the question open; dispatch to a new pane in that case.
  If the question is still on screen when dispatch reads the pane after the inject, its title
  line classifies the pane as hook-trust and the failure message names the question.

## v0.5.354

Release v0.5.354 (2026-12-03): folded 27 pending master-ops changelog fragments and rolled the root CHANGELOG.md Unreleased section into 0.5.354.

Verified with Orca 1.4.287.

- Fixed the memory curator's Windows ready-file handshake, migration ownership reconciliation, safe Beads-body recovery, strict Beads key parsing, explicit `--memory-dir` resolution from the current directory, required `--memory-dir` for `--migrate`, inert fault hooks without a temporary marker, and the `.curate/` ignore hint.

# Memory curator migration safeguards

- Migration rejects reserved Beads metadata names before writing bodies or ownership.
- Bodies migrated from Beads keys retain their source Beads value for ownership recovery, and invalid-body diagnostics escape paths and parse errors.

- `scripts/merge-ready` now measures every reviewer's latest APPROVED, CHANGES_REQUESTED,
  or DISMISSED decision across all commits and blocks while any reviewer still requests
  changes. COMMENTED and PENDING reviews leave that decision unchanged, malformed review
  data is unmeasurable with exit 2, and the summary names the reviewer and commit.

# Patch release numbering follows the previous release

Changed `scripts/next-version` to increment the highest strict release tag for
the owner-managed major and minor, and documented recording the verified Orca
version in release notes.

# Orca release check identifier-bound commands

Changed watched show commands that require an identifier now record an
unmeasurable release state, so dispatch retries the check instead of accepting
a cached passing state. Baseline refresh continues to require measured evidence
for every changed watched command.

- Product-path guard fixes for #394 and #396 now ship in the template, covering
  mutating Git push forms, shell expansion writes, function and environment
  indirection, function-body writes and substitutions, `find` write actions
  including `find -fls`, and guarded Git directory targets while
  preserving the template's `{{OPS_REPO}}` runtime-config stamping.

- Product-path guard now closes the legacy-mode bypass where xargs writes hidden
  behind command-position wrappers were admitted, including `ls P | timeout 5
  xargs touch`; wrapper parsing fails closed for unparseable forms while
  read-only wrapper cases remain admitted.
- Wrapper operands stay out of nested command arguments, `taskset -c` keeps its
  CPU-list mode, and `sudo -e` or `sudo --edit` file operands are classified as
  writes.
- Function-body analysis resolves known shell-variable bindings in `GIT_*`
  assignments, including `GIT_DIR`, `GIT_WORK_TREE`, and `GIT_INDEX_FILE`.
- Braced shell-variable destinations such as `${r}/f` are resolved across
  bare and wrapped `cp` and `install` commands before write targets are
  classified.
- The Bash guard now runs its isolated parser from a shipped Python module,
  rejects incomplete or ambiguous parser verdicts, resolves symlinked hooks,
  and closes wrapped `time` output and piped `find` to `rg` to `xargs` writes.

# Promotion PR 3: regression tests

This template update carries the compatible regression-test machinery for #382,
the third PR in the four-part promotion. The dispatch runtime fixture now answers
the `lock-path` probe inside its temporary ledger state, and the required-infra
self-check and compaction-hook tests cover the current template-owned contracts.
Operations-only hunks that require unshipped release-cache, terminal-show, or
rollout-search machinery remain documented in the promotion commit's hunk table.
The final commit records each source hunk range and its disposition.

Pin the auto-compact window (2026-12-02):

- Onboarding and upgrades write `CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000`; the succession monitor's 70-90% band uses the statusline bridge's effective `threshold_tokens` denominator of 967000 after its 33K reserve, so 70% is about 677K and 90% about 870K, with configured monitor thresholds required for both states.
- Add a CI-safe context threshold check for the 650K, 680K, and 880K boundaries that uses 30% warning and 10% critical thresholds, isolates session files, and skips when the GSD monitor hook is unavailable.

# Promotion PR 2: dispatch, hooks, and template machinery

This template update carries portable Python selection for hooks, configured
workspace roots in `spawn-test`, execution-rule injection, and the current
product-path guard. Installation paths remain template placeholders. The
public-origin refusal is intentionally not shipped because the template has no
separate development-repository layout. Dispatch now reuses the measured
worktree and aligns its egress with the configured public origin. Dispatch
card and sender-terminal fixtures answer the lock-path probe inside their
temporary state, so the shell-test loop leaves no JSON-named files at the
repository root. The product-path guard now consumes `env -u` variable names
before classifying the command that follows.

- New installations now set `bd config set prime.max-memories 15` and `bd config set prime.max-memory-chars 12000` after `bd init` in onboarding step 06.

- Ported the shared charter, runbook, observability, postmortem, and standing-rule guidance into the template's `master-ops/` tree. Charter §1 states that the template is upstream for machinery that every installation receives. It also states that installation-owned values, including workspace paths, repository lists, runtime settings, and session records, are not template drift. Charter §4 records launch posture and review routing, §6 records successor placement, and §8 records the role-lock hook. The contract, ctx, error-and-logging, inbox-warning, worker-wait, postmortem, and review-voice runbooks now state their applicable measurement, routing, logging, or writing requirements; Clause 21 requires each research report to list every source it relies on with its URL or repository and ref, read date, and `read_how` value of `fetched` or `search summary only`, while unverified sources remain in coverage and out of conclusions; unsupported session-export machinery remains out of the template. Private paths, workspace values, session identities, and incident-specific narrative were replaced with placeholders or general rules; instance-owned records remain in the source seat.
- The release test resolves `harness-selfcheck.sh` from its own directory before failing loudly when absent, and the tracker-banner test ignores unrelated host hook-log entries while still failing on new `tracker-check` writes.

# Promotion PR 4: skills and workspace card

Sources: earlier operations `origin/main` at `140baeba2ae80bcbc41830eb99d965c83fdaa8ed`; round-two operations PR #67 merge commit `5ba7a6928283133d08ac045ec3bee5c524f4e922`.

The target already contained the public versions of the anti-slop and workspace-card
machinery. The anti-slop asset uses generic public wording. The workspace card retains
placeholders for installation values. The promotion carried forward the newer postmortem
common clauses and the blame-agent corrective-action wording.

The public transform removes private paths and installation names, replaces them with
placeholders or public relative forms, generalizes session and process identities to roles
or generations, and omits instance history.

| Source revision | Source hunk at the operations SHA | Disposition in the template | Reason or transform |
|---|---|---|---|
| `140baeb` | `skills/anti-slop/SKILL.md:37-39` | Promoted as the existing generic public wording | The wording is generic and contains no installation-specific values. |
| `140baeb` | `skills/blame-agent/SKILL.md:137-141` | Promoted to item 9 in `master-ops/skills/blame-agent/SKILL.md` | The item now names a corrective action and keeps the explanation generic. |
| `140baeb` | `skills/postmortem/SKILL.md:5-9` | Promoted to the template frontmatter | Public trigger and argument-hint coverage is shared machinery. |
| `140baeb` | `skills/postmortem/SKILL.md:16` | Promoted with the owner date removed | The five-question diagnostic rule is shared; the owner attribution is instance history. |
| `5ba7a69` | `skills/postmortem/SKILL.md:36-38` | Promoted as the recurrence check | The check is a portable evidence rule; its wording is generalized. |
| `5ba7a69` | `skills/postmortem/SKILL.md:44` | Promoted with the owner date removed | One document per incident is shared machinery. |
| `5ba7a69` | `skills/postmortem/SKILL.md:162` | Promoted as the frontmatter tag example | The example shows `postmortem` plus two domain keywords. |
| `5ba7a69` | `skills/postmortem/SKILL.md:172` | Promoted as mode-specific metadata guidance | Repository submission mode follows the repository convention; document mode follows the target document repository convention. |
| `4876a12` | `skills/postmortem/SKILL.md:174` | Added as template-only provenance guidance | The public template defines a portable provenance line without instance-owned values. |
| `140baeb` | `skills/postmortem/SKILL.md:201` | Promoted to the hypothesis-writing rule | The explanation and cheap-signal ordering are shared diagnostic machinery. |
| `140baeb` | `skills/postmortem/SKILL.md:345` | Promoted to the evidence rule for diagnostic skills | This is a portable evidence boundary. |
| `140baeb` | `workspace-card/AGENTS.md:1-33` | Kept at the existing public template form | Placeholder, role, and gate wording already carries the public execution rules. |
| `140baeb` | `workspace-card/CLAUDE.md:1-33` | Kept byte-identical with `AGENTS.md` | The public twin already contains the same transformed machinery. |
| `140baeb` | `workspace-card/README.md:1-31` | Kept at the existing public template form | The deployment and link-base machinery is already promoted and generalized. |
| `140baeb` | `skills/blame-agent/SKILL.md:20` | Left out | Explicit contract exclusion; the template's host-neutral adoption note remains unchanged. |
| `140baeb` | `skills/postmortem/SKILL.md:321-333` | Left out | Operations-specific postmortem conventions, storage paths, and local gate policy do not ship in the template. |
| `140baeb` | `workspace-card/README.md:33-37` | Left out | Explicit owner decision and card correction history are instance records. |
| `140baeb` | Card source hunks containing persona, private paths, repository names, or measured local commands | Left out or generalized | Private paths, repository names, and measured local commands are omitted or replaced with placeholders or public relative forms. |
| `140baeb` | Source wording superseded by the template's newer public blame schema | Left out | Retaining the newer template schema avoids downgrading public validation machinery. |

- Dispatch contracts with a named policy tier now proceed for unlisted models while retaining the `TIER_UNKNOWN_MODEL` warning and measurement status. Known model tier mismatches and tiers not listed in the policy remain refused.

- Added the host-neutral `memory-curate` lifecycle tool with Git bodies as the source of truth, mechanical view repair, owner-approved proposals, migration dry-runs, and a documented state machine.
- Wired memory checks into boot grading, set the Beads prime caps during onboarding, and documented the Git-first memory rule for session close and succession.

# Orca release response

The template now measures Orca changes before dispatch. `scripts/orca-call-list`
derives the harness call surface, `scripts/orca-release-check` records the
emitted R0, R2, R3, and R5 states, smokes changed commands, scans the changelog and orchestration
docs, and refreshes the baseline only after R2 evidence. The boot self-check
and dispatch wrapper run the check at their two trigger points, with a report
path for measured breaks and unmeasurable inputs.

Changed watched commands are included in the smoke set even when the current
harness no longer calls them, and baseline refresh refuses any changed command
that remains unmeasured.

The state-machine procedure is in `docs/runbooks/orca-release-state-machine.md`.
Existing generated operations repositories need the template changes copied
through their normal template adoption process.

- The template now classifies actions as G0 through G3 before execution and
  reserves Proposal -> Approval -> Execution for G2 actions outside a contract
  or standing delegation, G3, and unknown classes.
- An existing installation with its own `Execution rule:` line keeps that
  local rule, while an installation that relied on the built-in default now
  receives the classify-first text. An installation that needs the previous
  default can set `Execution rule: Proposal -> Approval -> Execution.` in its
  instance role-state file.
- The per-turn hook carries role state, a pointer to charter §3, and the
  product-repo dispatch reminder; the execution rule is read at session start
  from the workspace card and §3.
  This also removes the one-line rule (`Execution rule: Proposal -> Approval ->
  Execution.`, or an installation's own `Execution rule:` line) that `main`
  injects today.
- The short form now states that hard stops override every class and that a
  worker's G2 action proceeds inside its dispatched contract while the master's
  G2 action requires a written standing delegation it can point to or an
  approval for that action.

- `scripts/merge-ready` now recognizes stop-list entries in both template and installed layouts, uses the exact `Upgrade to GitHub Pro` message to classify a rules plan limitation, and continues every measurement when a legacy source supplies the required contexts.
- Upgrade apply plans now seed the merge-ready stop-list and bot roster only when absent, and missing configuration tells the operator how to copy it into the install.
- Rate-limit timestamp failures now print one clean sentence without a traceback.
- Round-two review coverage now preserves stop-list asks through both HTTP 403 error paths, requires a non-empty fallback context set, rejects invalid merge-ready seed paths, and publishes absent-only seeds without replacing a concurrent file.
- Round-three coverage now keeps rate-limit HTTP 403 responses at exit `1` when no independent stop-list, contract, or configuration ask applies; asks with exit `2` for a plan-limit response only when no usable fallback source exists; and matches stop-list paths case-insensitively.

- Runbook structure (#356) now gives every runbook front matter, a generated
  index, and a bounded `Brief`. Dispatch contracts can name `runbooks` and
  `runbooks_waived`; the gate records trigger, existence, injection, and Brief
  outcomes, while the wrapper injects each named Brief before the worker starts.

Upgrade installs now record a `git describe --tags --match` suffix using the
release tag named in `TEMPLATE-VERSION` when the template source is ahead of
that tag. Template stamps use the form `vX.Y.Z` or `vX.Y.Z-N-g<sha>`;
`template-check` now answers `cannot measure` with exit 2 for an installed
stamp in any other form. The resolver validates and compares the same
measurable stamp grammar and treats equal-distance stamps with different
commit IDs as unmeasurable. Registered intentional removals are now
recognized by both `template-check` and `template-apply`, including the write
pass, while malformed retirement records refuse writes. Existing operations
repositories must run Upgrade mode to pick up these changes, and template test
comments remain readable after placeholder substitution.
Template version measurement now ignores inherited Git repository-location
variables in both the resolver and its fixture helpers. Adoption notes now
include only released sections newer than the installed base release, and an
installed version newer than the template reports that state with exit 0 when
no newer adoption notes remain.

- Issue forms assign `baksohyeon` by default so reports from outside contributors arrive with a maintainer assigned.

- Dedupe check for new issues (new feature, milestone E). `master-ops/scripts/issue-similar`
  searches `gh search issues` for likely duplicates of a title and body before filing: no
  GitHub Action, no secret, no API key, and no model call, by owner choice over the
  `claude-code-action`/`/dedupe` and `pullfrog` patterns seen elsewhere. It builds several
  small queries from backtick spans, quoted strings, slash-paths, and a bounded set of
  distinctive plain words (GitHub's search ANDs bare terms, so a single query built from a
  whole reworded title would match nothing), scores every candidate locally (a shared
  path/quoted string outweighs a shared plain word), and exits `0` below threshold, `3` at
  or above it, `1` on any `gh` failure, timeout, or unparseable response (never `0` on a
  failure). `master-ops/docs/runbooks/issue-dedupe.md` covers filing-time use and a weekly
  sweep over open issues, paced to stay under `gh`'s 30-requests-per-minute search limit.
  `master-ops/scripts/test-issue-similar.sh` exercises the whole thing against a stubbed
  `gh`, so none of it ever makes a real network call.

  Out of scope here, by the owner's instruction: wiring the check into
  `rules/standing-rules.md` or `scripts/dispatch` so filing is checked automatically, which
  waits on #338 (already changing both files).

- New `scripts/merge-ready --repo <owner/name> --pr <n> [--contract <file>]` (#330): one
  GitHub-state measurement run by a worker before `worker_done` and by the master before merge.
  Exit `0` means every required check passed, the review-bot roster is covered, no review thread
  remains unresolved, and no stop-list or contract-scope path asks the owner. The summary carries
  the full measured head sha for the master's separate merge command. Exit `1` covers failed
  measurements and unreadable or unparseable GitHub responses. Exit `2` asks the owner for
  stop-list or contract-scope paths.
- The command never executes pull-request code. The master separately performs its independent
  review and reruns the suite from a tarball of the exact head before using
  `gh pr merge --match-head-commit <sha>`.
- Existing installs must copy `config/merge-ready-stop-paths.txt` and `config/merge-ready-bots.txt`
  into their own `config/` directory before running the command. The command fails closed when
  either file is missing or empty.
- The review-bot roster compares an exact bot notice with the latest qualifying PR timeline push
  event, so an author-controlled committer timestamp cannot qualify an older notice. The command rejects a
  pull-request files response at GitHub's 3000-file cap and reports when the out-of-contract check was skipped.
- The stop list in `config/merge-ready-stop-paths.txt` covers charter, workspace, gate, hook,
  workflow, scanner, and CODEOWNERS controls. Its examples include `.github/labeler.yml`,
  `.github/release.yml`, `CODEOWNERS`, `.github/CODEOWNERS`, and `docs/CODEOWNERS`.
- Required checks never use a rate-limit exception. Empty required-check, roster, stop-list, or
  malformed-response shapes fail closed.
- Required checks are compared with the complete required context set from the PR base branch's
  rules endpoint and legacy protection data. When the protection endpoint is unavailable, the
  branch response supplies `protection.required_status_checks`; failure to read both sources is
  not ready, and missing reported contexts are named in the summary.
- The final measurement re-reads the base branch and head, uses `gh pr checks --required` for the
  check verdict, falls back to branch protection data when the legacy endpoint is unavailable, and
  uses the latest qualifying head push for a rate-limit exemption.
- A known stop-list ask remains exit 2 when required-check sources are unavailable, and the command
  reports the check summary as unavailable. Base branch names are encoded in both REST paths, while
  missing push timestamps keep the rate-limit exemption unavailable without substituting another time.
- The legacy branch fallback requires explicit `protection` and `required_status_checks` keys;
  explicit `null` values represent an unprotected branch, while missing keys fail closed.
- Review-bot coverage now requires a standalone non-dismissed review on the measured head, while
  rate-limit coverage uses the notice's creation time and the head push event. Changed files and
  checks are pinned to the measured head, required rules are paginated, and the output reports when
  the contract scope check was skipped.
- Review and review-thread connections now paginate with GraphQL cursors and stop at a named page
  cap on malformed or excessive responses. Unknown ruleset types fail closed instead of being
  silently omitted, ordinary pushes cannot qualify a rate-limit exemption, and shared parsing keeps
  preflight and final roster, stop-list, and contract checks consistent.

- Required infra (#317 stage 2) follow-ups (#328), from the final review on
  PR #326 and a seat postmortem the day after it merged. `harness-selfcheck.sh`
  now judges MCP registration against the host actually running the check
  (`MASTER_HOST_RUNTIME`, resolved the same way `scripts/dispatch` resolves its
  own master host runtime): a Claude-hosted seat no longer reads a Codex-only
  `code-review-graph`/`ctx` registration as `OK`, an unconfigured host warns
  naming itself unmeasurable, and the symmetric Codex-hosted cases are
  covered too. A new `Infra: ctx-upgrade` line warns when `ctx upgrade
  status --format json` reports `error`, or the installed version is
  numerically behind the latest version it last recorded — the actual root
  cause of the seat postmortem that opened #317, a `ctx` stuck on an old
  release whose failure modes were already closed upstream; it reads
  `status`, never `check`, so this bounded check cannot itself trigger a
  network call or an upgrade. `code-review-graph`'s own `Runs:` timeout now
  names a cold `uv` cache as the likely cause instead of a bare "timed out",
  and the runbook documents that first-run download as a real, if narrow,
  side effect of a check otherwise read-only.

  The `.mcp.json` merge onboarding Step 7 used to carry as an inline python3
  snippet is now `scripts/install-mcp-config`, idempotent and refusing a
  malformed or non-object destination; both `08-settings-and-skills.md` and
  `upgrade.md` call it, so a re-stamp's walk-through can actually write
  `.mcp.json` instead of leaving it missing on a seat that never ran that
  subsection live. `test-dispatch-mcp-install.sh`'s doc-snippet extraction is
  replaced by `test-install-mcp-config.sh`, run directly against the script.
  Two tests that separately re-parsed the pinned `code-review-graph` entry by
  hand now read it through `install-mcp-config --print-entry` instead
  (#328 test hygiene). `test-dispatch-runtime.sh`'s `rm -rf "$work"` cleanup
  traps are guarded with `"${work:?}"`.

- `scripts/harness-selfcheck.sh` grades its own warning lines (#336 item 2: a
  boot card that only checks for non-zero used to read a warning as a pass).
  The three `Infra:` lines (`ctx`, `ctx-upgrade`, `code-review-graph`) and the
  `Seat: NOTICE` line are the only lines in this script that could already
  print without changing the exit code; each is now tagged `BLOCK:` or
  `INFO:`. `BLOCK:` covers every `ctx`/`code-review-graph` gap (an
  unmeasurable probe, an empty result such as no repository registered, a
  registration gap, or a stale graph) and every `ctx-upgrade` gap except one:
  the installed version being numerically behind the latest one `ctx`'s own
  checker last recorded is `INFO:`, since `ctx` still runs correctly on it.
  The `Seat: NOTICE` line (workspace id rotated across a succession, same
  seat) is `INFO:` too -- the seat already proved sole and correct, only the
  role-state record is stale.

  The `INFO:` grade for `ctx-upgrade` additionally requires the probe to have
  actually returned 0: a failed, non-timeout probe's own raw output could in
  principle contain the substring "is behind" for an unrelated reason, and
  text content alone must never grant a pass to a probe that never measured
  anything.

  A new exit code, 3, fires when no hard gap occurred but at least one line
  was tagged `BLOCK:`; it is distinct from 1 (a hard gap: Orca, skill, hook,
  tracker, seat, card/twins, template) and from the existing 0 and 2. A new
  summary line, `Self-check summary: N blocking warning(s), M informational
  warning(s)`, prints just before the exit. `docs/runbooks/succession-boot-
  card.md` gains the self-check step this repository's boot sequence never
  previously named, with a table of what to do for each exit code.

  The #336 report names a breakdown (33 skill-selection, 4 settings-drift, 28
  missing-instruction-path, 1 root-`AGENTS.md`-drift warning lines) and
  states a total of 41, which the four component counts do not sum to (they
  add to 66); neither figure maps onto this script or this template either
  way: it has no "settings drift" or "missing instruction path" checks at
  all, and only 8 skill directories exist here, so 33 skill warnings cannot
  come from this codebase. That breakdown is from the reporting peer's own,
  more heavily customized installation, outside this contract's `writes`
  scope; items 1, 3, and 4 of #336 stay open and untouched.

  New test: `scripts/test-harness-selfcheck-grading.sh`, which (unlike
  `test-harness-selfcheck-infra.sh`'s isolated-block extraction) renders the
  real script into a minimal fixture `OPS_DIR`/`WORKSPACE_ROOT` and runs it
  end to end, because the grading's effect on the exit code is computed
  after every other check has already run; covers a blocking `code-review-
  graph` and a blocking `ctx` case, an informational `ctx-upgrade` case, an
  empty-probe-result case, the failed-probe-text-collision case above, and
  the informational seat notice staying at exit 0. `test-seat-check.sh`
  gains one assertion that the rotated-id notice carries `INFO:`.

- Neutral home paths in two template fixtures and a root-cause fix for the codex
  git-index test on other hosts (#333). `test-tracker-check-banner.sh` no longer
  bakes the `OPS_REPO` template value into its mock `bd` fixtures; it reads the
  same basename `tracker-check.sh` itself computes, so neither the unrendered
  `{{OPS_REPO}}` token nor, once a peer's install renders it, their real
  home-containing path ends up committed inside the fixture's own source.
  `test-dispatch-codex-git-index.sh`'s `check_git_escalation_cli` assumed the
  sibling `dispatch` script still carried its raw `OPS_REPO`/`RUNTIME_ROOT`
  template tokens so its own sandbox substitution to a temp dir would apply;
  on an installed host where `dispatch` is already rendered with real absolute
  paths, that substitution was a silent no-op, `dispatch-gate`'s test mock
  became unreachable, and the CLI call failed instead of writing the ledger
  line the test expected; reproduced locally by rendering a copy of
  `dispatch` the way an install would and reading the resulting
  `git_escalation CLI validation did not cover accepted operations and
  refusals` failure. The test now reads whatever value `dispatch`'s own
  `OPS=`/`GATE=` lines currently hold (token or rendered path) before building
  its sandbox, and fails with a named reason instead of silently passing if it
  can't.

  A follow-up master review on the same PR (#341 round 2) found three more
  gaps. `check_git_escalation_cli` now substitutes the longer of
  `OPS_REPO`/`RUNTIME_ROOT` first, since one value being a path prefix of the
  other (for example `RUNTIME_ROOT=/a`, `OPS_REPO=/a/ops`) previously left
  `OPS` resolved as `$work/ops` instead of `$work`; a new test case renders a
  copy of `dispatch` with exactly that shape and the function now also reads
  the rendered `OPS=`/`GATE=` lines back to confirm they resolve to the
  sandbox root. It also fails by name when the render still contains the
  original `OPS_REPO`/`RUNTIME_ROOT` value or came out byte-identical to the
  source, and the empty-value guard names which of the two was unreadable.
  `test-tracker-check-banner.sh`'s repeated `$TMP/pass-root/$OPS_BASENAME`
  path is now one variable.

- `worker-wait` documents Orca handle rotation and re-attach close recovery for live workers.

## v0.5.353

Release v0.5.353 (2026-11-17): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.353 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.353.

- New `scripts/land --repo <path> --gate '<command>' <commit>...` for repositories whose
  `main` takes commits without a PR: fetch, cherry-pick and record the sha that produced
  (`picked`), run the gate and continue only on its exit code (never a line of its output),
  confirm the checkout is still on `main` at `picked` and clean, confirm the remote is an
  ancestor, push `picked` (never whatever `HEAD` happens to be by then), then confirm the
  remote now has `picked` as an ancestor, stopping at the first failure and resetting the
  checkout. A `--gate` that is empty or only whitespace is rejected before anything runs, and a
  reset that would destroy uncommitted changes left on the checkout is refused instead, with
  recovery shas printed, rather than silently discarding them. `docs/runbooks/land.md` has the
  steps and exit codes. Fixes #318.

- PR #326 round 2 (#317): `scripts/harness-selfcheck.sh`'s `code-review-graph`
  `Infra:` "Runs" check now probes the pinned launcher read from
  `templates/mcp-servers.json` (`uvx code-review-graph@<pin> --version`,
  the launcher `command` plus `args[0]`) instead of a bare `code-review-graph`
  binary on `PATH`, which no session ever calls directly and which warned
  forever on a host with `uvx` but no global `code-review-graph` shim — the
  common, correctly-wired case. A missing or unreadable servers file, or an
  entry with no `command`/`args`, is named by that reading; an absent
  launcher reports `launcher '<command>' absent from PATH`. `scripts/dispatch`
  now emits `--mcp-config` for a Claude worker only when that file is
  readable, warning once on stderr naming the path otherwise and continuing
  the launch, matching the Codex path's existing silent-skip for the same
  gap. Tests read the launcher command and pin from `templates/mcp-servers.json`
  and interpolate them into the expected Codex `-c` string, instead of a
  second hand-typed literal of either.
  Refs #317.

- Required infra (#317 stage 2) ships wired by default instead of just
  measured. `scripts/dispatch` launches every worker with the
  `code-review-graph` server pinned once in `templates/mcp-servers.json`:
  Claude workers get it through `--mcp-config`, Codex workers through an
  inline `-c mcp_servers.<name>={...}` TOML override; neither persists past
  the one launch. A `required-infra` standing-rule block (naming orca,
  beads, `ctx`, and code-review-graph) folds into every dispatched brief the
  same way `mail-before-done` does. On the master side, onboarding Step 7
  (`08-settings-and-skills.md`) now merges the same pinned entry into the
  workspace-root `.mcp.json`, keeping other servers already there (an
  existing `code-review-graph` entry is replaced with the pinned one) and
  refusing to touch a malformed file; merges `enabledMcpjsonServers` into the
  master's settings so that project-scope entry is actually reachable
  (the gap a peer seat hit via `disabledMcpjsonServers`); and registers
  every confirmed repository into code-review-graph's multi-repo registry
  so `cross_repo_search_tool`/`list_repos_tool` cover the workspace.
  Measured against `code-review-graph@2.4.0`: `serve` needs no `--repo`
  flag even from a non-repository directory, since every exposed tool takes
  an explicit `repo_root` argument instead. `upgrade.md` points existing
  seats at the same subsection. Refs #317.

- `scripts/harness-selfcheck.sh`'s `ctx`/`code-review-graph` `Infra:` checks
  (#317 stage 1) no longer print `OK` for a state nothing actually measured:
  an `orca search --index-status --json` that parses but carries no
  `result.sessionsByAgent`, or a `ctx status` with zero indexed providers,
  now warn `undecided`/`ctx has indexed no providers` instead of reading as
  a clean pass; an empty `code-review-graph` registry warns `no repository
  registered`; a non-finite or non-positive `CODE_REVIEW_GRAPH_STALE_DAYS`
  (`nan`, `inf`, `0`, `-1`) warns naming the variable and falls back to the
  default of 7; a Codex `[mcp_servers.<tool>]` table with `enabled = false`
  is no longer read as reachable, the quoted header form
  `[mcp_servers."<tool>"]` is now accepted, and a Claude local-scope server
  under `projects[<path>].mcpServers` now counts as registered. The 10s
  timeout bound is one variable (`INFRA_TIMEOUT_SECONDS`), and a timeout
  kill reports `timed out after Ns` instead of a generic empty-output
  reason. Refs #317.

- `scripts/harness-selfcheck.sh` adds one warning-only `Infra:` line each for
  `ctx` and `code-review-graph`: whether the CLI runs, whether it is
  reachable as an MCP server for this host session (Claude user-scope
  `mcpServers`, or a project `.mcp.json` entry gated by
  `enableAllProjectMcpServers`/`enabledMcpjsonServers` and rejected by a
  `disabledMcpjsonServers` entry in any settings file; Codex's
  `config.toml`), and whether it is fresh and covering (ctx: every provider
  Orca's own agent-session index reports sessions for among `claude` and
  `codex`; code-review-graph: every repo in its multi-repo registry has a
  graph no older than `CODE_REVIEW_GRAPH_STALE_DAYS`, default 7 days). These
  lines never change the script's exit code; Orca and beads keep their
  existing pass/fail checks unchanged. Refs #317.

- `succession-boot-card.md`'s spawn step now states that the kickoff must
  carry the card's own path and that no kickoff sentence overrides the card.
  `master-succeed spawn` enforces only the path reference; the no-override
  sentence is a procedural rule for whoever writes the kickoff. Fixes #320.
- `master-ops/onboarding/09-spawn.md`'s Step 8 kickoff-content list now
  names `docs/runbooks/succession-boot-card.md`'s path explicitly and says
  spawn exits 27 without it; the founding kickoff previously carried the
  path only by accident, through the warm resume note naming it. Fixes #320.

- `scripts/worker-pane-sweep` reads a mid-turn Claude Code worker's current status line (a verb,
  an ellipsis, then a parenthesized elapsed time with a middle-dot separator, e.g. "Sauteing…
  (1h 15m 48s · ↓ 182.4k tokens)") as `working`, even when an always-rendered, often-empty input
  line sits right below it, and even when a box-drawing separator line or a "⎿" continuation
  line (a tip, a queued message) sits between the two. The sweep walks upward from the input
  line, skipping separator and "⎿" lines, and tests only the first other line it finds, not a
  wider scrollback window: a finished turn overwrites the same screen row with a past-tense,
  ellipsis-free summary, so a copy of the status-line shape quoted elsewhere in the pane, above a
  genuinely idle prompt, still reads `idle`. Fixes #321.

- `scripts/dispatch` appends the `mail-before-done` standing-rule block to
  every brief when the install's rules file carries it (loop `orca
  orchestration check` before `worker_done` until one call returns no mail,
  stopping at 10 calls and naming that cap if mail remains; apply or
  explain any coordinator mail each call returns, and name a failed
  check's error text if one fails), the same way it already appends the
  token-budget line; a contract naming the block explicitly in
  `standing_rules` still gets it exactly once. An install whose rules file
  predates this change gets a warning instead and dispatches without the
  block. Fixes #310.
- `docs/runbooks/worker-wait.md` states that more work for a pane whose
  dispatch already sent `worker_done` goes as a new dispatch to the same
  pane; text typed into the pane runs outside any dispatch, so Orca sends no
  stop alerts for it. Fixes #307.
- `docs/runbooks/worker-wait.md`'s approval-clearing guidance adds
  `--wait-submit` plus a pane re-read (`orca terminal read --screen`) before
  an answered approval counts as cleared, and names `orca orchestration deny`
  for a refusal; `scripts/worker-pane-sweep` prints the same re-read check on
  every `approval` row. Fixes #286.

## v0.5.345

Release v0.5.345 (2026-11-15): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.345 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.345.

Codex dispatch briefs now include the measured branch, origin URL, and owner/repo
for authorized push and pull-request commands. An unmeasured destination is called
out explicitly and leaves push unauthorized. Product-repository discovery accepts
credential-bearing HTTPS and user/port SSH remotes while briefs display sanitized
GitHub URLs without remote userinfo. Repository components such as `.github` remain
valid, and branch names with Markdown delimiters receive safe code spans with
boundary padding when needed. Reused-terminal alignment no longer blocks dispatch.
When alignment is unavailable or mismatched, Codex receives an unmeasured no-push
paragraph and dispatch prints one warning, while other runtimes proceed without an
egress warning.
The authorized GraphQL scope is stated as read-only queries, with mutations and
other network writes explicitly unauthorized.

The template records a measured minimum Orca app version in the surface baseline, watches the worker and cleanup commands it calls, and reports below-minimum installations during preflight and surface checks.
Existing template installations need a restamp to receive the new minimum-version gate.
Missing or unparsable versions are reported as UNKNOWN so onboarding can distinguish an unavailable version from a parseable version below the minimum.
Preflight derives the version verdict from the existing `orca status --json` response, and missing or unparsable appVersion remains UNKNOWN without stopping onboarding.

Stage 1 promotes the research workflow and layout into the template.

- Adds `docs/runbooks/research-workflow.md`, `docs/research/README.md`, and the header-only `docs/research/literature/index.csv`.
- Adds the runbook and master-operations index links.
- Stage 1 adds no commit guard, hook, or execution script. A later owner-approved stage can evaluate those additions after both seats have used the workflow.

Added declared worker token budgets, provider usage readers, and settlement for measured or explicitly unmeasured runtime usage. A contract without a tokens entry reports that no cap was declared; tier-default computation and the account quota guard are deferred to a later design for issue #263.

Codex workers launched in linked worktrees now receive the repository's shared Git
directory as the only extra writable root. The dispatch ledger accepts one locked
`git_escalation` event per reported retry with the dispatch id, worktree, operation,
escalation state, and first refusal line.

The shared Git directory includes `.git/hooks` and `.git/config`, so this owner-chosen
scope allows a worker to plant a hook or change `core.hooksPath`, `core.fsmonitor`, or
an alias that could run later when the owner or master runs Git in the main checkout.
When the wrapper observes a completed dispatch, it compares the shared config hash and
the hooks directory listing with each hook's bounded content digest and mode bits
against the dispatch-time snapshot and prints one warning line if either changed.
Special hook entries are recorded without reading them, so the snapshot remains
bounded even when a writable hooks directory contains a FIFO. Symlink targets are
recorded with `readlink` without opening the target. The warning is informational
and does not block completion.

## v0.5.338

Release v0.5.338 (2026-11-14): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.338 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.338.

# docs: check web pages headless or in Orca's browser first

Contracts that name `headless-browser-first` now direct workers to use Orca's
embedded browser first, then headless capture or `curl`, with Computer Use
requiring a coordinator ask when a visible GUI is necessary. Issue #281.

# Installed hooks resolve from the workspace

Hook wiring now uses rendered operations-repository paths, and the harness
self-check parses quoted command paths without depending on the session cwd.
Worktree coverage proves the listed installed hook paths resolve from a worker
worktree, while the tracker hook reports a clean skip when workspace-root data
is unavailable.

Instance runtime configuration now lives under the generated operations
repository across the product-path guard, onboarding guidance, and rehearsal
check. Existing installs with a hand-edited hook should re-stamp the template;
the rendered default then matches the seat's ops repository and the local hook
edit can be dropped.

- Added a prose contract clause requiring evidence for every judgment in research and design deliverables, with a grade-count regression test.

`dispatch` now lets unknown or unoffered model ids proceed with a visible
measurement mark. A worker_done session-record path and raw model line can be
verified by `dispatch-gate measure-model`; the mark remains visible until that
evidence is confirmed, and a declared/measured difference is recorded as a
mismatch. The template Grok ids now match the measured `grok models` output:
`grok-4.6` and `grok-4.5`, replacing the legacy `grok-4-heavy` and
`grok-4.5-fast`. Released installs need a template restamp to receive this
policy update.

`agy` dispatches now pre-trust each worktree through its measured
`trustedWorkspaces` settings entry, and onboarding documents the contract
command allowlist for git, GitHub, Orca orchestration, and the repository test
commands. Issue #264.

# feat: restore tracker work after compact recall

The compact probe records its session, log offset, and state marker. A paired
PostToolUse and UserPromptSubmit hook waits for the matching recall record,
restores the Role State, tracker work, decisions, live panes, repository status,
and configured seat lines once, and records a bounded recall skip when the
continuation does not append the record. The probe now prints a runnable
`CONTEXT_QUALITY_LOG=... context-quality-log.sh ...` command.

Harness inventory merges an optional install-owned `docs/evals/evidence.instance.json` ledger,
so instance-specific hooks can satisfy `--check` without changing template evidence.

- Fixed the product-path-guard regression test so installed-hook fixtures derive the runtime-root replacement anchor from the hook's default configuration line.

- Added workspace-card routing guidance so template pull requests receive a review skill pass before merge alongside review bots, with a shell checklist for repeated paths and hardcoded absolute paths.

# Worker reclaim resumes by worktree

`worker-reap` records the Orca worktree selector and available agent session id
at dispatch time, selects panes by worktree membership, and closes them through
Orca only after the existing `worker-pane-sweep` reports every member idle.
Landing accepts squash merges through a path-scoped content comparison and
reports whether ancestry or content decided the result. The dispatch runbook
now routes abnormal worker exits through session resume before re-dispatch.

## v0.5.326

Release v0.5.326 (2026-11-12): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.326 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.326.

# fix: codex workers can commit in a fresh worktree

## Summary
Codex workers launched in fresh linked worktrees with the `workspace-write` sandbox were blocked on the first `git add` with "index.lock: Operation not permitted". The index lives outside the sandbox's write root (`.git/worktrees/<name>/`). Running `git status --porcelain` once before the worker launches "unlocks" the index, allowing all subsequent sandboxed git operations in that session to succeed.

## Root Cause
Git worktree indices reside in the shared `.git/worktrees/<name>/` directory, which falls outside the `workspace-write` sandbox's permitted write paths (worktree root, `/tmp`, `$TMPDIR`). The fix is to initialize git's index state before sandbox isolation by running a git read operation (status) from the wrapper, outside the sandbox.

## Changes
- `master-ops/scripts/dispatch`: Added `git status --porcelain` call for codex runtime only, before worker launch (section 3c)
- `master-ops/scripts/test-dispatch-codex-git-index.sh`: Test verifying the fix does not break the wrapper

## Testing
Verified that `git status --porcelain` succeeds on a fresh linked worktree; the test does not exercise a sandboxed `git add`.

## References
- Card: mgm-up2w
- The private postmortem records the observed sandbox boundary and the pre-launch status check used to prepare the index.

# chore: Fable 5.2 defaults

## Summary

Claude master onboarding and succession now recommend and default to `claude-fable-5-2`.

## Changes

- `model-tier-policy.json` adds `claude-fable-5-2` to `tiers.top` and re-adds `claude-fable-5` alongside `claude-fable-5-1` for compatibility.
- Onboarding recommends `claude-fable-5-2` for the Claude master candidate.
- `master-succeed` and `spawn_successor` agree on `claude-fable-5-2`, while an explicit model remains authoritative.

## References

- Issue: #252

# refactor: route remaining Orca JSON callers through the shared reader

## Summary

The spawn-test and dispatch-smoke harnesses now read both supported Orca JSON
shapes through `scripts/lib/orca_json.py`, and worker-wait has an end-to-end
regression fixture for a target dispatch on the second worker-list page.

## Changes

- `scripts/spawn-test` uses `run_id()` for coordinator Run detection and tests
  both response shapes.
- `scripts/dispatch-smoke` uses `dispatch_status()` for both dispatch-show
  reads and tests both response shapes.
- `scripts/test-worker-wait.sh` covers old and new two-page worker-list
  responses and proves a page-one-only mutant drops the page-two dispatch.

## References

- Issue: #218

# feat: resolve succession spawn from the recorded seat path

## Summary

Onboarding records the stable master seat path in the instance runtime config, and `master-succeed spawn` resolves the current live Orca workspace selector from that path when no selector is supplied.

## Changes

- `master-succeed spawn` refuses when the recorded path has zero or multiple live workspace matches and keeps explicit selector overrides available.
- Onboarding step 3.5 and the public lifecycle guide document the path record and runtime resolution.
- Tests cover one match, zero matches, multiple matches, explicit override, and the missing-record fallback.

## References

- Issue: #216

# fix: worker-reap retires the matching merged local branch

Before a clean merged worktree is removed, `worker-reap` now captures the local
branch tip and repository and checks the pull request state through `gh`. After
removal, it deletes the local branch only when the pull request is `MERGED` and
`headRefOid` equals that tip, which covers squash merges while keeping branches
for missing, open, or unmeasurable pull requests and for changed tips.

Dry runs report the planned branch deletion, and every refusal records a reason
alongside the existing reap actions.

## v0.5.319

Release v0.5.319 (2026-11-12): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.319 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.319.

- Require every supervised dispatch to carry a tracker card id or an explicit gap reason, add daily gap warnings, and include card recall in the compaction probe.

Onboarding configures the master's workspace-level Claude Code settings with `bashOutputMaxChars: 6000` on Claude Code v2.1.261 and later; the template ships the guidance and hook changes. Successful results above the cap are saved to a session file and represented to the model by the path and a short preview; oversized failures receive a head-and-tail excerpt. The trim warning hook now treats bounded `rg` forms (`-c`, `--count`, `-q`, `--quiet`, `-l`, `-m N`, `--max-count N`) plus `head`, `tail`, `--jq`, `wc`, and pipeline `grep -c`/`grep -q` as pass cases. The `rg -m N` and `--max-count N` forms limit matches per file; the 6000-character settings cap still bounds the result, and the hook remains a reminder. Compound commands are checked segment by segment so a later filter cannot exempt an earlier unbounded large-output command. Onboarding and observability docs describe the settings cap as enforcement and both output hooks as reminders.

Verification: the focused hook test passed; the full `master-ops/scripts/test-*.sh` shell set passed with 32 of 32 scripts; `PYTHONPATH=src python3 -m pytest tests -q` recorded 978 passed, 19 subtests passed, and 7 environment-related failures.

Organization redaction rules now load from the workspace-root `.redaction-extra.txt` by default, with `REDACTION_EXTRA_PATTERNS` taking precedence and `~/.config/redaction-extra.txt` retained as the fallback. The export profile loads `workspace_` rules, while the internal profile counts and skips them. Operators should move the file to the workspace root, leave a symlink at `~/.config/redaction-extra.txt` for tools that still use the legacy location, and set `REDACTION_PROFILE=internal` in the operations repository's own pre-push hook.

Records, reports, and owner-facing messages now require exact minute timestamps anchored to one named event, with masked and rounded times excluded.

## v0.5.312

Release v0.5.312 (2026-11-12): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.312 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.312.

- Codex workers now launch with `--approve-for-me` and `-c sandbox_workspace_write.network_access=true` by default, and the workspace-write sandbox still applies through `--approve-for-me` per `codex --help`; the configured bypass path is retained. The default launch was measured on codex-cli 0.167.0; a codex-cli without `--approve-for-me` fails at launch with clap's unexpected-argument error, and the operator upgrades codex. Historical baseline on 2026-11-11: the prior default, launched with `-s workspace-write` as set by PR #235 and #237, produced approval prompts 29 and 15 times. The measured basis for the new path is one six-step probe on 2026-11-11 that produced 0 prompts and reached DONE after 31 seconds, with output quality not evaluated, plus one real dispatch on 2026-11-12 for this PR (task `task_ad1c23b4416a`, three rounds including two bot rounds) that produced 0 approval prompts and whose output was accepted by review. Existing installs are copies and receive this default only after the template Upgrade/refresh flow. With `-s workspace-write` gone, an out-of-worktree escalation is decided by the Codex automatic reviewer, and whether it ever approves one is unmeasured; one observation on 2026-11-12 recorded 7 `~/.mogui` writes denied with none escalated.

- Codex dispatches tolerate a `default` effort label on the start screen, re-check the footer for up to 30 seconds after delivery, extending dispatch by up to that long, and record either `effort: measured` or `effort_unverified: true` on the register row.

- New charter section, `docs/charter/11-earn-its-place.md` (and its `MASTER-OPERATIONS.md` row): every card section, skill, hook, memory file, and dispatch artifact earns its place, with evidence that it helps or a stated reason, owner, and measure-by date; safety guards are exempt on their stated reason. `scripts/harness-inventory --check` is the part of this that is machine-enforced today: it requires a ledger row for every skill and registered hook on disk, every `docs/charter/*.md` section, and the two `AGENTS.md` card twins, plus the fields each row's status requires. Memory files, other card kinds, and anything not covered by those checks still rely on this charter section and review, not a gate.
- New ledger, `docs/evals/evidence.json`, seeded with 33 parts today: 15 cards (the workspace card and its `AGENTS.md` twin, the ops-repo `AGENTS.md` twin, `MASTER-OPERATIONS.md`, and all eleven `docs/charter/*.md` sections), 8 skills, 9 hooks, and 1 dispatch artifact. Each is `untested, plan: "none (grandfathered)"` except: `scripts/hooks/product-path-guard.sh` (`safety`); the five new ECC skills, whose plan is `"prereg page due by measure_by; selected by a peer workspace survey of 2026-11-06"` with owner `master` and measure-by 2026-12-11; and `docs/charter/11-earn-its-place.md`, new content rather than a pre-existing part, so it gets the same prereg-page plan shape and measure-by instead of grandfathering.
- New script, `scripts/harness-inventory`, Python 3 standard library only: ranks ledger-declared parts by an estimated token cost (`ascii_bytes / 4 + non_ascii_chars / 1.5`), marked `*` when a row instead carries `measured_tokens`. A `hook` or `dispatch` row without a `measured_tokens` override prints `exec` (not sized from disk) and ranks after every sized row; a card, skill, memory, or shared row without a `measured_tokens` override and with no file on disk prints `absent`. `load_ledger` rejects a malformed ledger (duplicate key, a non-enum `kind`/`loads`/`status`, or a `sources` list with a non-string entry) with exit 2 instead of crashing or silently passing it through. `--check` exits 1 naming each offender: a skill, registered hook, charter section, or `AGENTS.md` twin on disk with no ledger row; a non-numeric `measured_tokens`; an `untested` row with no string `plan`, or a non-grandfathered plan missing `owner` or a `measure_by` that does not match `YYYY-MM-DD`; a `safety` row with no `reason`; or a `helps`/`no-effect`/`hurts` row with no `sources`. Table cells escape `|` so a pipe in `plan`, `reason`, or `sources` cannot add a column. Regression test: `scripts/test-harness-inventory.sh`.
- New preregistration guide, `docs/evals/README.md`: the ledger's field shapes (including that a `plan` is always either `"none (grandfathered)"` or a pointer to a prereg page, never a bare review-style label), the disqualifier words a fair test is checked against, a note that a grandfathered row gets its owner and measure-by date when the master reaches it in `harness-inventory`'s rank order, why a charter section is seeded at `loads: "every session"` despite loading one section at a time, and a preregistration template with its headings.
- Five skills vendored verbatim from `affaan-m/ECC` at commit `b38be6a7f6350964d59328b52f0624e1d1d552d1` (hash-checked against the upstream file), each with its own `LICENSE` (MIT) and `SOURCE.md` (origin, commit, fetch date, hash, selection reason, a vendor-neutral reading of every Claude-only phrase it still carries, and any known gap in the vendored text that is upstream-only to fix): `skills/learn-eval`, `skills/growth-log`, `skills/agent-security-hardening`, `skills/skill-host-compat`, `skills/loop-design-check`. None of the five `SKILL.md` or `LICENSE` files is edited from upstream.
- `MANIFEST.json` retains 151 required paths; this release changes only its `template_version` to `v0.5.312`.

- The ledger plan strings in `docs/evals/evidence.json` and the earlier `2026-11-11-earn-its-place-and-ecc-skills` fragment now name a peer workspace survey instead of a workspace by name.

- A codex launch without the bypass flag now adds `-c sandbox_workspace_write.network_access=true` to `-s workspace-write`. Measured 2026-11-10 on codex-cli 0.167.0 (Orca 1.4.255): `-s workspace-write` alone denied the Orca CLI's own socket connect with `runtime_access_denied` (EPERM), stopping a codex worker's `worker_done` and `ask` at a human-only approval prompt; the added key restores that connect, and a `touch` outside the worktree still fails.

- The read-proof token's `config/gitleaks.toml` allowlist entry moves from `regexTarget = "match"` with the unanchored regex `\back-[0-9a-f]{12}\b` to `regexTarget = "secret"` with the anchored regex `^ack-[0-9a-f]{12}$`. Measured: the old entry cleared `ACCESS_TOKEN="ack-<12 hex>-real-secret"` entirely, because a match-target regex is compared against the whole matched secret and the unanchored token shape matched as a substring of it. The new entry clears only a secret that IS the token.
- `master-ops/scripts/test-redaction-read-token.sh` no longer hardcodes the scan two directories above itself. It walks up from its own directory looking for a sibling `scripts/redaction-scan.sh`, which an install finds one level up (ships from a top-level `scripts/`) and the authoring template finds two levels up (ships from a nested `scripts/`), and SKIPs only once every level to the filesystem root has been tried. Its assertions now measure the three cases above: a token-only file is not flagged, the prefixed real secret is still flagged, and a fake AWS key sharing a line with the token is still flagged.
- `master-ops/scripts/template-check` gains an `advisories` key, which never fails the check. It reports when an install's `config/gitleaks.toml` exists but has no `[[allowlists]]` entry matching the read-proof-token shape above, with the exact TOML block to paste; `config/gitleaks.toml` stays seat-owned, so the template still never writes it. `master-ops/onboarding/upgrade.md` documents the check and the block. The onboarding generator does not render `config/gitleaks.toml` for new installs, so there is nothing to update there.
- `template_manifest.py`'s `_is_normalized` rejects an `instance_owned` entry containing a null byte, the same way `template-apply`'s `normalize_rel` already does, so malformed metadata cannot pass manifest validation.
- `template-check`'s read-token advisory now also flags a surviving legacy `[[allowlists]]` entry (any entry whose regexes mention the `ack-` shape but is not the anchored `regexTarget = "secret"` form), telling the install to replace it rather than paste the new block beside it; it also reports a non-failing "could not inspect" advisory on an unreadable or malformed `config/gitleaks.toml`, and treats a non-list `allowlists` value as no entries instead of raising. `test-redaction-read-token.sh` adds a fourth row: the token written as a quoted key assignment (`access_token = "ack-<12 hex>"`) is still flagged, since the assignment rule's secret is the whole assignment, by design — a token belongs only in a worker's completion message, never in a committed file.

- `test-product-path-guard.sh`'s `run_worker()` now pins `MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0`, like the other runners in the suite, so the allowed interpreter-read case in worker mode still holds when the suite runs with `MOGUI_PRODUCT_GUARD_FAIL_CLOSED=1` exported from the caller's environment.
- `scripts/memory-link-check`'s `FENCE_RE` now matches a fence opener or closer indented by at most three spaces, matching the CommonMark rule that four or more spaces makes an indented code block, not a fence; a four-space line that merely looks like a fence no longer swallows the links that follow it. A backtick fence opener whose info string itself contains a backtick is also no longer accepted as an opener, matching CommonMark.
- `docs/runbooks/memory-link-check.md` and `docs/runbooks/product-path-guard.md` are narrowed: the memory-link-check doc states exactly which fenced and inline-code shapes the checker handles (and the two it does not), and the product-path-guard doc states that an empty or unset `MOGUI_WORKER_WRITE_ROOT` means master mode, not a refusal, and that `dispatch` sets it to a non-empty absolute path on newly created Claude panes; Codex uses its sandbox instead.
- `scripts/worker-wait`'s `_worker_list` now raises `WorkerListError`, naming the shape it got, when a `worker-list` result parses but is not a dict, or its `workers` value is missing or not a list, instead of silently reading it as zero dispatches; `{"workers": []}` still reports a genuinely empty run (issue #219).

## v0.5.304

Release v0.5.304 (2026-11-10): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.304 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.304.

- Added `scripts/memory-link-check`, a standard-library tool that sorts a memory directory's missing `[[name]]` links into `typo`, `tracker-key`, `not-yet-written`, and `invalid`, so a near-miss on an existing file fails the check while a deliberate placeholder does not. See `docs/runbooks/memory-link-check.md`.

- Each claude worker now has one write root. `product-path-guard.sh` gains a worker mode (`MOGUI_WORKER_WRITE_ROOT`): a file-tool write or a parsed Bash write outside that root is refused with a message naming the root and the path; `product_repositories` is not read; master mode is unchanged. `dispatch` writes `<state dir>/worker-settings/<task-id>.json` per claude dispatch, where the state directory is `MOGUI_STATE_DIR` when set and `~/.mogui` otherwise, (two `PreToolUse` matchers running the guard with the worktree as root) and launches the worker with `--settings` on that file. A reused pane (`--terminal`) is not covered: a running claude keeps the hooks it launched with (measured 2026-11-10), so `dispatch` writes no file there and prints `write root: not enforced on a reused pane`. Of the file-tool writes and the Bash writes the guard parses, only `/dev/null`, `/dev/stdout`, `/dev/stderr`, and `/dev/tty` stay writable outside the root (an opaque interpreter body is admitted; charter 04, claude row, 2026-11-10), and the refusal message names an outside path only when that path caused the refusal. No cleanup path removes the file yet.
- codex launches with `-s workspace-write` when `codex_bypass_approvals_and_sandbox` is false. Measured 2026-11-09 on codex-cli 0.167.0: without it the pane ran `danger-full-access` and wrote into the enclosing repository root; with it the same write failed with `Operation not permitted`.
- `dispatch` stops at startup with an error when `approval-prompt-markers.txt` is unreadable or holds no marker. The dispatch pane classifier gains the class `approval`, read from the shared `approval-prompt-markers.txt`, deciding with `hook-trust` and `limit` regardless of the pre-inject state. The delivery line reads `class=approval`, the wrapper prints the pane handle and the `worker-pane-sweep` command, exits 5, and records a `finding`. codex's "Hooks need review" modal is added to `HOOK_TRUST_MARKERS` so it stays `hook-trust`.
- Charter 04 "Worker Launch Approval Posture" is a dated coverage table, one row per runtime `runtime_command()` names (launch posture, covers, measured not covered, write-root guard) instead of one flag per runtime read as total.
- The contract FIRST ACTION template states that the worktree is the worker's only write root.

## v0.5.301

Release v0.5.301 (2026-11-09): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.301 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.301.

- The template no longer ships incident records. The twelve `docs/blame/BLAME-2026-08-*.md` files were one workspace's records and now live with the seat that wrote them; `docs/blame/` keeps a README on the template side that explains the genre, and an install's own records are instance-owned.
- `MANIFEST.json` gains an `instance_owned` key: path prefixes and exact paths that `template-apply` and `template-check` treat as instance-owned. Files under an instance-owned prefix are left out of `files`; exact paths stay in `files` and are skipped on Upgrade. `scripts/generate-manifest --check` fails if a `files` entry falls under a prefix. `template-apply` and `template-check` read the key, and fall back to the built-in list in `scripts/template_common.py` for a manifest written before it existed.
- `template-check` reports instance-owned paths present on the install under a new `instance_owned` key, except `.beads/` contents, which it does not walk (tracker internals). An instance-owned path is never `absent_required` and never `unknown_present`, so an install that has not yet written one of its own records no longer reports drift.
- The redaction gate no longer fails when a worker's acknowledgement token (`ack-<12 hex>`) appears in a committed file. The token shape is globally allowlisted in `config/gitleaks.toml` with the regex `\back-[0-9a-f]{12}\b` and is documented as a non-secret because it carries no sensitive data. Fixes: redaction gate false-positive on read-proof tokens (measured 2026-11-09).
- The standing rule `ack-token` remains: type the token in the completion message only, never in a commit, pull request body, or review reply. A committed token proves nothing about reading the contract. The test `master-ops/scripts/test-redaction-read-token.sh` measures the gate behavior with two fixtures: one read token (must pass) and one fake AWS key (must fail).
- Dispatch delivery now asks Orca first whether the injected prompt started a turn: the `dispatch --inject --json` reply's `prompt.stages`, then, unless the pane was already running a turn, up to five one-second reads of `orchestration worker-show --full` for `projection.stage.activity: working`. When Orca reports a turn, the pane text loop is skipped and the class is normally `agent-started`; `done`, `hook-trust`, and `limit` keep their precedence. Otherwise the pane loop decides as before. The delivery line ends in `source=orca:turn_started`, `source=pane-read`, or `source=dispatch:completed` when the dispatch record already reads `completed`, and the `dispatch_launched` event records the same value as `delivery_source`.

- Fixed: five `pytest` cases that only failed inside an Orca worktree. `bootstrap()`'s dual-instance
  check seats on `os.getcwd()` when no `seat_root` is given, so a real `claude` process parked at the
  same cwd, routine when a worktree holds more than one agent, reported a false `SEAT_PEER`. The
  `master-bootstrap`/`master-recover` CLIs have no way to pass `seat_root`, so an optional
  `MOGUI_SEAT_ROOT` env var override (same name `mogui_log.py` already reads for the same question)
  lets a caller opt the live cwd out without changing the unset-var default. A `MOGUI_SEAT_ROOT` that
  does not resolve to an existing directory raises `BootstrapError`.

## v0.5.296

Release v0.5.296 (2026-11-09): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.296 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.296.

- Codex dispatch now retries with up to five reads when the footer's reasoning effort is still applying, instead of failing immediately on the first read. The retry budget increased from three, spaced three seconds apart, giving a slow footer repaint up to twelve seconds to complete.
- Dispatch delivery now recognizes when a pane shows a running turn by matching "esc to interrupt" or "esc:cancel" in the status line, and reports `class=agent-started` for that state. Previously, a turn running in the pane would remain classified as `prepared-prompt` until the turn completed.

## v0.5.294

Release v0.5.294 (2026-11-08): master-ops/TEMPLATE-VERSION and master-ops/MANIFEST.json move to v0.5.294 alongside the changelog fold, and the root CHANGELOG.md rolls its Unreleased section into 0.5.294.

Fixed: `PREPARED_UNICODE_PROMPT_MARKERS` now recognizes the codex CLI's "Ask Codex to do anything" prepared-prompt placeholder, so codex dispatches no longer read as `UNVERIFIED`.

Fixed: `README.md` now says the public explainer walks through twenty-seven mechanisms, three walkthroughs, and eight concept notes, matching what is measured on the explainer's own `main`.

Fixed: `docs/internal/release-runbook.md` section 3 now exports `REDACTION_EXTRA_PATTERNS` before the release gates run and explains where `redaction-inventory`'s exit 2 comes from and why a generic-only `redaction-scan.sh` run is not a clean pass.

Fixed: `DISPATCH_FROM_TERMINAL` now passes `--from` on orchestration `task-create` and `dispatch` calls.

The skill-composition guide now refers to the peer seat's operations repository generically while omitting the unlocatable commit hash.

## v0.5.288

One reader for orca orchestration JSON, old and 1.4.246+ shapes (2026-11-07, measured against orca 1.4.249):

- New `scripts/lib/orca_json.py`: `task_id`, `run_id`, `terminal_handle`, `dispatch_id`, `dispatch_status`, `delivery_id`, `messages`, `workers`, `next_cursor`, and `parse_envelope`. The shape-varying readers (`task_id`, `run_id`, `terminal_handle`, `dispatch_id`, `dispatch_status`, `workers`, `next_cursor`) read the pre-1.4.246 key path first and the 1.4.246+ path second; `delivery_id` reads the one key that exists before 1.4.246 and returns None after, `messages` uses the same key in both shapes, and `parse_envelope` decodes the envelope. Not migrated in this release: `scripts/spawn-test` still reads `result.run.id`, and `scripts/dispatch-smoke` still reads `result.dispatch.status`; on 1.4.246+ those reads return no value (see `docs/runbooks/orca-json.md`). The migrated shape-varying readers in `dispatch` and `worker-wait` now route through here instead of a one-off `jqf` expression or a direct `.get()` chain, so a future change to one of these normalized fields touches this module and its test, nowhere else. `terminal list` and `check`'s streaming envelope (`worker-wait`'s `_terminal_list`/`_last_non_keepalive`) are not migrated; see `docs/runbooks/orca-json.md`.
- `scripts/dispatch`: the four `jqf` readers for `task-create`, `terminal create`, `dispatch --inject`, and `dispatch-show` now call the module; an empty read prints the first 200 characters of the raw response to stderr before the existing failure line, so the next shape change is visible instead of silent.
- `scripts/worker-wait`: `_resolve_bound_run`, `_worker_list`'s accounting, and the `check`/ack delivery handling in `_wait_for_message` and `_flush_ack` now route through the module. A worker row's "still active" status (old `dispatchStatus: dispatched`, new `outcome: in_progress`) normalizes to `in_progress` either way. A heartbeat batch with no `deliveryId` (always true on 1.4.246+, which dropped the field) no longer prints a warning: `--ack` is a no-op there and a consuming `check` already marks the batch handled. The prior `ack` still carries forward unchanged, so it is not discarded.
- `scripts/harness-selfcheck.sh`: new `Orca: <version> (last install <mtime>)` line, appending `changed since <old>` when `~/.mogui/orca-version.txt` recorded a different version on the previous run.
- `scripts/test-orca-json.sh`: one fixture per shape per module function, plus `parse_envelope`'s trailing-human-line and multi-document cases, each new-shape/new-only case re-run against a mutant that reads only the old path to prove it can fail.
- `scripts/test-worker-wait.sh`: one new-shape `worker-list` fixture (DEAD verdict via `outcome`/`terminal`/`nextCursor`) and one `check`-without-`deliveryId` case, each with its own old-path-only mutant. The existing sed-mutant cases for `worker-wait` now stage `lib/orca_json.py` and `mogui_log.py` alongside the mutated copy, since the script now hard-depends on its `lib/` sibling.
- The `terminal create` / `dispatch --inject` new-shape key names (`terminalHandle` or `handle` for the terminal reader) come from a peer seat's report, not an independent re-measurement in this change: `orca orchestration task-create`/`task-update` real calls are blocked for a dispatched worker (`worker_cannot_coordinate_own_run`), and creating a real worker terminal was judged out of scope for this change's blast radius. `run-current` and `worker-list` were measured directly against a live orca 1.4.249.
- `scripts/test-dispatch-runtime.sh`: the codex start-screen wiring tests extract `dispatch`'s shell functions by awk range; the new `orca_json_read` call inside `dispatch` added a second `if` block the old range stopped inside, leaving an unclosed `if` and a syntax error in the generated scratch script. Both wiring tests now extract `orca_json_read` alongside the others and stop the range at the next bare `fi`.

CI runs the shell tests from a rendered copy of master-ops (2026-10-29):

- New `rendered-shell-tests` job in `.github/workflows/gates.yml`: renders `master-ops` with `template-apply --write` the way an operator's install does, then runs the same `scripts/test-*.sh` loop against the rendered copy, catching a test that passes unrendered in CI and fails only once `{{PLACEHOLDER}}` tokens are filled in (#186).
- `test-dispatch-unavailable-runtime.sh`: the nine fake-gate fixtures no longer carry a literal `{{RUNTIME_ROOT}}` substring a whole-tree render would rewrite into a broken path; the one case that must reach the gate now derives the real gate path from `dispatch`'s own `GATE=` line instead (#186).
- `test-seat-check.sh` and `test-template-currency-line.sh`: SKIP with one line when `SELFCHECK_BIN` (`scripts/harness-selfcheck.sh`, instance-owned) is absent, instead of failing on a file a template-only render never creates (#186).
- `test-hook-verdict.sh`: the role-state "pass path" case now builds its own scratch `role-state.md` fixture instead of depending on this repository's own instance-owned `docs/runbooks/role-state.md`, which a rendered copy never has (#186).
- `test-product-path-guard.sh`: the `unsubstituted-runtime-root-token` case SKIPs when the hook's `RUNTIME_ROOT` sentinel has already been substituted, instead of failing on the hook's correct post-render behavior (#186).

Workspace card scope sentence (2026-10-28):

- In the generated `workspace-card/CLAUDE.md` and `workspace-card/AGENTS.md`, replace the opening line `You are the ops master of this workspace.` with a scope sentence naming the appointed master and its dispatched workers, so a session that already holds another role does not read the card and claim the master role (#207).

Product-path guard quoted newline (2026-10-27):

- Treat only an unquoted, unescaped newline as a command separator in the
  product-path guard. A newline inside single or double quotes stays part of
  its word, so `touch '<LF>' <product path>` is blocked instead of being split
  into two harmless-looking segments; a backslash newline is removed as a line
  continuation, as bash does.
- Deny a Bash command that contains an ANSI-C quote opener (`$'`, an
  unescaped `$` right before `'`, outside single quotes, double quotes, and
  comments) as unparseable in both modes, because bash reads `\'` inside it as
  an escaped quote and the guard's lexers do not, so `echo $'\''<LF>touch
  <product path><LF>#'` was allowed while bash ran the touch.
- Close three more lexer divergences in the product-path guard: a line
  continuation between `$` and its quote no longer hides the ANSI-C opener;
  an escaped heredoc operator (`ls \<<EOF`) no longer strips the following
  command lines as a body; and an unquoted-delimiter heredoc body is denied
  under `FAIL_CLOSED=1` when it contains `$(`, a backtick, or a `${...@P}`
  prompt-expansion transformation, because bash expands them into code. The
  deny reason recorded is `heredoc body expansion`, filed in the event log
  under the same `unresolved_target` bucket an unparseable command lands in.
  A bare `${...}` parameter expansion without `@P` runs no code and is not
  denied on its own. A line continuation inside the body is removed before
  this check, matching bash's own line-continuation removal. In legacy mode
  (the default) that body is instead admitted only when it names no product
  root and the shell's own working directory is not already inside one; the
  same `cd`, redirection-into-root, and product-root scrutiny already
  applied to an interpreter-fed heredoc body decides it, so a benign opener
  such as `$(date)` still passes outside a product root.
  Upgrade cost: a legacy-mode body that hides a product-root write behind
  obfuscation the shared scrutiny does not yet model can still pass;
  tightening that later means extending the shared scrutiny function, not
  this check.
- The legacy-mode product-root scrutiny above tested the body text for the
  configured root's exact realpath string, so a symlinked spelling, `~/...`,
  a `./`- or `../`-relative spelling, or a bare relative spelling with a
  slash all resolved into the root without that string ever appearing and
  were admitted. It now resolves each such body token against the shell's
  working directory and checks the result, the way the redirection-into-root
  check already does for a redirect target, so every one of those spellings
  denies. A bare directory name with no slash at all (`rm -rf product` with
  the working directory beside the root) is a known gap left for a later
  round.
- That body-token resolution split on plain whitespace, so a product root
  whose own name has a space in it (`$(touch '<root with a space>/x')`) was
  cut into fragments at that space and never resolved whole, even though it
  was quoted. The split is now quote-aware (`shlex.split`, falling back to
  the previous whitespace split when it raises), and the exact-root
  substring test is checked first and kept alongside the token split rather
  than replaced by it, so a spelling the tokenizer still cannot cleanly
  isolate is caught the same way.
- A `cd` earlier on the same line as the heredoc operator changes the
  directory a relative body path resolves against, but that `cd` sits on the
  operator's own line, outside the stripped body the root/`cd`/redirect
  scrutiny inspects, so it passed unscrutinized. In legacy mode a `cd`
  anywhere before the operator on that line is now treated the same as one
  found inside the body itself and denies in both checks: the
  unquoted-body-expansion check reports `heredoc body expansion`, filed
  under `unresolved_target` like the rest of that check's denials, while
  the interpreter-fed heredoc scrutiny reports `opaque interpreter heredoc
  body may contain an unparsed write`, filed under `guarded_target` since
  that body may hold a real write. Upgrade cost: a `cd` to a directory with
  no relation to any product root, on the same line as an otherwise benign
  heredoc, now denies too (`cd /tmp && cat <<EOF` with a `$(date)` body).

`master-ops/scripts/dispatch` scopes a codex worker's model probe to its own rollout instead of the
newest rollout across every account and date: the script snapshots the rollout files before the worker launches and
selects the one file that appears afterward, reporting `PROBE_STATE=unavailable` instead of guessing when
no new file appears or more than one does. The codex rollout glob now resolves
its accounts directory through `codex_accounts_dir` (the `CODEX_ACCOUNTS_DIR` override, then an
OS-specific default) instead of a hardcoded macOS path, so it also reaches the rollout tree on Linux.

`scripts/model-probe-rollout` tolerates whitespace around the `"model"` field's colon and takes the
first `"model"` field on a line with `grep -o`'s left-to-right match order instead of a greedy regex
that landed on the last one; an unreadable rollout file now takes the same exit-1 path as a missing
one.

`master-ops/scripts/test-dispatch-runtime.sh` extracts the `jqf()` helper with the same brace-matching
`awk` already used for `tier_for_model()`, since `jqf()` is no longer a single physical line.

Guard sentinel and Task retry corrections (2026-10-13):

- Keep the product-path guard's unsubstituted `{{RUNTIME_ROOT}}` sentinel out
  of template replacement, so an installed hook accepts its default runtime
  config path instead of blocking every tool call.
- Document Orca 1.4.224's coordinator-worktree Task binding, the
  `terminal_worktree_mismatch` from cross-worktree `worker-start` retries, and
  the `dispatch --inject` recovery path.

## v0.5.278

Release v0.5.278 (2026-10-26): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to
v0.5.278 alongside the changelog fold, and the root `CHANGELOG.md` rolls its Unreleased section into
0.5.278.

`labeler.yml` now also triggers on `labeled` and `unlabeled`, with a new `assignee follows the turn`
step: every run sets the assignee to the author while `waiting-user-response` is on and the author
is not a bot, and to the maintainer otherwise. An assignee other than those two logins stays as it
is. Every assignment check reads current assignees first, and a 404 from a removed account does not
fail the workflow. The step runs in its own `assignee` job with its own concurrency group and
`cancel-in-progress: false`, so a push or a second label event queues behind it instead of
cancelling it mid-run. Every surviving run reconciles the desired assignee from the pull request's
current labels instead of the triggering event, so it converges to the same assignee no matter which
job starts first.

`product-path-guard.sh` denied a `cd` target as unresolvable in two ordinary shapes: a redirection inside the same segment (`cd <dir> 2>/dev/null && ...`, which tokenizes the redirection operator off into its own tokens) and a command on the next physical line (`cd <dir>` followed by a newline then another command, since the tokenizer treated the newline as plain whitespace and merged both lines into one segment). Both now resolve: a redirection operator and its target are dropped from the `cd` operand count before counting, and a newline ends a segment the same way `;` does, so each line is checked on its own. A `cd` into a product root still denies, whether reached through a redirection-bearing segment or a later line, and a redirection target that itself resolves into a product root still denies with the existing redirection reason.

A second pass closed four gaps the first round left open. A spaced digit before a `cd` redirection operator (`cd /outside 2 > /dev/null`) was dropped from the operand count as if it were a file descriptor attached to that operator, letting the guard's modeled directory move outside a product root while a real shell, rejecting the same `cd` as a two-target command, stays inside it; the digit is now sentinel-marked before lexing only when it is lexically attached to the operator in the source text, so a spaced digit still counts as a second operand and the `cd` still denies. A `cd` redirection target containing `$`, a backtick, a glob character, or a `~` not followed by `/` reached the guard as literal text and resolved outside a product root even though a real shell would expand it to a path inside one; such a target is now denied before any resolution. An unquoted `#` comment let the lexer's own comment handling swallow the line's closing newline along with the next physical line, silently turning that next line's command into extra arguments of the commented one; the comment is now stripped up to, but not through, its newline before lexing. A `cd` segment's input redirection (`<`, `<&`, `<<<`) was still counted as an unresolved operand even though it only reads; it is now dropped from the operand count without a product-root check on its target.

A third pass closed a gap the second round left open. A `cd` segment carrying a redirection, output or input, advanced the guard's modeled directory to the `cd` target unconditionally, even though a real shell resolves that segment's own redirection before running the `cd` builtin and aborts the move when the redirection target cannot be opened; a later relative write then resolved against a directory the shell never actually entered and landed inside a product root undetected. The assignment to the modeled directory is now conditional on the segment carrying no redirection at all, so a `cd` whose redirection target cannot be opened leaves the modeled directory where it was, and a write that follows still resolves against the real, unchanged location.

A fourth pass closed a gap the third round left open in fail-closed mode. The legacy denial for entering a product root only fires when fail-closed mode is off, so when it is on, a redirection-bearing `cd` into a product root passed unmodeled: the third round keeps the guard's modeled directory outside the root for that shape, while a real shell still moves into it, since an output redirection to a path like `/dev/null` does not stop the move. A relative write right after then resolved against the real, inside location while the guard still checked it against the stale, outside one. A `cd` segment that carries a redirection and whose target resolves under a product root now denies in every mode, right after the target is computed.

A fifth pass closed two gaps a review found in the fourth round. A `cd` segment's own input redirection target was dropped from the operand count with no expansion check at all, even though bash expands that target the same way it expands an output target before opening the file; both kinds of target now go through the same expansion refusal, and the product-root write check stays on the output target alone. A `cd` operand itself can also carry an expansion character that the guard's own path resolver reads literally; since bash expands that operand before the `cd` builtin ever runs, such an operand now denies with the same message as a malformed operand count, in every form, with or without a redirection on the same segment.

`WorkerReaper._check_worktree_safe_to_remove` (`src/master_runtime/core/worker_reap.py`) reads `git status --porcelain`, which never lists ignored files, so a worker worktree whose `.gitignore` covers rendered media lost that media with `git worktree remove`. `reap()` now runs a third check once the clean and merged checks pass: `_ignored_media(worktree_path)` runs `git status --porcelain --ignored --untracked-files=all -z` and matches its `!! ` paths against `IGNORED_MEDIA_SUFFIXES` (`.mp4 .webm .mov .mkv .wav .mp3 .flac .png .jpg .jpeg .gif .webp .pdf`, case-insensitive), recorded as `measurements["worktree_ignored_media"]`. A clean, merged worktree holding matching ignored media is left in place with `worktree_left:<path>:ignored_media:<count>`; `scripts/worker-reap --remove-ignored-media` (and the matching `WorkerReaper`/`reap()` parameter, both defaulting to off) overrides that positive count and removes the worktree anyway. A git failure during the scan leaves the worktree in place with `worktree_left:<path>:ignored_media_unmeasured` regardless of the flag. An ignored file outside the suffix list, such as a stray `.pyc`, does not block removal. `docs/runbooks/worker-reap.md` documents the new condition and measurement key.

`master-ops/scripts/dispatch-smoke` now prints the artifact it judged to stderr before its `cleanup` trap removes the scratch state directory and worktree. A new `print_artifact LABEL PATH [MAX_LINES]` function writes the label, the path, and one of `absent`, `empty`, the first `MAX_LINES` lines of a file (5 by default), or an `ls -la` listing for a directory. The five branches that previously named a step and exited with nothing left to inspect call it before `FINAL_RC` is set: `no-scratch-ledger-row` (the ledger file and the `$STATE` directory), `leak` and `concurrent-writer` (the ledger path, alongside the added rows that already printed), `contract-read step=missing` (`SMOKE.txt` and the worktree root), and `contract-read step=mismatch` (`SMOKE.txt`). Stdout is unchanged: every `smoke FAIL ...` line and the pass line keep their exact text. `master-ops/docs/runbooks/dispatch-smoke.md`'s look-next table points each affected row at the label its print uses.

Four fixes from ops PR #24's cubic review (`mgm-jme8`). `standing_rules_append_test` in `scripts/test-dispatch-runtime.sh` now pins `DISPATCH_STANDING_RULES` and `DISPATCH_STANDING_RULES_LOCAL` to its own fixtures inside the generated snippet, so a seat whose wrapper already exports those names no longer makes the case read the seat's real files; a new `standing_rules_missing_file_test` covers the companion fix below. `scripts/test-loop-check.sh`'s pick and count fixtures for Case 27 gain a `contracted` and a `dispatched` row whose ids are also in the ready set, so a filter that excluded only `picked`-state rows would now fail where it used to pass by coincidence. `rules/standing-rules.md`'s `## voice` block no longer cites `docs/runbooks/review-voice.md` by a path a worker in a product-repository worktree does not have; it states the rules a worker can follow directly and names the file's location in the template checkout instead. Before this fix, the gate validated a contract's `standing_rules` names against its bundled template copy while the append step (`standing_rule_block`) read the missing install file and found nothing, so a passed contract could not be delivered. Now `scripts/dispatch` refuses with exit 10 (the precondition code `docs/runbooks/dispatch-smoke.md` already maps) and the missing path, before the gate call, when its own `rules/standing-rules.md` is absent and no `DISPATCH_STANDING_RULES` override is set. A round-two cubic pass on this PR also moved `test-dispatch-runtime.sh`'s block extraction for this guard from a quoted string carrying an escaped `\$` to anchored `/^.../$/` regexes, so a non-gawk `awk` extracts the same block.

`master-ops/scripts/dispatch` reads two optional instance runtime config keys for codex workers. `codex_reasoning_effort` (`minimal`, `low`, `medium`, `high`, `xhigh`, or `max`) replaces the hard-coded `xhigh` in both the launch line and the start-screen footer check, and `codex_bypass_approvals_and_sandbox: true` appends `--dangerously-bypass-approvals-and-sandbox` as an explicit operator opt-in and prints a warning on stdout; the per-dispatch `host_diversity_audit` ledger line records the choice as `codex_bypass` (`true` or `false`). Only a codex dispatch reads the keys. Absent or null keys leave the launch line unchanged, and an invalid value stops a codex dispatch with exit 2. An installation that chose another effort or the bypass can now take template upgrades whole without losing that choice. Measured 2026-10-24 on codex-cli 0.164.0 with one unreviewed hook in a scratch codex home directory: the "Hooks need review" modal appears the same with and without `--dangerously-bypass-approvals-and-sandbox`, so a bypass launch still goes through the hooks vet.

`scripts/onboarding-preflight.sh` adds an essential `agent-route` check for a `claude` or `claude-code` agent CLI. It fails when `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`, or `ANTHROPIC_API_KEY` is set in the `env` block of `settings.json` in the Claude config directory (`$CLAUDE_CONFIG_DIR`, default `~/.claude`) or in the shell, and names each source it found (`settings.env.<VAR>`, `shell.<VAR>`). A `settings.json` it cannot read (malformed JSON, a non-object top level or `env`, or no `python3` to read it) fails as an unmeasured route, and `PREFLIGHT_ALLOW_AGENT_PROXY=1` does not pass it. Measured case: a vendor setup command (`vercel ai-gateway setup`) rewrote the agent config to a proxy that did not serve the configured model, and every request failed with 429 with nothing pointing at the rewrite. `PREFLIGHT_ALLOW_AGENT_PROXY=1` turns an intentional proxy or direct-key override into a PASS that names the route; `PREFLIGHT_WAIVE=agent-route` also works as for any check. For any other agent CLI, or none selected, only `agent-route` itself reports not measured, so the essential label stays visible; with `ORCA_AGENT_CLI` unset, the separate `agent-cli` failure stands. `master-ops/onboarding/01-preflight.md` lists it under Verify.

The workspace session card gains an optional file for installation-specific sections. `workspace-card/CLAUDE.md` and `AGENTS.md` (still byte-identical) now say: if `{{OPS_REPO}}/workspace-card/LOCAL.md` exists, read it after the card; its additions never override any rule on the card; absent, nothing changes. The pointer is plain prose, not an include, so every agent host reads it the same way. `workspace-card/LOCAL.md` is added to `INSTANCE_OWNED_EXACT` in `scripts/template_common.py`, so `template-apply` skips it as instance-owned and `template-check` does not report it as unknown; the template ships no copy and the manifest does not claim it. `onboarding/upgrade.md`, the `template-apply` header, and `workspace-card/README.md` (new "Local extension" section) name the path. `onboarding/upgrade.md` gains step 8, which redeploys the card pair to the workspace root with the owner's confirmation after a write pass rewrote it, so the pointer reaches the card the master reads. An existing install needs no action until it wants the file: move its own card sections into that file, then upgrade and redeploy the card pair.

Fixes from a real founding install. Placeholder sentinels in `product-path-guard.sh`, `harness-selfcheck.sh`, `template-apply`, and `onboarding-rehearsal` are split strings, so the step 05 fill no longer substitutes them and the sentinel checks keep working. `template_common.py` builds its token list from split braces so the step 05 Verify scan passes after a fill. `role-state-inject.sh` reads an optional `Execution rule:` line from the instance role-state file, else the default. Onboarding now checks that Orca's worker worktree base sits outside the workspace root (step 04), writes a per-checkout `claudeMdExcludes` so product sessions skip the root session card (step 05), accepts the `<repoId>::<path>` folder seat shape reported by Orca 1.4.224 (step 04), and tells the owner that `master-succeed spawn` runs `claude` with `--dangerously-skip-permissions` (step 09).

## v0.5.265

Release v0.5.265 (2026-10-24): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to v0.5.265 alongside the changelog fold.

`codex_hooks_vet_homes` in `master-ops/scripts/dispatch` skipped every codex home with no `hooks.json` and returned 0 when every home was skipped, so a codex "Hooks need review" modal triggered by a hook source outside its enumerated homes was auto-answered with no hook command ever read. It now counts the homes it actually measured and fails closed, printing one line and returning 1, when that count is zero; a measured-and-passing or measured-and-failing set behaves exactly as before. `codex --help`, `codex plugin list --help`, `codex doctor --all`, and a read-only listing under `~/.codex` found no single plugin-hooks home in the shape the function already enumerates, only a per-marketplace, per-plugin, per-version cache that grows as plugins install, so that gap stays documented as found and nothing was guessed. `master-ops/scripts/test-dispatch-runtime.sh` gained the `all_homes_missing` and `one_home_measured` cases plus a failability line for the new guard, and `master-ops/docs/runbooks/worker-wait.md` now describes the refusal instead of the old no-file explanation.

A contract may now open with a typed front matter block (`tier`, `runtime`, `repo` required; `budget`, `writes`, `standing_rules` optional), parsed and validated in `DispatchGate.check` before any Orca call. An unknown key, a missing required key, or a malformed line all refuse with `CONTRACT_FRONT_MATTER`; a declared tier or runtime that does not match the dispatch refuses with `CONTRACT_TIER_MISMATCH` or `CONTRACT_RUNTIME_MISMATCH`, a runtime that is not eligible for the declared tier refuses with `RUNTIME_NOT_ELIGIBLE` (eligible means the runtime appears in the policy's `runtimes` list and the declared tier exists, the same list for every tier until the policy carries a runtime-to-tier join), and an unrecognized `standing_rules` name refuses with `STANDING_RULE_UNKNOWN`; a contract with no block only warns (`CONTRACT_FRONT_MATTER_MISSING`) this release. The validated object is exposed on `GateDecision.front_matter` and in the CLI's JSON (never the raw form behind a refusal), so `master-ops/scripts/dispatch` reads named `standing_rules` blocks straight off the gate's own recorded check instead of re-parsing the contract, and appends each block's text to the dispatched spec, checking the never-overwritten instance overlay `master-ops/config/standing-rules.overlay.md` first and the template-layer `master-ops/rules/standing-rules.md` second, so the overlay's own text wins when both name the same block. Five canonical blocks ship: `headless`, `ack-token`, `placement`, `voice`, `pr-house`.

`master-ops/scripts/dispatch`'s unicode prompt marker now also matches a fresh `claude` pane's placeholder arrow line (the arrow, a no-break space, then `Try "..."`, measured 2026-10-23), so a pane whose prompt never emptied is no longer read as `unknown` before an inject even lands. `delivery_result` takes a third argument, the dispatch record's own status, and reports a new `done` class when that status reads `completed` even while the pane sits back on a prepared prompt, which is what a worker finishing inside the delivery window actually looks like; the printed line carries the new `status=` field alongside `pre=`, `post=`, and `class=`. `master-ops/scripts/dispatch-smoke`'s `normal_case_verdict` treats `done` as a pass like `agent-started`, and folds a `completed` dispatch status into its `unknown` verdict so the seat reads one combined line instead of two that disagree. The runbook table and both test suites cover the new class and the folded verdict, each with a failability line.

`master-ops/scripts/loop-check` now rejects a negative `compactions-seen` header value as malformed, naming line 5, matching the existing check on a negative `--compactions` count. The loop runbook's pick step now excludes every id already in the progress table, whatever its state, so a finished or blocked row is never picked again, and the round's `--ready-count` applies the same exclusion so the count and the pick pool always agree. The runbook's dispatch step now checks the owner's stop file before dispatching a contracted row, and section 5's drain step says a `contracted` or `picked` row needs no drain since nothing has been dispatched yet.

`master-ops/docs/runbooks/dispatch-smoke.md`'s exit table now matches `scripts/dispatch-smoke` on two rows: the gate row splits `task-count-unreadable` from `top-tier-refusal` and `runtime-unavailable`, since the script prints only the `before:`/`after:` task counts for that step and writes no `failure.log` line for it, and the isolation row gains `no-scratch-ledger-row` for an empty scratch ledger after a passing wrapper run. `master-ops/docs/runbooks/host-harness-inventory.md`'s seam paragraph now says the `MOGUI_STATE_DIR` check runs before any state operation, matching the wrapper's own order: the instance runtime config read and argument parsing both run first.

`scripts/test-dispatch-smoke.sh` failed in an installed copy: its unrendered-wrapper fixture spelled `{{OPS_REPO}}` and `{{RUNTIME_ROOT}}` literally, so `template-apply` replaced them with the instance's paths at install time, `wrapper_is_rendered` then answered `RENDERED`, and the assertion that the fixture is refused failed; measured when an installed instance merged v0.5.254 (CI runs the unrendered tree, so it passed there). The fixture now splits the braces as `'{''{'` so substitution sees no token and the shell joins them back into a literal template token at run time. The matching `FAIL:` and `ok   :` lines name "an unrendered RUNTIME_ROOT token" instead of a token rendering would rewrite. The test passes both in the repository tree and in a copy rendered by `template-apply --write`.

## v0.5.258

Release v0.5.258 (2026-10-23): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to v0.5.258 alongside the changelog fold.

`_detect_dual_instances` in `src/master_runtime/core/bootstrap.py` warned only about another `claude` process whose argv carried the booting session's own id, so a second `claude` started at the same seat root under a different session id was invisible by design; measured by a peer seat with a second session at its root since 2026-10-18 15:23 while eleven boots printed `[DUAL-INSTANCE] none`.
A new `SEAT_PEER:<pid>` boot line now covers any other process whose argv[0] basename is `claude` and whose current directory, resolved with `realpath`, equals the seat root (a new optional `seat_root` on `BootstrapConfig`, defaulting to `os.getcwd()`), whatever its session id.
The detector excludes its own pid and the nearest `claude` ancestor found by walking `ppid` from `os.getpid()`; if that walk fails, only the own pid is excluded, so matching peers can still appear.
The process, cwd, and ancestor probes are all injectable for tests.
`strict_lease=True` rejects `SEAT_PEER:` the same way it already rejected `DUAL_INSTANCE:`, and `recovery.py` treats both prefixes the same at its Step 0 check.

Added `scripts/loop-check PROGRESS_FILE [--now ISO] [--ready-count N] [--compactions N] [--stop-file PATH]`, which reads a loop progress file and its own arguments only (no `orca`, `bd`, `gh`, or `git`).
It evaluates the six stop conditions in order: the round budget spent, the wall-clock budget spent, no eligible item open, two consecutive failures, a worker question or escalation or the owner's stop file, and a compaction passed since the start line.
It prints one `continue round=<n> ...` or `stop reason=<k>: ...` line and exits 0, 3, or 2: a malformed file names its line; a malformed option names the option.
`test-loop-check.sh` covers each stop condition, including the escalation and malformed-option cases, with a failability line per condition.
[`docs/runbooks/loop.md`](docs/runbooks/loop.md) is the procedure the master follows around it, linked from `host-harness-inventory.md`.

`scripts/redaction-scan.sh` fixed its working directory to its own repository, so a caller in another repository that ran it with `--staged` scanned this repository's empty index and read `clean` with `files=0`; measured when a gate wired this script as its staged credential lane and that lane scanned nothing while gitleaks run directly on the same staged file found the planted key. `--repo-root PATH`, or `REDACTION_REPO_ROOT` for callers that cannot pass a flag (the flag wins when both are set), names the repository to scan instead: every `git` call and every finding path is relative to it. Unset, the target stays the script's own repository, exactly as before. The gitleaks config (`config/gitleaks.toml`) keeps resolving against the script's own repository regardless of the target; a relative `REDACTION_EXTRA_PATTERNS`, `--allowlist`, or `REDACTION_ALLOWLIST` value resolves against the caller's own invocation directory instead, since that is where the caller typed the path. Both summary lines now carry `root=<target top level>` so a caller can see what was scanned. A target that is not inside a git work tree prints one stderr line naming the flag and the value and exits 2 before any scan, as does `--repo-root` given an empty or missing operand. Inherited `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_COMMON_DIR`, `GIT_OBJECT_DIRECTORY`, and `GIT_ALTERNATE_OBJECT_DIRECTORIES` are unset before the target is resolved, so they cannot point any `git` call, or its object lookup, at another repository. A failure enumerating files or commits exits 2 with the mode or range named; it no longer scans zero and reads `OK`.

## v0.5.254

Release v0.5.254 (2026-10-17): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to v0.5.254 alongside the changelog fold.

`master-ops/scripts/dispatch-smoke`, a new seat-run check, drives the real `scripts/dispatch` wrapper through one deterministic top-tier refusal and one real haiku worker under the `MOGUI_STATE_DIR` seam, and prints `smoke PASS` or a `smoke FAIL` verdict; failures may identify gate, orca, register, delivery, wrapper, worker, contract-read, timeout, or isolation (precondition failures are reported separately). It covers only the wrapper's created-pane path for `--runtime claude`; the reused-pane path, codex and cursor, and worker output quality stay out of scope. `master-ops/scripts/test-dispatch-smoke.sh` extracts the script's pure functions (the milestone parser and layer verdict, the isolation comparison, the expected-token derivation, and the precondition that refuses an unrendered wrapper) and runs them under CI with no Orca, no network, and no `claude`. `master-ops/docs/runbooks/dispatch-smoke.md` documents the localization table, exit codes, what `MOGUI_STATE_DIR` isolates and what stays shared by design, and the Orca field vocabulary measured for this contract.

`MOGUI_STATE_DIR`, a new environment override, redirects a dispatch's mutable state off `~/.mogui` without moving `$HOME`: the dispatch ledger, the delivered-contract copies, the gate's tickets and known roots, and the event log. `master-ops/scripts/dispatch`, `src/master_runtime/core/dispatch_gate.py`, `src/master_runtime/core/dispatch_timeline.py`, `master-ops/scripts/mogui_log.py`, `master-ops/scripts/worker-wait`, `master-ops/scripts/dispatch-collision-check`, and `master-ops/scripts/workstream-render.sh` all derive their state paths from it. Unset or empty, every default is exactly what it was before; set, it must be an absolute path to an existing directory, checked before any other work, one line on stderr naming the variable and the value, exit 1 (`SystemExit(1)` from the Python CLI entries). `mogui_log.py`'s `emit` keeps its fail-open contract: a bad value there writes the one stderr line and returns the same minimal fallback event dict its exception path returns, writing no file. No script creates the directory; the caller owns it, and production never sets the variable. This is the precondition for the next contract's `master-ops/scripts/dispatch-smoke`.

`master-ops/scripts/dispatch` skipped pre-trust on a reused pane: `--terminal` alone, with no `--worktree`, left `WORKTREE` empty, so the selected runtime's pre-trust helper rejected the empty path and dispatch exited 2 before the recording gate, for every claude, codex, and cursor dispatch onto a reused pane. The three helpers now run only when there is something to pre-trust; a reused pane with no worktree named skips them and prints `pre-trust · skipped · pane reused, nothing launched; the post-inject pane check still catches a trust gate`, and the post-inject `hook-trust` classification still catches a trust dialog on that pane. A reused pane with no worktree also never auto-answers the codex hooks-review modal, because `codex_hooks_vet_homes` cannot measure project hooks without one and now fails closed.

`master-ops/model-tier-policy.json` lists `gpt-6.1-sol` in `tiers.efficient`, right after `gpt-5.6-luna`, so a dispatch naming it records the efficient tier instead of `tier=unknown` with `TIER_UNKNOWN_MODEL`. `gpt-5.6-luna` stays the first efficient gpt id, so the dispatch default for an unnamed codex model is unchanged. This applies when dispatch resolves the template policy at `master-ops/model-tier-policy.json`; an instance with its own `config/model-tier-policy.json` still classifies `gpt-6.1-sol` as unknown until it adds the id there itself.

## v0.5.249

Release v0.5.249 (2026-10-12): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to v0.5.249 alongside the changelog fold.

`scripts/changelog-fragment-check` now exempts a release-shaped diff from the added-fragment requirement: when every `master-ops/` path changed outside `changelog.d/` is `CHANGELOG.md`, `TEMPLATE-VERSION`, or `MANIFEST.json`, and at least one root fragment is deleted, the gate exits 0 with no fragment of its own; a `TEMPLATE-VERSION` or `MANIFEST.json` bump with no fragment deleted still needs one, and `master-ops/scripts/test-changelog-fragment-check.sh` carries two new cases plus a failability line for the deleted-fragment condition.

Lands the seven round-three rows from `docs/reports/test-gaps-2026-10-07.md`. Row 6 adds a
`tests/test_dispatch_gate.py` case pinning that `--ledger` given after the subcommand already exits 2
on argparse's own unrecognized-arguments refusal and writes no file in the cwd. Row 7 fixes a live
`IndexError` in `dispatch_gate.py`'s `_registration_candidate`: registering once without
`--contract-sha` leaves that ticket's file on disk, and registering again with its contract sha hit an
unguarded `matching_pending` lookup; the guard now matches its two sibling branches. Row 9 adds a
`tests/test_changelog_release.py` case pinning that a fragment added after a release's own fold still
carries over whole into the next fold. Row 8 adds `scripts/test-contributing-shell-loop.sh`, extracting
`CONTRIBUTING.md`'s documented shell-test loop at runtime and replaying it against a failing and a
passing fixture script. Row 10 fixes `scripts/worker-pane-sweep` to classify from the lines at and
after a pane's last prompt line, so an approval marker left in scrollback above a now-idle prompt no
longer reports a false `ACTION approval`. Row 11 hardens `scripts/test-product-path-guard.sh`'s
`sed-dash-n-print-range-passes` case against the guard's unsafe-command check reading a bare `w`, `W`,
or `e` in the scratch temp path's random name. Row 12 makes `scripts/test-bash-output-size-warn.sh`
resolve the real `python3` before swapping `$HOME`, so a mise-managed shim no longer installs a Python
mid-test and leaks its banner into the captured output.

`template-apply` collects, at plan time, which documented placeholder tokens the planned write set's substituted text still carries, and refuses the write while any of them remains. `plan_actions` marks instance-owned and refused paths as skipped or refused, leaving only template-layer paths as planned and write-eligible; `scripts/template_common.py` stays planned among them and is written byte-for-byte, and `missing_placeholders` skips reading it only for token-scanning because it is never substituted. A `--write` run without `--placeholder OPS_REPO=...` against a founded install used to exit 0, write every file, and leave `OPS={{OPS_REPO}}` in `scripts/dispatch` for `test-dispatch-multi-vendor-host.sh` to trip over later as a `FileNotFoundError`. The write pass now prints the missing set and exits 2 before the confirmation prompt and writes nothing, the same could-not-decide status `template-check` already uses for an unreadable input; a dry run with the same gap prints the same report and exits 2. A supplied key that no planned file uses stays unreported, and a token in a skipped or refused file is never counted toward the gap.

Upgrade apply will not overwrite living records that an existing installation customizes in place: operating cards (`AGENTS.md`, `CLAUDE.md`), `docs/MASTER-OPERATIONS.md`, the closed-decisions ledger, the succession boot card, the boot comparison set, and the local self-check and compaction scripts. They stay in the manifest so presence is still required; apply refuses them by name the same way it refuses role-state. `scripts/template_common.py` is copied without placeholder substitution so the token registry cannot be rewritten into installation values.

Makes `until` a required `YYYY-MM-DD` field of every `unavailable_runtimes` entry: an entry past its `until` date is expired, and dispatch stops refusing the runtime it names, printing one line on stderr naming the expired entry and dispatching anyway; `config/instance-runtime.example.json`, `01-preflight.md`, and `reverify.md` document the field, and an expired entry is removed or re-dated by the owner on reverify.

Adds an optional `unavailable_runtimes` key to `config/instance-runtime.json`: dispatch refuses a listed runtime with its reason and the remaining alternatives, and drops it from the default pick and the alternatives list; the host-diversity audit row in the ledger now carries the names. The unavailable-runtime helpers and `default_model_for_runtime` pass the runtime name and the config contents into Python through `sys.argv`, never interpolated into the source: a crafted `--runtime` value is data, never code. A config file that is missing, or missing the key, is "no entries" and dispatch proceeds; unreadable JSON, a non-object `unavailable_runtimes` value, a non-object entry, or a non-string, empty, or CR/LF-carrying `since` or `why` is malformed, and dispatch refuses closed with `✗ invalid unavailable_runtimes in <path>: <reason>`, on the explicit `--runtime` path and the default-pick path alike, under `--check-only` too. Empties `config/instance-runtime.example.json`'s `unavailable_runtimes` map so copying the example declares no outage; the entry shape stays documented in `_docs`. Fixes `reverify.md`'s instance config path to match `01-preflight.md`'s spelling, and names the six accepted runtime names in `01-preflight.md`'s schema sentence.

Adds `docs/reports/test-gaps-2026-10-07.md`: maps the twelve behaviours that broke in the last two weeks
to what pins each one now, classifying each row (`covered`, `pytest`, `shell-inline`, `out-of-harness`,
`fix-flaky`) and placing the gaps under `CONTRIBUTING.md`'s "Adding a test" rules for round three. Finds
two live bugs (`dispatch-gate register`'s `IndexError` on a stale ticket, `worker-pane-sweep`'s false
`approval` verdict from a resolved dialog's scrollback) and one live flake: the `small result` case in
`test-bash-output-size-warn.sh` already exercises the hook under a scratch `HOME` and fails on this
install, so it guards nothing until the fix lands (`fix-flaky`).

Adds `docs/reports/upgrade-rehearsal-2026-10-07.md`: a full dry-run-then-write rehearsal of Upgrade mode against a scratch clone of the ops repository at v0.5.230, finding that `template-apply` silently ships unsubstituted `{{...}}` placeholders with no `--placeholder` supplied (one of them load-bearing in `scripts/dispatch`'s executable source), that it has no awareness of `config/template-retirements.json` and recreates a file the ops install deliberately retired, and that in this run refusal-by-name only matched `docs/runbooks/role-state.md` among the five named instance-owned paths, because the template's manifest ships no entry under the other four prefixes today.

## v0.5.239

Release v0.5.239 (2026-10-07): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to `v0.5.239` alongside the changelog fold, satisfying the `changelog-fragment-check` gate for a release commit that touches `master-ops/` outside `changelog.d/`.

`dispatch` now runs `scripts/claude-worker-pretrust` before a claude launch, the same way it already does for codex and cursor: the script writes `hasTrustDialogAccepted: true` into the `projects["<absolute worktree>"]` entry of `CLAUDE_CONFIG_PATH` (defaulting to `~/.claude.json`), measured against a scratch install of Claude Code accepting its own folder-trust dialog, and `HOOK_TRUST_MARKERS` now recognizes that dialog's wording ("Quick safety check...", "pre-approves ... tool permissions...") so a pane still carrying it classifies as hook-trust instead of reporting a false delivery success.

Adds `docs/reports/test-audit-2026-10-06.md`: a case-by-case audit of the dispatch template's test
suites (`scripts/test-dispatch-runtime.sh`, `scripts/test-dispatch-timeline.sh`,
`scripts/test-worker-wait.sh`, and the orchestrator's `tests/test_dispatch_gate.py`), re-deriving round
one's result for the runtime suite and adding an assertion-based pass for `test_dispatch_gate.py` after
round one's exhaustive-mutation approach to it was terminated unfinished at 600 seconds. No deletion; the
report finds every measured case earns its keep.

`test-dispatch-timeline.sh` resolves its runtime root from `MOGUI_RUNTIME_ROOT` when set, then the two-up layout when `scripts/dispatch-timeline` exists there, then prints `SKIP: runtime root not found (set MOGUI_RUNTIME_ROOT)` and exits 0 instead of failing an install's suite for a runtime checkout it cannot see.

`codex_hooks_vet` tokenizes each hook command with `shlex.shlex(command, posix=True, punctuation_chars=True)` instead of `shlex.split`, so a quoted path immediately followed by `;`, `&&`, `||`, `|`, `(`, `)`, `<`, or `>` tokenizes as a clean path plus a separate punctuation token instead of fusing the punctuation onto the path and failing the existence check; this restores the hooks-review modal answer on every host whose Codex hooks carry an Orca-managed hook command shaped that way.

`dispatch` now launches codex with its reasoning effort pinned, update checks on startup disabled, and the one measured model-migration pair acknowledged, then reads the pane's own model/effort footer up to three times before injecting. A start screen it cannot recognize (a migration menu, a limit notice, an update prompt, or a footer that does not match the request) fails the dispatch closed instead of swallowing the spec.

`dispatch_gate`'s default ledger path now matches `dispatch_timeline` and the `worker-wait` docs (`~/.mogui/dispatch-ledger.jsonl`), so a direct `dispatch-gate register` without `--ledger` is no longer invisible to `worker-wait`.

`dispatch` now answers codex's "Hooks need review" start-screen modal itself, under dispatch authority, once `codex_hooks_vet_homes` accepts every hook command on the host's Codex homes: the listed shell keywords and builtins as first words, every other first word on PATH, and every absolute path on disk; a vet failure or any other selection menu still takes the existing exit-3 path instead of answering.

Succession boot card step 4 now tells the owner the predecessor stays alive before any measurement, then runs the retirement handshake to CLOSED before the test and drift sweep and not after, so the owner no longer reads the sweep's duration as a stall.

## v0.5.230

Release v0.5.230 (2026-10-01): `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json` move to `v0.5.230` alongside the changelog fold, satisfying the `changelog-fragment-check` gate for a release commit that touches `master-ops/` outside `changelog.d/` and `CHANGELOG.md`.

Release verification (2026-10-01):

- `PYTHONPATH=src python -m pytest tests -q` reported 735 passed and 19 subtests.
- `./scripts/generate-manifest --check` exited 0.
- `./scripts/redaction-scan.sh` exited 0: 0 findings (mode=tracked, files=318), with organization
  rules unmeasured (`REDACTION_EXTRA_PATTERNS` unset), same follow-up as v0.5.187 (mgm-e7e).
- Every `master-ops/scripts/test-*.sh` exited 0 except `test-bash-output-size-warn.sh`, which fails
  in this execution environment because the test resets `$HOME` to a scratch directory and the
  sandbox's `python3` is a `mise` shim: with no cache under the scratch `$HOME`, `mise` downloads
  `python@3.12.14` on every invocation, and that download's progress text leaks into the hook's
  captured stdout, breaking the test's "small result is silent" assertion. The failure reproduces
  identically on an unmodified checkout and is independent of this release's changes (changelog,
  version file, manifest).

Reclamation that measures before it closes, and a dispatch lifecycle you can read back (2026-09-30):

- `src/master_runtime/core/worker_reap.py`: `WorkerReaper.reap()` no longer closes a settled
  dispatch's pane unconditionally. Three measurements now gate the close, all required: the
  terminal handle is still present in `orca terminal list`; no `dispatched` row in `orca
  orchestration worker-list` (paginated, every Run) names the same handle — a newer dispatch may
  have reused the pane before this one was reaped; and no agent CLI process (`claude`, `codex`,
  `cursor`, `agy`, `grok`, matched by comm basename) has its cwd inside the dispatch's worktree
  (`lsof -a -p <pid> -d cwd -Fn`, falling back to `/proc/<pid>/cwd`). A measurement that could not
  be taken at all is a refusal, the same as a measurement that failed — never a pass. Each refusal
  is a named reason in `actions_taken` (`pane_absent`, `reused_by:<dispatch-id>`,
  `agent_process:<pid>:<comm>`, or an `_unmeasured` suffix). `--dry-run` now prints
  `would_close_terminal:`/`would_remove_worktree:` instead of the executed-action strings, and
  never prints `terminal_closed` — the bug this scope item exists for: a dry run on a pane closed
  hours earlier, and on a pane a newer, still-`dispatched` dispatch was using, both reported
  `terminal_closed:<handle>` with no check against measured state. Untracked `__pycache__/` litter
  no longer counts as dirty when deciding whether a worktree is safe to remove. `ReapRecord` gained
  a `measurements` field (`terminal_present`, `terminal_reused_by`, `agent_process`,
  `worktree_clean`, `worktree_merged`) carried through to the ledger and the CLI's JSON output.
- `master-ops/scripts/worker-wait` gains `--reap` (default off): an `OPEN_PANE` row additionally
  calls `scripts/worker-reap --task-id <id> --json` for that row's dispatch and folds the reaper's
  record into the row under a `reap` key, instead of the coordinator running it as a manual
  follow-up. `_worker_list` now also tracks a handle-to-taskId map (every worker-list row seen, not
  just `dispatched` ones) so an `OPEN_PANE` row can resolve the task id of whichever dispatch last
  claimed that pane. Without `--reap`, `--once --json` output is byte-identical to before. A
  missing `scripts/worker-reap` (a template-applied tree with no sibling orchestrator checkout)
  reports `worker_reap_not_found` on the row rather than raising.
- Dispatch lifecycle events, through the existing `master-ops/scripts/mogui_log.py` `emit()`, no
  new file: `master-ops/scripts/dispatch` emits `dispatch_launched` after its register step, with
  dispatch id, task id, pane, pid (usually empty — `dispatch` creates the worker's terminal through
  an RPC, not a local process), and model. `scripts/dispatch-gate register` emits
  `dispatch_registered`. `worker-wait` emits `wait_verdict` once per actionable row (`DEAD`,
  `STALL`, `OPEN_PANE`) per accounting pass, and `wait_wake` once per non-heartbeat delivery, with
  the message type(s) and delivery id. `scripts/worker-reap` emits `reaped` with `actions_taken`
  after a real (non-dry-run) reap. Every event carries `dispatch_id`/`task_id` where known.
  `mogui_log._session_kind()` now returns `master` when the process's cwd is the workspace root
  (`config/workspace-descriptor.json`'s `workspace_root`, checked at `<cwd>/config/`, or the new
  `MOGUI_SEAT_ROOT` environment variable when set — checked first, ahead of the descriptor file),
  `worker` as today (unchanged: `ORCA_TASK_ID` set, or `.orca/worktrees` in the cwd), `unknown`
  otherwise. `worker-wait`'s `mogui_log` import is fail-open (a copy of the script made without its
  sibling, or a template-apply that has not landed `mogui_log.py` yet, logs nothing instead of
  crashing the wait loop) — this file is template-applied together with its sibling in normal
  deployment, so the fallback is a defensive floor, not the expected path.
- `scripts/dispatch-timeline <task_id|dispatch_id>`, new, read-only
  (`src/master_runtime/core/dispatch_timeline.py` plus a thin CLI, mirroring `worker-reap`'s own
  split): joins the ledger row(s), every event-log line, and the current `dispatch-show` record for
  one dispatch into a time-ordered table (timestamp, source, event, outcome, detail) and `--json`.
  A source with nothing matching is named in `missing_sources`, never silently absent. `--since
  <hours>` with no id lists every dispatch seen in that window with its last event — the seat's
  daily accounting view.
- Tests, each with a failability case: `tests/test_worker_reap.py` gained pane-absent,
  pane-reused-by-a-dispatched-dispatch, agent-process-in-the-worktree, each measurement's
  unmeasured case, `__pycache__`-litter-is-not-dirty (mocked and real-git), and dry-run-shape
  cases, alongside the existing dirty/clean/squash-merge coverage (now routed through one
  `_MeasuredEnvironment` fake covering all five external measurements, defaulted to the happy
  path). `tests/test_worker_wait.py` gained `--reap` invoking the reaper exactly once per
  `OPEN_PANE` row and not otherwise, plus an autouse fixture pointing `mogui_log.LOG_DIR` at a
  scratch path so the suite never appends to a developer's real `~/.mogui/event-log.jsonl`.
  `tests/test_mogui_log.py` (new): `session_kind` `master` via `MOGUI_SEAT_ROOT` and via the
  descriptor file, `worker`, `unknown`, and a malformed descriptor swallowed rather than raised.
  `tests/test_dispatch_timeline.py` (new): join order across all three sources, each source named
  missing independently (not just an all-or-nothing check), and `--since` windowing.
  `master-ops/scripts/test-dispatch-timeline.sh` (new, promoted shell test): `--json` against
  fixture ledger/event-log files and a fake `orca`, with a sort-removal mutant against a mirrored
  scripts+src tree (`__pycache__` stripped from the copy, since a stale compiled copy of the
  mutated module silently shadowed the edit during development of this test).
- Docs: `master-ops/docs/runbooks/worker-wait.md` gained the `--reap` section and the reaper's
  three pane measurements; new `master-ops/docs/runbooks/dispatch-timeline.md` names the event
  kinds and the accounting view. `docs/runbooks/worker-reap.md` (repo root) corrected — it
  described the pre-existing unconditional close and a two-measurement-only worktree check; now
  describes all three pane measurements, `--dry-run`'s `would_*` action shape, and the
  `measurements` field on the record and ledger row. `docs/public/reference.md` gained a row for
  `scripts/dispatch-timeline`. `MANIFEST.json` regenerated for the new files.
- Tracker: `mgm-cxj2`.

Changelog fragment tooling: thirteen review-thread fixes in one pass (2026-09-29):

- `scripts/changelog-release`: `--dry-run` no longer truncates the preview when a fragment or
  existing entry contains a `## ` line inside a fenced code block. The fold is now a recoverable
  step — a rerun after a partial failure (changelog written, a fragment's deletion failed) detects
  that a fragment's body is already present as a whole paragraph block under `## Unreleased`
  (boundary-padded match, not a bare substring test, so a new fragment whose body merely overlaps
  unrelated existing text still folds instead of being silently dropped), reports it
  `already folded`, and deletes it without folding it again. A malformed date (e.g. `2026-02-30`)
  is refused the same way a bad name is. A missing or unreadable `master-ops/CHANGELOG.md` prints
  one stderr line and exits 2 instead of a raw traceback.
- `scripts/changelog-fragment-check`: only root-level `changelog.d/*.md` files count as fragments,
  matching what both fold consumers actually read — a fragment left in a subdirectory, or a
  non-`.md` file such as a stray `.DS_Store`, no longer satisfies or trips the gate. Both diff
  scans now run with `--no-renames`, so `git mv` of a fragment (or of a `master-ops/` file) is seen
  as an add/delete pair instead of a rename `--diff-filter=A` would silently drop. An added
  fragment with an empty body, or an impossible calendar date, now fails the gate, mirroring the
  release script's own refusals — an impossible date could otherwise merge and then block the
  next release-time fold.
- Fragment-name grammar (`FRAGMENT_RE`): the canonical definition, plus the impossible-date check,
  now lives in `master-ops/scripts/template_common.py`; `master-ops/scripts/template-check` imports
  it. `scripts/changelog-release` and `scripts/changelog-fragment-check` cannot import across the
  template boundary without a `sys.path` hack, so they keep string-identical duplicates instead,
  checked by a test that compares the compiled regex patterns.
- `master-ops/scripts/template-check`: an unreadable fragment (bad encoding, etc.) is now skipped
  and recorded under `questions_unanswered`, matching its own docstring, instead of aborting the
  whole check with exit 2.
- `master-ops/CHANGELOG.md`: the fragment instruction now states the two gate exemptions
  (`changelog.d/`-only and `CHANGELOG.md`-only changes) so the guidance agrees with the gate.
- `master-ops/MANIFEST.json`: `scripts/test-changelog-fragment-check.sh` is now excluded from the
  install manifest (`scripts/generate-manifest` `EXCLUDE_FILES`) since the script it exercises,
  `scripts/changelog-fragment-check`, is deliberately not installed; a skipping test is a line
  nobody reads, so exclusion was chosen over a subject-absent skip.
- Tests: `tests/test_changelog_release.py` gained coverage for the fenced-heading preview, the
  impossible-date refusal, the missing-changelog error, both idempotent-rerun halves, and the
  shared-grammar equality check. `tests/test_template_check_apply.py` now asserts the `README.md`
  fixture body never leaks into an adoption note. `master-ops/scripts/test-changelog-fragment-check.sh`
  gained cases for the subdirectory fragment, the empty-body fragment, and the `git mv` rename.
- Tracker: `mgm-q5am`; round one `task_04bfdb95c7d6`.

One wait loop over live dispatches, with dead and stall verdicts from measured state (2026-09-29):

- `master-ops/scripts/worker-wait`: new, self-contained script — one loop per Run over
  `check --wait --types worker_done,escalation,question`. A pure-heartbeat batch is acked and the
  wait re-armed silently (parsed with `raw_decode`, since keepalive documents precede the result
  in the same stream); anything else wakes the caller and is left unacknowledged for the
  coordinator to ack after acting. `--once` runs a single accounting pass with no wait at all — a
  read-only snapshot safe to run from any seat. Before arming the wait, a second `worker-wait` on
  the same Run refuses with exit 2 via a lock file at `~/.mogui/worker-wait/<run_id>.lock` holding
  the waiter's pid; a lock whose pid is no longer alive is taken over rather than honored.
- Accounting per pass, from `orca orchestration worker-list --run <id>`, `orca terminal list`
  (`lastOutputAt`), the registered pid (via `scripts/dispatch-gate register`'s new fields, read
  from the dispatch ledger), and one `scripts/worker-pane-sweep` call: `working`, `DEAD` (pid
  recorded, not alive), `STALL` (pid alive, output stale, sweep class idle/shell/limit/
  start-screen/update/approval), `UNKNOWN` (no pid, sweep cannot classify), and `OPEN_PANE` for a
  settled dispatch whose pane is still listed. A no-pid row can never read `DEAD` or `STALL` — both
  require a measured pid — and, when the sweep does classify a no-pid row as something other than
  `working`, the sweep class is reported verbatim rather than forced into `UNKNOWN`, since every
  real row on this seat is a no-pid row (`dispatch` creates a worker's terminal through `orca
  terminal create`, an RPC, so it never has a local pid to record). Only `DEAD`, `STALL`, and
  `OPEN_PANE` wake the caller; the loop never closes a pane, never abandons a dispatch, and never
  sends to a pane.
- `scripts/dispatch-gate register` gains `--worker-pid` and `--pane` (both optional), stored on
  the ledger row only when given. `master-ops/scripts/dispatch` now passes `--pane "$TERMINAL"`;
  it never passes `--worker-pid`, since it always creates the worker's terminal through the Orca
  RPC rather than launching the process itself.
- Tests: `tests/test_worker_wait.py` (fake `orca` and `ps` on `PATH`) covers the heartbeat
  ack-and-rearm, an unacked `worker_done` wake, `DEAD`/`STALL`/`working`/`UNKNOWN` verdicts (pure
  and end-to-end through the real `worker-pane-sweep`), `OPEN_PANE`, the ledger-to-pid/pane index,
  a held lock refusing a second waiter, and a stale lock being taken over.
  `tests/test_dispatch_gate.py` gained the `--worker-pid`/`--pane` round-trip through the ledger,
  both via the API and the CLI, and confirms omitted fields write no placeholder keys.
  `master-ops/scripts/test-worker-wait.sh`: `--once --json` against a scratch ledger and fake
  `orca` prints the table and exits 0, and a held lock exits 2 — each case also run against a
  sed-mutated copy of the script to prove it can fail, then against the original to confirm it
  passes again.
- Runbook: `master-ops/docs/runbooks/worker-wait.md` — the verdict table, what the coordinator
  does on each verdict, and the single-waiter rule. Cross-linked from
  `master-ops/docs/charter/05-dispatch-gate.md`.
- Review hardening (cubic and CodeRabbit, same PR): the loop accounts once before ever waiting
  (an already-settled Run no longer sits through a wait timeout) and returns immediately on a real
  delivery or an actionable verdict instead of looping past it — the prior shape re-entered
  `check --wait` with the same already-seen ack after printing a delivery, which the orchestration
  contract replays forever until acked, and a heartbeat-only batch was re-armed inside an internal
  loop that could starve accounting for as long as heartbeats kept arriving. `_pid_alive` and the
  ledger's `worker_pid` now distinguish "confirmed not running" from "could not be measured" (bad
  pid data, empty/whitespace pid, `ps` missing or erroring) — only a confirmed answer may read
  `DEAD`; an unmeasurable one reads `UNKNOWN`. The `STALL` verdict now requires a measured age, not
  just a stall-shaped sweep class, so a pid alive with no readable `lastOutputAt` no longer reads
  `STALL` from the sweep class alone. `orca orchestration worker-list` failing or returning a
  well-formed `{"ok": false, ...}` envelope now raises rather than being read as zero dispatches
  (which would exit 0, claiming the Run had settled). The lock is now acquired with
  `os.open(O_CREAT|O_EXCL)` instead of an `exists()`-then-`write_text()` check, closing the
  race the single-waiter rule exists to close. `master-ops/scripts/test-worker-wait.sh`'s lock
  mutant now asserts the bypassed-lock exit code exactly (`-eq 0`) instead of merely `-ne 2`, and
  no longer depends on GNU `timeout` (not present on macOS by default) since the fixed initial
  accounting pass makes the bypassed case exit before any wait call.
- Tracker: `mgm-pstc`.

Per-change changelog fragments replace shared `## Unreleased` edits (2026-09-28):

- `master-ops/changelog.d/`: a change touching `master-ops/` now adds a dated fragment file here
  instead of editing `## Unreleased` directly, so concurrent pull requests stop conflicting on the
  same shared lines. `README.md` documents the name pattern and the fold script; the directory
  ships with no fragment in it once a release folds the ones that came before.
- `scripts/changelog-release` (template side, not installed): folds every `changelog.d/*.md`
  fragment into `## Unreleased`, newest first by date then name, when the owner cuts a release.
  `--dry-run` previews the fold without changing anything. It refuses a malformed fragment name or
  an empty body instead of folding it silently.
- `scripts/generate-manifest` and `master-ops/scripts/template-check` both exclude `changelog.d`
  from the install manifest, so fragments never install and are never reported as unknown files.
- `master-ops/scripts/template-check`: `adoption_notes` for the `Unreleased` section now prepends
  the template's fragment bodies (same newest-first order) ahead of whatever `CHANGELOG.md` itself
  already holds under that heading, so an install compared against a live template still sees
  notes added since the last release.
- `.github/workflows/gates.yml`: a new `changelog-fragment` job, `pull_request` only, requires at
  least one added, well-named fragment whenever a pull request changes `master-ops/` outside
  `changelog.d/`. Its logic lives in `scripts/changelog-fragment-check <base-sha>` so it can also
  run locally. A pull request touching only `changelog.d/` or only `CHANGELOG.md` passes without one.
- Tracker: `mgm-q5am`.

The unknown tier stops capping models the policy has never heard of (2026-09-29):

- `master-ops/model-tier-policy.json` and `config/model-tier-policy.example.json`: the
  `fanout_caps.unknown` entry is removed, so both ship `fanout_caps: {}`. A dispatch denied only
  because its model post-dates the tier table was a harness error, not a policy decision: the gate
  already treats a missing `fanout_caps` key as uncapped for every tier
  (`src/master_runtime/core/dispatch_gate.py` `cap_for`), and `TIER_UNKNOWN_MODEL` already stays a
  warning rather than a denial. An unlisted model is recorded as `unknown` with that warning and no
  longer blocked on fan-out.
- Measured side effect, not changed: `strictness_of` ranks an uncapped tier as loosest. With
  `unknown` now uncapped, a job with `declared=top` and a measured model that resolves to `unknown`
  goes from a `MODEL_TIER_ESCALATION` denial to a `MODEL_MISMATCH` warning: previously the measured
  `unknown` tier (cap 8) was stricter than declared `top` (uncapped), so the escalation branch in
  `_model_verification` denied the job; now both sides are uncapped, so the disagreement is a
  warning rather than a denial (measured: `gate._model_verification` returns
  `(None, "declared=... measured=...")` before the fix, `(ReasonCode.MODEL_MISMATCH, None)` after).
  The ranking itself is untouched.
- `_notes` (template) and `_docs.fanout_caps` (example): each gained one sentence dated 2026-09-29
  recording the directive.
- `tests/test_dispatch_gate.py`: `test_instance_tier_policy_example_is_loadable_version_2` and
  `test_template_policy_resolves_claude_sonnet_5_as_efficient` now assert `cap_for("unknown") is
  None` against the shipped files instead of `== 8`; a new
  `test_template_policy_unknown_model_is_allowed_uncapped` loads the shipped template and asserts
  ten dispatches of an unlisted model all allow with the `TIER_UNKNOWN_MODEL` warning.
- Onboarding already read as uncapped-by-default (`master-ops/onboarding/01-preflight.md` lines 44,
  53, 56 already describe a missing key, including `unknown`, as uncapped); no step required the
  `unknown` key, so no onboarding text changed.
- Tracker: `mgm-lnd3`.

The manifest learns retirements; unknown files stop failing the check (2026-09-26):

- `scripts/template-check`: reads an optional `config/template-retirements.json` at the install
  root (path overridable with `--retirements`), a JSON array of `{"path", "since", "why"}`. A
  manifest path listed there is reported under a new `retired` key instead of `absent_required`.
  A listed path not in the manifest is reported under `retirements_unknown` and does not fail. A
  malformed retirements file is reported as `retirements_status: malformed` and does fail (exit
  1), leaving `manifest_status` untouched.
- `scripts/template-check`: `unknown_present` is still reported (count and list) but no longer
  contributes to a failing exit code, on its own or in the `--template` comparison branch.
  Installs add contracts, lineage, and runbooks by design; the drift the template cares about is
  a required file missing or changed, not a file the install wrote. Root cause `mgm-o4g`: the
  previous all-or-nothing manifest could not express partial adoption, so an install that
  retired one file on purpose and accumulated its own contracts read "run Upgrade mode" forever.
- `scripts/harness-selfcheck.sh`: the `Template:` currency line now reads
  `Template: <ver> (manifest=ok, absent=N, retired=M, unknown=K) — run Upgrade mode` on a
  failing install, or `Template: <ver> (matches template <tver>, M retired)` when the install is
  current with `M` declared retirements. A malformed retirements file reads
  `Template: <ver> (manifest=ok, retirements=malformed) — run Upgrade mode`. The formatting logic
  moved into `format_template_currency_line()` so it is directly testable, the same way
  `template_adoption_probe` and `twins_probe` already are.
- `docs/runbooks/harness-selfcheck.md`: documents how an install declares a retirement and that
  unknown files are reported, not failed.
- Tracker: `mgm-xlen`; root cause `mgm-o4g`.

Product-path guard admits three measured read-only shapes (2026-09-25):

- `scripts/hooks/product-path-guard.sh`: a heredoc body (`<<WORD`, `<<-WORD`, `<<'WORD'`,
  `<<"WORD"`, `<<\WORD`) is now stripped, terminator line included, before the command is
  tokenized, so prose with an apostrophe in the body no longer unbalances the tokenizer into a
  fail-closed "unparseable command" denial. Recognizing the operator is quote-and-comment-aware
  (`<<` inside a quoted string, or after an unquoted `#`, is not a heredoc — the latter closes a
  gap where a `#` comment mentioning `<<WORD` made the guard strip and ignore real commands that
  Bash would still execute) and does not require whitespace before it (`cat<<EOF` is recognized,
  not just `cat << EOF`). The operator's own line keeps its tokens, so a redirect into
  a product root on that line still denies. When the operator line is a bare interpreter
  invocation with no `-c` (`bash <<'EOF'`), the heredoc body is the whole script and gets the same
  scrutiny a `-c` body already gets — a `cd`, a root substring, or a redirect into the root denies
  the command outright, in both modes, closing a gap the stripping would otherwise have opened (an
  opaque interpreter script that used to leak into the general token scan and get caught by
  accident would otherwise now be invisible). The interpreter need not be the operator line's
  first token — `true && bash <<'EOF'`, `cd /tmp; python3 <<EOF`, `echo x | sh <<EOF` all get the
  same scrutiny, by segmenting the operator line on `;`/`&&`/`||`/`|`/`&` the same way the main
  parser does and checking every segment that itself carries the heredoc redirect. An unterminated
  heredoc is still unparseable, as before.
- `scripts/hooks/product-path-guard.sh`: an interpreter command (`bash`, `sh`, `dash`, `ksh`,
  `zsh`, `python`, `python3`, `perl`, `ruby`, `node`) no longer denies merely because some plain
  argument's text contains a product root. A plain argument now denies only when it is a write
  shape — a product path following `-o`, `--output`, or a literal `>` inside that argument — and a
  plain argument no longer counts as a touch on its own, matching that the interpreter is only
  given a path to open (this means `python3 <root>/script.py` from a cwd outside the root is now a
  read, regardless of the `legacy_readonly` entry below — that entry only matters when the command
  touches the root some other way, e.g. a cwd already under it). A `-c` body is unaffected: it
  still denies on a `cd`, a root substring anywhere in the body, or a redirect into the root, and
  every existing fail-closed rule is unchanged (`FAIL_CLOSED=1` keeps the old blanket substring
  check, so this widens legacy mode only).
- `scripts/hooks/product-path-guard.sh`: `legacy_readonly` gained `diff`, `cmp`, `comm`, `wc`,
  `sort`, `uniq`, `cut`, `tr`, `shasum`, `sha256sum`, `md5`, `xxd`, `od`, `less`, `more`, `jq`;
  `legacy_git_readonly` gained `git blame`, `git cat-file`, `git ls-tree`, `git merge-base`, `git
  merge-tree`, `git rev-list`, `git branch --show-current`, `git worktree` (`git worktree
  add`/etc. are independently denied as write-capable before this gate, so in practice only `git
  worktree list` passes), `git fetch`. `diff`/`cmp`/`sort` lose that admission if an `-o`/
  `--output` flag points into the root (`sort -o <root>/out` writes there); `uniq`/`xxd` lose it
  if their second positional operand — an optional output file, not an input — resolves into the
  root, tracking each command's own value-taking options first so a flag's value is never
  mistaken for that positional operand. `sed` and `awk` are admitted through a separate branch,
  not this set: without `-i` (anywhere in a combined short-flag cluster, not just as its own
  token), without `-f` (an external script file this guard cannot inspect), and without an unsafe
  construct in the program text — a `w`, `W`, or `e` command for `sed` (`e` and `s///e` execute a
  shell command), or a `system(` call, `>`, or `|` for `awk` (`print > file`, `print | "cmd"`, and
  `"cmd" | getline` are program-level I/O this guard cannot otherwise see). `python3` admits, when
  it reaches this gate at all (see above), only with no `-c` and a first non-flag argument that is
  `-` or outside every product root. `git branch` admits only the exact `--show-current`
  invocation, so creating, deleting, or renaming a branch is still denied.
- `scripts/test-product-path-guard.sh`: a pass/deny pair per shape above, plus `git blame`, `git
  worktree list`, `git fetch`, `git branch --show-current`, and `git branch <name>` staying
  denied.
- `docs/runbooks/product-path-guard.md`: new runbook documenting the guard and all three shapes.

Twins probe and test-hook-verdict guard (2026-09-25):

- `scripts/harness-selfcheck.sh`: ported the seat's `Twins:` probe (seat lines 282-311, owner
  instruction 2026-08-06) as `twins_probe()`, added right after the `Card:` check. Confirms the
  canonical `workspace-card/{CLAUDE.md,AGENTS.md}` pair is byte-identical, the deployed `AGENTS.md`
  at the workspace root matches its canonical copy, and this repository's own `CLAUDE.md`/`AGENTS.md`
  agree — the pair `Card:` above never compares, since it inspects only the canonical and deployed
  copies; the other two `Twins:` confirmations mirror checks `Card:` already performs. Paths through
  the same `CARD_*` variables the `Card:` check already resolves, so no duplicate
  `TWIN_CANONICAL`/`TWIN_DEPLOYED` variables were introduced. Fixed a bug carried over from the
  seat's own version along the way: a missing canonical file (one file present, the other absent) was
  reported as "DIVERGED" instead of "missing" — `twins_probe` now checks existence of both canonical
  files first, matching `Card:`'s own "canonical pair missing" phrasing for the same state. A
  codex-hosted master boots from `AGENTS.md`; a diverged twin boots it with a different card than a
  claude-hosted master gets.
- `scripts/test-seat-check.sh`: added `Twins:` cases beside the existing `check_template` cases —
  canonical pair diverged, canonical pair missing, deployed copy missing, deployed copy drifted, the
  ops repository's own pair diverged, the ops repository missing an entry file, and all pairs
  identical — each exercising `twins_probe` directly with `OPS_DIR`/`CARD_*` overridden (same
  isolation technique as `template_adoption_probe`), paired with a generated-mutant failability guard
  per case.
- `scripts/test-hook-verdict.sh`: the `bash-poll-warn` block now runs only when
  `hooks/bash-poll-warn.sh` exists, printing one `skip:` line otherwise instead of failing the whole
  test in a checkout that retired the hook (the seat did, 2026-08-05); the skip does not change the
  test's other pass/fail counts.
- `docs/runbooks/harness-selfcheck.md`: documented the `Twins:` check.

Conversation-redaction-scan glob guard, per-match follow-up (2026-09-25):

- `master-ops/scripts/conversation-redaction-scan` and `master-ops/scripts/pr-body-check`: the
  glob guard now decides per home-path match, not per whitespace token. A token that holds both a
  glob segment and a real home path no longer loses the real path when the glob segment follows it,
  and a glob path comma-joined to a real leak in one whitespace token no longer excuses the leak —
  candidates now split on commas as well as whitespace.
- `master-ops/scripts/test-pr-body-check-redaction.sh`: added one fixture per shape above (real
  path then glob in one token; comma-joined), each with a failability mutant, alongside the
  existing glob-only and real-leak fixtures.
- Added `master-ops/scripts/test-conversation-redaction-scan-glob-guard.sh`: the same fixtures
  driven through `conversation-redaction-scan`'s own `scan_text`, plus a regression case proving an
  ordinary non-matching candidate no longer aborts the scan under `set -euo pipefail` (the capture
  that fed the glob-guard decision was an unguarded command substitution, which failed the whole
  scan on the first candidate that matched no pattern — the common case for real scanned text).

Conversation-redaction-scan glob false positive, follow-up (2026-09-24):

- `master-ops/scripts/conversation-redaction-scan`: the glob guard is now scoped to the
  whitespace-delimited path token (`*/` or `/*/` anywhere in the same token), replacing the
  single-preceding-character check that could excuse a real leak sitting right after an
  unrelated `*`. The PR-comment and PR-review-body fetches now fail closed (exit 2) like the
  PR-list and issue-list fetches, instead of swallowing a fetch failure and reporting 0 findings.
- Added `master-ops/scripts/test-pr-body-check-redaction.sh` covering `pr-body-check`'s
  `(?<!\*)` guard: glob passes, real leak fails, real leak after an unrelated asterisk still
  fails, plus a failability mutant.

Dispatch seat-ahead features (2026-09-24):

- `scripts/dispatch`: ported `MULTI_VENDOR_HOSTS`, `is_multi_vendor_host`, and `host_model_ids` from
  the seat, plus the mismatch-check branch that validates a model against a multi-vendor host's own
  list (`cursor-agent models`) instead of a vendor prefix. `runtime_accepts_vendor` still handles
  single-vendor hosts.
- `scripts/dispatch`: ported the contract-delivery block that copies `--contract` into
  `$HOME/.mogui/dispatch-contracts/<hash>-<name>.md`, appends an acknowledgement token, prints
  `contract delivered · <path> · read-token required`, and writes the delivered path into the spec
  the worker receives.
- Did not port the seat's `GATE_LEDGER` mktemp/cp/`EXIT`-trap workaround for `--check-only`: this
  template already keeps a dry run from consuming the fanout cap through `dispatch-gate`'s own
  `--no-record` flag, which the seat has not adopted yet. Porting the seat's copy here would add dead
  machinery beside the mechanism already doing the job.
- `scripts/test-dispatch-runtime.sh`: added one case per feature above (including the already-met
  check-only case, to guard `--no-record` going forward), each extracting its function or block by
  exact-line range and running it in an isolated subshell against a fake `cursor-agent`/`dispatch-gate`
  or `$HOME`, paired with a mutant-based failability check.

Seat-ahead promotion, batch 4 runbooks (2026-09-24):

- `docs/runbooks/ctx-query-doctrine.md`, `docs/runbooks/dispatch-collision-warning.md`,
  `docs/runbooks/harness-selfcheck.md`, `docs/runbooks/host-harness-inventory.md`,
  `docs/runbooks/master-placement.md`, `docs/runbooks/orca-surface-drift.md`,
  `docs/runbooks/pr-body-check.md`, `docs/runbooks/worker-host-diversity.md`: promoted from the
  seat with seat identifiers (session ids, terminal handles, workspace selectors, tracker ids,
  a peer seat name, Korean example text) de-instanced. Draft PR: the owner reads every file
  before it leaves draft, per charter 01 section 1.1.

Seat-ahead promotion, batch 3 template four (2026-09-24):

- `scripts/harness-selfcheck.sh`: ported the seat's `Template:` probe as the first check, into a
  `template_adoption_probe` function, reading `MANIFEST.json` and an adoption-ledger path from
  `TEMPLATE_MANIFEST_FILE`/`TEMPLATE_ADOPTION_LEDGER` (both overridable, defaulting to the ops
  repository root and the seat's ledger file name; this template ships its own `MANIFEST.json` but no
  ledger, so a default run here takes the "ledger missing" branch). The python substitution is guarded
  with `|| probe=""` under `set -e`, so a malformed `MANIFEST.json` falls through to the "undecided"
  line instead of aborting the script with no output. An install's boot banner can now say which
  template version it was stamped from and whether adoption is recorded, the same as the seat.
- `scripts/test-seat-check.sh`: ported the seat's `check_template` cases (manifest absent, stamped
  with the ledger missing, stamped with the ledger present), each asserting `template_adoption_probe`'s
  exit-code contribution (1, 1, 0) as well as its printed line — exercised directly via `eval` of the
  function body sourced from `harness-selfcheck.sh` — plus each case's own generated-mutant failability
  guard (`FAIL: mutant not generated` on a no-op `sed`, verdict-text mutation asserted to change the
  reported line).

Product-repositories schema, template-to-seat (2026-09-23):

- `scripts/hooks/product-path-guard.sh`: `load_product_repo` (single string) is now
  `load_product_repositories`, printing one absolute path per line; every guarded
  target check (`Edit`/`Write`/`NotebookEdit` file paths and the Bash command
  parser's `PRODUCT_ROOT`) now matches under any listed repository instead of one.
  Reads the canonical `product_repositories` array, still accepts the one-entry
  `product_repo` string, and warns to stderr when both are set. Fixes a seat whose
  live config carries three product repositories under `product_repositories`:
  installing this guard verbatim blocked every tool call with `cannot load
  product_repo`.
- `scripts/test-product-path-guard.sh`: fixture config now uses a two-repository
  `product_repositories` array; added cases for the second repository (file-path
  and Bash write) and a path outside both. All prior cases stay green.
- `scripts/dispatch-collision-check`: `MOGUI_PRODUCT_REPO` now accepts either a
  single `owner/repo` string or a JSON array of them, scanning PRs across every
  configured product repository instead of one.
- `config/instance-runtime.example.json`, `onboarding/01-preflight.md`,
  `02-workspace-facts.md`, `08-settings-and-skills.md`: document
  `product_repositories` as the canonical key, with `product_repo` named as the
  still-accepted one-entry form.

Conversation-redaction-scan glob false positive (2026-09-22):

- `master-ops/scripts/conversation-redaction-scan` no longer flags user-home or Linux-home segments immediately preceded by a glob `*` (for example `codex-accounts/*/home/sessions`) as leaked home directories; real leaks still match. The summary line now labels the scanned total as items (PRs+issues) instead of calling the combined count PRs.
- The `/home/` finding class is now `home_path_linux`, issue-list failures fail closed, and `master-ops/scripts/pr-body-check` applies the same glob guard as the conversation scan.

Seat-ahead promotion, batch 3 template three (2026-09-22):

- `scripts/test-spawn-test.sh`: added the failability block proving a `spawn-test` mutant whose
  `FAIL*` arm reports `SKIP` makes the failure-kind cases fail, plus the generated-mutant guard the
  other template tests carry (`FAIL: mutant not generated`, exit 1, cleanup via an `EXIT` trap) so a
  no-op `sed` cannot pass silently.

Seat-ahead promotion, batch 3 template one (2026-09-21):

- `scripts/hooks/orch-inbox-warn.sh`: the `messages` type check now rejects a list containing non-dict
  elements outright (`__SKIP__`) instead of silently filtering them out before use.
- `scripts/test-tool-naming.sh`: added a self-test case intended to prove a pattern for the wrong verb
  (`ctx.zzz`) does not match the known-bad `ctx.sql` line. Ported verbatim from the seat; review found
  the check runs after its fixture directory is already removed, so it currently passes vacuously
  regardless of the pattern's behavior. Fix belongs in the seat (read-only from this worktree);
  follow-up needed there before this assertion actually exercises anything.
- `scripts/test-measure.sh`: added a mutant case intended to prove `scripts/measure` fails case 2
  (silent failure) when its status-line `echo` is stripped out. Ported verbatim from the seat.
- `model-tier-policy.json`: `tiers.top` now lists `claude-fable-5-1`, not `claude-fable-5`. Owner
  decision 2026-09-21: two generations of drift audits on two seats measured `claude-fable-5-1` and
  the old id never appeared in a transcript.
- `onboarding/02-workspace-facts.md`: the master-session model table's `claude` row now recommends
  `claude-fable-5-1`, matching the identifier `model-tier-policy.json` has recommended since PR #137.

Skill-composition guide (2026-08-25):

- Added `docs/guides/skill-composition.md`, documenting the workspace's adopted skill-layer composition with measured host-skill counts, measured template-shipped skills, the harness discovery path, the routing table source text, and explicit `unmeasured` labeling where checkout-local evidence is unavailable.

## v0.5.187

Release verification (2026-08-09):

- `PYTHONPATH=src uv run pytest tests -q` reported 582 passed and 13 subtests.
- `python3 scripts/generate-manifest --check` exited 0.
- `./scripts/redaction-scan.sh` exited 0.
- `bash master-ops/scripts/test-tool-naming.sh` exited 0.
- `./scripts/redaction-inventory` exited 2:
  `redaction-inventory: FAIL. REDACTION_EXTRA_PATTERNS is unset. A blind spot
  cannot be measured without rules.` This release proceeds by owner judgment
  with organization rules unmeasured, not passed, because the repository's
  redaction patterns are owner-local and singly owned. Follow-up: mgm-e7e.

Upgrade mode and template currency (#98):

- Upgrade mode brings operations repositories founded on old template copies up
  to the current template layer. The release adds generated `MANIFEST.json`,
  template-side `template-check` against arbitrary operations paths,
  `template-apply` with dry-run and confirmation, Founding-guard routing to
  Upgrade, and manifest enforcement that rejects instance-owned paths by name.
  This replaces the earlier read-only Reverify-only skew story.

Dispatch delivery classification (#100, #102):

- Dispatch verification now names measured pane states instead of counting
  output as delivery: hook/trust gates, provider limits, agent-started,
  prepared prompts that did not change, and unclassified panes. The change is
  grounded in two observed failures: a Codex hook-trust modal swallowed the
  specification while a success line printed, and a runtime updated itself
  during dispatch so a package-manager progress line made the check look green.

Onboarding progressive loading and rehearsal (#58, #78, #95):

- Onboarding is now a router that loads only one step file per turn, requires
  the current step's `Verify` section to complete before the next step opens,
  and never loads all step files at once. It has eleven step files, measured
  postconditions per step, and a rehearsal harness. The router preserves Orca
  as the required execution substrate while keeping template-improvement work
  out of the founding flow.

Derived release versioning (#72, #74):

- Release numbers are derived as `MAJOR.MINOR.BUILD`, with BUILD coming from
  the git commit count. Gaps between printed numbers are normal output, not
  evidence that releases were skipped.

Charter split (#67):

- `MASTER-OPERATIONS.md` is now an index over ten charter section files instead
  of the monolithic daily load surface. The split preserved rule text and moved
  readers to section pointers.

Succession, placement, and dispatch leases (#63, #83, #86):

- Succession measurement now treats `retire` as three disappearances: process,
  pane handle, and tty. Placement rules distinguish a folder workspace from a
  repository worktree, and dispatch leases gained measured lifecycle handling
  instead of relying on return values alone.

Dispatch gates (#76, #84):

- Dispatch attempts now carry contract-hash lineage across retries. The old
  daily top-tier fan-out cap is replaced by per-dispatch owner approval, and
  previously unseen model ids are recorded as unknown rather than punished as
  policy violations by identity alone.

Worker lifecycle and host cards (#81, #89, #92, #97):

- Worker dispatch leases close, squash-merged worker branches are reaped by
  measured tree comparison, and the workspace session card now ships as a
  byte-identical `CLAUDE.md` / `AGENTS.md` pair. Repository tests assert both
  canonical and deployed host-card twins.

Template promotion sweep (#73, #80, #87, #88, #90, #93, #96, #102):

- Successor knowledge, review-voice rules, dispatch policy, working-directory
  clauses, sweep 2A tools, master-ops scripts, and six support scripts moved
  from the authoring operations instance into the public template. Public prose
  keeps measured cause and ownership boundaries without carrying private
  machine or person identifiers.

README and first-run documentation (#60, #61, #62, #65, #94, #101, #103, #104, #105, #107):

- README and quickstart material now start with the problem they answer, reduce
  first execution to three actions, and include first-run guidance for readers
  who have not used Orca before.

CI and release gates (#69, #70, #75, #106):

- Windows is now part of the gate matrix while Unix-only script surfaces are
  skipped there deliberately. `test-tool-naming.sh` is added to the release
  runner gate list and the same change corrects a deployed skill that named ctx
  tools the host could not call.

Known defects shipping with this release:

- The deployed template still cites 26 paths it does not deploy, including six
  evidence lines in `contract-conventions.md`. Follow-up: mgm-mal.
- Repository tests assert the host-card twin invariant, but the installed boot
  check does not yet print a `Twins:` line. Follow-up: mgm-2il.
- Two pane-classification consumers match markers independently, and three
  misclassifications were measured across three days. Follow-up: mgm-hww.

Existing installation upgrade:

- Compare the generated operations repository's `MANIFEST.json`
  `template_version` with this repository's `master-ops/TEMPLATE-VERSION`, read
  the intervening entries in this changelog, and then follow the onboarding mode
  router. Local edits in the generated operations repository win where they
  conflict with the template layer.

Blame-agent ctx tool names (2026-08-09):

- Corrected `skills/blame-agent/SKILL.md` to name callable `mcp__ctx__*`
  tools and load their deferred schemas before the ctx coverage gate.

Approval-gated onboarding dependency install (2026-08-09):

- Step 0 now asks once for approval to install the dependency set and names the
  `ctx` local history indexing side effect before running `--fix`. Step 7.5
  reuses that answer before either running known install commands and
  re-measuring each result or printing the commands for manual execution.
  Host settings, hooks, and plugin configuration require a separate host-edit
  approval; when declined, commands are printed and wiring is recorded as
  pending rather than configured.
  Existing installations do not auto-update; adopt this by merging
  `onboarding/08-settings-and-skills.md` and running the relevant onboarding or
  upgrade path.

Support script promotion (2026-08-09):

- Added `scripts/gate_runner.py` for fail-close gate execution, `scripts/hooks/worker-block-warn.sh`
  for coordinator-visible blocked-pane warnings, `scripts/mogui_errors.py` for shared gate exit
  vocabulary, `scripts/mogui_log.py` for fail-open structured event logging,
  `scripts/test-mogui-logging.sh` for logging and gate regression coverage, and
  `scripts/worker-pane-sweep` for live Orca pane classification. Nothing calls these files yet;
  installations do not need to wire them until adopting the corresponding workflow. Copy the
  regenerated `MANIFEST.json` with the scripts so template checks track the same required paths.

Dispatch pane classification (2026-08-06):

- Delivery verification now classifies hook/trust gates, provider limits,
  prepared prompts, and unknown panes independently instead of treating output
  activity as delivery evidence. Pane classes use this precedence: hook/trust
  gate, provider limit, prepared prompt, then unknown, and matching is limited
  to the retained recent state area with line-prefix matching. TUI text can still
  collide with task or agent output; marker precision is tracked separately in
  mgm-hww. After injection, visible hook/trust and limit gates remain confirmed
  failures; the only positive transition is
  prepared-prompt -> unknown, which returns agent-started. Every other
  transition remains unknown. Regression coverage records the measured Codex
  hook-trust swallow and the worktree-specific unreviewed-hook modal.
  On 2026-08-07, the pane sweep classified this regression test's `Rate limit
  reached` literal as an ACTION limit until the pane was read; the test source
  was content, not a quota state. Pane consumers should apply the same recent
  state-area and line-prefix matching rule used here; a gate phrase at the
  start of task text or agent output can still be misclassified, and marker
  precision is tracked separately in mgm-hww.

Upgrade mode — path in, detect drift, apply template layer (2026-08-06):

- Added `MANIFEST.json` (generated by repo-root `scripts/generate-manifest`) as
  the machine-readable install set and version stamp. The exclusion list moved
  out of onboarding prose into the generator; regenerating must produce no diff.
- Generator frame hygiene fails the build when an install-bound file carries an
  ADE-frame `master-ops/` path or the authoring ops repository name.
  `docs/blame/` is exempt: incident records keep measured names as evidence.
- Added `scripts/template-check` (install report and optional `--template`
  compare, including template-side runs against an arbitrary ops path) and
  `scripts/template-apply` (always dry-run first; interactive confirm phrase
  required; refuses instance-owned paths and unclaimed paths by name).
- Router mode 3 is Upgrade (`onboarding/upgrade.md`). Standing block: do not
  spawn. The Founding guard routes here for template-layer catch-up instead of
  only refusing; succession remains outside Upgrade. Reverify gains check 8
  (template currency, report-only). `harness-selfcheck.sh` prints a `Template:`
  line at every boot.
- Existing installations do not auto-update. To adopt: copy `MANIFEST.json`,
  `scripts/template-check`, `scripts/template-apply`, and merge charter path
  cleanups; then run Upgrade mode against the template.

Workspace session-card host twin and deployment (2026-08-06):

- Added byte-identical `workspace-card/AGENTS.md` alongside the canonical
  `CLAUDE.md` card.
- Onboarding, reverify, and harness self-check now validate the canonical pair
  against itself before checking both host-recognized root card names.
- Onboarding now stops and re-syncs the canonical pair before redeploying when
  those source files diverge.

Successor-facing promotion audit and redacted knowledge promotion (2026-08-06):

- Added the [promotion inventory](../docs/internal/promotion-audit-2026-08-06.md) and
  [redacted incident records](docs/blame/).
- Added the [boot comparison procedure](docs/runbooks/boot-comparison-set.md) and
  [public lineage entry format](docs/lineage/README.md).
- Reconciled contract writing conventions and review voice through rule 11.
- Shipped the product-repository path guard and documented both host hook matchers.
- Promoted measured `agy` Gemini-host mapping and Antigravity folder-trust markers.
- Existing installations must merge these template changes deliberately; generated
  operations repositories are copies and do not update automatically.

Onboarding rehearsal measurement:

- Added `scripts/onboarding-rehearsal`, a read-only post-install rehearsal with
  postcondition results, JSON output, live-seat measurement, and an explicit
  gap list that does not treat missing evidence as a pass.
- Added the internal rehearsal report and focused tests. Existing generated
  operations repositories do not auto-update; apply these template changes
  deliberately when adopting the rehearsal.

Contract convention merge-time re-measurement and citation repair (2026-08-05 worker contract fix):

- Added clause 14, Merge-time re-measurement, so merge decisions re-run thread
  and review measurements, record `review_measured_at` immediately after
  fetching `reviews[]`, and compare later `reviews[].submittedAt` values
  against that timestamp before merging.
- Corrected the prose backlog citation for Chat-to-docs from clause 11 to
  clause 13 and removed the duplicate prose count in the grade distribution.
- Worker routing now calls `scripts/worker-reap --task-id <task-id> --ledger
  <ledger-path>` after a worker pull request merges and keeps ambiguous
  worktrees in place with a report.
- Existing installations do not auto-update. To adopt this entry, copy or merge
  `docs/runbooks/contract-conventions.md` and
  `docs/charter/04-worker-routing-review.md` into the generated operations
  repository and preserve local additions deliberately.

Review follow-up for successor promotion (2026-08-06):

- Product-path guard now supports an opt-in Bash policy inversion via
  `MOGUI_PRODUCT_GUARD_FAIL_CLOSED=1`: any target normalized under the product
  root is denied unless its command class was measured as read-only in the event
  log; unresolved targets are denied with a reason. The flag is off by default so
  an unmeasured allowlist is never the default policy. The shipped allowlist is
  empty because the existing hook-fire log has 0 usable command observations;
  command observations now go to the separate event log, so the measured
  rejection report is `0/0`, N/A rather than an inferred rate.
  Symlink normalization, canonical `product_repo` configuration, runtime config
  resolution, configurable fire logs, and the requested bypass regressions are covered by
  `scripts/test-product-path-guard.sh`; run `scripts/measure-product-path-guard.sh`
  to report the live rate.
- The agy dispatch path now accepts its measured Gemini vendor mapping; the full
  runtime capability table remains a separate contract. `scripts/test-dispatch-runtime.sh`
  preserves this minimum behavior.
- Removed a UUID and corrected public-document wording and structure identified by review.

Dispatch policy and review voice promotion from operations repository
(owner directive 2026-08-05):

- `master-ops/scripts/dispatch` now passes measured model flags through to
  `codex`, `grok`, and `cursor-agent`, and uses `cursor-agent` rather than the
  `cursor` updater command.
- `dispatch --check-only` now calls `dispatch-gate check --no-record`, so dry
  runs inspect the real ledger without appending a row that later fan-out caps
  count as spent budget.
- The shipped tier policy no longer caps `top`; top-tier dispatch now asks the
  owner directly through `dispatch --top-approved "<reason>"`, while
  `unknown: 8` stays capped.
- `docs/runbooks/review-voice.md` now carries rules 8 through 10 and widens
  those rules to every written surface, including chat, commit messages, code
  comments, and self-checks.

Master tooling promotion from operations repository (2026-08-05 measurement,
provenance `mgm-w7m.5`):

- Promoted the measured operations `scripts/` tooling into the template so
  cards and runbooks that call `dispatch`, `measure`, `harness-selfcheck.sh`,
  collision checks, stewardship status, workstream rendering, spawn tests, and
  Orca surface checks have delivered files in fresh installs.
- De-instanced promoted scripts by replacing the source runtime root,
  operations repository, and workspace root with existing onboarding tokens.
  The substitution order is longest path first:
  `{{RUNTIME_ROOT}}`, then `{{OPS_REPO}}`, then `{{WORKSPACE_ROOT}}`.
- Kept the transcript probe default out of the template as a machine-specific
  mangled Claude path; `dispatch` now derives a Claude transcript glob from the
  worker worktree when it can be scoped, and otherwise records the probe as
  unavailable instead of inheriting the source machine's directory name.
- Left out `scripts/hooks/product-path-guard.sh` because it encodes the source
  owner's sibling product repositories and has no existing template token that
  can express that product list without leaking instance state.
- Existing installations do not auto-update. To adopt this entry, copy or merge
  the promoted scripts into the generated operations repository, keep local
  instance config files and tier-policy values local, and wire hooks only after
  confirming the target install's host settings.

Workspace session card onboarding (2026-08-05 owner decision; measured gap:
no step created the workspace-root session card):

- Skeleton: `master-ops/workspace-card/CLAUDE.md` (canonical session card with
  `{{...}}` placeholders) and `README.md` (canonical vs root deploy; link base
  is the workspace root, a deliberate exception to the working-directory
  clause). README carries no template placeholders (step 03 copies it into the
  ops repo; step 05 forbids leftover `{{...}}`). Not the ops-repo agent
  instruction pair and not step 10's owner operating card.
- Card points dispatch at charter §5 (`docs/charter/05-dispatch-gate.md`), not
  at a skeleton-absent wrapper path; review-bot routing cites charter §4.
- Step 05: fill every ops-repo token (no deferral), deploy the filled card to
  the workspace root as a Run action, then Verify (no-placeholder, ops pair,
  root-vs-canonical card). Placement is before `09-spawn.md`.
- Reverify check 6 matches (no deferral pass); check 7 reports root-vs-canonical
  drift only, never silent redeploy.
- Name disambiguation in steps 03, 05, 06, and reverify so nobody `cmp`s the
  wrong `CLAUDE.md` pair.

## v0.4.4

Promotion sweep 2A verified tools (2026-08-04 staging to template):

- New `master-ops/scripts/orca-wait`, `master-ops/scripts/hooks/bash-poll-warn.sh`,
  and `master-ops/docs/runbooks/orca-wait.md` carry the deliveryId
  ack-chain wait wrapper and hand-rolled poll-loop warning hook from the
  authoring operations instance.
- New `master-ops/scripts/conversation-redaction-scan`,
  `master-ops/scripts/pr-body-check`, and
  `master-ops/docs/runbooks/conversation-redaction.md` cover PR bodies,
  PR comments, review-thread comments, and issue bodies for
  conversation-surface home-path leaks without printing the matched value.
- Hook fire-log observability is promoted through fail-open fire-log calls in
  shipped hooks, the new `master-ops/scripts/hook-coverage-report`, and
  `master-ops/docs/runbooks/hook-fire-observability.md`; each hook appends one
  record before ordinary work, logging never blocks hook execution, and the log
  path resolves as `${MOGUI_HOOK_FIRE_LOG:-$HOME/.mogui/hook-fire-log.jsonl}`.
- New `master-ops/scripts/spawn-test` and
  `master-ops/docs/runbooks/spawn-test-harness.md` carry the real-agent
  installer E2E harness, including the founding-guard scenario because it was
  present in the source operations `main` checkout when this sweep started.
- Existing installations do not auto-update from this template. To adopt this
  entry, copy the new scripts and runbooks into the generated operations
  repository, wire any host hooks deliberately, set the spawn-test coordinator
  environment for local runs, and merge local edits by hand.

Agent-inventory consent and default-on harness wiring (2026-08-04 owner
decisions, two onboarding gaps):

- Step 01 asks consent to probe installed agent CLIs with both purposes stated
  (task↔model strength matching; top-tier fan-out cap). On yes, measure
  runtimes/versions/model ids (never guess; use `unknown`); on no, write only
  owner-named entries. Lands instance
  `{{RUNTIME_ROOT}}/config/model-tier-policy.json` (template ships only
  `config/model-tier-policy.example.json`). Gate resolution:
  `DISPATCH_TIER_POLICY` → instance file → template
  `master-ops/model-tier-policy.json`.
- Step 08 wires every shipped hook/skill default-on; one owner sentence that
  any piece can be disabled later by asking the master (who explains first).
  Agent notes table documents disable paths. No per-item wiring opt-out
  questions.
- Existing installations do not auto-update. To adopt: copy the tier-policy
  example, fill from a measured inventory (or manual names), point the gate at
  it or rely on the new default path, and treat host hooks/skills as on unless
  deliberately disabled.

Workspace descriptor inventory (2026-08-04 owner decision; ledger mgm-tek.9
repository descriptor):

- Onboarding step 02 writes
  `{{RUNTIME_ROOT}}/config/workspace-descriptor.json` from the confirmed
  repository inventory (instance-owned; template ships only
  `config/workspace-descriptor.example.json`).
- Each member records `name`, workspace-root-relative `path`, `remote`,
  `role` (`product`|`ops`), `capabilities`, and `prohibited`. Workspace-level
  `workspace_root_is_plain_folder` is always true (plain folder of siblings;
  no submodules) and `master_seat` records where the master will sit.
- Worker routing (`docs/charter/04-worker-routing-review.md`) consults
  `scripts/workspace-descriptor-check` for `direct-main-commit` and
  `force-push` instead of a hardcoded product-path list (env → file →
  unconfigured).
- Existing installations do not auto-update. To adopt: copy the example into
  the runtime clone as `config/workspace-descriptor.json`, fill repositories
  from the live inventory, and stop relying on any local hardcoded product
  path list in hooks or runbooks.

Onboarding Herald voice (2026-08-04 owner decision):

- Router owner-facing rules now replace the old 3-6 sentence cap with
  genuinely kind, unhurried ELI5: explain as long as clarity needs, with no
  sentence-count limit, while still keeping command blocks and charter text out
  of owner-facing speech.
- Owner scripts in onboarding steps 00-10 now lightly frame the installer as a
  faithful Herald that prepares the place and raises the Master, with step 09
  and the founding kickoff carrying the clearest summoning language.
- Owner-facing register stays plain, warm, modern, and exact. Archaic English
  and Korean old-style honorific seasoning are explicitly not part of the
  voice; technical values, ids, paths, commands, and model names remain modern.

Installer retirement by newborn master (2026-08-04 onboarding 09/10):

- Step 8 now requires the founding kickoff to hand the newborn master an
  installer retirement switch: installer terminal handle, pty id when exposed,
  session id when exposed, exact `orca terminal close` command form, and a warm
  resume note that says a later installer resume should treat itself as retired
  unless the master is proven absent. The note appears before the kill switch.
  If the installer handle, pty id, or session id cannot be measured, the kickoff
  records `unavailable` for that field and does not invent it; an absent-Master
  case routes to `docs/runbooks/succession-boot-card.md` and must not rerun
  Founding.
- Step 10 no longer asks the owner to close the installer terminal. After the
  operating card is printed and verification passes, the newborn master closes
  the installer with that kill switch only after re-listing live terminals and
  confirming the installer handle plus any available pty/session identity match
  the installer and not the newborn master. It then verifies installer process,
  Orca terminal, and tty disappearance; unavailable identifiers, close failures,
  mismatches, ambiguity, or still-present targets are reported plainly and do
  not trigger guessed terminal closure.

Instruction-stacking countermeasure and promotion sweep 2B canon (2026-08-04 owner decisions):

- `master-ops/docs/charter/02-role-constitution.md` now states that the constitution outranks conflicting host, global, or session-injected autonomy defaults, including "do not ask" or "keep working" style instructions, and that conflicts must be named plainly.
- `master-ops/docs/charter/03-execution-principles.md` now carries the answer-first rule, the observable instruction-stacking drift signature, the stop-answer-resume response, and the no per-turn answer-sheet injection policy.
- `master-ops/docs/charter/05-dispatch-gate.md` now specifies camelCase `deliveryId` acknowledgement chaining for event-driven `check --wait`, including the stale-batch failure mode when a backlog is not acknowledged.
- `master-ops/docs/charter/08-boot-hooks-observability.md` and `master-ops/docs/orca-docs-grounding.md` now carry the Orca foundational-knowledge charter: Orca Documentation 22 pages, Developer Reference Wiki 6 pages, `stablyai/orca` snapshots, index-first reading, live binary flags, and Orca primitives before hand-rolled sleep/poll loops.
- `master-ops/docs/runbooks/contract-conventions.md` now includes merge-time `reviews[].submittedAt` re-measurement, public-forge redaction, context-injection policy, and chat-to-docs clauses; `master-ops/docs/charter/07-records.md` mirrors the accepted chat-to-docs rule.
- Existing installations do not auto-update. To adopt this entry, copy the changed charter files, grounding file, contract-conventions runbook, and the new canon tests into the generated operations repository or merge their equivalent local clauses deliberately; then update the local template version record to `v0.4.4`.

Instance runtime config landing (2026-08-04 owner onboarding-parameterization decision):

- Onboarding steps now write confirmed runtime answers into
  `{{RUNTIME_ROOT}}/config/instance-runtime.json` (instance-owned; template
  ships only `config/instance-runtime.example.json`).
- Step 01 lands `master_host_runtime` from the agent-CLI answer, preferring
  measured installer runtime over an empty ask.
- Step 02 may land optional `product_repo` and measured `transcript_globs`.
- Step 08 completes `transcript_globs` for named master hosts; Step 09 requires
  launch and model-probe guidance to read the config (or env overrides) rather
  than hardcoding a host runtime or transcript path.
- Existing installations do not auto-update. To adopt: copy the example into
  the runtime clone as `config/instance-runtime.json`, fill the keys from the
  live master host and measured transcript locations, and stop using any local
  wrapper default such as a stale `DEFAULT_MASTER_HOST_RUNTIME`.

Instance-validated asset promotion (2026-08-04 staging to template):

- New `master-ops/docs/runbooks/contract-conventions.md` carries the authoring
  instance's eight graded worker-contract clauses, reading-surface doctrine, and
  prose backlog, adapted with template placeholders and authoring-instance
  evidence labels.
- Worker routing now points to the contract conventions runbook and requires
  isolated `git worktree` placement proof for operations-repository workers.
- New `master-ops/skills/blame-agent/SKILL.md` and the Blame observability genre
  register the structured incident observation tool, including its Korean output
  contract and proposed trigger list pending owner decision.
- New `master-ops/scripts/hooks/orch-inbox-warn.sh` and
  `master-ops/docs/runbooks/orch-inbox-warn.md` carry the orchestration inbox
  warning hook, including correct-Run precondition, binding-first doctrine, and
  idle-session limit.
- Existing installations do not auto-update from this template. To adopt this
  entry, copy the new files into the generated operations repository, wire the
  hook in host settings by hand, and merge local charter or observability edits
  deliberately.

Master-operations charter progressive split (2026-08-03 post-founding):

- `master-ops/docs/MASTER-OPERATIONS.md` is now an index table (26 lines) with a section brief for each of the ten charter topics; full section bodies moved to `master-ops/docs/charter/` one file per section (01-document-map.md … 10-closed-principles-pointer.md). Load one section at a time; sections not needed for the current task stay closed.
- Every section file opens with a one-line statement of what it governs and a link back to the index.
- Cross-references throughout the repository that pointed at sections by number (in README.md, docs/public/defense-inventory.md, onboarding step files, and CHANGELOG.md) updated to link to the new charter files while keeping the section number visible in the link text.
- No rule text changed; this is a structural reorganization only. The original §0–§9 numbering became §1–§10 after splitting to remove a monolithic load pattern that reappeared post-founding (every boot loaded all 325 lines even when one dispatch question needed one rule).

Cursor worker pre-trust runbook guidance (2026-08-03 measurement):

- `master-ops/docs/charter/04-worker-routing-review.md` now includes a Cursor
  pre-trust companion beside the Codex guidance: run
  `scripts/cursor-worker-pretrust <worktree-path>` before attach and require exit
  status 0 with a summary reporting `added`, `updated`, or `already trusted`
  (not `skipped`), so trust prompts do not block startup in isolated worktrees.
- `master-ops/docs/charter/05-dispatch-gate.md` now repeats the same attach
  requirement so pre-trust verification is explicit in both worker-routing and
  dispatch-gate procedures.
- Follow-up measurement on `cursor-agent 2026.07.23-e383d2b` is now recorded in
  both sections: a fresh workspace with project-local `.cursor/hooks.json` showed
  no second startup trust gate after pre-trust (no extra prompt), hooks executed,
  and Cursor state persisted no `hooks.state` or `trusted_hash` key.

Orchestration channel doctrine: acknowledgement, addressing, and reachability rules
(2026-08-03 incident and measurement):

- New §9 rule "Acknowledgement is part of reading. A handle is routing metadata; a Run address is an identity. A loopback test proves nothing about reachability from outside," with observation from a blocking incident on 2026-08-03 where two masters could not reach each other for about an hour because a read-but-unacknowledged delivery held the queue head while both senders saw success and both receivers saw nothing to read. Measurement includes `orca orchestration check --terminal <handle>` returning the oldest unacknowledged delivery as proof of a stalled queue, `orca orchestration run-current --json` verifying the terminal's actual bound Run, and cross-session delivery testing to confirm reachability from outside.
- §5 now specifies that a coordinator clears each delivery with the acknowledgement flag before waiting again, and cross-master traffic addresses a standing Run rather than a transient handle.
- Succession boot card now binds a standing coordinator Run to the session at step 4, recording its durable address for peers before anyone needs it, with a note that a handle recorded in its place will be dead by the next restart.

Selector kinds and worker placement documentation (2026-08-03):

- `docs/public/orca-concepts.md` adds distinction between folder workspace and repository worktree selector kinds to the object model, with the consequence for what a session can do on its first command.
- `master-ops/onboarding/04-seat.md` adds a worker placement subsection stating the rule inverse to the master's placement and the verification check.

ONBOARDING.md installer UX pass from the 2026-08-03 mogui founding run
(feedback tracked as maintainer backlog on that install):

- Standing owner-facing language rules: no jargon quizzes; plain glosses for
  probe/placement/selector; shell examples the owner sees use a `$ ` prefix.
- Pacing and context diet: ship one step chunk at a time; start path is
  Orientation → Step 0 only; re-read the step from disk if the transcript drifts.
- Step 1 splits into purpose (with examples) → root → full-child inventory by
  default → name/monitor/model. Outside repositories lead with "move or clone
  under the root"; external lane is secondary opt-in. Monitor namespace is
  explicitly not the issue-tracker prefix.
- Step 1A no longer measures or ranks workspace-root folder candidates (that
  felt intrusive). The installer explains terms, gives pick criteria, asks the
  owner to choose the folder and paste an absolute path (prefer Orca **Copy
  path**), then validates only what was pasted.
- Step 3.5 explains the full open-measure-close temporary-terminal flow before
  any UI action; owner speech says "temporary terminal," not "probe."
- Step 5 byte-only CLAUDE.md/AGENTS.md drift is announce-and-proceed with an
  ELI5 line; only substantive divergence asks the owner.
- Step 6 asks for a master callsign; "master" stays the doc role label.
- Step 7.6 drops the comprehension-quiz verify; explain the gate gap and continue.
- README notes that callsign is chosen at install and lists example names.

ONBOARDING progressive-load split (mgm-ed3), same 2026-08-03 feedback, second
pass — the first pass added rules to the monolith, which made the overload
worse; this pass cuts the load unit itself:

- `ONBOARDING.md` becomes a router: session-mode question, agent load rules,
  standing owner-language rules, placeholder list, and a step index. Everything
  else moves to one file per step under `onboarding/` (`00-orientation.md` …
  `10-card-and-retire.md`), loaded one file per turn, next file only after the
  current step's Verify passes.
- Session-mode triad at the top of the router: Founding (00→10), Reverify
  (`onboarding/reverify.md`, read-only health checklist, spawn blocked), and
  Template improve (not installation; route as an ordinary task). Mixing modes
  in one session is what the 2026-08-03 run measured going wrong.
- Every numbered founding step file carries an "Owner script (3–6 sentences)" block;
  `reverify.md` keeps an Owner script and adds `Checklist` and `Report` sections;
  owner-facing turns are capped at that plus one or two questions. Verify lists, the Orca
  charter, and the Step 8 command sequence are agent-only sections; Step 8
  commands are folded under "do not paste to the owner" and lose the `$`
  owner-prompt prefix.
- Progressive loading is host- and model-agnostic by rule: a stronger model does
  not earn monolith reading, and a model that summarizes well does not earn
  skipping a step file.
- Step 3's skeleton copy and its verify now also exclude the `onboarding/`
  directory alongside `TEMPLATE-VERSION`, `CHANGELOG.md`, and `ONBOARDING.md`.
- Entry files (`CLAUDE.md`/`AGENTS.md`) now instruct: read the router only, ask
  the mode question, open `00-orientation.md`, one step file per turn, never all
  step files at once.

Charter countermeasure for host-injected autonomy defaults (2026-08-03,
instance-validated, promotion per staging→production loop):

- UserPromptSubmit hook now couples the role-state injection with the
  `Proposal -> Approval -> Execution` rule in every turn, establishing a
  mechanical guard against host defaults that override the charter. See
  MASTER-OPERATIONS §8 hook spec and §9 incident-derived rules for motivation
  and measurement.
- New §9 rule "Host-injected autonomy defaults override the charter unless
  mechanically countered," with observation from 2026-08-03 founding run,
  measurement via hook wiring and transcript audit.

## v0.4.1

No template changes in this release; the version string moves so an
installation's skew check compares equal against the latest tag.

## v0.4.0

A prose pass over the onboarding guide removed em dashes and filler; no rule,
step, or verification changed meaning.

Retirement gets a completion criterion and a revival check. Complete means
three measured disappearances (process, pane, tty), never a close command's
return value, which has been wrong in both directions on real hosts. Frozen
sessions stay resumable forever from any terminal the agent CLI runs in,
phones included; four retired masters revived at once by a mobile resume is
the measured incident. The boot card now scans running agent processes for
lineage session ids (the session id is the portable key, since resume flags
differ per agent CLI), recovers unanswered owner instructions from revivals,
and takes them through the same three disappearances.

Step 1 stops leaving outside repositories implicit. When the user names a
repository that lives outside the confirmed workspace root, the installer asks
which home it gets: moved or cloned under the root (recommended when the master
will route real work into it, since the inventory and workspace-level code
measurement only see what lives under the root) or recorded as an external
lane, staying put with its absolute path and access rules in the operations
document. The installer never moves repositories itself, and the step's
verification now requires every named outside repository to end up in one of
the two homes.

The master's seat moves to the workspace level. Step 3.5 previously prescribed
the ops repository worktree and forbade the folder route as unverified; the
folder route is now verified from the CLI (`id:folder:<uuid>` passes precheck
listing, terminal create, and spawn placement match, measured 2026-08-03), and
a master seated in one repository's worktree shipped as a real misplacement the
same day. Step 3.5 now seats the master in the workspace root's folder
workspace (or the primary worktree when the workspace is a single repository),
proves the seat with a placement probe terminal (`terminal show` must report
`worktreeId` as `folder:<uuid>`; an empty `worktreePath` is the expected shape,
judge by `worktreeId`), persists the selector in `id:` prefixed form (bare
`folder:` is accepted by `terminal create` but rejected by `terminal list`, a
measured subcommand asymmetry, so only the `id:` form works everywhere), treats
the probe handle as transient rather than durable, and closes the probe so
Step 8's spawn is the only terminal in the seat. Step 8 resolves the durable
selector on the host again instead of checking a dead handle.

Onboarding gains an Orca Context Charter, installer scope only: ground every
Orca claim in the docs snapshot (agent index first, smallest page next), treat
the snapshot as read-only and generated, cite the page or source file used and
check the live Orca repository when freshness matters, keep provider
assumptions out of plans, state in one line what was relied on before
proceeding, answer newcomer questions about projects, workspaces, and worktrees
in place, and explain expected UI labels that look alarming (the "Unavailable
worktree" chip on folder workspace sessions) before the user has to ask. The
operating card printed in Step 10 now points at the runtime repository's Orca
concepts guide, and Step 10 answers lingering Orca questions under the charter
before the installer retires.

## v0.3.0

The charter's review-bot rule gains its missing half. The v5 rule said who
handles bot threads (workers, without per-round owner instruction); it did not
say when a merge may proceed. Now, on a repository with review bots attached,
zero unresolved threads is a merge precondition: every thread gets a reply
stating what was done or why not, and the merge waits for the bots' pass over
the latest push. A bot finding is verified against the code before it is acted
on, because bots produce false positives and a thread resolved without
measuring is silence dressed as review. Repositories without bots inherit no
ceremony. Generalized from field use: one pull request ran the full cycle with
five threads from two bots, all answered and resolved before merge.

The charter's Codex pre-trust posture stops overstating what the tool
guarantees. Pre-trust holds when the summary reports the worktree added,
updated, or already trusted; the skip path (`Summary: skipped`, no TOML-capable
interpreter on the host) leaves the trust prompt in place and says so on
stdout. The attach instruction now says to confirm the summary is not
`skipped`, instead of promising unconditionally that startup never blocks.

ONBOARDING's Step 0 verification matches the preflight's new tiering: `gitleaks`
and `ctx` are measured and warn without blocking when absent, with the
consequence attached (the redaction gate cannot decide without its engine; the
records practice cannot query cross-provider history), so an install that will
publish treats the warning as a real item while a host that does neither
onboards without ceremony.

Onboarding gains a Step 10 that ends the session properly.

Everything installed is worthless if the user does not know the handful of
sentences that operate it, so the installer prints an operating card as plain text
and tells the user to keep it under a name they will find again. The card is written
to be pasted into any agent, so it depends on nothing about the installer session:
how to ask for role state, how to propose and approve, how to delegate, which gates
run before publishing and what they do not cover, how to ask for succession, and
which components were declined at install so behaviour that looks like a defect can
be checked against that first. A blank decline line is not allowed, because blank
reads as unknown rather than as none.

The step also verifies the conversation rather than the artifacts. The earlier steps
ask questions, and a run that produced files without answers guessed; the check is
that facts were confirmed rather than inferred and that each essential decline was
re-asked once.

Then it asks the user to close the installer terminal, with the reason: two agents
holding one repository is how uncommitted work gets lost, and the installer has no
further role. The installer does not close anything itself.

Onboarding now names the stack this template was built against, with each
component's role and the boundary it is deliberately kept inside. A tool adopted
without its boundary becomes the next thing to unwind, so the table states both:
the tracker's memory is a pointer cache toward Git rather than the knowledge source
of truth, the history index is a trace archive rather than routine boot context,
the review graph earns its place on token cost rather than correctness, and the
worker runtime plugin is one wiring of the adapter layer rather than a harness
requirement. The same boundaries are recorded in `docs/MASTER-OPERATIONS.md`, where
the master reads them daily.

The preflight checks the behaviour-shaping layers, methodology and restraint. Both
are skill packs rather than one agent's plugins, so detection is agent-neutral and
accepts either packaging: a skill directory under any known root, or an agent's
plugin manifest, which is the same content wrapped differently. Only the install
hint varies by host. They warn rather than fail, with the consequence attached to
the warning: without the methodology layer the charter reads as advice rather than
procedure, and without the restraint layer expect larger diffs and more speculative
structure.

Onboarding also records the five questions that decided the stack, so the same test
applies to what an installer chooses to install: does it require an API key, does it
force or over-collect telemetry, does it add a management point, does it survive the
operation growing past one person, and what does it resolve beyond the agent-context
help that every tool claims. The maintainer-facing version of the same bar lives in
`CONTRIBUTING.md`, since an installation receives a stack rather than choosing one.

Declining an essential component now gets one re-ask. Not a nag: the consequence is
restated and the question is asked again, once, then the answer is final. The first
no usually answers a different question, because a component list reads as
preferences: the first pass answers "do I want this" while the question that matters
is "am I accepting this behaviour". The confirmed decline is recorded together with
what it accepts. Where the agent has no interactive query interface the re-ask cannot
happen, so the contract carries the confirmed declines up front and the record says
they were confirmed in advance rather than asked.

The preflight summary repeats every missing essential component with its consequence
in a block of its own, because fifteen lines of check output is exactly the length at
which the important line gets skimmed past.

And one asymmetry is written down rather than left to be discovered: an agent with
no interactive query interface cannot run the steps that ask the user a question.
Onboarding is a conversation, so either run it from an agent that can ask, or supply
every answer in the dispatch contract and record that they were answered in advance
rather than asked.

The redaction gate now runs on gitleaks. `scripts/redaction-scan.sh` keeps only
what gitleaks does not do: scoping to tracked content, scanning commit messages,
translating the organization rules file, and stating what was covered. The file
went from 440 lines to 304, and the rule list, allowlist parser, and masking
plumbing are gone.

The operator interface does not change. `REDACTION_EXTRA_PATTERNS` still names a
file of `id|description|regex` lines outside version control, and the wrapper
translates it into a gitleaks config that extends the committed one, so no host
converts anything. `REDACTION_REQUIRE_EXTRA=1` still exits 2 when those rules are
absent.

Two behaviours are new because the engine changed. Exemptions move to gitleaks'
own mechanisms, a `.gitleaksignore` fingerprint or a config allowlist, and an
allowlist file still holding entries in the retired format now exits 2 rather than
being ignored: an installation whose exemptions stopped applying should hear it
from the gate. Scanning is one path per invocation, because gitleaks scopes a
single path argument reliably and falls back to the whole directory when given
several, which would make a tracked scan depend on untracked local scratch.

The reported organization-rule count now describes what was loaded rather than what
the file held. A mutation that kept the count while dropping the generated config
from the run was invisible, since a clean tree stays clean either way. A test now
plants a token no shipped rule matches and requires it to be found with the rules
and missed without them.

The adapter's health check no longer probes Orca with `orca --version`. That flag
does not exist: on one host it prints the usage banner and exits 0, so the check
passed while proving nothing, and a Linux user reported the same command launching
the GUI application. It now uses `orca status --json`, the documented probe, which
is what the onboarding preflight already used. Added to the incident-derived rules
as its own entry, since the shape generalizes past this one tool.

The preflight also requires `ctx`, the cross-provider agent history index, with a
reachable local index. The records practice asks what happened across sessions and
providers, which no single provider's transcript can answer. Waivable like any
other check for a host that does no history work.

Onboarding now states consequences instead of listing options.

Step 7.5 offered a skill layer as optional. The template carries documents and
scripts and cannot carry the host layer that makes a master behave the way those
documents describe, so several of those components are optional in name only. Each
one now comes with the consequence of declining it, said in the same breath as the
offer, and the user's answer is recorded per component including a decline. A
declined component is a fact about the installation; later behaviour that looks
like a master defect is often a declined component instead.

New Step 7.6 states what the publish gates do not cover: pull request titles and
bodies, review comments, release notes, issue text, and anything typed into a
forge web interface. None of it is in the repository, so no scanner here reads it,
and it is where internal names arrive most easily because it is prose rather than
code. A gate trusted beyond its scope is worse than no gate, since it turns an
unchecked surface into a believed-clean one. The same rule is added to the
incident-derived rules section with the grep that settles it.

The redaction gate starts moving onto gitleaks as its matching engine, and this
release carries the preparation rather than the swap.

`config/gitleaks.toml` holds the rules this repository needs beyond gitleaks'
maintained default set, which covers provider secrets far better than a
hand-written list. Organization-specific patterns stay out of it: this repository
is public, so committing them would publish what they protect. They belong in a
second config named by `GITLEAKS_CONFIG`, kept outside version control, which is
the same contract `REDACTION_EXTRA_PATTERNS` has.

`tests/test_gitleaks_parity.py` is the safety net for the swap. It runs both
engines over one fixture per rule plus the excused classes and requires them to
agree, because zero findings on both sides proves nothing by itself. Two
translation errors surfaced while writing it and are fixed: synthetic home
prefixes had become gitleaks `paths`, which skips files rather than content, and
the placeholder list had become `stopwords`, which excused nothing here while
`regexes` does. Current state: 14 of 14 positives flagged by both, 3 of 3
negatives excused by both, no divergence.

The preflight now requires `gitleaks` on PATH, waivable like any other check.

One scope fact the swap depends on: `gitleaks dir .` walks the working tree,
including untracked build output, and compiled bytecode alone produced 57 findings
against 0 in tracked content. Build products are excluded in the config, and the
wrapper will feed gitleaks the tracked file list rather than the directory.

What gitleaks does not do, measured rather than assumed: it does not scan commit
messages. A key placed only in a commit message returns "no leaks found" while the
same key in file content is found. The wrapper keeps that scan, and keeps
`redaction-inventory`, which measures the inverse question of which tokens no rule
covers and has no gitleaks equivalent.

`scripts/redaction-scan.sh` now scans commit messages, which it never did.

The scan read tracked file contents, so a message was outside its scope while a
green result read as a full check. An internal workspace name sat in four commit
messages of this public repository and the scanner never objected; a person found
it by eye, and the cleanup needed a history rewrite.

`--range A..B` now also scans the messages of the commits in that range, and
`--commit-messages A..B` does it in any mode. Findings are reported against
`commit:<sha>` with the line number inside the message, so they can be allowlisted
the same way a file line can. Both summary lines state the count, and say
`commit-messages=not-scanned` where messages were not in scope, because a green
line that does not name what it skipped is indistinguishable from a full check.

Five tests drive the scanner inside temporary repositories that carry a copy of
it, which is also the shape a real installation has. Two mutations confirmed they
bite: disabling the message scan fails three, and dropping the scope from the OK
line fails four.

`scripts/redaction-inventory` gets its first tests, and two ways it could report
a clean result without having read anything are closed.

Rule lines that are malformed or whose regex does not compile were dropped in
silence, so the printed rule count described what loaded rather than what the file
held: coverage narrowed while the file still looked populated. The scope line and
the JSON output now report how many lines were considered and how many were
unusable.

A repository with no tracked files reported OK. Reading nothing is not a clean
result, so that case now exits 2 as undecidable, the same as a missing pattern
file or a non-repository.

Nine tests drive the real script in temporary git repositories and assert exit
codes, since the exit code is what the publish gate consumes: unset pattern file,
a file with no usable rule, unusable lines reported, no tracked files, outside a
repository, an uncovered candidate, a rule that covers it, a baseline that
suppresses it, and the JSON scope fields. Two mutations confirmed they bite:
restoring the silent drop fails two of them, and letting an empty repository pass
fails another.

`register` now compares the model a dispatch declared with the model the worker
actually ran. Until now the gate enforced the declaration at `check` and
`register` took no model at all, so a worker inheriting a tier nobody asked for
registered clean: the incident the tier policy exists for lives one step past the
declaration.

Declare the measurement per dispatch with `--model-probe-cmd`, alongside
`--declared-model`. The command must read an artifact the agent itself produced,
such as its session transcript; `scripts/model-identity-probe` is the reference
implementation. A TUI status line is not a measurement source, because it is what
a renderer drew rather than what the session recorded, and authenticating against
it would leave a verification stamp with nothing behind it.

The verdict is graded rather than absolute. No declared model warns as
`MODEL_UNVERIFIED`, a probe that returns nothing warns as `MODEL_PROBE_FAILED`,
and both still register: a runtime with no way to report its model would
otherwise be unable to dispatch, and a check nobody can satisfy is a check nobody
enables. A measured model in a tier the policy watches more closely than the
declared one denies with `MODEL_TIER_ESCALATION`. Running looser than declared
warns as `MODEL_MISMATCH`. Every registration records `model_declared`,
`model_measured`, and `model_verified`, so an unverified one is distinguishable
from a verified one.

Tier ranking reuses the policy's own per-window caps rather than a new ordering
field, so the two cannot disagree about which tier is trusted less. Version 1
policies have no tiers to rank, so a mismatch there is recorded and not ranked.

## v0.2.0

`docs/MASTER-OPERATIONS.md` gains an Incident-Derived Rules section: eleven
rules, each carrying the observation that produced it and the measurement that settles
it. The Closed Principles Pointer moves from section 8 to section 9.

The rules were already being applied across the preceding versions; what was
missing was their evidence. A rule stated bare gets argued away by the next
reader, who has not seen the failure it came from, and a rule with no
measurement cannot be checked at all. Both halves are therefore mandatory for
anything added to that section.

The rules cover what the recent template versions were built against:
reachability is not capability and a record is not an effect; silence is not a
pass; a declaration is not a measurement; put the guard where the incident was;
say whether a constraint came from availability or from policy; fix the pair or
the survivor lies; a green light must name its scope; a gate nobody can pass is
a gate nobody runs; do not read a blocker, test it. Two are about the work
itself rather than the system: a squash merge erases the base a stacked branch
was built on, and reverting a file discards work that was never committed.

Upgrade an existing installation by copying the new section into its operations
SSOT and renumbering the Closed Principles Pointer. The installed `Template
version` line moves at the next release tag rather than here. An installation
that has its own incidents should
append them in the same form rather than replacing these: the section is meant
to accumulate, and a rule earned locally outranks one inherited from a template.

The tier policy gains a version 2 shape that gates on tier multiplied by fan-out
instead of on model identity. The incident this policy exists for was a top tier
spread across ten workers, and identity was the wrong axis for it in both
directions: a single top-tier dispatch passed, while `unknown_model: "deny"`
blocked every model the file had not been hand-edited to name, including cheaper
or stronger ones released later.

A version 2 policy lists `tiers` and a `fanout_caps` entry per tier, plus a
required cap for `unknown`. A model in no tier is `unknown` and capped there
rather than denied, so a new model is usable once before anyone edits the file,
and never silently: the tier lands in the ledger, the decision carries a
`TIER_UNKNOWN_MODEL` warning distinct from a denial, and `report` prints an
`unknown` row labelled as allowed without a known tier. Exceeding any cap still
requires `--tier-override "<reason>"`, which is recorded as before.

The cap counts accumulation inside `window_seconds`, not concurrency. Ten
sequential single-agent dispatches therefore reach the same cap as one fan-out of
ten, because the cost the window measures does not care whether the workers
started together. An override passes one request without refunding what the
window already counted.

Version 1 policies load and behave exactly as before, so upgrading the runtime
alone changes no verdicts. Migrate by rewriting the file to version 2 with the
models this host actually offers, measured rather than copied from the template
default.

The gate also stops mixing its two output streams in a way that reads as one:
the verdict remains JSON on stdout, and every human diagnostic on stderr is now
prefixed with `dispatch-gate: `. Callers must not merge the streams, since
`2>&1` into a JSON parser fails and an unprefixed reason code made that look like
malformed output rather than a second stream.

Upgrade an existing installation by rewriting `master-ops/model-tier-policy.json`
in the version 2 shape and re-reading the dispatch section of
`docs/MASTER-OPERATIONS.md`. The installed `Template version` line moves at the
next release tag rather than here.

## 6

The dispatch gate now enforces the installation-specific
`model-tier-policy.json` fail closed, records justified tier overrides in its
ledger, and provides a stable plain-text `report` rollup for model use, cost
proxy, denials, overrides, and time span. Existing installations should copy
and customize the policy file before adopting this gate version.

Model identifiers are matched casefolded, because exact-string membership let a
case variant of a denied tier miss the denied set and pass as a warning wherever
`unknown_model` is `warn`. Every check entry also records `tier_policy_path` and
`tier_policy_sha256`, and `report` lists each policy a span was judged against:
the policy path is caller-supplied through `--tier-policy` or
`DISPATCH_TIER_POLICY`, so without that identity an allowed top-tier dispatch
cannot be told apart from one a substituted policy allowed. More than one policy
row in a day's rollup is the signal.

Upgrade an existing installation by copying `master-ops/model-tier-policy.json`,
re-running `bash scripts/onboarding-preflight.sh`, and raising the installed
`Template version` line to 6.

## 5

Onboarding now requires Orca infrastructure and uses Orca orchestration for all
supervised dispatch. A new read-only-by-default `scripts/onboarding-preflight.sh`
checks Orca status, orchestration capability, the `orca-cli` and
`orchestration` skills, Beads resolution when an ops repository exists, and
Python before onboarding proceeds. It also gates the rest of the tool surface a
master and its workers actually invoke: the named agent CLI, the worker runtimes
dispatch targets, Git, an authenticated `gh`, a runnable test entry point, a
writable dispatch ledger directory, and the organization rules file.

Enforcement is graded rather than absolute, because a check that cannot be
satisfied and cannot be waived teaches the operator to skip the whole preflight
and lose every other check with it. `PREFLIGHT_WAIVE=<labels>` downgrades named
failures to printed, counted waivers, and the summary then reads READY WITH
WAIVERS and lists them: a waived required check was not satisfied. Entries that
match no check are named as well, since a misspelled waiver leaves the check
enforced while the operator believes otherwise. Two checks are graded on their
own: a missing worker runtime warns when another listed runtime resolves, and
`gh` blocks only when the binary is absent, while unauthenticated or a missing
`workflow` scope warns.
`ONBOARDING.md` is rewritten as a token-lean script-and-command flow while
retaining its questions, safeguards, and verification gates; `--fix` may add or
refresh only the required global skills. Template v5 also adds the append-only
`scripts/codex-worker-pretrust` helper so every Orca Codex account trusts a
worker worktree before dispatch.

Two of those checks measure differently than a first reading suggests, because
both were wrong in the first cut. Orchestration is judged by capability, not
reachability: a retained legacy coordinator answers reads and drops writes with
`effectsApplied:false`, so `run-current` must report a bound non-legacy Run.
Skills are judged by the artifact, not the installer: the required skills can
resolve on a host that has no `skills` package manager at all, and an installer
listing that cannot run is not evidence of absence.

The organization rules file moves from optional to required, since two of the
three publish gates refuse to run without it. The preflight validates its format
and reports counts only. It never prints a rule, an identifier, or a match,
because that file's contents are what the scanner protects. The format is one
rule per line as `id|description|regex`, `#` comments and blank lines skipped,
split on the first two pipes only so the regex may contain `|`, and every regex
must compile: the inventory drops uncompilable rules without reporting them, so
a malformed rule narrows coverage while the file still looks populated.

The minimum Python version is now 3.11 because the pre-trust helper uses the
standard-library `tomllib` parser to make config edits safely.

The v5 upgrade contract also adds governance rules to the template: Orca is
required infrastructure, neutrality covers only artifact formats and agent
swappability, PR review-bot threads are worker-handled by standing delegation,
and supervised dispatch is vendor-neutral Orca orchestration only. Existing
installations should add these rules to their operations SSOT when applying the
v5 upgrade; accidental out-of-orchestration work must remain plainly recorded.

Upgrade an existing installation in this order:

1. Pull template v5 in the orchestrator clone.
2. Run `bash scripts/onboarding-preflight.sh` from that clone and fix every FAIL;
   re-collect and confirm the workspace facts before routing work.
3. Before each Codex worker attach, run `scripts/codex-worker-pretrust <worktree-path>` from the orchestrator clone.
4. Enable Orca orchestration and bind a Run with `orca orchestration run-create`,
   then verify the preflight reports a non-legacy Run bound to this terminal.
5. Select or create the approved ops repository, then verify `bd where` from the
   workspace root resolves to it and no tracker root is selected above it.
6. Replace all template placeholders, verify `CLAUDE.md` and `AGENTS.md` are
   byte-identical, and make settings and security-sensitive hook ownership
   explicit before enabling anything.
7. Install only the required skills with
   `npx skills add stablyai/orca -g --skill orca-cli --skill orchestration`;
   refresh the orchestration skill with `npx skills update orchestration -g`
   when needed.
8. Raise the installation's `Template version` line in
   `docs/MASTER-OPERATIONS.md` to 5 after applying the relevant local changes.

Existing local edits still win. From this version onward, raw terminal polling
and vendor-direct agent CLIs do not satisfy supervised dispatch: bind a Run,
create a Task, attach a worker Dispatch, and wait for `worker_done` through Orca
orchestration. Finish by spawning exactly one verified Generation 1 master
through Orca and have that master perform the Step 9 first-boot smoke, including
role, model, placement, lineage, and completion evidence.

## 4

The Step 8 spawn gate accepts MATCH_REISSUED alongside MATCH (in `ONBOARDING.md`
only, not copied into installations). The runtime's spawn now verifies the
returned terminal handle is live, because Orca reissues handles between creation
and first use — observed on both founding spawns of 2026-08-02. When the
reported handle is stale and exactly one new terminal in the requested worktree
carries the pane title, the spawn adopts that handle and reports
MATCH_REISSUED with `handle_reissued: true`; a gate that requires the literal
MATCH would reject exactly the case the verification exists to survive.

Installations copy nothing for this version; only the onboarding flow changed.
An installation on version 3 raises the `Template version` line in
`docs/MASTER-OPERATIONS.md` to 4 if it wants to record currency.

The Step 8 failure contract is fail-closed: it does not retry with a filesystem
path selector and does not boot the master in the installer session.
Disconnected, zero-candidate, or ambiguous (2+) candidates fail closed without
terminal cleanup.

## 3

The operations card (`CLAUDE.md`/`AGENTS.md`) gains an owner-communication
rule: tracker issues are referred to by title with the ID in parentheses, never
by bare ID, and charter vocabulary gets one plain clause of explanation on
first use. Added after a production master proposed "Maintenance 범위에서 74m
착수 승인" and the owner's reply was to ask, twice, what that meant.

Onboarding changes in the same spirit, in `ONBOARDING.md` (not copied into
installations, listed for completeness): an Orientation section before Step 0
that explains the system, the three layers, the step map, and the end state
before any question is asked; a position line opening every step; and Step 5
now explains the tracker's role and asks the user to choose the issue prefix
instead of silently taking the tracker's repo-name default.

An installation on version 2 applies this in two edits. Copy the new
communication bullet into both `CLAUDE.md` and `AGENTS.md` (they stay
byte-identical), then raise the `Template version` line in
`docs/MASTER-OPERATIONS.md` to 3.

## 2

One integrity rule added to `docs/observability/README.md`: an instruction to
leave something out of the record is itself recorded, along with what was asked,
when, and by whom. A request carrying a credential, token, or key is recorded as
metadata only, never as a value or a verbatim quote, and the gap is marked where
it was.

Two genres removed: `docs/field-notes/` and `docs/agent-journey/`. They were
carried while the authoring workspace worked out what the observability suite
should be, and neither paid for its tokens once it had. A generated repository
gets retro and travelog, and adds its own genre if a question stays unanswered.

An installation on version 1 applies this in two edits. Copy the new bullet from
`docs/observability/README.md`, then raise the `Template version` line in
`docs/MASTER-OPERATIONS.md` to 2. That line is how a later upgrade knows what
this installation already has; leaving it at 1 makes the next pass offer this
same change again.

Already running field notes or an agent journey? Nothing forces you to stop. The
template no longer ships them; your copy is yours.

## 1

First versioned template. Everything before this shipped unversioned, so an
installation created earlier will not carry a version line. Add one by hand
after applying whatever entries look relevant, and treat its starting point as
unknown.

The list below covers changes since the public release, not the whole history
of the template. An installation older than that should diff against
`master-ops/` directly rather than trust this list to be complete.

Notable content at this version:

- Section 1 states that a coordinated repository's agent instruction file does
  not declare the master's role. Added after a first-generation master read a
  product repository's instruction file and reported itself as that
  repository's paired developer.
- Section 3 says a boot measurement is a snapshot and names the points to
  re-measure at, with the whole-transcript audit for changes a recent-turn
  probe cannot see.
- Step 5 of onboarding wires the issue tracker to the workspace root, where the
  master actually runs, and verifies from there.
- Step 7.5 offers the skill layer and prints install commands without running
  them.
