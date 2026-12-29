#!/bin/bash
# Regression rows for ADE batch F in harness-selfcheck.sh:
#   #438 Dolt remote check, #437 .orca/ paths in a graph,
#   #336 item 4 seat lookup from Orca's live store, #337 Codex "disabled" reason.
# $1 (optional) is the self-check binary, so a mutant copy can be measured.
set -u
# Resolve an explicit binary against the caller's directory before the cd below.
EXPLICIT_BIN=""
if [ -n "${1:-}" ]; then
  EXPLICIT_BIN="$(cd "$(dirname "$1")" 2>/dev/null && pwd)/$(basename "$1")"
fi
cd "$(dirname "$0")/.."

SELFCHECK_DEFAULT=./scripts/harness-selfcheck.sh
SELFCHECK_BIN="${EXPLICIT_BIN:-$SELFCHECK_DEFAULT}"
# harness-selfcheck.sh is instance-owned: a rendered template-only copy has none,
# so the default path skips. An explicit override that is missing fails loudly.
if [ ! -f "$SELFCHECK_BIN" ]; then
  if [ "$SELFCHECK_BIN" != "$SELFCHECK_DEFAULT" ]; then
    echo "FAIL: $SELFCHECK_BIN not found" >&2
    exit 1
  fi
  echo "SKIP: $SELFCHECK_BIN not found (instance-owned, not part of a template-only checkout)"
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT
# Each test owns its home, state, and release report paths.
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$TMP/test-home"
export MOGUI_STATE_DIR="$TMP/test-state"
export STATE_DIR="$MOGUI_STATE_DIR"
export ORCA_RELEASE_STATE="$STATE_DIR/orca-release-state.json"
export ORCA_RELEASE_REPORT="$STATE_DIR/orca-release-report.md"
mkdir -p "$HOME" "$STATE_DIR"
pass=0
fail=0

expect() {
  # $1 = name, $2 = substring that must appear in $3
  if printf '%s\n' "$3" | grep -qF -- "$2"; then
    echo "ok   - $1"
    pass=$((pass + 1))
  else
    echo "FAIL - $1"
    echo "       expected: $2"
    echo "       actual:   $3"
    fail=$((fail + 1))
  fi
}

# --- #438: Tracker Dolt remote -------------------------------------------
DOLT_BLOCK="$TMP/dolt-block.sh"
{
  echo 'set -e'
  echo 'blocking_warnings=0'
  echo 'informational_warnings=0'
  echo 'INFRA_TIMEOUT_SECONDS=${INFRA_TIMEOUT_SECONDS:-5}'
  sed -n '/^infra_with_timeout() {/,/^}/p;/^infra_capture() {/,/^}/p' "$SELFCHECK_BIN"
  sed -n '/^# --- Tracker Dolt remote ---$/,/^echo "Self-check summary/p' "$SELFCHECK_BIN" | sed '$d'
  echo 'echo "blocking=$blocking_warnings informational=$informational_warnings"'
} > "$DOLT_BLOCK"

BIN="$TMP/bin"
mkdir -p "$BIN"
# git stub: only `ls-remote` is called; FAKE_LS_RC, FAKE_LS_OUT and FAKE_SLEEP steer it.
cat > "$BIN/git" <<'EOF'
#!/bin/bash
[ -n "${FAKE_SLEEP:-}" ] && sleep "$FAKE_SLEEP"
[ -n "${FAKE_LS_OUT:-}" ] && printf '%s\n' "$FAKE_LS_OUT"
echo "$*" >> "${FAKE_GIT_LOG:-/dev/null}"
exit "${FAKE_LS_RC:-0}"
EOF
# bd stub: `bd dolt remote list` prints FAKE_BD_OUT (the real shape is
# `origin               git+https://...`) and exits FAKE_BD_RC.
cat > "$BIN/bd" <<'EOF'
#!/bin/bash
[ -n "${FAKE_BD_SLEEP:-}" ] && sleep "$FAKE_BD_SLEEP"
[ -n "${FAKE_BD_OUT:-}" ] && printf '%s\n' "$FAKE_BD_OUT"
exit "${FAKE_BD_RC:-0}"
EOF
chmod +x "$BIN/git" "$BIN/bd"

OPS="$TMP/ops"
mkdir -p "$OPS/.beads"
printf '# no sync key\n' > "$OPS/.beads/config.yaml"

run_dolt() {
  PATH="$BIN:$PATH" OPS_DIR="$OPS" bash "$DOLT_BLOCK" 2>&1
}

DATA_REF='3812d3a8080ade16174fa0b14ce512c8e00bf215	refs/dolt/data'
REAL_LIST='origin               git+https://example.invalid/ops.git'

out=$(FAKE_BD_OUT="$REAL_LIST" FAKE_LS_OUT="$DATA_REF" FAKE_GIT_LOG="$TMP/git.log" run_dolt)
expect "registered git remote with refs/dolt/data passes" "Tracker: Dolt remote has refs/dolt/data" "$out"
expect "pass leaves zero blocking warnings" "blocking=0 informational=0" "$out"
expect "the git+ prefix is stripped before ls-remote" "ls-remote https://example.invalid/ops.git" "$(cat "$TMP/git.log")"

out=$(FAKE_BD_OUT="No remotes configured." run_dolt)
expect "no remote is blocking" "BLOCK: Tracker: no Dolt remote configured" "$out"
expect "no remote names the fix" "bd dolt push --yes" "$out"
expect "no remote counts one blocking warning" "blocking=1" "$out"

printf 'sync.remote: "git+https://example.invalid/ops.git"\n' > "$OPS/.beads/config.yaml"
out=$(FAKE_BD_OUT="No remotes configured." FAKE_LS_OUT="$DATA_REF" run_dolt)
expect "config naming a remote that bd does not list is none configured" "config names git+https://example.invalid/ops.git, bd lists no remote" "$out"
expect "config alone counts one blocking warning" "blocking=1" "$out"
printf '# no sync key\n' > "$OPS/.beads/config.yaml"

out=$(FAKE_BD_OUT="origin    git@example.invalid:team/ops" FAKE_LS_OUT="$DATA_REF" FAKE_GIT_LOG="$TMP/git.log" run_dolt)
expect "scp-form remote is probed as a git remote" "Tracker: Dolt remote has refs/dolt/data" "$out"

out=$(FAKE_BD_OUT="$REAL_LIST" FAKE_LS_RC=128 FAKE_LS_OUT="fatal: unable to access" run_dolt)
expect "unreachable remote is blocking" "BLOCK: Tracker: Dolt remote unreachable" "$out"
expect "unreachable counts one blocking warning" "blocking=1" "$out"

out=$(FAKE_BD_OUT="$REAL_LIST" FAKE_LS_OUT="" run_dolt)
expect "remote never pushed is blocking" "BLOCK: Tracker: Dolt remote has no refs/dolt/data" "$out"
expect "never pushed counts one blocking warning" "blocking=1" "$out"

out=$(FAKE_BD_OUT="$REAL_LIST" FAKE_SLEEP=4 FAKE_LS_OUT="$DATA_REF" INFRA_TIMEOUT_SECONDS=1 run_dolt)
expect "a hung git ls-remote is bounded and reads unreachable" "BLOCK: Tracker: Dolt remote unreachable" "$out"

out=$(FAKE_BD_RC=1 FAKE_BD_OUT="bd: no database" run_dolt)
expect "failing bd says could not check" "Dolt remote could not check (bd dolt remote list failed: bd: no database)" "$out"
expect "could not check counts one blocking warning" "blocking=1" "$out"

out=$(FAKE_BD_SLEEP=4 FAKE_BD_OUT="$REAL_LIST" INFRA_TIMEOUT_SECONDS=1 run_dolt)
expect "a hung bd is bounded and says could not check" "Dolt remote could not check (bd dolt remote list failed" "$out"

out=$(FAKE_BD_OUT="origin    https://doltremoteapi.dolthub.com/team/ops" run_dolt)
expect "a DoltHub remote is informational" "INFO: Tracker: Dolt remote could not check (non-git Dolt remote: https)" "$out"
expect "a non-git remote blocks nothing" "blocking=0 informational=1" "$out"

out=$(FAKE_BD_OUT="origin    gs://bucket/ops" run_dolt)
expect "a gs remote is informational" "(non-git Dolt remote: gs)" "$out"
out=$(FAKE_BD_OUT="origin    aws://[table:bucket]/ops" run_dolt)
expect "an aws remote is informational" "(non-git Dolt remote: aws)" "$out"
out=$(FAKE_BD_OUT="origin    file:///srv/dolt/ops" run_dolt)
expect "a file remote is informational" "(non-git Dolt remote: file)" "$out"
out=$(FAKE_BD_OUT="origin    /srv/dolt/ops" run_dolt)
expect "a bare path is a file remote, not none configured" "(non-git Dolt remote: file)" "$out"

rm -rf "$OPS/.beads"
out=$(FAKE_BD_OUT="$REAL_LIST" run_dolt)
expect "no .beads directory says could not check" "Dolt remote could not check (no .beads directory" "$out"
expect "no .beads counts one blocking warning" "blocking=1" "$out"
mkdir -p "$OPS/.beads"

# --- #437: .orca/ paths in a graph ---------------------------------------
CRG_PY="$TMP/crg.py"
sed -n "/<< 'EOFCRG'/,/^EOFCRG\$/p" "$SELFCHECK_BIN" | sed '1d;$d' > "$CRG_PY"

REPO="$TMP/repo"
mkdir -p "$REPO/.code-review-graph"
cat > "$TMP/mkgraph.py" <<'EOF'
import sqlite3, sys
db, *paths = sys.argv[1:]
con = sqlite3.connect(db)
con.execute("create table nodes (id integer primary key, file_path text not null)")
con.executemany("insert into nodes (file_path) values (?)", [(p,) for p in paths])
con.commit()
con.close()
EOF
echo '{"repos":[{"path":"'"$REPO"'","alias":"ops"}]}' > "$TMP/registry.json"
echo '{"product_repositories":[]}' > "$TMP/runtime.json"

run_crg() {
  CODE_REVIEW_GRAPH_REGISTRY="$TMP/registry.json" CODE_REVIEW_GRAPH_STALE_DAYS=7 \
    INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" OPS_DIR="$REPO" python3 "$CRG_PY" 2>&1
}

rm -f "$REPO/.code-review-graph/graph.db"
python3 "$TMP/mkgraph.py" "$REPO/.code-review-graph/graph.db" "$REPO/scripts/a.sh" "$REPO/.orca/worktrees/w1/scripts/a.sh"
out=$(run_crg)
expect "graph with .orca/ paths is reported" "graph indexes .orca/ worker worktrees: ops (1 files)" "$out"

rm -f "$REPO/.code-review-graph/graph.db"
python3 "$TMP/mkgraph.py" "$REPO/.code-review-graph/graph.db" "$REPO/scripts/a.sh"
out=$(run_crg)
if printf '%s\n' "$out" | grep -qF ".orca/"; then
  echo "FAIL - clean graph must not mention .orca/"; echo "       actual: $out"; fail=$((fail + 1))
else
  echo "ok   - clean graph is not flagged"; pass=$((pass + 1))
fi

# A repository that itself lives under .orca/worktrees/ must not flag every file.
NESTED="$TMP/.orca/worktrees/nested"
mkdir -p "$NESTED/.code-review-graph"
echo '{"repos":[{"path":"'"$NESTED"'","alias":"ops"}]}' > "$TMP/registry.json"
python3 "$TMP/mkgraph.py" "$NESTED/.code-review-graph/graph.db" "$NESTED/scripts/a.sh"
out=$(CODE_REVIEW_GRAPH_REGISTRY="$TMP/registry.json" CODE_REVIEW_GRAPH_STALE_DAYS=7 \
  INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" OPS_DIR="$NESTED" python3 "$CRG_PY" 2>&1)
if printf '%s\n' "$out" | grep -qF "graph indexes"; then
  echo "FAIL - repo under .orca/worktrees must not flag its own files"; echo "       actual: $out"; fail=$((fail + 1))
else
  echo "ok   - repo checked out under .orca/worktrees is not flagged"; pass=$((pass + 1))
fi

echo '{"repos":[{"path":"'"$REPO"'","alias":"ops"}]}' > "$TMP/registry.json"
echo 'not a database' > "$REPO/.code-review-graph/graph.db"
out=$(run_crg)
expect "unreadable graph says could not check" "could not check .orca/ paths in the graph: ops" "$out"

# --- #336 item 4: seat lookup from Orca's live store ---------------------
STORE="$TMP/store"
mkdir -p "$STORE"
SEAT=/seat/path
cat > "$TMP/role-state.md" <<EOF
Master seat (absolute path): \`$SEAT\`
Master seat (workspace id): \`folder:aaaa\`
EOF
cat > "$TMP/mkstate.py" <<'EOF'
import json, sqlite3, sys
# usage: mkstate.py <db> <id|path|archived> ...
db, *rows = sys.argv[1:]
entries = []
for row in rows:
    wid, path, archived = row.split("|")
    entries.append({"id": wid, "folderPath": path, "isArchived": archived == "1"})
con = sqlite3.connect(db)
con.execute("create table profile_state_documents (domain text primary key not null, payload text not null, domain_version integer not null, revision integer not null, updated_at integer not null, content_hash text not null)")
con.execute("insert into profile_state_documents values ('folderWorkspaces', ?, 1, 1, 0, '')", (json.dumps(entries),))
con.commit()
con.close()
EOF
write_json() {
  # same row syntax as mkstate.py
  python3 - "$STORE/orca-data.json" "$@" <<'EOF'
import json, sys
out, *rows = sys.argv[1:]
entries = []
for row in rows:
    wid, path, archived = row.split("|")
    entries.append({"id": wid, "folderPath": path, "isArchived": archived == "1"})
json.dump({"folderWorkspaces": entries}, open(out, "w"))
EOF
}
# The self-check writes $HOME/.mogui/orca-version.txt and reads its release state
# from $HOME or STATE_DIR: run it with both under $TMP so a hand run never touches
# the operator's ~/.mogui. MOGUI_PYTHON is the real interpreter, so a version-manager
# shim does not look for its install under the scratch HOME.
SCRATCH_HOME="$TMP/home"
mkdir -p "$SCRATCH_HOME/.mogui" "$TMP/state"
REAL_PYTHON="$(python3 -c 'import sys; print(sys.executable)')"
seat_line() {
  HOME="$SCRATCH_HOME" STATE_DIR="$TMP/state" MOGUI_PYTHON="$REAL_PYTHON" \
    ROLE_STATE_PATH="$TMP/role-state.md" ORCA_DATA_PATH="$STORE/orca-data.json" \
    ORCA_WORKSPACE_ID="folder:aaaa" "$SELFCHECK_BIN" 2>/dev/null | grep -m1 '^Seat:'
}
reset_store() { rm -f "$STORE/profile-state.db" "$STORE/orca-data.json"; }

# The json is a stale decoy that disagrees with the database in every row, so a
# lookup that reads only the json cannot give the database's answer.
reset_store
python3 "$TMP/mkstate.py" "$STORE/profile-state.db" "aaaa|$SEAT|0"
write_json "aaaa|/elsewhere|0"
expect "live store: one workspace holds the seat path" "Seat: $SEAT (folder:aaaa, sole workspace for the recorded path)" "$(seat_line)"

# A '#' or '?' in the database directory must not truncate the filename: the seat line
# below is read from the database at that path (this row does not check mode=ro).
reset_store
ORIGINAL_STORE="$STORE"
STORE="$TMP/store#1?x"
mkdir -p "$STORE"
python3 "$TMP/mkstate.py" "$STORE/profile-state.db" "aaaa|$SEAT|0"
expect "live store under a directory with # and ? is read" "Seat: $SEAT (folder:aaaa, sole workspace for the recorded path)" "$(seat_line)"
STORE="$ORIGINAL_STORE"

reset_store
python3 "$TMP/mkstate.py" "$STORE/profile-state.db" "aaaa|$SEAT|0" "bbbb|$SEAT|0"
write_json "aaaa|$SEAT|0"
line=$(seat_line)
expect "live store: two workspaces on the path block" "Seat: AMBIGUOUS" "$line"
expect "live store: the clone is named" "folder:bbbb" "$line"

reset_store
python3 "$TMP/mkstate.py" "$STORE/profile-state.db" "cccc|$SEAT|0"
write_json "aaaa|$SEAT|0"
expect "live store: an id that is not registered is undecided" "Seat: undecided (could not resolve folder:aaaa to a path)" "$(seat_line)"

reset_store
python3 "$TMP/mkstate.py" "$STORE/profile-state.db" "aaaa|$SEAT|0" "bbbb|$SEAT|1"
expect "live store: an archived clone is ignored" "sole workspace for the recorded path" "$(seat_line)"

reset_store
echo 'not a database' > "$STORE/profile-state.db"
write_json "aaaa|$SEAT|0"
expect "unreadable database falls back to the json" "Seat: $SEAT (folder:aaaa, sole workspace for the recorded path)" "$(seat_line)"

reset_store
write_json "aaaa|$SEAT|0"
expect "absent database falls back to the json" "sole workspace for the recorded path" "$(seat_line)"

reset_store
echo 'not a database' > "$STORE/profile-state.db"
line=$(seat_line)
expect "unreadable database and no json is could not check" "Seat: could not check (profile-state.db:" "$line"

reset_store
expect "neither store present is could not check" "Seat: could not check (neither profile-state.db nor orca-data.json exists)" "$(seat_line)"

# The database is opened read-only: reading it must not create a journal or
# change it.
reset_store
python3 "$TMP/mkstate.py" "$STORE/profile-state.db" "aaaa|$SEAT|0"
before=$(cksum < "$STORE/profile-state.db")
seat_line > /dev/null
after=$(cksum < "$STORE/profile-state.db")
expect "the seat lookup leaves the database byte-identical" "$before" "$after"

# --- #337: Codex disabled reason -----------------------------------------
INFRA_MCP="$TMP/mcp-block.sh"
{
  echo 'set -e'
  echo 'PY=python3'
  sed -n '/^codex_mcp_reachable() {/,/^}/p;/^infra_mcp_status() {/,/^}/p' "$SELFCHECK_BIN"
  echo 'infra_mcp_status "$1"'
} > "$INFRA_MCP"
printf '[mcp_servers.code-review-graph]\nenabled = false\n' > "$TMP/codex.toml"
echo '{}' > "$TMP/claude.json"
echo '{}' > "$TMP/claude-settings.json"
out=$(CODEX_MCP_CONFIG="$TMP/codex.toml" CLAUDE_MCP_CONFIG="$TMP/claude.json" CLAUDE_USER_SETTINGS="$TMP/claude-settings.json" \
  WORKSPACE_ROOT="$TMP" OPS_DIR="$TMP" MASTER_HOST_RUNTIME=claude bash "$INFRA_MCP" code-review-graph 2>&1 || true)
expect "Codex-disabled entry keeps its reason" "disabled in Codex config" "$out"

echo "----"
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
