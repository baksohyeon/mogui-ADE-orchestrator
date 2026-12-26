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

`REDACTION_ALLOW_LARGE=1` only bypasses the size gate for `--range` and
`--history`; full-tree and `--staged` scans ignore it. The `--allow-large` flag
requires `--range` or `--history` and exits 2 in other modes.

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

### `--range` blocks by default and warns only on base-content evidence

A full-tree or staged scan flags every match on the file, full stop. `--range` uses `gitleaks git --log-opts="A..B --diff-merges=first-parent --text --no-textconv"` with the same generated config as the tip scan to build part of its blocking set. The text and no-textconv options make history scanning inspect raw stored content, including paths marked `-diff`. Every finding in that history report blocks, including a finding added and deleted inside the range or introduced while resolving a merge. This is also why the range scan can catch a leak that the tip tree no longer contains.

```console
$ scripts/redaction-scan.sh --range origin/main..HEAD
redaction-scan: range preflight: files=3, binary-files=0, bytes=18432, limit=1073741824
redaction-scan: WARNING — 1 pre-existing finding(s) found in the range base blob (not blocking in range mode, still exempt only via .gitleaksignore):
  notes.md:40  [internal_host] Internal or corp hostname  :: ci.cor…
redaction-scan: OK: 0 findings (mode=range, files=3, ..., pre-existing=1, ...)
```

The warning set is a tip-scan finding whose `RuleID` and `Secret` are also reported when the same path's base blob is scanned with the same generated gitleaks config. For `A..B`, the base is `A`; for `A...B`, it is the merge base. The scanner reads that blob with `git show <base>:<path>` without filters or text conversion, materializes it in a temporary tree, and scans it once per path. A path absent at the base or a finding that the base scan does not reproduce remains blocking. A path with a filter attribute follows the same evidence rule, with no attribute-specific downgrade. An uncommitted finding in a changed path follows this evidence rule and blocks when the base scan does not reproduce the same `RuleID` and `Secret`. A deleted path marked `-diff` exits 2 with a named undecidable reason when git mode cannot report it. Commit-message scanning remains separate and unchanged, and commit-message findings always block. Full-file and staged modes do not use the range report. A malformed range report or an unresolvable base exits 2 with a named reason.

The range must resolve before either gitleaks scan starts. A missing commit or an otherwise unresolvable range exits 2 with a named reason; it never becomes an empty, passing scan. CI checks out complete history before invoking range mode for a pull request.

### Range size preflight and engine priority

Every `--range` run reports the number of touched regular files, the number classified as binary by Git's numstat output, and the total size of distinct blobs added by the range's commits. The preflight follows the same `--diff-merges=first-parent` history view as the engine. The default limit is `1073741824` bytes (1 GiB), chosen below the reported 3,366 MB range that saturated the host. A range above the limit exits 3 before gitleaks starts, prints the five largest blob paths, and names `--allow-large` together with `REDACTION_ALLOW_LARGE=1`; either continuation bypasses the size check and continues the scan.

The limit is controlled by `REDACTION_MAX_RANGE_BYTES`, which accepts a non-negative integer. For example, `REDACTION_MAX_RANGE_BYTES=536870912` sets a 512 MiB limit. The preflight reads every commit's raw changes, counts each blob once, and uses the blob size from Git's object database. Gitlink entries use mode `160000` and are skipped; a gitlink-to-file change counts the regular-file blob that the scan reads. Binary files contribute their stored size even though Git reports their line counts as `-`.

Exit 3 blocks the push or CI step. A person reviews the range and chooses `--allow-large` or `REDACTION_ALLOW_LARGE=1` when the larger scan is intentional; the continuation bypasses only the size check and keeps the priority wrapper active.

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

Exit codes: `0` clean, `1` findings, `2` cannot decide — `gitleaks` missing, required organization rules missing, retired allowlist entries present, or a usage error. Exit `3` comes from an oversized `--range` before the engine starts; a person can review it and pass `--allow-large` or set `REDACTION_ALLOW_LARGE=1` to continue.

## What this scan does not cover

The scan reads repository content. It does not read pull request titles or bodies, review comments, release notes, or issue text, because none of that is in the repository. Those are also where internal names arrive most easily, since they are prose rather than code. Grep outgoing text before posting it.

`scripts/redaction-inventory` answers the inverse question, which tokens no rule covers, and has no gitleaks equivalent. It uses the same rules lookup and profile filter as the scanner; under `internal`, `workspace_` rules are counted as `export-only-skipped` and excluded from coverage.

### What it flags

| Class | Examples |
|-------|----------|
| Secrets | PEM private keys, `AKIA…`, `ghp_`/`gho_`, Slack `xox…`, `sk-` / `sk-ant-`, `Bearer …`, `password=` / `api_key=` assignments, exported secret env vars |
| Internal IDs | prior-redact company/personal codenames (rules `company_*` / `personal_*`), Jira `HF-*`, Slack URLs, `*.internal` / `*.corp` hosts, RFC1918 IPs |
| Home paths | `/Users/<name>/…` except synthetic fixture prefixes (`/Users/dev/`, …) |

Document / test placeholders (`example.com`, `YOUR_API_KEY`, `sk-test-…`, AWS example key id, etc.) are ignored.

## Wire as `pre-push` hook

The repository ships `hooks/pre-push`. Enable it once per clone:

```bash
git config core.hooksPath hooks
```

For each pushed ref the hook scans every commit reachable from the pushed sha that the destination does not already have. What the destination has is read from the destination itself: the remote sha git puts on stdin and the tips `git ls-remote "$2"` lists, each counted only when its object is present in this clone. `$2` is the URL git is about to push to, after `pushurl` and `url.*.pushInsteadOf`, and no local remote-tracking ref decides what is known. The hook scans with `--range` from that known set, or with `--history <sha>` when nothing is known (an empty or first-push remote). A ref with nothing new passes. When `git ls-remote` fails the hook exits 2, because what the remote has is then unknown, and it does not name the remote (the hook prints no remote name or URL at all, because text after a `helper::` prefix is defined by the helper and no pattern could strip a credential from it); the listing runs with `GIT_TERMINAL_PROMPT=0`, which turns git's own credential prompt off (ssh may still ask), so a remote that needs credentials typed at git's prompt fails here. The presence check on listed tips runs with `GIT_NO_LAZY_FETCH=1` (git 2.44 and later; older git ignores it), so a partial clone does not fetch to answer it. When a range scan fails (a `--history` scan prints no hint) over a range built from the listed tips and the remote has tips that a plain `git fetch` would bring (refs matching a source of `remote.<name>.fetch` and no negative `^` refspec of it; not `refs/pull/*`) that this clone lacks, the hook says how many commits were scanned and that fetching from that remote (`git fetch <remote>`) may reduce the range. A push by URL gets no such hint, because `git fetch <URL>` brings only `HEAD`, and neither does a remote with `remote.<name>.pushurl` set, because `git fetch <name>` then reads another repository. The hook lists the destination string git pushed to, unchanged (it does not rewrite a local path, so the `.git` suffix, `~`, symlinks and `CDPATH` are resolved by git's own code), with the two skips above; a destination that cannot be listed makes the hook exit 2. The hook's exit status is the highest code any ref produced. A ref whose sha is not a commit (a tag of a blob or a tree) exits 2 naming the ref; an annotated tag of a commit is scanned as that commit. The hook never scans the working tree in place of a pushed commit; with no ref to scan (empty stdin, deletions only) it scans the tracked tree. Limits. Listing: for every pushed ref the hook treats the commits the destination lists (a second connection, `git ls-remote`) as already there and does not scan them, so a server, transport or remote helper that answers the listing from a different repository than the one receiving the push, or a destination changed between the listing and the push, can make the hook skip commits the destination claimed to have. Configuration: the skips read configuration with `git config`; settings that send the push or the listing somewhere else without `git config` seeing them the same way (an exported `GIT_CONFIG`; `remote.<name>.receivepack`, `uploadpack` or similar commands aimed at another repository) are outside what the hook checks. Such configuration aimed at a repository that already holds the pushed commits bypasses the hook as `--no-verify` does. When git would read `$2` as a remote name (a `remote.<$2>.*` key that `git config` reports, including global and `git -c` settings, or `.git/remotes` or `.git/branches`), or any `url.*.insteadOf` is set, the listing is skipped and only the stdin remote sha counts as known, which can only widen the scan. The hook covers accidental under-scan; a hand-written ref, `git replace`, `--no-verify` and an edited hook are out of scope, and the message of an annotated tag object is not scanned (only the commit it points at).

### `--history REV`

`scripts/redaction-scan.sh --history REV` scans every commit reachable from `REV`, the root commit included, and their messages. A merge commit's own changes and every commit message are scanned as well. It has no base revision, so there is no base-content evidence and no finding is downgraded to a warning. A `.gitleaksignore` fingerprint (`path:rule:line`) in the tip tree still exempts a finding that is present at the tip (measured: exit 0), and did not exempt a finding that lives only in an earlier commit (measured: exit 1 with the fingerprints listed). The size preflight runs over the same history. On this repository's own history it reports 877 files and about 64 MB, below the 1 GiB limit, and the full scan of `HEAD` took about 10 minutes on a laptop, so a first push of a large history is slow.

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
