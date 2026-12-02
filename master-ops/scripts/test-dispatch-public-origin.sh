#!/bin/bash
# Regression checks for the dispatch guard that keeps worker origins away from
# the public template repository.
set -eu

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}
guard_fn=$(awk '$0=="guard_worker_public_origin() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
resolve_fn=$(awk '$0=="resolve_dispatch_worktree_path() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
[ -n "$guard_fn" ] || { echo "FAIL: public-origin guard is missing" >&2; exit 1; }
[ -n "$resolve_fn" ] || { echo "FAIL: worktree resolver is missing" >&2; exit 1; }

work="${TMPDIR:-/tmp}/mogui-dispatch-public-origin.$$"
mkdir -p "$work/repo"
trap 'rm -rf "$work"' EXIT
public_slug='owner/public-template'
public_remote="https://github.com/${public_slug}.git"
git -C "$work/repo" init -q
git -C "$work/repo" remote add public "$public_remote"
git -C "$work/repo" remote add origin "$public_remote"
git -C "$work/repo" config mogui.publicSlug "$public_slug"

run_guard() {
  local script="$1"
  {
    echo 'set -u'
    printf 'WORKTREE=%q\n' "path:$work/repo"
    printf 'REPO_SLUG_HELPER=%q\n' "$(cd "$(dirname "$dispatch")" && pwd)/lib/repo-slug.sh"
    printf '%s\n' "$resolve_fn"
    printf '%s\n' "$script"
    echo 'guard_worker_public_origin'
  } > "$work/run.sh"
  bash "$work/run.sh" 2>&1
}

if output=$(run_guard "$guard_fn" 2>&1); then
  echo "FAIL: public-template origin was accepted" >&2
  printf '%s\n' "$output" >&2
  exit 1
fi
printf '%s\n' "$output" | grep -Fq 'worker origin is the public template' || {
  echo "FAIL: public-template refusal did not identify the guarded interface" >&2
  printf '%s\n' "$output" >&2
  exit 1
}
echo "ok   : public-template origin is refused"

git -C "$work/repo" config --unset mogui.publicSlug
if output=$(run_guard "$guard_fn" 2>&1); then
  echo "FAIL: missing public-template slug was accepted" >&2
  printf '%s\n' "$output" >&2
  exit 1
fi
printf '%s\n' "$output" | grep -Fq 'git config mogui.publicSlug <owner/repo>' || {
  echo "FAIL: missing public-template slug did not name the configuration repair" >&2
  printf '%s\n' "$output" >&2
  exit 1
}
echo "ok   : missing public-template slug names its configuration repair"
git -C "$work/repo" config mogui.publicSlug "$public_slug"

git -C "$work/repo" remote set-url origin https://github.com/owner/private-dev.git
if ! run_guard "$guard_fn" >/dev/null 2>&1; then
  echo "FAIL: private-dev origin was refused" >&2
  exit 1
fi
echo "ok   : private-dev origin is accepted"

git -C "$work/repo" remote set-url origin "$public_remote"
mutant=$(printf '%s\n' "$guard_fn" | sed '/if \[ "\$origin_slug" = "\$public_slug_compare" \]; then/,/fi/d')
if run_guard "$mutant" >/dev/null 2>&1; then
  echo "ok   : guard test mutant accepts the public origin and is caught by the assertion"
else
  echo "FAIL: guard test mutant did not remove the refusal behavior" >&2
  exit 1
fi

echo "dispatch public-origin regression tests passed"
