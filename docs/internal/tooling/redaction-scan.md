# Redaction scan (public-release guard)

Prevents secrets and internal identifiers from leaving the machine on `git push`.

## Script

```bash
# Full tracked tree (CI / manual audit)
scripts/redaction-scan.sh

# Staged index only
scripts/redaction-scan.sh --staged

# Commits about to be pushed, and those commits' messages (pre-push)
scripts/redaction-scan.sh --range "$remote_sha..$local_sha"

# Continue after the range-size preflight reports an oversized range
scripts/redaction-scan.sh --range "$remote_sha..$local_sha" --allow-large

# The same continuation for fixed-argument hooks and CI jobs
REDACTION_ALLOW_LARGE=1 scripts/redaction-scan.sh --range "$remote_sha..$local_sha"

# Commit messages for any range, in any mode
scripts/redaction-scan.sh --commit-messages "$remote_sha..$local_sha"
```

The size override boundary is enforced by `tests/test_redaction_scan_range_preflight.py::test_environment_allow_large_is_ignored_outside_range` and `::test_invalid_environment_allow_large_is_ignored_full_tree`.

- **Fail-closed:** any match that is not exempted → exit 1.
- **Engine:** gitleaks does the matching. The script scopes the scan to tracked content, scans commit messages, translates the organization rules, and reports what it covered.
- **Tools:** `bash`, `git`, `python3`, and `gitleaks` on `PATH`. The former `rg` and `grep -E` paths are gone.
- **Committed rules:** `config/gitleaks.toml`, extending gitleaks' maintained default set.
- **Exemptions:** a `.gitleaksignore` fingerprint for one finding, or an allowlist block in `config/gitleaks.toml` for a class. The old `scripts/redaction-allowlist.txt` format is retired, and a file still holding entries in it exits 2 rather than being ignored.

### Scope is stated in the output

A green line that does not name its scope cannot be told apart from a full audit, so every run says what it read:

```console
$ scripts/redaction-scan.sh
redaction-scan: OK: 0 findings (mode=tracked, files=144, commit-messages=not-scanned, org-rules=10, org-rules-source=workspace-root, profile=export, export-only-skipped=0)
```

`commit-messages=not-scanned` is the honest reading in tracked and staged modes. gitleaks does not read commit messages: a key present only in a message returns no findings while the same key in file content is found. That is measured, and it is why the message loop lives in this script.

`org-rules=N` counts rules actually loaded into the run, not lines the file happens to hold.
`org-rules-source` names whether the file came from the environment, the workspace root, or the legacy home path. `profile=export` is the safe default and loads every valid rule. `profile=internal` skips rules whose id starts with `workspace_` and reports them as `export-only-skipped=N`.
`pre-existing=N` and `stale-fingerprints=N` are explained below.

### Range blocking and base-content warnings

Range blocking and base-content warnings are covered by `tests/test_redaction_scan_range_gitleaks_git.py::test_range_mode_keeps_a_pre_existing_finding_as_a_warning_in_an_edited_file` and `::test_range_mode_blocks_the_same_key_moved_to_a_different_path`.

The measured range invocation is covered by `tests/test_redaction_scan_range_gitleaks_git.py::test_range_mode_matches_the_gitleaks_git_measured_table`.

```console
$ scripts/redaction-scan.sh --range origin/main..HEAD
redaction-scan: range preflight: files=3, binary-files=0, bytes=18432, limit=1073741824
redaction-scan: WARNING — 1 pre-existing finding(s) found in the range base blob (not blocking in range mode, still exempt only via .gitleaksignore):
  notes.md:40  [internal_host] Internal or corp hostname  :: ci.cor…
redaction-scan: OK: 0 findings (mode=range, files=3, ..., pre-existing=1, ...)
```

The base-blob warning boundary is covered by `tests/test_redaction_scan_range_gitleaks_git.py::test_range_mode_keeps_a_pre_existing_finding_as_a_warning_in_an_edited_file`, `::test_range_mode_blocks_the_same_key_moved_to_a_different_path`, and `::test_range_mode_blocks_when_base_finding_is_only_on_an_allowlisted_line`.

The range must resolve before either gitleaks scan starts. A missing commit or an otherwise unresolvable range exits 2 with a named reason; it never becomes an empty, passing scan. CI checks out complete history before invoking range mode for a pull request.

### Range size preflight and engine priority

Every `--range` run reports the number of touched regular files, the number classified as binary by Git's numstat output, and the total size of distinct blobs added by the range's commits. The preflight follows the same `--diff-merges=first-parent` history view as the engine. The default limit is `1073741824` bytes (1 GiB), chosen below the reported 3,366 MB range that saturated the host. A range above the limit exits 3 before gitleaks starts, prints the five largest blob paths, and names `--allow-large` together with `REDACTION_ALLOW_LARGE=1`; either continuation bypasses the size check and continues the scan.

The limit is controlled by `REDACTION_MAX_RANGE_BYTES`, which accepts a non-negative integer. For example, `REDACTION_MAX_RANGE_BYTES=536870912` sets a 512 MiB limit. The preflight reads every commit's raw changes, counts each blob once, and uses the blob size from Git's object database. Gitlink entries use mode `160000` and are skipped; a gitlink-to-file change counts the regular-file blob that the scan reads. Binary files contribute their stored size even though Git reports their line counts as `-`.

Oversized ranges and the intentional continuation are covered by `tests/test_redaction_scan_range_preflight.py::test_oversized_range_stops_before_starting_the_engine` and `::test_allow_large_runs_with_background_priority_wrapper`.

The gitleaks engine runs at background priority for the scan process. macOS uses `taskpolicy -b`; Linux uses `nice -n 19` and `ionice -c3` when available. If the platform wrapper is unavailable, the scanner reports the fallback on stderr and runs normally. Set `REDACTION_DISABLE_PRIORITY=1` when a caller explicitly needs normal priority; the scanner reports that choice on stderr. Only gitleaks subprocesses are wrapped.

### Stale `.gitleaksignore` fingerprints

A file fingerprint is `path:rule:line`. gitleaks 8.30.1 normalizes backslashes in the path field to forward slashes before matching. It has no content-based fingerprint (confirmed against its own source, `detect/detect.go`: the fingerprint is built from the file path, rule id, and start line alone), so adding a line above an exempted finding shifts it to a new fingerprint, and the old one silently stops matching anything, which is not visible on its own: the finding it used to cover either reappears as a live, blocking finding (safe, if noisy) or the fingerprint simply goes unused forever (invisible drift). A commit-message fingerprint has the same `rule:line` shape but no file, so it reads as `:rule:line`.

In tracked-mode runs, when `.gitleaksignore` holds entries, the scan reruns the same files with ignore-matching disabled, and, when this run also scanned commit messages, those same commits the same way, then reports any listed fingerprint that now matches nothing live:

```console
redaction-scan: WARNING — 2 .gitleaksignore fingerprint(s) match no current finding (stale; the exempted line likely shifted or was removed); review .gitleaksignore:
secret.txt:aws_access_key:1
secret.txt:aws-access-token:1
```

This never fails the scan on its own: a fingerprint going stale because its line really did move with the secret still present already fails the normal pass above, on its own merits. The unfiltered reports in this block are used only to collect live fingerprints, so their paths and origins never enter the blocking or pre-existing classification. Staged and range-mode runs skip this check, since they only ever touch a subset of files and would misreport an untouched file's still-valid fingerprint as stale. A run without `--commit-messages` leaves every commit-message-shaped (`:rule:line`) entry unchecked for the same reason: it never rescanned the commits that would confirm one way or the other.

### Organization-specific rules (`REDACTION_EXTRA_PATTERNS`)

Real company, product, and personal identifiers are deliberately **not** committed to the
scanner: this repository is public, so hardcoding them would leak what the scan protects.
Supply them per checkout instead.

```bash
# keep this file out of version control; the workspace root is one directory above the repository
cat > ../.redaction-extra.txt <<'RULES'
company_acme|Company identifier acme|(?i)acme
personal_handle|Personal handle|(?i)(?<![A-Za-z0-9_])myhandle(?![A-Za-z0-9_])
RULES

# This explicit path is optional. Without it, the scan checks the workspace
# root file first, then ~/.config/redaction-extra.txt.
export REDACTION_EXTRA_PATTERNS=../.redaction-extra.txt
```

Each line is `id|description|regex`. Blank lines and `#` comments are ignored. Only the first two pipes separate fields, so a regex may contain a pipe.

The file is translated into a gitleaks config that extends the committed one, so this format is unchanged and no checkout converts anything. A line that is malformed, or whose regex does not compile, is skipped with a warning that counts it rather than dropped in silence.

Set `REDACTION_WORKSPACE_ROOT` when the main checkout and linked worktree layout cannot identify the workspace root.

Use `REDACTION_PROFILE=internal` in the operations repository's own pre-push hook and steward gates when workspace-local rules should be excluded from those private scans. The public template and export checks use `REDACTION_PROFILE=export`, which is also the default; credentials and generic rules behave the same in both profiles.

When no such rules are loaded, the scan prints a warning to stderr and still exits 0, so a
green result means "generic patterns only" — not "fully audited". In CI or before a public
push, make that gap fail instead:

```bash
bash scripts/redaction-scan.sh --require-extra    # or REDACTION_REQUIRE_EXTRA=1
```

Exit behavior is covered by `tests/test_redaction_scan_engine_validation.py::test_lookbehind_rule_fails_closed_and_names_the_rule`, `tests/test_redaction_scan_range_preflight.py::test_oversized_range_stops_before_starting_the_engine`, and `::test_small_range_keeps_zero_file_scan_clean`.

## What this scan does not cover

The scan reads repository content. It does not read pull request titles or bodies, review comments, release notes, or issue text, because none of that is in the repository. Those are also where internal names arrive most easily, since they are prose rather than code. Grep outgoing text before posting it.

The inverse inventory and profile filtering are covered by `tests/test_redaction_inventory.py::test_uncovered_candidate_is_reported_with_exit_one` and `::test_internal_profile_excludes_workspace_rules_and_counts_them`.

### What it flags

| Class | Examples |
|-------|----------|
| Secrets | PEM private keys, `AKIA…`, `ghp_`/`gho_`, Slack `xox…`, `sk-` / `sk-ant-`, `Bearer …`, `password=` / `api_key=` assignments, exported secret env vars |
| Internal IDs | prior-redact company/personal codenames (rules `company_*` / `personal_*`), Jira `HF-*`, Slack URLs, `*.internal` / `*.corp` hosts, RFC1918 IPs |
| Home paths | `/Users/<name>/…` except synthetic fixture prefixes (`/Users/dev/`, …) |

Document / test placeholders (`example.com`, `YOUR_API_KEY`, `sk-test-…`, AWS example key id, etc.) are ignored.

## Wire as `pre-push` hook

This repo has no husky/lefthook. Use a local git hook (not committed under `.git/`):

```bash
# from repo root
cat > .git/hooks/pre-push <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
# stdin: <local_ref> <local_sha> <remote_ref> <remote_sha>
zero=0000000000000000000000000000000000000000
while read -r local_ref local_sha remote_ref remote_sha; do
  if [[ "${local_sha}" = "${zero}" ]]; then
    continue   # delete
  fi
  if [[ "${remote_sha}" = "${zero}" ]]; then
    range="${local_sha}"
    # new branch: scan all commits reachable from local tip not on main default — fall back to full tree
    scripts/redaction-scan.sh || exit 1
  else
    scripts/redaction-scan.sh --range "${remote_sha}..${local_sha}" || exit 1
  fi
done
# Always also scan the full tree at tip (catches un-changed but still-tracked leaks)
scripts/redaction-scan.sh
HOOK
chmod +x .git/hooks/pre-push
```

Optional shared hook path (team machines):

```bash
git config core.hooksPath .githooks   # if you later commit a .githooks/pre-push
```

## Manual audit before first public push

```bash
scripts/redaction-scan.sh -v
# History rewrite (filter-repo/BFG) is separate — this scanner only sees the tip tree / chosen range.
```

## Allowlisting

Only after confirming the hit is intentional synthetic content:

```
# scripts/redaction-allowlist.txt
tests/fixtures/demo.env:12
PREFIX:/Users/dev/
```

Never allowlist a real secret; rotate it and remove it from history instead.
