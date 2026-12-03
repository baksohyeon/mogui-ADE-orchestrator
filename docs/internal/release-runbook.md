# Release runbook

This runbook describes one orchestrator release cut under `MAJOR.MINOR.PATCH`.
MAJOR and MINOR are owner-managed milestones; automation must never bump them.
The patch number is one greater than the highest strict `vMAJOR.MINOR.PATCH`
tag for the owner-managed MAJOR.MINOR. The patch must match zero or a non-zero
digit followed by no more than eight digits; tags for another MAJOR.MINOR or
tags that do not match that pattern are ignored. With no matching tag, the
patch starts at 0.

## 1) Sync and derive the patch number

If the repository is shallow, unshallow first:

```console
if [ "$(git rev-parse --is-shallow-repository)" = "true" ]; then
  git fetch --unshallow origin main --tags || exit $?
fi
```

Sync origin main and derive the version:

```console
set -e
git fetch origin main --tags
version="$(./scripts/next-version)"
printf '%s\n' "$version"
```

## 2) Stage new files before redaction checks

```console
git add -A
```

The scanners read tracked content, so an unstaged new file is invisible.

## 3) Run release gates

```console
set -e
# The scanner and inventory use REDACTION_EXTRA_PATTERNS when set; otherwise
# they find .redaction-extra.txt at the workspace root, then ~/.config/redaction-extra.txt.
# Set REDACTION_WORKSPACE_ROOT when the checkout layout cannot identify the
# workspace root; see the tooling guide.
export REDACTION_PROFILE=export
PYTHONPATH=src uv run pytest tests -q
bash master-ops/scripts/test-tool-naming.sh
./scripts/redaction-scan.sh
rc=0
./scripts/redaction-inventory || rc=$?
if [ "$rc" -ne 0 ]; then [ "$rc" -eq 1 ] || exit "$rc"; fi
```

`redaction-inventory` exit 1 is the normal triage state. Exit 2 means the tool
could not decide, most often because no rules file was loaded or the directory
is not a git repository, and it blocks the release cut until the tool returns
0 or 1. A `redaction-scan.sh` run that prints the organization-rules warning
covered only generic patterns and is not a clean pass; see
[Organization-specific rules](tooling/redaction-scan.md#organization-specific-rules-redaction_extra_patterns)
for where the rules file comes from.

Exit 3 comes only from `./scripts/redaction-scan.sh --range A..B` when the range
exceeds `REDACTION_MAX_RANGE_BYTES`; the full-tree gate above does not run that
preflight. If a range scan exits 3, a person reviews the range and reruns with
`--allow-large` when the larger scan is intentional.

## 4) Finalize release metadata

This repository cuts through a release pull request (`release: cut v0.5.265`
was #196), so the fold and the roll below are committed on the release branch
and merged before anything is tagged.

- Ensure `CHANGELOG.md` has the release notes for `v${version}`.
- Run `orca --version` and write `Verified with Orca <version>` into the
  release notes at this step, before the release pull request merges.
- Verify links and release date text.
- Roll the root changelog's `## [Unreleased]` section into `## [${version}]`:
  `./scripts/changelog-release --roll-root CHANGELOG.md --version "${version}"`.
  The first roll after this change gathers everything recorded since
  `0.4.1` under one version heading, which is the honest record of what
  shipped between those two tags.
- Set both template version stamps to `v${version}`:
  `printf '%s\n' "v${version}" > master-ops/TEMPLATE-VERSION` and
  `./scripts/generate-manifest` to regenerate `master-ops/MANIFEST.json`.
- Inspect `git diff HEAD --stat`, stage the changed files including
  `master-ops/TEMPLATE-VERSION` and `master-ops/MANIFEST.json`, and commit
  `release: cut v${version}` on the release branch.

## 5) Master-cut patch release after the pull request merges

The maintainer agent cuts patch releases after the release pull request merges,
unless a known regression is present on `main`. MAJOR.MINOR changes still need
the owner's approval.

After the release pull request merges, sync `main` and derive the version
again. This prevents a shell restart or another release pull request from
reusing a stale value:

```console
set -e
git fetch origin main --tags
version="$(./scripts/next-version)"
printf '%s\n' "$version"
if ! grep -Fqx "## v${version}" master-ops/CHANGELOG.md ||
   ! grep -Fq "## [${version}] - " CHANGELOG.md; then
  printf '%s\n' 'release metadata does not match derived version; stop for review' >&2
  exit 1
fi
git push origin "origin/main:refs/tags/v${version}"
git fetch origin "refs/tags/v${version}:refs/tags/v${version}"
```

If the tag push is rejected because the tag already exists, run only these two
commands: `git fetch origin main --tags` and
`version="$(./scripts/next-version)"`. Then stop the cut for review; do not
rerun the tag commands or reuse the old number.

Confirm that the tag identifies a commit already on `origin/main` before
creating the Release:

```console
git merge-base --is-ancestor "v${version}" origin/main
```

Create the Release from the pushed tag:

```console
awk -v ver="${version}" 'BEGIN{p=0} $0=="## v"ver{p=1; print; next} p && /^## /{exit} p; END{if (!p) exit 1}' master-ops/CHANGELOG.md > "${TMPDIR:-/tmp}/release-notes-v${version}.md" && \
awk -v ver="${version}" 'BEGIN{p=0} $0 ~ "^## \\[" ver "\\] - "{p=1; print; next} p && /^## /{exit} p; END{if (!p) exit 1}' CHANGELOG.md >> "${TMPDIR:-/tmp}/release-notes-v${version}.md" && \
gh release create "v${version}" --title "v${version}" --notes-file "${TMPDIR:-/tmp}/release-notes-v${version}.md" --verify-tag --generate-notes
```

A missing `## v${version}` or `## [${version}] - ` section makes its awk line
exit non-zero, and the `&&` stops the step before any Release exists.

The awk line writes `master-ops/CHANGELOG.md`'s `## v${version}` section, where
`scripts/changelog-release` folds each cut's notes, to a temp file for
`--notes-file`. `--verify-tag` refuses the command when the tag is not already
on the remote, so a mistyped or unpushed tag cannot become a Release cut from
the default branch. `--generate-notes` appends the pull request list, grouped
by `.github/release.yml`, under the handwritten notes.

The four tags without a Release (`v0.5.249`, `v0.5.254`, `v0.5.258`,
`v0.5.265`) are back-filled once, oldest first, by the owner, with the
version typed into each command below and `--notes-start-tag` naming the tag
directly before it. A normal cut names no `--notes-start-tag` because its
previous Release is already the latest one.

```console
awk -v ver="0.5.249" 'BEGIN{p=0} $0=="## v"ver{p=1; print; next} p && /^## /{exit} p; END{if (!p) exit 1}' master-ops/CHANGELOG.md > "${TMPDIR:-/tmp}/release-notes-v0.5.249.md" && \
gh release create "v0.5.249" --title "v0.5.249" --notes-file "${TMPDIR:-/tmp}/release-notes-v0.5.249.md" --verify-tag --generate-notes --notes-start-tag "v0.5.239"
awk -v ver="0.5.254" 'BEGIN{p=0} $0=="## v"ver{p=1; print; next} p && /^## /{exit} p; END{if (!p) exit 1}' master-ops/CHANGELOG.md > "${TMPDIR:-/tmp}/release-notes-v0.5.254.md" && \
gh release create "v0.5.254" --title "v0.5.254" --notes-file "${TMPDIR:-/tmp}/release-notes-v0.5.254.md" --verify-tag --generate-notes --notes-start-tag "v0.5.249"
awk -v ver="0.5.258" 'BEGIN{p=0} $0=="## v"ver{p=1; print; next} p && /^## /{exit} p; END{if (!p) exit 1}' master-ops/CHANGELOG.md > "${TMPDIR:-/tmp}/release-notes-v0.5.258.md" && \
gh release create "v0.5.258" --title "v0.5.258" --notes-file "${TMPDIR:-/tmp}/release-notes-v0.5.258.md" --verify-tag --generate-notes --notes-start-tag "v0.5.254"
awk -v ver="0.5.265" 'BEGIN{p=0} $0=="## v"ver{p=1; print; next} p && /^## /{exit} p; END{if (!p) exit 1}' master-ops/CHANGELOG.md > "${TMPDIR:-/tmp}/release-notes-v0.5.265.md" && \
gh release create "v0.5.265" --title "v0.5.265" --notes-file "${TMPDIR:-/tmp}/release-notes-v0.5.265.md" --verify-tag --generate-notes --notes-start-tag "v0.5.258"
```

The `Verified with Orca <version>` line is written in step 4 before the release
pull request merges; step 5 re-derives and tags the merged `origin/main` commit.
