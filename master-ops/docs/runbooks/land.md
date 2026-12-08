---
status: active
summary: lands commits directly on main while stopping at the first failed step
---

# Landing Commits Without a Pull Request

`scripts/land` carries one or more already-made commits onto a repository's `main` when that
repository takes commits without a PR, and it stops at the first failed step instead of chaining
commands whose exit code a later `|` or `;` could drop. A worker's own claim that a gate passed is
not accepted in place of this run; this is the master's re-run, on the commit that is about to
land on `main`.

## Usage

```bash
scripts/land --repo <path> --gate '<command>' <commit>...
```

`<path>` is the repository checkout to land into; `<command>` runs in that repository's root (for
example `PYTHONPATH=src python -m pytest tests -q`); `<commit>...` are one or more commit-ishes,
in the order they should land.

## Allowed gates

Each installation owns its permitted gate commands in `config/instance-runtime.json` under
`land_allowed_gates`. The value is a non-empty JSON array of exact command strings. `land` honors
`MOGUI_INSTANCE_RUNTIME_CONFIG`, then `INSTANCE_RUNTIME_CONFIG`, then this default path, matching
the instance-config override order used by `scripts/hooks/tracker-check.sh`.
The gate must be listed exactly before `land` fetches or cherry-picks anything. An unlisted command
exits 2 and names the command and `land_allowed_gates`. A missing or malformed config, a missing
key, or an empty list fails closed with an onboarding message that tells the operator to register
a non-empty array of exact command strings. A listed command still passes through the no-op refusal
check below.

`land` rejects exact `true`, exact `:`, `true # comment`, `true #<TAB>c`, `true;`, `: # x`, `exit 0`, blank lines before a no-op, and comment-only lines before a no-op or by themselves before fetching or changing the checkout. Each refused no-op reports `land: refusing no-op gate: <form>` and exits 2.

`land` honors `MOGUI_PYTHON` for its interpreter preflight and exits 2 when that interpreter is missing, not executable, or does not produce the exact `allowed` probe result.

The checkout must not be edited while `land` runs, by anything other than the gate itself: `land`
is re-checking that checkout from a clean, known start, and any change it did not make is one it
cannot tell apart from a gate's own (possibly bad) edit. A gate that rewrites a tracked file, or
that starts its own git operation and does not finish it, fails the run the same way a gate that
actually fails does.

## Steps

In order, stopping at the first failure:

1. the checkout is on `main`, clean, and equal to `origin/main` after `git fetch origin`
2. `git cherry-pick` each commit; on conflict, abort the cherry-pick; record `picked`, the sha
   this produced, before anything else runs
3. run the gate in the repository root under `set -o pipefail`, with its full output kept in a
   log file whose path is printed; continue only on exit `0`, read from the gate's own process,
   not from any line of its output (a truncated or misread line is how issue #318 happened)
4. confirm the checkout is still on `main`, still at `picked`, and still clean; a gate that
   commits, amends, checks out something else, or leaves an edit on a tracked file without
   committing it fails this step
5. confirm `origin/main` (as fetched in step 1) is an ancestor of `picked`
6. `git push origin "${picked}:refs/heads/main"` (never `--force`), the sha the gate actually ran on, not
   whatever `HEAD` happens to be by then
7. fetch again and confirm `origin/main` now has `picked` as an ancestor; if this post-push fetch
   fails, leave local `main` at the pushed sha because the push may already have landed

A step-1 failure (wrong branch, dirty checkout, or local `main` not equal to `origin/main`)
leaves the checkout exactly as it was found, since nothing has changed yet. A failure from step 2
onward that only moved the checkout (an extra commit, a different branch checked out, nothing
uncommitted left behind) resets it to the sha it started from and says so. A failure that left
the checkout dirty instead (an uncommitted edit, an unfinished cherry-pick) is never reset over:
`land` refuses and prints `start_sha` and `picked` so the operator can recover by hand rather than
have a `reset --hard` destroy that work silently. To recover: note whatever `git status` shows (a
diff to save or discard), run `git cherry-pick --abort` if `CHERRY_PICK_HEAD` or `.git/sequencer`
is present; if Git reports no operation to abort, remove the stale `.git/sequencer` by hand, then
`git checkout main && git reset --hard <start_sha>`. That dirty check runs before
`cherry-pick --abort` in every case except the cherry-picks' own conflict in step 2, so a conflict
the gate itself leaves unresolved in step 3 reads as a refusal instead of being discarded by the
abort before `land` ever sees it. A post-push fetch failure leaves local `main` at the pushed sha
because the push in step 6 may already have landed; a post-push confirmation failure resets the
checkout to the start sha because the remote did not retain the pushed sha as an ancestor. Each
message names the relevant sha and recovery state.

## Exit Codes

- `0`: landed and pushed; `origin/main` confirmed to have `picked` as an ancestor.
- `1`: a step above said no, and failures before a successful push reset the checkout cleanly to
  the sha it started from. The repository was not ready (step 1), the cherry-pick conflicted, the
  gate exited nonzero, the gate moved the checkout without leaving it dirty (step 4), the ancestor
  check failed, or the push failed. A step-1 failure leaves the checkout untouched, since nothing
  has changed yet. A post-push fetch failure leaves local `main` at the pushed sha because the push
  may already have landed. A post-push confirmation failure resets the checkout to the start sha.
- `2`: the check could not run at all, or could not safely recover from a failure: bad usage,
  the repository path given is not a git checkout, a commit argument does not resolve, a
  `--gate` that is empty, whitespace-only, `true`, `:`, `true # comment`, `true #<TAB>c`,
  `true;`, `: # x`, `exit 0`, blank lines before a no-op, or comment-only lines before a no-op or
  by themselves, the pre-push `git fetch` (step 1) failed, an
  internal step (reading `HEAD`, writing a log file) failed, resetting the checkout itself
  failed, or a reset was refused because the gate left the checkout dirty (an uncommitted edit,
  an unfinished cherry-pick) and a `reset --hard` would have destroyed that instead of
  recovering it.

## Honest Limit

The allowed-gate list identifies the commands an installation has chosen to run; it does not prove
that every command performs a meaningful check. `land` still trusts the listed command's exit code.
With `set -o pipefail`, a pipeline in the gate fails when any of its stages fails. The gate's status
is still that of the whole command, so a later command in a list can mask it. A listed command that
exits `0` without testing anything can still land unless it matches the no-op refusal check.

The allowed-gate list identifies the commands an installation has chosen to run; it does not prove
that every command performs a meaningful check. `land` still trusts the listed command's exit code.
With `set -o pipefail`, a pipeline in the gate fails when any of its stages fails. The gate's status
is still that of the whole command, so a later command in a list can mask it. A listed command that
exits `0` without testing anything can still land unless it matches the no-op refusal check.

Step 4's clean check does not distinguish a tracked-file edit from an untracked build artifact;
anything a gate's own run leaves behind that is not already gitignored reads as the gate having
dirtied the checkout, and the run fails even though the gate itself passed. Point a repository's
`--gate` command at something that cleans up after itself, or gitignore what it leaves, before
wiring it into `land`.

Every cleanliness check passes `--ignore-submodules=none`, so a dirty submodule is not hidden by
a `submodule.<name>.ignore` setting in the repository's own config. Every cleanliness check also
treats an unfinished cherry-pick (`CHERRY_PICK_HEAD` or a `.git/sequencer` directory) as dirty on
its own, even when `git status --porcelain` itself is clean. A conflict resolved by staging a
result identical to `HEAD`, without running `cherry-pick --continue`, is otherwise invisible to a
plain status check. That same check does not recurse into submodules: a gate that enters an
initialized submodule, resolves a conflict there back to exactly the commit the superproject's
gitlink already records, and never continues it, leaves that submodule's own `CHERRY_PICK_HEAD`
in place with nothing for `land` to see. The ordinary case (a submodule actually left modified or
conflicted) already surfaces through the superproject's own status; this narrower one does not,
and fixing it would mean `land` checking each submodule's own operation state in its own right.
