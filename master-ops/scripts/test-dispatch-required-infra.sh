#!/bin/bash
# Regression check for required-infra (#317 stage 2): the standing-rule block
# that folds into every dispatched brief the same way mail-before-done does
# (test-dispatch-runtime.sh covers that sibling feature).
# The dispatch script carries unrendered RUNTIME_ROOT and OPS_REPO template tokens, so it cannot run directly.
# This extracts just the functions and the 1.6c block by exact-line awk range.
# It runs that snippet in an isolated subshell with a fixture standing-rules.md,
# rather than invoking the whole script.
set -eu

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}

required_infra_always_test() (
  set +e
  set -u
  local dispatch="$1" work jqf_fn section_fn block_fn append_block rif_block script_file
  local out status mutant_block count

  jqf_fn=$(awk '$0=="jqf() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  section_fn=$(awk '$0=="markdown_section() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  block_fn=$(awk '$0=="standing_rule_block() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  append_block=$(awk '
    /^STANDING_RULE_NAMES=\$\(echo "\$CHK" \| jqf/{f=1}
    f{print}
    f && /^fi$/{exit}
  ' "$dispatch")
  rif_block=$(awk '
    /^# 1\.6c required-infra ships to every brief/{f=1}
    f{print}
    f && /^esac$/{exit}
  ' "$dispatch")

  [ -n "$jqf_fn" ] || { echo "FAIL: could not extract jqf" >&2; return 1; }
  [ -n "$section_fn" ] || { echo "FAIL: could not extract markdown_section" >&2; return 1; }
  [ -n "$block_fn" ] || { echo "FAIL: could not extract standing_rule_block" >&2; return 1; }
  [ -n "$append_block" ] || { echo "FAIL: could not extract the STANDING_RULE_NAMES append block" >&2; return 1; }
  [ -n "$rif_block" ] || { echo "FAIL: could not extract the required-infra always-append block" >&2; return 1; }

  work="${TMPDIR:-/tmp}/mogui-dispatch-required-infra-test.$$"
  mkdir -p "$work/rules" "$work/scripts"
  trap 'rm -rf "${work:?}"' EXIT
  cat > "$work/rules/standing-rules.md" <<'RULES'
## headless

headless body text.

## required-infra

required-infra body text.
RULES

  write_script() {
    local outfile="$1" chat_json="$2" rules_file="${3:-$work/rules/standing-rules.md}"
    {
      echo 'set -u'
      printf 'SCRIPTS_DIR=%q\n' "$work/scripts"
      printf 'export DISPATCH_STANDING_RULES=%q\n' "$rules_file"
      printf 'export DISPATCH_STANDING_RULES_LOCAL=%q\n' "$work/config/standing-rules.overlay.md"
      printf '%s\n' "$jqf_fn"
      printf '%s\n' "$section_fn"
      printf '%s\n' "$block_fn"
      printf 'CHK=%s\n' "$(printf '%q' "$chat_json")"
      echo 'SPEC="original spec"'
      echo 'fail_after_tracker_claim() { echo "✗ $1"; exit "${2:-3}"; }'
      echo 'fail_post_inject() { echo "✗ $1"; exit "${2:-3}"; }'
      printf '%s\n' "$append_block"
      printf '%s\n' "$rif_block"
      echo 'printf "SPEC_TAIL::%s\n" "$SPEC"'
    } > "$outfile"
  }

  script_file="$work/run.sh"

  # Case: front matter has no standing_rules key at all — required-infra
  # still appends and prints its own milestone line.
  write_script "$script_file" '{"allow": true, "front_matter": {}}'
  out=$(bash "$script_file" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: front matter with no standing_rules key should not fail" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF 'required-infra body text.'; then
    echo "FAIL: required-infra block text missing when standing_rules is absent" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF '📎 standing rules · required-infra (always)'; then
    echo "FAIL: missing the always-milestone line when standing_rules is absent" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : a front matter with no standing_rules key still gets required-infra appended"

  # Case: the contract already names required-infra — the original loop
  # appends it once, and the unconditional step must not append it again.
  write_script "$script_file" '{"allow": true, "front_matter": {"standing_rules": ["required-infra"]}}'
  out=$(bash "$script_file" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: naming required-infra explicitly should not fail" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  count=$(printf '%s\n' "$out" | grep -cF 'Standing rules (required-infra):')
  if [ "$count" -ne 1 ]; then
    echo "FAIL: naming required-infra explicitly should append its block exactly once, got $count" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if printf '%s\n' "$out" | grep -qF '(always)'; then
    echo "FAIL: a block the contract already named should not also print the always-milestone line" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : naming required-infra explicitly appends its block exactly once, with no duplicate from the unconditional step"

  # Case: a rules file that predates this feature (no required-infra
  # heading) warns and continues rather than refusing the dispatch.
  : > "$work/rules/standing-rules-missing.md"
  write_script "$script_file" '{"allow": true, "front_matter": {}}' "$work/rules/standing-rules-missing.md"
  out=$(bash "$script_file" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: a rules file missing the required-infra heading should warn, not fail the dispatch" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF 'required-infra standing-rule block not found'; then
    echo "FAIL: missing the warning naming the absent required-infra block" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF 'SPEC_TAIL::original spec'; then
    echo "FAIL: SPEC should stay unchanged when the block cannot be found" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : a rules file predating required-infra warns and continues rather than refusing the dispatch"

  # Failability: drop the always-milestone echo; the first case above must
  # then stop printing it, proving the assertion exercises the real line.
  mutant_block=${rif_block/'      echo "📎 standing rules · required-infra (always)"'/'      :'}
  if [ "$mutant_block" = "$rif_block" ]; then
    echo "FAIL: always-milestone mutant did not change the source" >&2
    return 1
  fi
  {
    echo 'set -u'
    printf 'SCRIPTS_DIR=%s\n' "$work/scripts"
    printf 'export DISPATCH_STANDING_RULES=%s\n' "$work/rules/standing-rules.md"
    printf 'export DISPATCH_STANDING_RULES_LOCAL=%s\n' "$work/config/standing-rules.overlay.md"
    printf '%s\n' "$jqf_fn"
    printf '%s\n' "$section_fn"
    printf '%s\n' "$block_fn"
    printf 'CHK=%s\n' "$(printf '%q' '{"allow": true, "front_matter": {}}')"
    echo 'SPEC="original spec"'
    echo 'fail_after_tracker_claim() { echo "✗ $1"; exit "${2:-3}"; }'
    echo 'fail_post_inject() { echo "✗ $1"; exit "${2:-3}"; }'
    printf '%s\n' "$append_block"
    printf '%s\n' "$mutant_block"
    echo 'printf "SPEC_TAIL::%s\n" "$SPEC"'
  } > "$script_file"
  out=$(bash "$script_file" 2>&1)
  if printf '%s\n' "$out" | grep -qF '(always)'; then
    echo "FAIL: failability: dropping the always-milestone echo should have stopped printing it, but it still appeared" >&2
    return 1
  fi
  echo "ok   : failability: dropping the always-milestone echo makes the milestone-line assertion fail"
)
required_infra_always_test "$dispatch" || exit 1

# The dispatched brief must carry the per-runtime guidance, not only
# the required-tool declaration. This runs the real always-append block against
# the shipped standing-rules file and then removes its SPEC append as a mutant.
required_infra_brief_text_test() (
  set +e
  set -u
  local dispatch="$1" work jqf_fn section_fn block_fn append_block rif_block
  local actual_rules script_file out status mutant_block
  local codex_phrase skill_phrase

  jqf_fn=$(awk '$0=="jqf() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  section_fn=$(awk '$0=="markdown_section() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  block_fn=$(awk '$0=="standing_rule_block() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  append_block=$(awk '/^STANDING_RULE_NAMES=\$\(echo "\$CHK" \| jqf/{f=1} f{print} f && /^fi$/{exit}' "$dispatch")
  rif_block=$(awk '/^# 1\.6c required-infra ships to every brief/{f=1} f{print} f && /^esac$/{exit}' "$dispatch")
  actual_rules=$(cd "$(dirname "$dispatch")/../rules" && pwd)/standing-rules.md

  [ -n "$jqf_fn" ] || { echo "FAIL: could not extract jqf" >&2; return 1; }
  [ -n "$section_fn" ] || { echo "FAIL: could not extract markdown_section" >&2; return 1; }
  [ -n "$block_fn" ] || { echo "FAIL: could not extract standing_rule_block" >&2; return 1; }
  [ -n "$append_block" ] || { echo "FAIL: could not extract standing-rule append block" >&2; return 1; }
  [ -n "$rif_block" ] || { echo "FAIL: could not extract required-infra append block" >&2; return 1; }

  codex_phrase="codex worker's workspace-write"
  skill_phrase="A contract that wants a skill's rules enforced"
  work="${TMPDIR:-/tmp}/mogui-dispatch-required-infra-brief-test.$$"
  mkdir -p "$work/scripts" "$work/config"
  trap 'rm -rf "${work:?}"' EXIT

  render_script() {
    local outfile="$1" block="$2"
    {
      echo 'set -u'
      printf 'SCRIPTS_DIR=%q\n' "$work/scripts"
      printf 'export DISPATCH_STANDING_RULES=%q\n' "$actual_rules"
      printf 'export DISPATCH_STANDING_RULES_LOCAL=%q\n' "$work/config/standing-rules.overlay.md"
      printf '%s\n' "$jqf_fn" "$section_fn" "$block_fn"
      printf 'CHK=%q\n' '{"allow": true, "front_matter": {}}'
      echo 'SPEC="original spec"'
      printf '%s\n' "$append_block" "$block"
      echo 'printf "SPEC_TAIL::%s\n" "$SPEC"'
    } > "$outfile"
  }

  script_file="$work/render.sh"
  render_script "$script_file" "$rif_block"
  out=$(bash "$script_file" 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: rendered required-infra brief should succeed (status=$status): $out" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$codex_phrase" || { echo "FAIL: rendered brief omitted the Codex sandbox guidance" >&2; printf '%s\n' "$out" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$skill_phrase" || { echo "FAIL: rendered brief omitted the skill-path guidance" >&2; printf '%s\n' "$out" >&2; return 1; }
  echo "ok   : a dispatched brief carries the per-runtime and skill-path guidance"

  mutant_block=${rif_block/'      SPEC="$SPEC'/'      _UNUSED_SPEC="$SPEC'}
  [ "$mutant_block" != "$rif_block" ] || { echo "FAIL: rendered-brief append mutant did not change the source" >&2; return 1; }
  render_script "$script_file" "$mutant_block"
  out=$(bash "$script_file" 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: rendered-brief mutant should remain syntactically valid (status=$status): $out" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF 'SPEC_TAIL::original spec' || { echo "FAIL: rendered-brief mutant changed SPEC unexpectedly: $out" >&2; return 1; }
  if printf '%s\n' "$out" | grep -qF "$codex_phrase"; then
    echo "FAIL: removing the required-infra SPEC append should remove the Codex guidance" >&2
    return 1
  fi
  echo "ok   : failability: removing the required-infra SPEC append removes the rendered guidance"
)
required_infra_brief_text_test "$dispatch" || exit 1

# The block is ALSO a known standing-rule name purely from the shipped
# rules file's own "## required-infra" heading (dispatch_gate.py derives
# known names by scanning that file's headings; no separate allowlist to
# keep in sync).
rules_file=$(cd "$(dirname "$dispatch")/.." && pwd)/rules/standing-rules.md
grep -qxF '## required-infra' "$rules_file" || {
  echo "FAIL: shipped standing-rules.md is missing the '## required-infra' heading" >&2
  exit 1
}
echo "ok   : the shipped standing-rules.md declares '## required-infra', so dispatch-gate accepts it as a known block"

# A per-runtime preflight that dispatch itself can check (binary
# presence on this host) before a worker is created, rather than letting a
# contract clause for a required tool go silently unmet while the worker
# reports succeeded. It reads the shipped required-infra block's own
# "required-tool: NAME runtimes=..." line instead of hardcoding bd and ctx
# for every non-codex runtime, so codex is checked the same way (only for
# what the block actually lists it for), and a tool the block does not list
# (ctx, as shipped) never blocks a launch.
required_infra_per_runtime_test() (
  set +e
  set -u
  local dispatch="$1" fn section_fn block_fn work out status mutant_fn scripts_dir
  local no_bd_path bd_missing master_side utility_bin python3_path utility utility_path

  fn=$(awk '$0=="check_required_infra_reachable() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  section_fn=$(awk '$0=="markdown_section() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  block_fn=$(awk '$0=="standing_rule_block() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  [ -n "$fn" ] || { echo "FAIL: could not extract check_required_infra_reachable" >&2; return 1; }
  [ -n "$section_fn" ] || { echo "FAIL: could not extract markdown_section" >&2; return 1; }
  [ -n "$block_fn" ] || { echo "FAIL: could not extract standing_rule_block" >&2; return 1; }

  work="${TMPDIR:-/tmp}/mogui-dispatch-required-infra-runtime-test.$$"
  mkdir -p "$work/bin" "$work/rules" "$work/scripts" "$work/config"
  trap 'rm -rf "$work"' EXIT
  printf '#!/bin/sh\nexit 0\n' > "$work/bin/bd"
  printf '#!/bin/sh\nexit 0\n' > "$work/bin/ctx"
  chmod +x "$work/bin/bd" "$work/bin/ctx"
  cat > "$work/rules/standing-rules.md" <<'RULES'
## required-infra

required-tool: bd runtimes=codex,claude,cursor,agy,grok,gemini,opencode,openclaude
RULES
  scripts_dir="$work/scripts"
  # check_required_infra_reachable shells out to python3 (via
  # standing_rule_block), sed and grep; keep those helpers in a dedicated
  # directory so the missing-bd cases never inherit a host directory that
  # happens to contain bd alongside one of them.
  utility_bin="$work/utility-bin"
  mkdir -p "$utility_bin"
  python3_path=$(type -P -a python3 2>/dev/null | awk '!/\/mise\/shims\//{print; exit}')
  [ -x "$python3_path" ] || python3_path=$(command -v python3)
  for utility in python3 sed grep; do
    if [ "$utility" = python3 ]; then
      utility_path="$python3_path"
    else
      utility_path=$(command -v "$utility")
    fi
    [ -x "$utility_path" ] || { echo "FAIL: could not resolve test utility $utility" >&2; return 1; }
    ln -s "$utility_path" "$utility_bin/$utility"
  done
  no_bd_path="$work/empty-path-does-not-exist"
  bd_missing='bd not on PATH'
  master_side='master-side tool'

  run_check() {  # runtime  path  [rules_fn]
    local script_file="$work/run.sh"
    {
      echo 'set -u'
      printf 'SCRIPTS_DIR=%q\n' "$scripts_dir"
      printf 'DISPATCH_STANDING_RULES=%q\n' "$work/rules/standing-rules.md"
      printf 'DISPATCH_STANDING_RULES_LOCAL=%q\n' "$work/config/standing-rules.overlay.md"
      printf 'PATH=%q\n' "$2:$utility_bin"
      printf '%s\n' "$section_fn"
      printf '%s\n' "${3:-$block_fn}"
      printf '%s\n' "$fn"
      printf 'check_required_infra_reachable %q\n' "$1"
    } > "$script_file"
    bash "$script_file" 2>&1
  }

  out=$(run_check codex "$work/bin"); status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: codex with bd on PATH should pass (status=$status): $out" >&2; return 1; }
  echo "ok   : codex passes the same bd reachability check every other runtime gets"

  out=$(run_check codex "$no_bd_path"); status=$?
  [ "$status" -eq 0 ] && { echo "FAIL: codex without bd on PATH should fail, the block lists codex too" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$bd_missing" || { echo "FAIL: codex missing-bd case did not name bd: $out" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$master_side" || { echo "FAIL: codex missing-bd case did not name bd as a master-side tool: $out" >&2; return 1; }
  echo "ok   : codex without bd on PATH fails closed, naming bd as a master-side tool, same as any other runtime"

  # Failability: the refusal message's own wording, not only a mutant of the
  # matching logic above, must be pinned. Stripping the master-side
  # parenthetical from the per-runtime refusal line must make the
  # master-side assertion above fail, proving it actually reads the real
  # message rather than passing on `bd not on PATH` alone.
  mutant_fn=${fn/'echo "✗ required-infra unreachable for $runtime: $tool not on PATH (a master-side tool, checked on the dispatching host; a worker that cannot reach it under its own sandbox reports that instead of using it)" >&2'/'echo "✗ required-infra unreachable for $runtime: $tool not on PATH" >&2'}
  if [ "$mutant_fn" = "$fn" ]; then
    echo "FAIL: master-side wording mutant did not change the source" >&2
    return 1
  fi
  {
    echo 'set -u'
    printf 'SCRIPTS_DIR=%q\n' "$scripts_dir"
    printf 'DISPATCH_STANDING_RULES=%q\n' "$work/rules/standing-rules.md"
    printf 'DISPATCH_STANDING_RULES_LOCAL=%q\n' "$work/config/standing-rules.overlay.md"
    printf 'PATH=%q\n' "$no_bd_path:$utility_bin"
    printf '%s\n' "$section_fn"
    printf '%s\n' "$block_fn"
    printf '%s\n' "$mutant_fn"
    echo 'check_required_infra_reachable codex'
  } > "$work/run-wording-mutant.sh"
  out=$(bash "$work/run-wording-mutant.sh" 2>&1)
  if printf '%s\n' "$out" | grep -qF "$master_side"; then
    echo "FAIL: failability: stripping the master-side wording should have removed it, but it is still present: $out" >&2
    return 1
  fi
  printf '%s\n' "$out" | grep -qF "$bd_missing" || { echo "FAIL: wording mutant unexpectedly also dropped '$bd_missing': $out" >&2; return 1; }
  echo "ok   : failability: stripping the master-side parenthetical from the refusal message makes the master-side assertion fail"

  out=$(run_check claude "$work/bin"); status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: claude with bd on PATH should pass (status=$status): $out" >&2; return 1; }
  echo "ok   : claude passes when bd is on PATH"

  out=$(run_check claude "$no_bd_path"); status=$?
  [ "$status" -eq 0 ] && { echo "FAIL: claude without bd on PATH should fail" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$bd_missing" || { echo "FAIL: missing-bd case did not name bd: $out" >&2; return 1; }
  echo "ok   : claude without bd on PATH fails closed, naming bd"

  mkdir -p "$work/ctx-only"
  cp "$work/bin/ctx" "$work/ctx-only/ctx"
  out=$(run_check cursor "$work/ctx-only"); status=$?
  [ "$status" -eq 0 ] && { echo "FAIL: cursor with bd missing but ctx present should still fail on bd" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$bd_missing" || { echo "FAIL: cursor missing-bd case did not name bd: $out" >&2; return 1; }
  echo "ok   : cursor without bd on PATH fails closed, naming bd, even with ctx present"

  mkdir -p "$work/bd-only"
  cp "$work/bin/bd" "$work/bd-only/bd"
  out=$(run_check agy "$work/bd-only"); status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: agy with bd present but ctx missing should still pass, ctx is not a required-tool line (status=$status): $out" >&2; return 1; }
  echo "ok   : agy without ctx on PATH still passes, ctx is not in the required-infra block's required-tool line"

  # Failability: a mutant that never matches any required-tool line (so the
  # block is read but every line is ignored) would silently accept a claude
  # dispatch with no bd on PATH at all.
  mutant_fn=${fn/'"required-tool: "*)'/'"never-matches-anything: "*)'}
  if [ "$mutant_fn" = "$fn" ]; then
    echo "FAIL: required-tool-line mutant did not change the source" >&2
    return 1
  fi
  {
    echo 'set -u'
    printf 'SCRIPTS_DIR=%q\n' "$scripts_dir"
    printf 'DISPATCH_STANDING_RULES=%q\n' "$work/rules/standing-rules.md"
    printf 'DISPATCH_STANDING_RULES_LOCAL=%q\n' "$work/config/standing-rules.overlay.md"
    printf 'PATH=%q\n' "$no_bd_path:$utility_bin"
    printf '%s\n' "$section_fn"
    printf '%s\n' "$block_fn"
    printf '%s\n' "$mutant_fn"
    echo 'check_required_infra_reachable claude'
  } > "$work/run-mutant.sh"
  out=$(bash "$work/run-mutant.sh"); status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: failability: the required-tool-line mutant should wrongly pass claude with no bd on PATH, but it refused (status=$status)" >&2; return 1; }
  echo "ok   : failability: a mutant that stops matching required-tool lines wrongly accepts claude with no bd on PATH"

  # Fallback: a rules file missing the required-infra heading entirely
  # (standing_rule_block returns nothing) still requires bd, the
  # conservative default, rather than silently passing every runtime.
  : > "$work/rules/standing-rules-missing.md"
  {
    echo 'set -u'
    printf 'SCRIPTS_DIR=%q\n' "$scripts_dir"
    printf 'DISPATCH_STANDING_RULES=%q\n' "$work/rules/standing-rules-missing.md"
    printf 'DISPATCH_STANDING_RULES_LOCAL=%q\n' "$work/config/standing-rules.overlay.md"
    printf 'PATH=%q\n' "$no_bd_path:$utility_bin"
    printf '%s\n' "$section_fn"
    printf '%s\n' "$block_fn"
    printf '%s\n' "$fn"
    echo 'check_required_infra_reachable claude'
  } > "$work/run-missing-block.sh"
  out=$(bash "$work/run-missing-block.sh" 2>&1); status=$?
  [ "$status" -eq 0 ] && { echo "FAIL: a missing required-infra block should fall back to requiring bd, not pass silently" >&2; return 1; }
  printf '%s\n' "$out" | grep -qF "$bd_missing" || { echo "FAIL: missing-block fallback did not name bd: $out" >&2; return 1; }
  echo "ok   : a missing required-infra block falls back to requiring bd rather than passing silently"

  # Wiring: dispatch calls it once, before --check-only's own exit and
  # before pretrust, naming both by line number.
  check_only_line=$(grep -nF 'if [ "$CHECK_ONLY" = 1 ]; then' "$dispatch" | tail -1 | cut -d: -f1)
  pretrust_line=$(grep -nF 'ensure_codex_pretrust "$RUNTIME" "$WORKTREE" || exit 2' "$dispatch" | cut -d: -f1)
  call_line=$(grep -nF 'check_required_infra_reachable "$RUNTIME" || exit 2' "$dispatch" | cut -d: -f1)
  [ -n "$check_only_line" ] && [ -n "$pretrust_line" ] && [ -n "$call_line" ] \
    || { echo "FAIL: could not locate check-only, pretrust or the required-infra call to order them" >&2; return 1; }
  [ "$call_line" -lt "$check_only_line" ] || { echo "FAIL: check_required_infra_reachable must run before the --check-only exit" >&2; return 1; }
  [ "$call_line" -lt "$pretrust_line" ] || { echo "FAIL: check_required_infra_reachable must run before pretrust" >&2; return 1; }
  echo "ok   : dispatch calls check_required_infra_reachable before --check-only's exit and before pretrust"
)
required_infra_per_runtime_test "$dispatch" || exit 1

echo "dispatch required-infra-always regression test passed"
