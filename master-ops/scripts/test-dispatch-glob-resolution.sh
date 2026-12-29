#!/bin/bash
# Regression rows for selector resolution at transcript-glob and Codex probe
# consumers. The pre-trust selector test proves the guard path; these rows pin
# the later model-probe consumers that use the same resolved path.
set -u

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}
FAILED=0
fail() { echo "FAIL: $*" >&2; FAILED=1; }
ok() { echo "ok   : $*"; }

work="${TMPDIR:-/tmp}/mogui-dispatch-glob-resolution.$$"
mkdir -p "$work/tree" "$work/home" "$work/accounts"
trap 'rm -rf "$work"' EXIT

resolver_fn=$(awk '$0=="resolve_dispatch_worktree_path() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
selector_fn=$(awk '$0=="resolve_worktree_selector_path() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
glob_fn=$(awk '$0=="transcript_glob_for() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
fallback_block=$(awk '/^      if \[ -z "\$CODEX_WORKTREE_PATH" \]; then/{f=1} f{print} f && /^      fi$/{exit}' "$dispatch")
[ -n "$resolver_fn" ] || fail "could not extract resolve_dispatch_worktree_path"
[ -n "$selector_fn" ] || fail "could not extract resolve_worktree_selector_path"
[ -n "$glob_fn" ] || fail "could not extract transcript_glob_for"
[ -n "$fallback_block" ] || fail "could not extract the Codex probe path fallback"

cat > "$work/orca" <<EOF
#!/bin/bash
if [ "\$1 \$2" = "terminal list" ]; then
  printf '{"result":{"terminals":[{"worktreePath":"$work/tree"}]}}\\n'
  exit 0
fi
exit 1
EOF
chmod +x "$work/orca"
real_python=$(type -P -a python3 2>/dev/null | awk '!/\/mise\/shims\// {print; exit}')
[ -x "$real_python" ] || fail "could not find a non-mise python3 for the fake HOME fixture"
{
  echo '#!/bin/bash'
  printf 'exec %q "$@"\n' "$real_python"
} > "$work/python3"
chmod +x "$work/python3"

run_glob() {
  local outfile="$1" function_text="$2"
  {
    echo '#!/bin/bash'
    echo 'set -u'
    printf 'ORCA_BIN=%q\n' "$work/orca"
    printf 'HOME=%q\n' "$work/home"
    printf 'CODEX_ACCOUNTS_DIR=%q\n' "$work/accounts"
    printf '%s\n' "$resolver_fn" "$selector_fn" "$function_text"
    echo 'transcript_glob_for claude id:wt-1'
  } > "$outfile"
  PATH="$work:$PATH" bash "$outfile"
}

expected_mangled=$(printf '%s' "$work/tree" | sed 's|[/.]|-|g')
glob_out=$(run_glob "$work/glob.sh" "$glob_fn")
expected_glob="$work/home/.claude/projects/$expected_mangled/*.jsonl"
if [ "$glob_out" = "$expected_glob" ]; then
  ok "transcript_glob_for resolves an id: selector before deriving the Claude glob"
else
  fail "transcript_glob_for did not derive the resolved Claude glob: $glob_out"
fi

mutant_glob=${glob_fn/'      wt_path=$(resolve_worktree_selector_path "$wt")'/'      wt_path="${wt#path:}"'}
if [ "$mutant_glob" = "$glob_fn" ]; then
  fail "transcript-glob selector mutant did not change the source"
else
  mutant_out=$(run_glob "$work/glob-mutant.sh" "$mutant_glob")
  if [ "$mutant_out" = "$expected_glob" ]; then
    fail "transcript-glob selector mutant still resolved the id: selector"
  else
    ok "failability: transcript_glob_for loses the resolved path when selector resolution is removed"
  fi
fi

snapshot_call='    && CODEX_ROLLOUT_GLOB=$(transcript_glob_for codex "$RESOLVED_WORKTREE_PATH"); then'
probe_call='elif DERIVED_GLOB=$(transcript_glob_for "$RUNTIME" "${RESOLVED_WORKTREE_PATH:-${REUSED_TERMINAL_WORKTREE_PATH:-}}"); then'
grep -Fq "$snapshot_call" "$dispatch" || fail "Codex rollout snapshot does not pass RESOLVED_WORKTREE_PATH"
grep -Fq "$probe_call" "$dispatch" || fail "model probe glob does not pass RESOLVED_WORKTREE_PATH"
if [ "$FAILED" -eq 0 ]; then
  ok "glob arguments pass the cached resolved worktree path to snapshot and probe consumers"
fi
sed \
  -e 's|^    && CODEX_ROLLOUT_GLOB=$(transcript_glob_for codex "\$RESOLVED_WORKTREE_PATH"); then$|    \&\& CODEX_ROLLOUT_GLOB=$(transcript_glob_for codex "\$WORKTREE"); then|' \
  -e 's|^elif DERIVED_GLOB=$(transcript_glob_for "\$RUNTIME" "\${RESOLVED_WORKTREE_PATH:-\${REUSED_TERMINAL_WORKTREE_PATH:-}}"); then$|elif DERIVED_GLOB=$(transcript_glob_for "\$RUNTIME" "\$WORKTREE"); then|' \
  "$dispatch" > "$work/dispatch-glob-mutant"
if grep -Fq "$snapshot_call" "$work/dispatch-glob-mutant" || grep -Fq "$probe_call" "$work/dispatch-glob-mutant"; then
  fail "glob-argument mutant still retained a resolved-path call"
else
  ok "failability: glob consumers lose their resolved-path arguments in the mutant"
fi

run_fallback() {
  local outfile="$1" block="$2"
  {
    echo '#!/bin/bash'
    echo 'set -u'
    printf 'WORKTREE=%q\n' id:wt-1
    printf 'RESOLVED_WORKTREE_PATH=%q\n' "$work/tree"
    echo 'CODEX_WORKTREE_PATH='
    printf '%s\n' "$block"
    printf 'printf "CODEX_WORKTREE_PATH=%%s\\n" "$CODEX_WORKTREE_PATH"\n'
  } > "$outfile"
  PATH="$work:$PATH" bash "$outfile"
}

fallback_out=$(run_fallback "$work/fallback.sh" "$fallback_block")
if [ "$fallback_out" = "CODEX_WORKTREE_PATH=$work/tree" ]; then
  ok "Codex probe fallback uses the cached resolved path when the terminal has no path"
else
  fail "Codex probe fallback did not use the resolved path: $fallback_out"
fi

mutant_fallback=${fallback_block/'CODEX_WORKTREE_PATH="$RESOLVED_WORKTREE_PATH"'/'CODEX_WORKTREE_PATH="${WORKTREE#path:}"'}
if [ "$mutant_fallback" = "$fallback_block" ]; then
  fail "Codex probe fallback mutant did not change the source"
else
  mutant_fallback_out=$(run_fallback "$work/fallback-mutant.sh" "$mutant_fallback")
  if [ "$mutant_fallback_out" = "CODEX_WORKTREE_PATH=$work/tree" ]; then
    fail "Codex probe fallback mutant still used the resolved path"
  else
    ok "failability: Codex probe fallback loses the resolved path in the path-only mutant"
  fi
fi

exit "$FAILED"
