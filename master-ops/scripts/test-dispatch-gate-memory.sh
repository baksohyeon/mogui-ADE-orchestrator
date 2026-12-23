#!/bin/bash
# Regression check for the owner-memory lines dispatch prints and puts in the
# brief for a gate-changing contract (card mgm-2m2k). No real dispatch: the
# matcher runs on fixtures and on the real contracts, and the 1.6f block of
# scripts/dispatch is extracted by awk and run on a fixture brief.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
dispatch=${1:-$here/dispatch}
lib_src=$(dirname "$dispatch")/lib/gate_memory_match.py
fixtures="$here/fixtures/gate-memory"
real_memory="$fixtures/memory"
real_contracts="$fixtures"

tmp_root=${TMPDIR:-/tmp}
work=$(mktemp -d "${tmp_root%/}/mogui-dispatch-gate-memory-test.XXXXXX")
cleanup() { chmod -R u+rwx "$work"; rm -rf "${work:?}"; }
trap cleanup EXIT

mem_dir="$work/memory"
con_dir="$work/contracts"
scripts_dir="$work/scripts"
lib_rel=lib/gate_memory_match.py
lib_real="$scripts_dir/$lib_rel"
mutant_dir="$work/m"
mutant_lib="$mutant_dir/$lib_rel"
small="$work/small"
no_dir="$work/no-such-dir"
bad_scripts="$work/bad/scripts"
run_sh="$work/run.sh"
run_bad_sh="$work/run-bad.sh"
mkdir -p "$scripts_dir/lib" "$mem_dir" "$con_dir" "$mutant_dir/lib" "$small"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   : $*"; }

block=$(awk '/^# 1\.6f owner memories/{f=1} f{print} f&&/^fi$/{exit}' "$dispatch")
[ -n "$block" ] || fail "could not extract the 1.6f block from $dispatch"
[ -f "$lib_src" ] || fail "matcher missing: $lib_src"
cp "$lib_src" "$lib_real"

mem() { # dir name status description
  printf -- '---\nname: "%s"\ndescription: "%s"\nstatus: "%s"\n---\nBODY-MARKER-7c1\n' "$2" "$4" "$3" > "$1/$2.md"
}
model_desc="owner rule: never refuse an unknown model id at dispatch, warn instead"
mem "$mem_dir" refuse-model-id active "$model_desc"
mem "$mem_dir" old-refuse-model superseded "$model_desc"
mem "$mem_dir" coffee-order active "owner prefers oat milk coffee, unknown brand ok, on Fridays"
printf -- '---\nname: "refuse-index"\ndescription: "owner rule: never refuse an unknown model id at dispatch"\nstatus: "active"\n---\n' > "$mem_dir/MEMORY.md"
cp "$mem_dir/refuse-model-id.md" "$mem_dir/old-refuse-model.md" "$mem_dir/MEMORY.md" "$mem_dir/coffee-order.md" "$small/"
for i in 1 2 3 4 5 6 7; do mem "$mem_dir" "model-gate-$i" active "refuse unknown model id dispatch warn instead variant $i"; done

change_line="Change: dispatch should refuse an unknown model id before the task exists, never warn instead, per the owner rule."
contract() { # file change-line [egress-line]
  printf -- '---\ntier: efficient\n---\n\n# Contract\n\nRuntime reason: codex panes stop at a modal.\n\n%s\n\n## Gates and egress\n\n%s\n' "$2" "${3:-run the checks; do not block on CI.}" > "$con_dir/$1.md"
}
contract gate "$change_line"
contract gate-quoted "$change_line Owner rule refuse-model-id applies."
contract nogate "Change: fix the owner rule on unknown model id dispatch warn heading, never instead."
contract gate-only-in-egress "Change: fix the changelog heading." "do not block; refuse an unknown model id at dispatch and warn."
contract gerund "Change: dispatch is stopping an unknown model id before the task exists, never warn instead, per the owner rule."
# gate words only inside a path or a compound: the lookbehind and lookahead must not count them
contract nogate-compound "Change: owner rule on unknown model id dispatch warn instead, in scripts/dispatch-gate and the pre-block list and gate-words."
printf -- '---\ntier: efficient\nreason: dispatch should refuse an unknown model id, never warn instead, per the owner rule\n---\n\n# Contract\n\nChange: fix the heading.\n' > "$con_dir/gate-in-front-matter.md"
printf '\377\376bad' > "$con_dir/unreadable.md"

run_lib() { python3 "${LIB:-$lib_real}" "$1" "${2:-$mem_dir}"; }
listed() { printf '%s\n' "$1" | awk '/^owner memory on this gate: /{n++} END{print n+0}'; }
# lib_try: run the matcher, keep output and exit code instead of stopping on a non-zero exit
lib_try() { if lib_out=$(run_lib "$@" 2>&1); then lib_rc=0; else lib_rc=$?; fi; }
notes() { printf '%s\n' "$1" | awk '/^note: /{n++} END{print n+0}'; }

# 1. a gate contract lists the active matching memory, with its description and an absolute path
out=$(run_lib "$con_dir/gate.md")
printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $mem_dir/refuse-model-id.md: $model_desc" || fail "gate contract did not list refuse-model-id: $out"
ok "a gate contract lists the matching memory with its description and the directory it was given"

# 2. no gate subject: nothing printed
out=$(run_lib "$con_dir/nogate.md"); [ -z "$out" ] || fail "no-gate contract printed: $out"
out=$(run_lib "$con_dir/gate-only-in-egress.md"); [ -z "$out" ] || fail "a gate word only under Gates and egress counted: $out"
out=$(run_lib "$con_dir/nogate-compound.md"); [ -z "$out" ] || fail "a gate word inside a path or compound counted: $out"
out=$(run_lib "$con_dir/gate-in-front-matter.md"); [ -z "$out" ] || fail "a gate word in the front matter counted: $out"
ok "no gate subject prints nothing: gate word only under Gates and egress, inside a path or compound, or in the front matter"

# 3. quoted, superseded, index, unrelated, cap
out=$(run_lib "$con_dir/gate-quoted.md")
printf '%s\n' "$out" | head -1 | grep -qxF "owner memory on this gate: $mem_dir/refuse-model-id.md: $model_desc (quoted)" || fail "quoted memory not first and marked: $out"
ok "a memory the contract names is listed first and marked (quoted)"
printf '%s\n' "$out" | grep -q 'old-refuse-model\|MEMORY.md' && fail "superseded memory or MEMORY.md listed: $out"
printf '%s\n' "$out" | grep -q 'coffee-order' && fail "unrelated memory listed: $out"
[ "$(listed "$out")" -eq 5 ] || fail "expected the cap of 5 to bind with 8 matching memories: $out"
printf '%s\n' "$out" | tail -1 | grep -qxF '... and 3 more' || fail "the cap cut 3 memories without saying so: $out"
ok "superseded memories, the index and unrelated memories are not listed; at most 5 are, and the last line says how many more"

# 3b. quoted-first: a quoted memory with fewer shared words still outranks a better-matching one
qf="$work/qf"; mkdir -p "$qf"
mem "$qf" aaa-strong-match active "$model_desc"
mem "$qf" zzz-weak-quoted active "oat milk coffee"
contract quoted-weak "$change_line Owner rule zzz-weak-quoted applies."
out=$(run_lib "$con_dir/quoted-weak.md" "$qf")
printf '%s\n' "$out" | head -1 | grep -qF "$qf/zzz-weak-quoted.md: oat milk coffee (quoted)" || fail "a quoted memory with fewer shared words did not rank first: $out"
printf '%s\n' "$out" | sed -n 2p | grep -qF "$qf/aaa-strong-match.md" || fail "the stronger unquoted match was not second: $out"
ok "a quoted memory with fewer shared words still ranks before a stronger unquoted match"

# 3c. the quoted check needs a word boundary: a longer or prefixed name does not quote a shorter memory
wb="$work/wb"; mkdir -p "$wb"
mem "$wb" refuse-model active "oat milk coffee"
contract not-quoted "$change_line See refuse-model-ids and pre-refuse-model for context."
out=$(run_lib "$con_dir/not-quoted.md" "$wb"); [ -z "$out" ] || fail "a name inside a longer name counted as quoted: $out"
ok "a memory name inside a longer name is not quoted"

# 3d. function words never count as shared, whatever the corpus size
sw="$work/sw"; mkdir -p "$sw"
fn_words="with after same from that this have when then than they them their there been were"
mem "$sw" function-words active "$fn_words"
contract fn-only "Change: refuse the lookup $fn_words."
out=$(run_lib "$con_dir/fn-only.md" "$sw"); [ -z "$out" ] || fail "a memory sharing only function words was listed: $out"
ok "a memory that shares only function words is not listed"

# 3d2. a plural of a function word is a function word: "others" is "other" once the s is stripped
pf="$work/pf"; mkdir -p "$pf"
plural_fn_words="others mores elses evers onlys sames suchs thens"
mem "$pf" plural-function-words active "$plural_fn_words"
contract plural-fn-only "Change: refuse the lookup $plural_fn_words."
out=$(run_lib "$con_dir/plural-fn-only.md" "$pf"); [ -z "$out" ] || fail "a memory sharing only plural function words was listed: $out"
ok "a memory that shares only plurals of function words is not listed"

# 3e. a trailing s does not hide a shared word
pl="$work/pl"; mkdir -p "$pl"
mem "$pl" plural-forms active "owners rules refuses unknowns models warns"
out=$(run_lib "$con_dir/gate.md" "$pl"); printf '%s\n' "$out" | grep -qF "$pl/plural-forms.md" || fail "plural forms were not matched to their singular: $out"
ok "plural and singular forms count as one shared word"

# 3f. the printed path is the file stem, not the front-matter name
st="$work/st"; mkdir -p "$st"
printf -- '---\nname: "other-name"\ndescription: "%s"\nstatus: "active"\n---\n' "$model_desc" > "$st/the-file-stem.md"
out=$(run_lib "$con_dir/gate.md" "$st"); printf '%s\n' "$out" | grep -qF "$st/the-file-stem.md:" || fail "the path did not use the file stem: $out"
ok "the printed path uses the file stem"

# 3g. non-ASCII descriptions do not crash the matcher on an ASCII stdout
na="$work/na"; mkdir -p "$na"
mem "$na" korean-note active "owner rule 한글 설명: never refuse an unknown model id at dispatch, warn instead"
if out=$(PYTHONIOENCODING=ascii run_lib "$con_dir/gate.md" "$na" 2>&1); then rc=0; else rc=$?; fi
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF "$na/korean-note.md" || fail "non-ASCII description crashed the matcher (exit $rc): $out"
ok "a non-ASCII description prints with replacement characters and exit 0"

# 4. missing memory directory, an unreadable file, an unreadable contract
out=$(run_lib "$con_dir/gate.md" "$no_dir") || fail "matcher exited non-zero with no memory/"
[ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] && printf '%s\n' "$out" | grep -q '^note: .*no memory/ directory' || fail "missing memory/ did not give one note line: $out"
out=$(run_lib "$con_dir/nogate.md" "$no_dir"); [ -z "$out" ] || fail "no-gate contract with no memory/ printed: $out"
ok "no memory/ directory gives one note line and exit 0; no gate subject stays silent"
printf '\377\376bad' > "$mem_dir/broken.md"
out=$(run_lib "$con_dir/gate.md"); [ "$(notes "$out")" -eq 1 ] || fail "unreadable file did not give one note: $out"
printf '%s\n' "$out" | grep -q 'refuse-model-id' || fail "unreadable file stopped the other matches: $out"
rm "$mem_dir/broken.md"
ok "an unreadable memory file gives one note line and the rest still match"
lib_try "$con_dir/unreadable.md"
[ "$lib_rc" -eq 0 ] && [ "$(notes "$lib_out")" -eq 1 ] && printf '%s\n' "$lib_out" | grep -q 'contract unreadable' || fail "an unreadable contract did not give one note and exit 0 (exit $lib_rc): $lib_out"
ok "an unreadable contract gives one note line and exit 0"

# 4b. a memory/ that cannot be listed, and one with no usable memory, are never silent
locked="$work/locked"; mkdir -p "$locked"; mem "$locked" refuse-model-id active "$model_desc"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$locked"
  lib_try "$con_dir/gate.md" "$locked"
  chmod 700 "$locked"
  [ "$lib_rc" -eq 0 ] && [ "$(notes "$lib_out")" -eq 1 ] && printf '%s\n' "$lib_out" | grep -q 'cannot be listed' || fail "an unlistable memory/ did not give one note and exit 0 (exit $lib_rc): $lib_out"
  ok "a memory/ that cannot be listed gives one note line and exit 0"
else
  echo "skip : unlistable memory/ row needs a non-root user"
fi
unusable="$work/unusable"; mkdir -p "$unusable"
printf '\357\273\277---\nname: "bom-memory"\ndescription: "%s"\n---\n' "$model_desc" > "$unusable/bom-memory.md"
printf -- '---\ndescription: "%s"\n---\n' "$model_desc" > "$unusable/no-name.md"
printf '\377\376bad' > "$unusable/binary.md"
lib_try "$con_dir/gate.md" "$unusable"
[ "$lib_rc" -eq 0 ] && printf '%s\n' "$lib_out" | grep -q 'skipped 2 memory file' || fail "a memory/ with no usable memory gave no note (exit $lib_rc): $lib_out"
ok "a non-empty memory/ with no usable memory (BOM, no name, unreadable) says so"

# 4c. only a closed front matter is read: a body line is never a key or a description
fb="$work/fb"; mkdir -p "$fb"
mem "$fb" closed-with-body active "$model_desc"
printf 'description: "%s BODY-DESC-4e1"\n' "$model_desc" >> "$fb/closed-with-body.md"
printf -- '---\nname: "no-close"\nstatus: "active"\ndescription: "%s"\nBODY-NOCLOSE-9d2\n---not-a-delimiter\n' "$model_desc" > "$fb/no-close.md"
printf -- '---\nname: "body-only-desc"\n---\nBODY-MARKER-7c1\ndescription: "%s BODY-DESC-4e1"\n' "$model_desc" > "$fb/body-only-desc.md"
printf -- 'name: "no-open"\ndescription: "%s"\n---\n' "$model_desc" > "$fb/no-open.md"
printf -- '---\r\nname: "crlf-memory"\r\ndescription: "%s"\r\n---\r\n' "$model_desc" > "$fb/crlf-memory.md"
out=$(run_lib "$con_dir/gate.md" "$fb")
printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $fb/closed-with-body.md: $model_desc" || fail "a closed front matter was not read, or a body description replaced it: $out"
printf '%s\n' "$out" | grep -qF "$fb/crlf-memory.md: $model_desc" || fail "a CRLF front matter was not read: $out"
printf '%s\n' "$out" | grep -q 'BODY-DESC-4e1\|no-close\|no-open' && fail "a body line or an unclosed front matter reached the output: $out"
unclosed="$work/unclosed"; mkdir -p "$unclosed"; cp "$fb/no-close.md" "$fb/no-open.md" "$unclosed/"
lib_try "$con_dir/gate.md" "$unclosed"
[ "$lib_rc" -eq 0 ] && printf '%s\n' "$lib_out" | grep -q 'skipped 2 memory file' && ! printf '%s\n' "$lib_out" | grep -q 'owner memory' || fail "files without an opening and a complete closing delimiter were not skipped and counted (exit $lib_rc): $lib_out"
ok "only a closed front matter is read; a body description, a missing or partial delimiter line never reaches the output, and skipped files are counted"

# 4c1. a missing closer with a later '---' rule in the body: the rule closes the front matter, but
# only keys before the first blank line count, and the first value of a key wins
bb="$work/bb"; mkdir -p "$bb"
printf -- '---\nname: "rule-closes"\ndescription: "%s"\n\nBODYLEAK-text-1a\nstatus: "superseded"\ndescription: "BODYLEAK-desc-2b"\n---\n' "$model_desc" > "$bb/rule-closes.md"
printf -- '---\ndescription: "%s"\n\nname: "body-name"\n---\n' "$model_desc" > "$bb/body-name.md"
printf -- '---\nname: "indent-after-blank"\ndescription: "%s"\n\n  BODYLEAK-indent-5e\n---\n' "$model_desc" > "$bb/indent-after-blank.md"
printf -- '---\nname: "dup-key"\ndescription: "%s"\ndescription: "BODYLEAK-dup-4d %s"\n---\n' "$model_desc" "$model_desc" > "$bb/dup-key.md"
lib_try "$con_dir/gate.md" "$bb"
printf '%s\n' "$lib_out" | grep -qxF "owner memory on this gate: $bb/rule-closes.md: $model_desc" || fail "a missing closer with a body rule changed the real description or status: $lib_out"
printf '%s\n' "$lib_out" | grep -qxF "owner memory on this gate: $bb/indent-after-blank.md: $model_desc" || fail "an indented body line after a blank line joined the description: $lib_out"
printf '%s\n' "$lib_out" | grep -qxF "owner memory on this gate: $bb/dup-key.md: $model_desc" || fail "a later duplicate key overrode the first: $lib_out"
printf '%s\n' "$lib_out" | grep -q 'BODYLEAK\|body-name' && fail "a body line reached the output: $lib_out"
printf '%s\n' "$lib_out" | grep -qxF 'note: gate memory match skipped 1 memory file(s) without a name in a closed front matter' || fail "a name found only after the blank line was not skipped and counted: $lib_out"
ok "a body rule, a body key after the first blank line or a duplicate key never changes what is printed"

# 4c1b. a plain description that continues on indented lines is joined, not cut
pc="$work/pc"; mkdir -p "$pc"
printf -- '---\nname: "plain-continued"\ndescription: owner rule: never refuse an unknown\n  model id at dispatch,\n  warn instead\nstatus: "active"\n---\n' > "$pc/plain-continued.md"
out=$(run_lib "$con_dir/gate.md" "$pc")
printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $pc/plain-continued.md: $model_desc" || fail "a plain description on indented lines was cut: $out"
ok "a plain description that continues on indented lines is joined"

# 4c2. one unusable file beside a usable one is still named, with the count
bu="$work/bu"; mkdir -p "$bu"
mem "$bu" refuse-model-id active "$model_desc"
printf -- '---\ndescription: "%s"\n---\n' "$model_desc" > "$bu/no-name.md"
lib_try "$con_dir/gate.md" "$bu"
[ "$lib_rc" -eq 0 ] && printf '%s\n' "$lib_out" | grep -qxF 'note: gate memory match skipped 1 memory file(s) without a name in a closed front matter' && printf '%s\n' "$lib_out" | grep -qF "$bu/refuse-model-id.md" || fail "an unusable file beside a usable one was dropped silently (exit $lib_rc): $lib_out"
ok "one unusable file beside a usable memory prints a note with the count, and the usable memory still lists"

# 4c3. a symlink named *.md is never followed out of memory/, and a blank quoted name is unusable
sl="$work/sl"; outside="$work/outside"; mkdir -p "$sl" "$outside"
mem "$outside" refuse-model-id active "$model_desc"
ln -s "$outside/refuse-model-id.md" "$sl/linked-rule.md"
printf -- '---\nname: "  "\ndescription: "%s"\n---\n' "$model_desc" > "$sl/blank-name.md"
lib_try "$con_dir/gate.md" "$sl"
[ "$lib_rc" -eq 0 ] && printf '%s\n' "$lib_out" | grep -q 'skipped 1 non-regular' && printf '%s\n' "$lib_out" | grep -qxF 'note: gate memory match skipped 1 memory file(s) without a name in a closed front matter' || fail "a symlink or a blank name was not skipped and counted (exit $lib_rc): $lib_out"
printf '%s\n' "$lib_out" | grep -q 'owner memory on this gate' && fail "a symlink target or a blank name was listed: $lib_out"
ok "a symlink named *.md is skipped and counted as non-regular, and a whitespace-only name as unusable"

# 4d. quoted and block-scalar values
qv="$work/qv"; mkdir -p "$qv"
printf -- "---\nname: 'sq-superseded'\ndescription: '%s'\nstatus: 'superseded'\n---\n" "$model_desc" > "$qv/sq-superseded.md"
printf -- "---\nname: 'sq-active'\ndescription: 'owner rule: don''t refuse an unknown model id at dispatch, warn instead'\nstatus: 'active'\n---\n" > "$qv/sq-active.md"
printf -- '---\nname: "block-literal"\ndescription: |\n  owner rule: never refuse\n  an unknown model id at dispatch,\n  warn instead\nstatus: "active"\n---\n' > "$qv/block-literal.md"
printf -- '---\nname: "block-folded"\ndescription: >-\n  owner rule: never refuse an unknown\n  model id at dispatch, warn instead\n---\n' > "$qv/block-folded.md"
for hdr in '|2-' '|-2' '>-' '>2+' '|+' '> # note' '|- # note'; do
  printf -- '---\nname: "hdr"\ndescription: %s\n  owner rule: never refuse an unknown\n  model id at dispatch, warn instead\n---\n' "$hdr" > "$qv/hdr.md"
  out=$(run_lib "$con_dir/gate.md" "$qv")
  printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $qv/hdr.md: owner rule: never refuse an unknown model id at dispatch, warn instead" || fail "block-scalar header '$hdr' was not read: $out"
done
rm "$qv/hdr.md"
out=$(run_lib "$con_dir/gate.md" "$qv")
printf '%s\n' "$out" | grep -q 'sq-superseded' && fail "a single-quoted status 'superseded' still counted as active: $out"
printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $qv/sq-active.md: owner rule: don't refuse an unknown model id at dispatch, warn instead" || fail "a single-quoted value was not decoded: $out"
printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $qv/block-literal.md: owner rule: never refuse an unknown model id at dispatch, warn instead" || fail "a literal block-scalar description was not read: $out"
printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $qv/block-folded.md: owner rule: never refuse an unknown model id at dispatch, warn instead" || fail "a folded block-scalar description was not read: $out"
ok "single-quoted values are decoded and block-scalar descriptions are read"

# 4e. a FIFO or a directory named *.md never blocks the matcher
if command -v mkfifo >/dev/null 2>&1; then
  ff="$work/ff"; mkdir -p "$ff/dir-note.md"
  mem "$ff" refuse-model-id active "$model_desc"
  mkfifo "$ff/fifo-note.md"
  timed() { # python3 is already required; kills the matcher after 15 s and exits 124
    python3 -c 'import subprocess, sys
try:
    r = subprocess.run(sys.argv[1:], capture_output=True, text=True, timeout=15)
except subprocess.TimeoutExpired:
    sys.exit(124)
sys.stdout.write(r.stdout + r.stderr)
sys.exit(r.returncode)' python3 "${LIB:-$lib_real}" "$@"
  }
  if out=$(timed "$con_dir/gate.md" "$ff"); then rc=0; else rc=$?; fi
  [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF "$ff/refuse-model-id.md" && printf '%s\n' "$out" | grep -q 'skipped 2 non-regular' || fail "a FIFO or directory named *.md blocked or was not counted (exit $rc): $out"
  ok "a FIFO and a directory named *.md are skipped and counted without blocking"
else
  echo "skip : FIFO row needs mkfifo"
fi

# 5. dispatch block: the brief gains the section only for a match, with an absolute path
run_block() { # contract-or-empty
  {
    echo 'set -u'; printf 'SCRIPTS_DIR=%q\n' "$scripts_dir"; printf 'CONTRACT=%q\n' "${1:-}"
    echo 'SPEC="original spec"'; printf '%s\n' "${BLOCK:-$block}"; echo 'printf "SPEC::%s\n" "$SPEC"'
  } > "$run_sh"
  bash "$run_sh" 2>&1
}
abs_mem=$(cd "$scripts_dir/.." && pwd)/memory
out=$(run_block "$con_dir/gate-quoted.md")
tail_out=$(printf '%s\n' "$out" | sed -n '/^SPEC::/,$p')
head_out=$(printf '%s\n' "$out" | sed '/^SPEC::/,$d')
printf '%s\n' "$tail_out" | grep -qF "SPEC::original spec" || fail "brief lost its original text: $out"
printf '%s\n' "$tail_out" | grep -qF "Owner memories on this change's subject. Read each before you change a gate. If your contract conflicts with one, ask before building." || fail "brief missing the section: $out"
printf '%s\n' "$tail_out" | grep -qF "owner memory on this gate: $abs_mem/refuse-model-id.md" || fail "brief lacks the absolute path of the memory: $out"
printf '%s\n' "$head_out" | grep -qF "owner memory on this gate: $abs_mem/refuse-model-id.md" || fail "master did not see the line: $out"
printf '%s\n' "$head_out" | grep -qxF '... and 3 more' || fail "master did not see how many memories the cap cut: $out"
if printf '%s\n' "$tail_out" | grep -q 'and 3 more'; then fail "the cap line reached the brief: $out"; fi
out=$(run_block "$con_dir/nogate.md"); [ "$out" = "SPEC::original spec" ] || fail "no-gate brief or output changed: $out"
out=$(run_block ""); [ "$out" = "SPEC::original spec" ] || fail "no-contract dispatch changed: $out"
out=$(run_block "$con_dir/gate-quoted.md")
if printf '%s\n' "$out" | grep -q 'BODY-MARKER-7c1'; then fail "a memory body reached the master output or the brief: $out"; fi
ok "the brief gains the section with absolute paths and the master sees the lines only when a memory matches; no memory body or cap line reaches the brief"

# 5b. a gerund-only contract gets its memory
out=$(run_lib "$con_dir/gerund.md"); printf '%s\n' "$out" | grep -q 'refuse-model-id.md' || fail "gerund-only contract got no memory: $out"
ok "a contract that only says 'stopping' gets its memory"

# 5b2. each gate word alone makes a gate subject; the floor is 6 shared words, not 5; a section after
# "Gates and egress" still counts
gw="$work/gw"; mkdir -p "$gw"
mem "$gw" refuse-model-id active "$model_desc"
for word in gate block refuse stop deny reject; do
  contract "word-$word" "Change: dispatch should $word an unknown model id before the task exists, never warn instead, per the owner rule."
  out=$(run_lib "$con_dir/word-$word.md" "$gw"); printf '%s\n' "$out" | grep -qF "$gw/refuse-model-id.md" || fail "the gate word '$word' alone did not make a gate subject: $out"
done
ms="$work/ms"; mkdir -p "$ms"
mem "$ms" five-shared active "owner rule unknown model dispatch"
mem "$ms" six-shared active "owner rule unknown model dispatch warn"
out=$(run_lib "$con_dir/gate.md" "$ms")
printf '%s\n' "$out" | grep -qF "$ms/six-shared.md" || fail "a memory sharing 6 words was not listed: $out"
printf '%s\n' "$out" | grep -qF 'five-shared' && fail "a memory sharing only 5 words was listed: $out"
printf -- '---\ntier: efficient\n---\n\n## Gates and egress\n\nrun the checks.\n\n## Follow-up\n\n%s\n' "$change_line" > "$con_dir/after-egress.md"
out=$(run_lib "$con_dir/after-egress.md"); printf '%s\n' "$out" | grep -qF 'refuse-model-id.md' || fail "a gate paragraph in a section after Gates and egress was skipped: $out"
ok "every gate word counts alone, 6 shared words list and 5 do not, and a section after Gates and egress is read"

# 5c. a matcher that crashes is never silent, names the exception line, and leaves the brief unchanged
mkdir -p "$bad_scripts/lib" "$work/bad/memory"
printf 'echo "Traceback (most recent call last):" >&2\necho "boom: matcher exploded" >&2\nexit 1\n' > "$bad_scripts/$lib_rel"
run_bad() {
  {
    echo 'set -u'; printf 'SCRIPTS_DIR=%q\n' "$bad_scripts"; printf 'CONTRACT=%q\n' "$con_dir/gate.md"
    printf 'python3() { bash "$@"; }\n'
    echo 'SPEC="original spec"'; printf '%s\n' "${BLOCK:-$block}"; echo 'printf "SPEC::%s\n" "$SPEC"'
  } > "$run_bad_sh"
  bash "$run_bad_sh" 2>&1
}
out=$(run_bad)
printf '%s\n' "$out" | grep -qxF 'note: gate memory match failed (exit 1): boom: matcher exploded; brief unchanged' || fail "a crashing matcher was not reported with its last stderr line: $out"
[ "$(printf '%s\n' "$out" | sed -n '/^SPEC::/,$p')" = "SPEC::original spec" ] || fail "a crashing matcher changed the brief: $out"
ok "a matcher that exits 1 prints one note line naming the exit and the last stderr line, and the brief is unchanged"

# 6. the real past mistake and a real no-gate contract
out=$(run_lib "$real_contracts/refuse-unoffered-model.md" "$real_memory")
printf '%s\n' "$out" | head -1 | grep -qF "owner memory on this gate: $real_memory/unknown-model-warn-not-block.md:" || fail "the real past mistake did not list unknown-model-warn-not-block first: $out"
out=$(run_lib "$real_contracts/pr555-round2.md" "$real_memory"); [ -z "$out" ] || fail "pr555 round 2 (no gate) printed: $out"
ok "the 2026-12-21 refuse-unoffered-model contract lists unknown-model-warn-not-block first; pr555 round 2 prints nothing"

# 7. mutants: each rule's mutation must break an assertion above
mutate_lib() { # label sed-expr -> sets mutant_lib
  sed "$2" "$lib_real" > "$mutant_lib"
  if cmp -s "$lib_real" "$mutant_lib"; then fail "mutant '$1' changed nothing"; fi
}
killed() { ok "mutant killed: $1 (breaks: $2)"; }
first() { printf '%s\n' "$1" | head -1 | cut -c1-70; }

mutate_lib no-gate-subject 's/if GATE_WORD.search(paragraph):/if True:/'
out=$(LIB=$mutant_lib run_lib "$con_dir/nogate.md"); [ -n "$out" ] || fail "mutant no-gate-subject survived"
killed "gate subject test" "no-gate contract printed: $(first "$out")"
mutate_lib egress-not-skipped 's/skipping = bool(SKIPPED_SECTION.match(line))/skipping = False/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate-only-in-egress.md"); [ -n "$out" ] || fail "mutant egress-not-skipped survived"
killed "Gates and egress skip" "gate-only-in-egress printed: $(first "$out")"
mutate_lib lookbehind-removed 's/(?<!\[\\w\/-])(gates/(gates/'
out=$(LIB=$mutant_lib run_lib "$con_dir/nogate-compound.md"); [ -n "$out" ] || fail "mutant lookbehind-removed survived"
killed "gate word lookbehind" "nogate-compound printed: $(first "$out")"
mutate_lib front-matter-kept 's/lines = lines\[end + 1:\]/pass/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate-in-front-matter.md"); [ -n "$out" ] || fail "mutant front-matter-kept survived"
killed "contract front-matter skip" "gate-in-front-matter printed: $(first "$out")"
mutate_lib superseded-listed 's/if fm.get("status") != "superseded":/if True:/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$small"); printf '%s' "$out" | grep -q old-refuse-model || fail "mutant superseded-listed survived"
killed "superseded skip" "listed old-refuse-model.md"
mutate_lib index-listed 's/path.name == "MEMORY.md"/False/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$small"); printf '%s' "$out" | grep -q 'MEMORY.md:' || fail "mutant index-listed survived"
killed "MEMORY.md skip" "listed MEMORY.md"
mutate_lib quoted-unmarked 's/ (quoted)//'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate-quoted.md"); if printf '%s' "$out" | grep -qF '(quoted)'; then fail "mutant quoted-unmarked survived"; fi
killed "quoted marker" "first line lost its (quoted) suffix"
mutate_lib quoted-not-first 's/scored.append((not quoted, /scored.append((False, /'
out=$(LIB=$mutant_lib run_lib "$con_dir/quoted-weak.md" "$qf"); if printf '%s\n' "$out" | head -1 | grep -qF 'zzz-weak-quoted'; then fail "mutant quoted-not-first survived"; fi
killed "quoted-first ordering" "first line was $(first "$out")"
mutate_lib quoted-no-boundary 's/return re.search(.*) is not None/return name in contract_text/'
out=$(LIB=$mutant_lib run_lib "$con_dir/not-quoted.md" "$wb"); [ -n "$out" ] || fail "mutant quoted-no-boundary survived"
killed "word boundary in the quoted check" "listed: $(first "$out")"
mutate_lib stopwords-off 's/if raw not in STOPWORDS and stem not in STOPWORDS/if True/'
out=$(LIB=$mutant_lib run_lib "$con_dir/fn-only.md" "$sw"); [ -n "$out" ] || fail "mutant stopwords-off survived"
killed "stopword rule" "function-words memory listed"
mutate_lib stopwords-before-strip 's/if raw not in STOPWORDS and stem not in STOPWORDS/if raw not in STOPWORDS/'
out=$(LIB=$mutant_lib run_lib "$con_dir/plural-fn-only.md" "$pf"); [ -n "$out" ] || fail "mutant stopwords-before-strip survived"
killed "stopword check after the s-strip" "plural-function-words memory listed"
mutate_lib strip-off 's/w\[:-1\] if w.endswith("s") else w/w/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$pl"); if printf '%s\n' "$out" | grep -qF 'plural-forms'; then fail "mutant strip-off survived"; fi
killed "trailing-s strip" "plural-forms memory no longer matched"
mutate_lib cap-removed 's/^MAX_LISTED = 5/MAX_LISTED = 50/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md"); [ "$(listed "$out")" -gt 5 ] || fail "mutant cap-removed survived"
killed "cap of 5" "listed $(listed "$out") memories"
mutate_lib more-line-removed 's/if len(ranked) > MAX_LISTED:/if False:/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md"); if printf '%s\n' "$out" | grep -qF 'more'; then fail "mutant more-line-removed survived"; fi
killed "... and N more line" "the cap cut memories silently"
mutate_lib loose-match 's/^MIN_SHARED = 6/MIN_SHARED = 1/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$small"); printf '%s' "$out" | grep -q coffee-order || fail "mutant loose-match survived"
killed "shared-word floor" "listed coffee-order.md"
mutate_lib no-dir-note 's/if not Path(memory_dir).is_dir():/if False:/'
LIB=$mutant_lib lib_try "$con_dir/gate.md" "$no_dir"
if ! printf '%s\n' "$lib_out" | grep -q 'no memory/ directory'; then killed "missing memory/ note" "the note no longer says the directory is missing"; else fail "mutant no-dir-note survived"; fi
mutate_lib contract-note-removed 's/except (OSError, UnicodeDecodeError) as err:/except OSError as err:/'
LIB=$mutant_lib lib_try "$con_dir/unreadable.md"
[ "$lib_rc" -ne 0 ] || fail "mutant contract-note-removed survived"
killed "unreadable-contract note" "matcher crashed with exit $lib_rc"
if [ "$(id -u)" -ne 0 ]; then
  mutate_lib unlistable-note-removed 's/except OSError as err:/except ZeroDivisionError as err:/'
  chmod 000 "$locked"; LIB=$mutant_lib lib_try "$con_dir/gate.md" "$locked"; chmod 700 "$locked"
  [ "$lib_rc" -ne 0 ] || fail "mutant unlistable-note-removed survived"
  killed "unlistable memory/ note" "matcher crashed with exit $lib_rc"
fi
mutate_lib no-usable-note-removed 's/^    if unusable:$/    if False:/'
LIB=$mutant_lib lib_try "$con_dir/gate.md" "$bu"
if printf '%s\n' "$lib_out" | grep -q 'without a name'; then fail "mutant no-usable-note-removed survived"; fi
killed "unusable-file note" "nothing said about an unusable file beside a usable one"
mutate_lib stdout-strict 's/sys.stdout.reconfigure(errors="replace")/pass/'
if out=$(PYTHONIOENCODING=ascii LIB=$mutant_lib run_lib "$con_dir/gate.md" "$na" 2>&1); then fail "mutant stdout-strict survived"; fi
killed "stdout errors=replace" "non-ASCII description crashed the matcher"
BLOCK=$(printf '%s\n' "$block" | sed 's/^    SPEC="\$SPEC$/    SPEC_UNUSED="$SPEC/')
[ "$BLOCK" != "$block" ] || fail "dispatch mutant changed nothing"
out=$(BLOCK="$BLOCK" run_block "$con_dir/gate-quoted.md")
if printf '%s' "$out" | sed -n '/^SPEC::/,$p' | grep -q 'owner memory on this gate'; then fail "mutant brief-append survived"; fi
killed "brief append" "SPEC lacks the name line"
BLOCK=$(printf '%s\n' "$block" | sed 's|"\$GATE_MEMORY_DIR" 2>|memory 2>|')
[ "$BLOCK" != "$block" ] || fail "relative-path mutant changed nothing"
out=$(BLOCK="$BLOCK" run_block "$con_dir/gate-quoted.md")
if printf '%s' "$out" | sed -n '/^SPEC::/,$p' | grep -qF "$abs_mem/refuse-model-id.md"; then fail "mutant relative-brief-path survived"; fi
killed "absolute brief path" "brief lacks $abs_mem"
BLOCK=$(printf '%s\n' "$block" | sed 's/tail -n 1/head -n 1/')
[ "$BLOCK" != "$block" ] || fail "first-line mutant changed nothing"
out=$(BLOCK="$BLOCK" run_bad)
if printf '%s\n' "$out" | grep -qF 'boom: matcher exploded'; then fail "mutant first-stderr-line survived"; fi
killed "last stderr line" "note named the Traceback line"
BLOCK=$(printf '%s\n' "$block" | sed 's|2>"\$GATE_MEMORY_ERR"|2>/dev/null|; s|^    GATE_MEMORY_OUT="note: gate memory match failed.*$|    GATE_MEMORY_OUT=""|')
[ "$BLOCK" != "$block" ] || fail "silent-path mutant changed nothing"
out=$(BLOCK="$BLOCK" run_bad)
if printf '%s\n' "$out" | grep -q 'gate memory match failed'; then fail "mutant silent-failure survived"; fi
killed "matcher failure note" "crashing matcher printed nothing: $(printf '%s' "$out" | head -1 | cut -c1-40)"

mutate_lib unclosed-accepted 's/line.rstrip() == "---"), None)$/line.rstrip() == "---"), len(lines))/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$unclosed"); printf '%s\n' "$out" | grep -q 'owner memory' || fail "mutant unclosed-accepted survived"
killed "closing delimiter required" "an unclosed front matter was read: $(first "$out")"
mutate_lib partial-delimiter 's/line.rstrip() == "---"), None)/line.startswith("---")), None)/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$unclosed"); printf '%s\n' "$out" | grep -q 'owner memory' || fail "mutant partial-delimiter survived"
killed "complete closing delimiter line" "a '---not-a-delimiter' line closed the front matter: $(first "$out")"
mutate_lib body-read 's/    while i < end and lines\[i\].strip():/    while i < len(lines) and lines[i].strip():/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$fb"); printf '%s\n' "$out" | grep -q 'BODY-DESC-4e1' || fail "mutant body-read survived"
killed "front matter ends at the closing line" "a body description was printed"
mutate_lib single-quote-kept 's/value\[0\] == value\[-1\] == "'"'"'"/False/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$qv"); printf '%s\n' "$out" | grep -q 'sq-superseded' || fail "mutant single-quote-kept survived"
killed "single-quote decoding" "a quoted superseded status counted as active"
mutate_lib block-scalar-off 's/if not BLOCK_SCALAR.fullmatch(value):/if True:/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$qv"); if printf '%s\n' "$out" | grep -qF 'block-literal.md: owner rule: never refuse an unknown'; then fail "mutant block-scalar-off survived"; fi
killed "block-scalar reading" "block-literal description no longer read"
if command -v mkfifo >/dev/null 2>&1; then
  mutate_lib regular-only-off 's/if path.is_symlink() or not path.is_file():/if False:/'
  if out=$(LIB=$mutant_lib timed "$con_dir/gate.md" "$ff"); then rc=0; else rc=$?; fi
  [ "$rc" -ne 0 ] || fail "mutant regular-only-off survived"
  killed "regular files only" "the matcher hung on a FIFO (exit $rc)"
fi
mutate_lib symlink-followed 's/if path.is_symlink() or not path.is_file():/if not path.is_file():/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$sl"); printf '%s\n' "$out" | grep -qF "$sl/linked-rule.md" || fail "mutant symlink-followed survived"
killed "symlinks never followed" "a link out of memory/ was listed"
mutate_lib blank-name-accepted 's/not fm.get("name", "").strip():/not fm.get("name"):/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$sl"); printf '%s\n' "$out" | grep -qF "$sl/blank-name.md" || fail "mutant blank-name-accepted survived"
killed "a blank name is unusable" "a whitespace-only name was listed"

# 7b. boundary and gate-word mutants
mutate_lib blank-line-ignored 's/    while i < end and lines\[i\].strip():/    while i < end:/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$bb")
if printf '%s\n' "$out" | grep -qF "$bb/rule-closes.md" && ! printf '%s\n' "$out" | grep -q 'body-name'; then fail "mutant blank-line-ignored survived"; fi
killed "keys only before the first blank line" "a body key after the blank line was read: $(first "$out")"
mutate_lib later-duplicate-wins 's/        if key not in fm:/        if True:/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$bb"); printf '%s\n' "$out" | grep -q 'BODYLEAK' || fail "mutant later-duplicate-wins survived"
killed "first value of a key wins" "a later duplicate overrode: $(first "$out")"
mutate_lib continuation-skips-blank 's/    while i < end and is_indented(lines\[i\]):/    while i < end and (is_indented(lines[i]) or not lines[i].strip()):/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$bb"); printf '%s\n' "$out" | grep -q 'BODYLEAK-indent' || fail "mutant continuation-skips-blank survived"
killed "continuation stops at a blank line" "an indented body line after a blank line was printed"
mutate_lib continuation-cut 's/        parts, i = continuation(lines, i, end).*/        parts = []/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$pc"); if printf '%s\n' "$out" | grep -qxF "owner memory on this gate: $pc/plain-continued.md: $model_desc"; then fail "mutant continuation-cut survived"; fi
killed "indented continuation lines" "a plain description was cut"
for spec in 'block|s/blocks?|blocked|blocking|//' 'deny|s/den(?:y|ies|ied|ying)|//' 'reject|s/|reject\\w\*//' 'stop|s/stop(?:s|ped|ping)?|//'; do
  word=${spec%%|*}; expr=${spec#*|}
  mutate_lib "gate-word-$word-removed" "$expr"
  out=$(LIB=$mutant_lib run_lib "$con_dir/word-$word.md" "$gw"); [ -z "$out" ] || fail "mutant gate-word-$word-removed survived"
  killed "gate word '$word' in GATE_WORD" "word-$word printed nothing"
done
mutate_lib floor-five 's/^MIN_SHARED = 6/MIN_SHARED = 5/'
out=$(LIB=$mutant_lib run_lib "$con_dir/gate.md" "$ms"); printf '%s\n' "$out" | grep -qF 'five-shared' || fail "mutant floor-five survived"
killed "floor of 6 shared words" "a 5-word memory was listed"
mutate_lib egress-never-ends 's/skipping = bool(SKIPPED_SECTION.match(line))/skipping = skipping or bool(SKIPPED_SECTION.match(line))/'
out=$(LIB=$mutant_lib run_lib "$con_dir/after-egress.md"); [ -z "$out" ] || fail "mutant egress-never-ends survived"
killed "egress skip ends at the next heading" "the later section was skipped"

echo "dispatch gate-memory regression test passed"
