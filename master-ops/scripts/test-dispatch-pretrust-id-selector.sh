#!/usr/bin/env bash
# Regression for selector resolution: codex, cursor, claude and agy pre-trust refused an
# id: worktree selector, even though resolve_dispatch_worktree_path already
# resolves one for guard_worker_public_origin. Each case drives the real
# pretrust helper with an id: selector and a fake `orca worktree list
# --json`, and checks the resolved absolute path reaches the pretrust
# binary rather than the raw, unresolved selector.
set -u
dispatch_dir="$(cd "$(dirname "$0")" && pwd)"
dispatch="$dispatch_dir/dispatch"
dispatch="${1:-$dispatch}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
FAILED=0
fail() { echo "FAIL: $*" >&2; FAILED=1; }
ok() { echo "ok   : $*"; }

mkdir -p "$work/tree"
cat > "$work/orca" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "worktree" ] && [ "\$2" = "list" ]; then
  printf '{"result":{"worktrees":[{"id":"wt-123","path":"$work/tree"}]}}\n'
fi
EOF
chmod +x "$work/orca"

resolver_fn=$(awk '$0=="resolve_dispatch_worktree_path() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
selector_fn=$(awk '$0=="resolve_worktree_selector_path() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
[ -n "$resolver_fn" ] || { echo "FAIL: could not extract resolve_dispatch_worktree_path" >&2; exit 1; }
[ -n "$selector_fn" ] || { echo "FAIL: could not extract resolve_worktree_selector_path" >&2; exit 1; }

check_runtime() {
  local runtime="$1" bin_var="$2" fn pretrust_bin out status
  pretrust_bin="$work/$runtime-pretrust"
  fn=$(awk -v h="ensure_${runtime}_pretrust() {" '$0==h{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  [ -n "$fn" ] || { fail "could not extract ensure_${runtime}_pretrust"; return; }
  cat > "$pretrust_bin" <<EOF2
#!/usr/bin/env bash
if [ "\$1" != "$work/tree" ]; then
  echo "unexpected worktree path: \${1:-<none>}" >&2
  exit 1
fi
printf 'Summary: 0 added, 0 updated, 1 already trusted\n'
EOF2
  chmod +x "$pretrust_bin"
  {
    echo '#!/usr/bin/env bash'
    echo 'set -u'
    printf 'ORCA_BIN=%q\n' "$work/orca"
    printf '%s=%q\n' "$bin_var" "$pretrust_bin"
    printf '%s\n' "$resolver_fn"
    printf '%s\n' "$selector_fn"
    printf '%s\n' "$fn"
    printf 'ensure_%s_pretrust %s id:wt-123 && printf "TRUSTED\\n"\n' "$runtime" "$runtime"
  } > "$work/run-$runtime.sh"
  chmod +x "$work/run-$runtime.sh"
  out=$(bash "$work/run-$runtime.sh" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q '^TRUSTED$'; then
    ok "ensure_${runtime}_pretrust resolves an id: selector to its worktree path"
  else
    fail "ensure_${runtime}_pretrust did not accept an id: selector: $out"
  fi
}

check_runtime codex PRETRUST_BIN
check_runtime cursor CURSOR_PRETRUST_BIN
check_runtime claude CLAUDE_PRETRUST_BIN
check_runtime agy AGY_PRETRUST_BIN

# L3: a folder: selector resolves through a different fallback than id: does
# (resolve_dispatch_worktree_path's worktree-list fallback only strips an
# id: prefix; folder: resolves only through the terminal-list lookup), so an
# id:-only fixture never exercises that path. A fake orca answering
# `terminal list --worktree folder:...` covers it here, representatively,
# for codex.
cat > "$work/orca-folder" <<EOF
#!/usr/bin/env bash
if [ "\$1 \$2" = "terminal list" ]; then
  printf '{"result":{"terminals":[{"worktreePath":"$work/tree"}]}}\n'
fi
EOF
chmod +x "$work/orca-folder"
{
  echo '#!/usr/bin/env bash'
  echo 'set -u'
  printf 'ORCA_BIN=%q\n' "$work/orca-folder"
  printf 'PRETRUST_BIN=%q\n' "$work/codex-pretrust"
  printf '%s\n' "$resolver_fn"
  printf '%s\n' "$selector_fn"
  fn=$(awk '$0=="ensure_codex_pretrust() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  printf '%s\n' "$fn"
  echo 'ensure_codex_pretrust codex folder:wt-123 && printf "TRUSTED\n"'
} > "$work/run-folder.sh"
chmod +x "$work/run-folder.sh"
out=$(bash "$work/run-folder.sh" 2>&1)
status=$?
if [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q '^TRUSTED$'; then
  ok "ensure_codex_pretrust resolves a folder: selector to its worktree path"
else
  fail "ensure_codex_pretrust did not accept a folder: selector: $out"
fi

# Failability: on origin/main (no resolver), the same id: selector is refused
# instead of resolved. Demonstrate it by stripping the selector down to the
# old `${2#path:}` behavior and showing the fixture above would then fail.
mutant_fn=$(awk '$0=="ensure_codex_pretrust() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
mutant_fn=${mutant_fn/'wt_path=$(resolve_worktree_selector_path "$selector")'/'wt_path="${selector#path:}"'}
if [ "$mutant_fn" = "$(awk '$0=="ensure_codex_pretrust() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")" ]; then
  echo "FAIL: pre-fix mutant did not change the source" >&2
  exit 1
fi
{
  echo '#!/usr/bin/env bash'
  echo 'set -u'
  printf 'ORCA_BIN=%q\n' "$work/orca"
  printf 'PRETRUST_BIN=%q\n' "$work/codex-pretrust"
  printf '%s\n' "$resolver_fn" "$selector_fn" "$mutant_fn"
  echo 'ensure_codex_pretrust codex id:wt-123 && printf "TRUSTED\n"'
} > "$work/run-mutant.sh"
chmod +x "$work/run-mutant.sh"
out=$(bash "$work/run-mutant.sh" 2>&1)
status=$?
if [ "$status" -ne 0 ] && printf '%s\n' "$out" | grep -q 'needs an absolute worktree path to pre-trust'; then
  ok "failability: the pre-fix selector handling refuses the same id: selector this fixture accepts"
else
  fail "failability: reverting to \${selector#path:} should have refused the id: selector: $out"
fi

# write_worker_settings must receive the resolved worktree path too: a fix
# scoped to pre-trust alone still dies later at the worker-settings write,
# after task-create and the tracker claim, which is worse than refusing up
# front. The final implementation moved the resolution itself to one call, cached in
# RESOLVED_WORKTREE_PATH before pretrust, so every later consumer (this one
# included) reads that instead of re-resolving the selector.
grep -Fq 'write_worker_settings "$TASK" "$RESOLVED_WORKTREE_PATH"' "$dispatch" \
  && ok "write_worker_settings uses the single resolved worktree path, not a bare 'path:' strip" \
  || fail "write_worker_settings still strips 'path:' instead of using the resolved worktree path"
grep -Fq 'RESOLVED_WORKTREE_PATH=$(resolve_worktree_selector_path "${WORKTREE-}")' "$dispatch" \
  && ok "the worktree selector is resolved once, before pretrust, into RESOLVED_WORKTREE_PATH" \
  || fail "could not find the single pre-pretrust worktree selector resolution"

# Behavioral check: a source grep can pass while the call still hands the
# writer the raw selector. Run the real resolver and writer together, then
# prove that the raw-selector mutant is refused by the writer's absolute-path
# guard.
settings_fn=$(awk '$0=="write_worker_settings() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
settings_script="$work/write-settings.sh"
[ -n "$settings_fn" ] || fail "could not extract write_worker_settings"
{
  echo '#!/usr/bin/env bash'
  echo 'set -u'
  printf 'ORCA_BIN=%q\n' "$work/orca"
  printf 'SCRIPTS_DIR=%q\n' "$dispatch_dir"
  printf 'STATE_DIR=%q\n' "$work/settings-state"
  printf '%s\n' "$resolver_fn" "$selector_fn" "$settings_fn"
  echo 'WORKTREE=id:wt-123'
  echo 'RESOLVED_WORKTREE_PATH=$(resolve_worktree_selector_path "$WORKTREE")'
  echo 'settings_file=$(write_worker_settings task-behavior "$RESOLVED_WORKTREE_PATH")'
  echo 'test -f "$settings_file"'
  printf 'grep -qF %q "$settings_file"\n' "$work/tree"
} > "$settings_script"
chmod +x "$settings_script"
mkdir -p "$work/settings-state"
if bash "$settings_script"; then
  ok "behavioral check: resolved selector path reaches write_worker_settings"
else
  fail "behavioral check: resolved selector path did not reach write_worker_settings"
fi
mutant_settings_script="$work/write-settings-mutant.sh"
sed 's/"\$RESOLVED_WORKTREE_PATH"/"\$WORKTREE"/' "$settings_script" > "$mutant_settings_script"
chmod +x "$mutant_settings_script"
if bash "$mutant_settings_script" >/dev/null 2>&1; then
  fail "failability: raw-selector write_worker_settings mutant unexpectedly succeeded"
else
  ok "failability: passing the raw selector to write_worker_settings is caught by its absolute-path guard"
fi

[ "$FAILED" -eq 0 ] && { echo "test-dispatch-pretrust-id-selector: OK"; exit 0; } || { echo "test-dispatch-pretrust-id-selector: FAILED"; exit 1; }
