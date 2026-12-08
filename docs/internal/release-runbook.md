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
printf '%s\n' "${version}"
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
  release notes at this step, before the release pull request merges. The
  version token uses the `MAJOR.MINOR.PATCH` form, such as `1.4.288`.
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
set -o pipefail
template_changelog="master-ops/CHANGELOG.md"
root_changelog="CHANGELOG.md"
git fetch origin main --tags
version="$(./scripts/next-version)"
printf '%s\n' "${version}"
commit="$(git rev-parse origin/main)"
if ! git show "${commit}:${template_changelog}" |
     grep -Fx "## v${version}" >/dev/null ||
   ! git show "${commit}:${root_changelog}" |
     grep -F "## [${version}] - " >/dev/null ||
   ! git show "${commit}:${template_changelog}" |
     awk -v ver="${version}" '
       /^[[:space:]]*```/ { fenced=!fenced; next }
       !fenced && $0 == "## v" ver { in_release=1; next }
       in_release && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/) { past_release=1 }
       in_release && !past_release && !fenced && /^Verified with Orca [0-9]+\.[0-9]+\.[0-9]+\.?$/ { verified=1 }
       END { exit !(in_release && verified) }
     '; then
  printf '%s\n' 'release metadata does not match derived version; stop for review' >&2
  exit 1
fi
git push origin "${commit}:refs/tags/v${version}"
git fetch origin "refs/tags/v${version}:refs/tags/v${version}"
```

For a checkout where local refs and `FETCH_HEAD` may be updated, use this
complete API flow. It keeps the sync and derivation steps, checks that the
selected commit is still on `main` before creating the remote ref, and creates
the Release through the API:

The flow runs `git fetch origin main --tags` because `scripts/next-version`
reads local tags only. That sync updates local refs and `FETCH_HEAD`; after the
sync, the API flow writes no additional local refs or fetch state.

```console
set -e
set -o pipefail
template_changelog="master-ops/CHANGELOG.md"
root_changelog="CHANGELOG.md"
git fetch origin main --tags
commit="$(git rev-parse origin/main)"
version="$(./scripts/next-version)"
printf '%s\n' "${version}"
if ! git show "${commit}:${template_changelog}" |
     grep -Fx "## v${version}" >/dev/null ||
   ! git show "${commit}:${root_changelog}" |
     grep -F "## [${version}] - " >/dev/null ||
   ! git show "${commit}:${template_changelog}" |
     awk -v ver="${version}" '
       /^[[:space:]]*```/ { fenced=!fenced; next }
       !fenced && $0 == "## v" ver { in_release=1; found=1; next }
       in_release && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/) { in_release=0 }
       in_release && !fenced && /^Verified with Orca [0-9]+\.[0-9]+\.[0-9]+\.?$/ { verified=1 }
       END { exit !(found && verified) }
     '; then
  printf '%s\n' 'release metadata does not match derived version; stop for review' >&2
  exit 1
fi
repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
tag="v${version}"
status="$(gh api "repos/${repo}/compare/${commit}...main" -q '.status')"
case "${status}" in
  ahead|identical) ;;
  *) printf '%s\n' "release commit ${commit} is not an ancestor of main; stop for review" >&2; exit 1 ;;
esac
notes_path="$(mktemp)"
if ! git show "${commit}:${template_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0=="## v"ver{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' > "${notes_path}"; then
  printf '%s\n' "could not extract release notes for ${tag}; stop for review" >&2
  exit 1
fi
if ! git show "${commit}:${root_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0 ~ "^## \\[" ver "\\] - "{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' >> "${notes_path}"; then
  printf '%s\n' "could not extract public release notes for ${tag}; stop for review" >&2
  exit 1
fi
body="$(<"${notes_path}")"
gh api "repos/${repo}/git/refs" \
  -f "ref=refs/tags/${tag}" \
  -f "sha=${commit}"
gh api "repos/${repo}/releases" \
  -f "tag_name=${tag}" \
  -f "target_commitish=${commit}" \
  -f "name=${tag}" \
  -f "body=${body}" \
  -F generate_release_notes=true
```

If the tag push is rejected because the tag already exists, run only these two
commands: `git fetch origin main --tags` and
`version="$(./scripts/next-version)"`. Then stop the cut for review; do not
rerun the tag commands or reuse the old number.

### Resume after the tag is pushed

If the shell stops after the tag is pushed and before the Release exists, resume
from the exact pushed tag. Set `tag` to that tag, take `version` from it, run the
ancestor check, then continue with the Release notes block below:

```console
set -e
tag="${tag:?set tag to the pushed release tag}"
version="${tag#v}"
git fetch origin "refs/tags/${tag}:refs/tags/${tag}"
git merge-base --is-ancestor "${tag}" origin/main
```

Do not run `./scripts/next-version` while resuming. The pushed tag supplies the
version for the rest of the cut.

Confirm that the tag identifies a commit already on `origin/main` before
creating the Release:

```console
git merge-base --is-ancestor "v${version}" origin/main
```

Create the Release from the pushed tag:

```console
set -e
template_changelog="master-ops/CHANGELOG.md"
root_changelog="CHANGELOG.md"
notes_path="$(mktemp)"
git show "v${version}:${template_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0=="## v"ver{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' > "${notes_path}" && \
git show "v${version}:${root_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0 ~ "^## \\[" ver "\\] - "{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' >> "${notes_path}" && \
gh release create "v${version}" --title "v${version}" --notes-file "${notes_path}" --verify-tag --generate-notes
```

A missing `## v${version}` or `## [${version}] - ` section makes its awk line
exit non-zero, and the `&&` stops the step before any Release exists.

The `git show` lines read the release sections from the pushed tag, where
`scripts/changelog-release` folds each cut's notes, and write them to
`${notes_path}` for `--notes-file`. `--verify-tag` refuses the command when the
tag is not already on the remote, so a mistyped or unpushed tag cannot become a
Release cut from the default branch. `--generate-notes` appends the pull
request list, grouped by `.github/release.yml`, under the handwritten notes.

The four tags without a Release (`v0.5.249`, `v0.5.254`, `v0.5.258`,
`v0.5.265`) are back-filled once, oldest first, by the owner, with the
version typed into each command below and `--notes-start-tag` naming the tag
directly before it. A normal cut names no `--notes-start-tag` because its
previous Release is already the latest one.

```console
set -e
set -o pipefail
template_changelog="master-ops/CHANGELOG.md"
version="0.5.249"
previous_version="0.5.239"
notes_path="$(mktemp)"
if ! git show "v${version}:${template_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0=="## v"ver{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' > "${notes_path}"; then
  printf '%s\n' "could not extract release notes for v${version}; stop for review" >&2
  exit 1
fi
gh release create "v${version}" --title "v${version}" --notes-file "${notes_path}" --verify-tag --generate-notes --notes-start-tag "v${previous_version}"
version="0.5.254"
previous_version="0.5.249"
notes_path="$(mktemp)"
if ! git show "v${version}:${template_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0=="## v"ver{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' > "${notes_path}"; then
  printf '%s\n' "could not extract release notes for v${version}; stop for review" >&2
  exit 1
fi
gh release create "v${version}" --title "v${version}" --notes-file "${notes_path}" --verify-tag --generate-notes --notes-start-tag "v${previous_version}"
version="0.5.258"
previous_version="0.5.254"
notes_path="$(mktemp)"
if ! git show "v${version}:${template_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0=="## v"ver{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' > "${notes_path}"; then
  printf '%s\n' "could not extract release notes for v${version}; stop for review" >&2
  exit 1
fi
gh release create "v${version}" --title "v${version}" --notes-file "${notes_path}" --verify-tag --generate-notes --notes-start-tag "v${previous_version}"
version="0.5.265"
previous_version="0.5.258"
notes_path="$(mktemp)"
if ! git show "v${version}:${template_changelog}" | awk -v ver="${version}" 'BEGIN{p=0; found=0; fenced=0} /^[[:space:]]*```/{fenced=!fenced; if (p) print; next} !fenced && $0=="## v"ver{p=1; found=1; print; next} p && !fenced && ($0 ~ /^## v[0-9]/ || $0 ~ /^## \[/){p=0} p; END{exit !found}' > "${notes_path}"; then
  printf '%s\n' "could not extract release notes for v${version}; stop for review" >&2
  exit 1
fi
gh release create "v${version}" --title "v${version}" --notes-file "${notes_path}" --verify-tag --generate-notes --notes-start-tag "v${previous_version}"
```

The `Verified with Orca <version>` line is written in step 4 before the release
pull request merges; step 5 checks it in the matching release section before
tagging the merged `origin/main` commit. A resumed cut uses the pushed tag's
version without re-deriving it.
