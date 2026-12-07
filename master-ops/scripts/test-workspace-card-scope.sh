#!/usr/bin/env bash
# Regression test for issue #207: the workspace card pair's first sentence
# after the title must be the scope sentence (who the card addresses). The
# old opener, "You are the ops master of this workspace.", let a dispatched
# worker or another workspace's session read it as its own role.
set -u

cd "$(dirname "$0")/.."

CLAUDE_CARD="workspace-card/CLAUDE.md"
AGENTS_CARD="workspace-card/AGENTS.md"
README="workspace-card/README.md"
OPS_REPO_ROOT="{{OPS_REPO}}"
README_OPS_REPO_ROOT="<ops-repo>"
README_TABLE_HEADER='| Addition | Home | Use it for |'
LOCAL_RELATIVE_PATH="workspace-card/LOCAL.md"
LOCAL_PATH="${OPS_REPO_ROOT}/${LOCAL_RELATIVE_PATH}"
README_CARD_HOME="${README_OPS_REPO_ROOT}/workspace-card"
README_LOCAL_PATH="${README_OPS_REPO_ROOT}/${LOCAL_RELATIVE_PATH}"
PROBE_ROOT="fixture-ops"

SCOPE_SENTENCE="This card applies to the owner-appointed master of this workspace and to the workers that master dispatches."
LOCAL_PROBE="local_path='${LOCAL_PATH}'; if test -f \"\$local_path\"; then printf '%s\\n' 'LOCAL.md: present'; cat \"\$local_path\" || printf '%s\\n' 'LOCAL.md: unreadable'; else printf '%s\\n' 'LOCAL.md: absent'; fi"
LOCAL_PROBE_RUNTIME="${LOCAL_PROBE//${LOCAL_PATH}/${PROBE_ROOT}/${LOCAL_RELATIVE_PATH}}"
PATH_BASE_SENTENCE="All relative paths on this card resolve from the workspace root."

pass=0
fail=0

first_paragraph_line() {
  # The first non-blank line after the H1 title.
  awk 'NR==1 {next} NF==0 {next} {print; exit}' "$1"
}

for card in "$CLAUDE_CARD" "$AGENTS_CARD"; do
  if grep -qF "$SCOPE_SENTENCE" "$card"; then
    echo "ok   - $card contains the scope sentence verbatim"
    pass=$((pass + 1))
  else
    echo "FAIL - $card is missing the scope sentence verbatim"
    fail=$((fail + 1))
  fi

  opener="$(first_paragraph_line "$card")"
  case "$opener" in
    "$SCOPE_SENTENCE"*)
      echo "ok   - $card opens with the scope sentence"
      pass=$((pass + 1))
      ;;
    *)
      echo "FAIL - $card does not open with the scope sentence: $opener"
      fail=$((fail + 1))
      ;;
  esac
done

if diff -q "$CLAUDE_CARD" "$AGENTS_CARD" >/dev/null; then
  echo "ok   - $CLAUDE_CARD and $AGENTS_CARD are identical"
  pass=$((pass + 1))
else
  echo "FAIL - $CLAUDE_CARD and $AGENTS_CARD differ"
  fail=$((fail + 1))
fi

probe_ok=true
for card in "$CLAUDE_CARD" "$AGENTS_CARD"; do
  if ! grep -qF "$LOCAL_PROBE" "$card"; then
    probe_ok=false
  fi
done
if [ "$probe_ok" = true ]; then
  echo "ok   - both cards include the zero-exit LOCAL.md case-reporting probe"
  pass=$((pass + 1))
else
  echo "FAIL - both cards do not include the zero-exit LOCAL.md case-reporting probe"
  fail=$((fail + 1))
fi

if grep -qF "$README_TABLE_HEADER" "$README" &&
   grep -qF "| Card | \`${README_CARD_HOME}/CLAUDE.md\` and \`${README_CARD_HOME}/AGENTS.md\` |" "$README" &&
   grep -qF "| \`LOCAL.md\` | \`${README_LOCAL_PATH}\` |" "$README" &&
   grep -qF "| Role state | \`${README_OPS_REPO_ROOT}/docs/runbooks/role-state.md\` |" "$README" &&
   grep -qF "| \`MASTER-OPERATIONS.md\` | \`${README_OPS_REPO_ROOT}/docs/MASTER-OPERATIONS.md\` |" "$README" &&
   grep -qF "| Memory | \`${README_OPS_REPO_ROOT}/memory/\` |" "$README"; then
  echo "ok   - README has a placement table for each workspace layer"
  pass=$((pass + 1))
else
  echo "FAIL - README is missing the workspace-layer placement table"
  fail=$((fail + 1))
fi

placement_table_ok() {
  awk -F'|' -v base="$README_OPS_REPO_ROOT" -v header="$README_TABLE_HEADER" '
$0 == header { table=1; next }
table && /^[|] ---/ { next }
table && /^[|]/ {
  home=$3
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", home)
  rows++
  count = split(home, parts, " and ")
  valid = (count >= 1 && count <= 2)
  for (i = 1; i <= count; i++) {
    if (parts[i] !~ /^`[^`]+`$/) {
      valid = 0
      continue
    }
    path = substr(parts[i], 2, length(parts[i]) - 2)
    if (index(path, base "/") != 1 || length(path) <= length(base) + 1) {
      valid = 0
    }
  }
  if (!valid) {
    bad=1
  }
  next
}
table { exit }
END { exit (rows > 0 && !bad ? 0 : 1) }
' "$1"
}

if placement_table_ok "$README"; then
  echo "ok   - every placement-table row uses the workspace-root ops path base"
  pass=$((pass + 1))
else
  echo "FAIL - placement-table rows do not share the workspace-root ops path base"
  fail=$((fail + 1))
fi

path_base_ok=true
for card in "$CLAUDE_CARD" "$AGENTS_CARD"; do
  if ! grep -qF "$PATH_BASE_SENTENCE" "$card"; then
    path_base_ok=false
  fi
done
if [ "$path_base_ok" = true ] &&
   grep -qF "writes them to \`${README_LOCAL_PATH}\`" "$README" &&
   ! grep -qF 'writes them to `workspace-card/LOCAL.md`' "$README"; then
  echo "ok   - card and README use one workspace-root path base"
  pass=$((pass + 1))
else
  echo "FAIL - card and README do not use one workspace-root path base"
  fail=$((fail + 1))
fi

probe_root="$(mktemp -d)"
probe_card_home="${probe_root}/${PROBE_ROOT}"
probe_local_path="${probe_card_home}/${LOCAL_RELATIVE_PATH}"
mkdir -p "${probe_card_home}/${LOCAL_RELATIVE_PATH%/*}"
trap 'rm -rf "${probe_root:?}"' EXIT

README_MUTANT="${probe_root}/README-mutant.md"
sed 's#<ops-repo>/memory/#<ops-repo>/mem`ory/#' "$README" > "$README_MUTANT"
if placement_table_ok "$README_MUTANT"; then
  echo "FAIL - placement-table check accepted an embedded backtick"
  fail=$((fail + 1))
else
  echo "ok   - placement-table check rejects an embedded backtick"
  pass=$((pass + 1))
fi

README_HEADER_MUTANT="${probe_root}/README-header-mutant.md"
sed "s#${README_TABLE_HEADER}#${README_TABLE_HEADER} malformed#" "$README" > "$README_HEADER_MUTANT"
if placement_table_ok "$README_HEADER_MUTANT"; then
  echo "FAIL - placement-table check accepted a malformed header"
  fail=$((fail + 1))
else
  echo "ok   - placement-table check rejects a malformed header"
  pass=$((pass + 1))
fi

run_local_probe() {
  (cd "$1" && eval "$LOCAL_PROBE_RUNTIME")
}

absent_output="$(run_local_probe "$probe_root")"
absent_rc=$?
if [ "$probe_ok" = true ] &&
   [ "$absent_rc" -eq 0 ] &&
   [ "$absent_output" = "LOCAL.md: absent" ]; then
  echo "ok   - absent LOCAL.md reports absent and exits 0"
  pass=$((pass + 1))
else
  echo "FAIL - absent LOCAL.md does not report absent with exit 0"
  fail=$((fail + 1))
fi

printf '%s\n' 'local fixture' > "$probe_local_path"
present_output="$(run_local_probe "$probe_root")"
present_rc=$?
if [ "$probe_ok" = true ] &&
   [ "$present_rc" -eq 0 ] &&
   [ "$present_output" = $'LOCAL.md: present\nlocal fixture' ]; then
  echo "ok   - present LOCAL.md reports present and exits 0"
  pass=$((pass + 1))
else
  echo "FAIL - present LOCAL.md does not report present with exit 0"
  fail=$((fail + 1))
fi

echo "----"
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
