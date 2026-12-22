#!/bin/bash
# Regression check for the owner-memory lines dispatch prints and puts in the
# brief for a gate-changing contract (card mgm-2m2k). No real dispatch: the
# matcher runs on fixtures and on the real contracts, and the 1.6f block of
# scripts/dispatch is extracted by awk and run on a fixture brief.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
dispatch=${1:-$here/dispatch}
lib_src=$(dirname "$dispatch")/lib/gate_memory_match.py
fixtures=$here/fixtures/gate-memory

work="${TMPDIR:-/tmp}/mogui-dispatch-gate-memory-test.$$"
mkdir -p "$work/scripts/lib" "$work/memory" "$work/contracts" "$work/m/lib"
trap 'rm -rf "${work:?}"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   : $*"; }

block=$(awk '/^# 1\.6f owner memories/{f=1} f{print} f&&/^fi$/{exit}' "$dispatch")
[ -n "$block" ] || fail "could not extract the 1.6f block from $dispatch"
[ -f "$lib_src" ] || fail "matcher missing: $lib_src"
cp "$lib_src" "$work/scripts/lib/gate_memory_match.py"
lib_real="$work/scripts/lib/gate_memory_match.py"

mem() { # name status description
  printf -- '---\nname: "%s"\ndescription: "%s"\nstatus: "%s"\n---\nBODY-MARKER-7c1\n' "$1" "$3" "$2" > "$work/memory/$1.md"
}
mem refuse-model-id active "owner rule: never refuse an unknown model id at dispatch, warn instead"
mem old-refuse-model superseded "owner rule: never refuse an unknown model id at dispatch, warn instead"
mem coffee-order active "owner prefers oat milk coffee, unknown brand ok, on Fridays"
printf -- '---\nname: "refuse-index"\ndescription: "owner rule: never refuse an unknown model id at dispatch"\nstatus: "active"\n---\n' > "$work/memory/MEMORY.md"
mkdir -p "$work/small"; cp "$work/memory/refuse-model-id.md" "$work/memory/old-refuse-model.md" "$work/memory/MEMORY.md" "$work/small/"
cp "$work/memory/coffee-order.md" "$work/small/" 2>/dev/null || true
for i in 1 2 3 4 5 6 7; do mem "model-gate-$i" active "refuse unknown model id dispatch warn variant $i"; done

contract() { # file change-line
  printf -- '---\ntier: efficient\n---\n\n# Contract\n\nRuntime reason: codex panes stop at a modal.\n\n%s\n\n## Gates and egress\n\n%s\n' "$2" "${3:-run the checks; do not block on CI.}" > "$work/contracts/$1.md"
}
contract gate "Change: dispatch should refuse an unknown model id before the task exists, never warn instead."
contract gate-quoted "Change: dispatch should refuse an unknown model id before the task exists, never warn instead. Owner rule refuse-model-id applies."
contract nogate "Change: fix the unknown model id dispatch warn heading, never instead."
contract gate-only-in-egress "Change: fix the changelog heading." "do not block; refuse an unknown model id at dispatch and warn."
contract gerund "Change: dispatch is stopping an unknown model id before the task exists, never warn instead."

run_lib() { python3 "${LIB:-$lib_real}" "$1" "${2:-$work/memory}"; }
listed() { printf '%s\n' "$1" | grep -c '^owner memory on this gate: ' || true; }

# 1. a gate contract lists the active matching memory, with its description
out=$(run_lib "$work/contracts/gate.md")
printf '%s\n' "$out" | grep -qxF 'owner memory on this gate: memory/refuse-model-id.md: owner rule: never refuse an unknown model id at dispatch, warn instead' || fail "gate contract did not list refuse-model-id: $out"
ok "a gate contract lists the matching memory with its description"

# 2. no gate subject: nothing printed
out=$(run_lib "$work/contracts/nogate.md"); [ -z "$out" ] || fail "no-gate contract printed: $out"
out=$(run_lib "$work/contracts/gate-only-in-egress.md"); [ -z "$out" ] || fail "a gate word only under Gates and egress counted: $out"
ok "a contract with no gate subject (or a gate word only under Gates and egress) prints nothing"

# 3. quoted, superseded, index, unrelated, cap
out=$(run_lib "$work/contracts/gate-quoted.md")
printf '%s\n' "$out" | head -1 | grep -qxF 'owner memory on this gate: memory/refuse-model-id.md: owner rule: never refuse an unknown model id at dispatch, warn instead (quoted)' || fail "quoted memory not first and marked: $out"
ok "a memory the contract names is listed first and marked (quoted)"
printf '%s\n' "$out" | grep -q 'old-refuse-model\|refuse-index' && fail "superseded memory or MEMORY.md listed: $out"
printf '%s\n' "$out" | grep -q 'coffee-order' && fail "unrelated memory listed: $out"
[ "$(listed "$out")" -eq 5 ] || fail "expected the cap of 5 to bind with 8 matching memories: $out"
ok "superseded memories, the index and unrelated memories are not listed, and at most 5 are"

# 4. missing memory directory, and an unreadable file
out=$(run_lib "$work/contracts/gate.md" "$work/no-such-dir") || fail "matcher exited non-zero with no memory/"
[ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] && printf '%s\n' "$out" | grep -q '^note: ' || fail "missing memory/ did not give one note line: $out"
out=$(run_lib "$work/contracts/nogate.md" "$work/no-such-dir"); [ -z "$out" ] || fail "no-gate contract with no memory/ printed: $out"
ok "no memory/ directory gives one note line and exit 0; no gate subject stays silent"
printf '\377\376bad' > "$work/memory/broken.md"
out=$(run_lib "$work/contracts/gate.md"); [ "$(printf '%s\n' "$out" | grep -c '^note: ')" -eq 1 ] || fail "unreadable file did not give one note: $out"
printf '%s\n' "$out" | grep -q 'refuse-model-id' || fail "unreadable file stopped the other matches: $out"
rm -f "$work/memory/broken.md"
ok "an unreadable memory file gives one note line and the rest still match"

# 5. dispatch block: the brief gains the section only for a match
run_block() { # contract-or-empty
  {
    echo 'set -u'; printf 'SCRIPTS_DIR=%q\n' "$work/scripts"; printf 'CONTRACT=%q\n' "${1:-}"
    echo 'SPEC="original spec"'; printf '%s\n' "${BLOCK:-$block}"; echo 'printf "SPEC::%s\n" "$SPEC"'
  } > "$work/run.sh"
  bash "$work/run.sh" 2>&1
}
out=$(run_block "$work/contracts/gate-quoted.md")
tail_out=$(printf '%s\n' "$out" | sed -n '/^SPEC::/,$p')
head_out=$(printf '%s\n' "$out" | sed '/^SPEC::/,$d')
printf '%s\n' "$tail_out" | grep -qF "SPEC::original spec" || fail "brief lost its original text: $out"
printf '%s\n' "$tail_out" | grep -qF "Owner memories on this change's subject. Read each before you change a gate. If your contract conflicts with one, ask before building." || fail "brief missing the section: $out"
printf '%s\n' "$tail_out" | grep -qF 'owner memory on this gate: memory/refuse-model-id.md' || fail "brief missing the name line: $out"
printf '%s\n' "$head_out" | grep -qF 'owner memory on this gate: memory/refuse-model-id.md' || fail "master did not see the line: $out"
out=$(run_block "$work/contracts/nogate.md"); [ "$out" = "SPEC::original spec" ] || fail "no-gate brief or output changed: $out"
out=$(run_block ""); [ "$out" = "SPEC::original spec" ] || fail "no-contract dispatch changed: $out"
out=$(run_block "$work/contracts/gate-quoted.md")
if printf '%s\n' "$out" | grep -q 'BODY-MARKER-7c1'; then fail "a memory body reached the master output or the brief: $out"; fi
ok "the brief gains the section and the master sees the lines only when a memory matches; no memory body reaches either"

# 5b. a gerund-only contract gets its memory
out=$(run_lib "$work/contracts/gerund.md"); printf '%s\n' "$out" | grep -q 'memory/refuse-model-id.md' || fail "gerund-only contract got no memory: $out"
ok "a contract that only says 'stopping' gets its memory"

# 5c. a matcher that crashes is never silent, and the brief stays unchanged
mkdir -p "$work/bad/scripts/lib" "$work/bad/memory"
printf 'echo "boom: matcher exploded" >&2\nexit 1\n' > "$work/bad/scripts/lib/gate_memory_match.py"
run_bad() {
  {
    echo 'set -u'; printf 'SCRIPTS_DIR=%q\n' "$work/bad/scripts"; printf 'CONTRACT=%q\n' "$work/contracts/gate.md"
    printf 'python3() { bash "$@"; }\n'
    echo 'SPEC="original spec"'; printf '%s\n' "${BLOCK:-$block}"; echo 'printf "SPEC::%s\n" "$SPEC"'
  } > "$work/run-bad.sh"
  bash "$work/run-bad.sh" 2>&1
}
out=$(run_bad)
printf '%s\n' "$out" | grep -qxF 'note: gate memory match failed (exit 1): boom: matcher exploded; brief unchanged' || fail "a crashing matcher was not reported: $out"
[ "$(printf '%s\n' "$out" | sed -n '/^SPEC::/,$p')" = "SPEC::original spec" ] || fail "a crashing matcher changed the brief: $out"
ok "a matcher that exits 1 prints one note line naming the exit and the first stderr line, and the brief is unchanged"

# 6. the real past mistake and a real no-gate contract (copies in fixtures/gate-memory)
out=$(run_lib "$fixtures/refuse-unoffered-model.md" "$fixtures/memory")
printf '%s\n' "$out" | grep -qF 'owner memory on this gate: memory/unknown-model-warn-not-block.md:' || fail "the real past mistake did not list unknown-model-warn-not-block: $out"
out=$(run_lib "$fixtures/pr555-round2.md" "$fixtures/memory"); [ -z "$out" ] || fail "pr555 round 2 (no gate) printed: $out"
ok "the 2026-12-21 refuse-unoffered-model contract lists unknown-model-warn-not-block; pr555 round 2 prints nothing"

# 7. mutants: each rule's mutation must break an assertion above
mutate_lib() { # label sed-expr -> path of the mutated copy
  sed "$2" "$lib_real" > "$work/m/lib/gate_memory_match.py"
  if cmp -s "$lib_real" "$work/m/lib/gate_memory_match.py"; then fail "mutant '$1' changed nothing"; fi
  echo "$work/m/lib/gate_memory_match.py"
}
killed() { ok "mutant killed: $1 (breaks: $2)"; }
first() { printf '%s\n' "$1" | head -1 | cut -c1-70; }

m=$(mutate_lib no-gate-subject 's/if GATE_WORD.search(paragraph):/if True:/')
out=$(LIB=$m run_lib "$work/contracts/nogate.md"); [ -n "$out" ] || fail "mutant no-gate-subject survived"
killed "gate subject test" "no-gate contract printed: $(first "$out")"
m=$(mutate_lib egress-not-skipped 's/skipping = bool(SKIPPED_SECTION.match(line))/skipping = False/')
out=$(LIB=$m run_lib "$work/contracts/gate-only-in-egress.md"); [ -n "$out" ] || fail "mutant egress-not-skipped survived"
killed "Gates and egress skip" "gate-only-in-egress printed: $(first "$out")"
m=$(mutate_lib superseded-listed 's/fm.get("status") == "superseded" or //')
out=$(LIB=$m run_lib "$work/contracts/gate.md" "$work/small"); printf '%s' "$out" | grep -q old-refuse-model || fail "mutant superseded-listed survived"
killed "superseded skip" "listed memory/old-refuse-model.md"
m=$(mutate_lib index-listed 's/path.name == "MEMORY.md"/False/')
out=$(LIB=$m run_lib "$work/contracts/gate.md" "$work/small"); printf '%s' "$out" | grep -q refuse-index || fail "mutant index-listed survived"
killed "MEMORY.md skip" "listed memory/refuse-index.md"
m=$(mutate_lib quoted-unmarked 's/ (quoted)//')
out=$(LIB=$m run_lib "$work/contracts/gate-quoted.md"); if printf '%s' "$out" | grep -qF '(quoted)'; then fail "mutant quoted-unmarked survived"; fi
killed "quoted marker" "first line lost its (quoted) suffix"
m=$(mutate_lib cap-removed 's/^MAX_LISTED = 5/MAX_LISTED = 50/')
out=$(LIB=$m run_lib "$work/contracts/gate.md"); [ "$(listed "$out")" -gt 5 ] || fail "mutant cap-removed survived"
killed "cap of 5" "listed $(listed "$out") memories"
m=$(mutate_lib loose-match 's/^MIN_SHARED = 3/MIN_SHARED = 1/')
out=$(LIB=$m run_lib "$work/contracts/gate.md" "$work/small"); printf '%s' "$out" | grep -q coffee-order || fail "mutant loose-match survived"
killed "shared-word floor" "listed memory/coffee-order.md"
m=$(mutate_lib no-dir-note 's/if not Path(memory_dir).is_dir():/if False:/')
out=$(LIB=$m run_lib "$work/contracts/gate.md" "$work/no-such-dir" 2>&1) && [ "$(printf '%s\n' "$out" | grep -c '^note: ')" -eq 0 ] || fail "mutant no-dir-note survived"
killed "missing memory/ note" "no note line printed"
BLOCK=$(printf '%s\n' "$block" | sed 's/^    SPEC="\$SPEC$/    SPEC_UNUSED="$SPEC/')
[ "$BLOCK" != "$block" ] || fail "dispatch mutant changed nothing"
out=$(BLOCK="$BLOCK" run_block "$work/contracts/gate-quoted.md")
if printf '%s' "$out" | sed -n '/^SPEC::/,$p' | grep -q 'owner memory on this gate'; then fail "mutant brief-append survived"; fi
killed "brief append" "SPEC lacks the name line"
BLOCK=$(printf '%s\n' "$block" | sed 's|2>"\$GATE_MEMORY_ERR"|2>/dev/null|; s|^    GATE_MEMORY_OUT="note: gate memory match failed.*$|    GATE_MEMORY_OUT=""|')
[ "$BLOCK" != "$block" ] || fail "silent-path mutant changed nothing"
out=$(BLOCK="$BLOCK" run_bad)
if printf '%s\n' "$out" | grep -q 'gate memory match failed'; then fail "mutant silent-failure survived"; fi
killed "matcher failure note" "crashing matcher printed nothing: $(printf '%s' "$out" | head -1 | cut -c1-40)"

echo "dispatch gate-memory regression test passed"
