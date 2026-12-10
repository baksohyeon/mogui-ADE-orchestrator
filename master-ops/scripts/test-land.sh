#!/usr/bin/env bash
# Cases for scripts/land: (a) gate passes: pushed, remote equals local; (b)
# gate exits nonzero even when its last printed line says "pass": nothing
# pushed, checkout back at the start sha, log kept (the #318 bug: a
# truncated last-line read, or a pipe that drops the gate's own exit code,
# would pass this); (c) a single-commit cherry-pick conflict: aborted,
# nothing pushed; (c2) the same, on the second of two commits, checked for
# leftover sequencer state too; (d) a dirty checkout: refused before any
# change, and the dirty content survives; (g) a checkout on a branch other
# than main; (h) local main diverged from origin/main; (e) no arguments;
# (f) a commit that does not resolve. (e) and (f) are could-not-run
# failures, exit 2, not the exit-1 shape of the others. Refused no-op gates
# name the refused form in their diagnostic.
#
# (i) a gate that commits an extra change, moving HEAD past the sha the
# cherry-picks produced: nothing pushed; (j) a gate that checks out a
# different, already-pushed branch: nothing pushed, and main on the remote
# is untouched; (i) and (j) are the two ways a gate can move the checkout
# that step 4 must catch before the push, not after it. (k) a gate that
# edits a tracked file without committing, then fails: the edit is not
# reset away, and the exit is 2 (could not safely recover), not 1, because
# a blind `reset --hard` would have destroyed it. (m) a gate that leaves its
# own cherry-pick conflicted, then fails: the conflict is not silently
# aborted before the dirty check ever sees it, same exit-2 shape as (k).
# (l) `--gate` made of only whitespace: exits 2 before any change, same as
# an empty one. (o) a gate that leaves a tracked-file edit uncommitted and
# exits 0: step 4's own clean check catches it, not step 3; exit 2, same
# as (k). (p) a pre-existing `.git/sequencer` directory with no
# `CHERRY_PICK_HEAD`, caught by step 1 from a cwd other than the
# checkout: proves the sequencer check does not depend on the caller's
# own directory. (q) a gate whose command is itself a pipeline (`false |
# cat`): case (b) and the mutant below only ever run one command, so
# neither would catch `set -o pipefail` being removed from the gate
# subshell.
#
# Each fixture is a fresh bare "origin" plus a clone, built from scratch per
# case so a result in one case cannot leak into the next.
set -u

PY="${MOGUI_PYTHON:-python3}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAND="${SCRIPT_DIR}/land"

if [ ! -x "${LAND}" ]; then
  echo "FAIL: ${LAND} is missing or not executable"
  exit 1
fi

F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }

EXAMPLE_CONFIG="${SCRIPT_DIR}/../config/instance-runtime.example.json"
if [ ! -f "$EXAMPLE_CONFIG" ]; then
  echo "SKIP: template runtime config example is instance-owned in this rendered install"
elif "$PY" - "$EXAMPLE_CONFIG" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    config = json.load(stream)
expected_gate = ["PYTHONPATH=src python -m pytest tests -q"]
if config.get("land_allowed_gates") != expected_gate:
    raise AssertionError("land_allowed_gates does not match the canonical pytest land gate")
PY
then
  ok "template runtime config registers the canonical pytest land gate"
else
  fail "template runtime config does not register the canonical pytest land gate"
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
RUNTIME_CONFIG="${WORK_DIR}/instance-runtime.json"
NO_OP_REFUSAL_PREFIX="land: refusing no-op gate: "
PROBE_GATE="echo pass"
PROBE_COMMIT="deadbeef"

missing_python="${WORK_DIR}/missing-python"
set +e
missing_python_output="$(MOGUI_PYTHON="${missing_python}" "${LAND}" \
  --repo "${WORK_DIR}" --gate "${PROBE_GATE}" "${PROBE_COMMIT}" 2>&1)"
missing_python_rc=$?
set -u
if [ "${missing_python_rc}" -eq 2 ] \
  && printf '%s\n' "${missing_python_output}" | grep -qF \
    "land: configured Python interpreter is unavailable or not executable: ${missing_python}"; then
  ok "a missing configured Python interpreter names the interpreter before config parsing"
else
  fail "a missing configured Python interpreter: rc=${missing_python_rc} output=${missing_python_output}"
fi

set +e
empty_probe_output="$(MOGUI_PYTHON=true "${LAND}" \
  --repo "${WORK_DIR}" --gate "${PROBE_GATE}" "${PROBE_COMMIT}" 2>&1)"
empty_probe_rc=$?
set -u
if [ "${empty_probe_rc}" -eq 2 ] \
  && printf '%s\n' "${empty_probe_output}" | grep -qF \
    "land: configured Python interpreter true did not produce allowed"; then
  ok "a configured interpreter that prints no allow result is refused by name"
else
  fail "a configured interpreter that prints no allow result: rc=${empty_probe_rc} output=${empty_probe_output}"
fi

set +e
nonzero_empty_probe_output="$(MOGUI_PYTHON=false "${LAND}" \
  --repo "${WORK_DIR}" --gate "${PROBE_GATE}" "${PROBE_COMMIT}" 2>&1)"
nonzero_empty_probe_rc=$?
set -u
if [ "${nonzero_empty_probe_rc}" -eq 2 ] \
  && printf '%s\n' "${nonzero_empty_probe_output}" | grep -qF \
    "land: configured Python interpreter false did not produce an allowed gate"; then
  ok "a configured interpreter with a nonzero empty probe names the interpreter"
else
  fail "a configured interpreter with a nonzero empty probe: rc=${nonzero_empty_probe_rc} output=${nonzero_empty_probe_output}"
fi

crlf_python="${WORK_DIR}/crlf-python"
cat >"${crlf_python}" <<'PYTHON'
#!/usr/bin/env bash
printf 'allowed\r\n'
PYTHON
chmod +x "${crlf_python}"

write_runtime_config() {
  local config_path="$1" gate="$2"
  "$PY" - "${config_path}" "${gate}" <<'PY'
import json
import sys

config_path, gate = sys.argv[1:]
try:
    with open(config_path, encoding="utf-8") as stream:
        config = json.load(stream)
except (OSError, UnicodeError, ValueError, TypeError):
    config = {}
if not isinstance(config, dict):
    config = {}
gates = config.get("land_allowed_gates")
if not isinstance(gates, list):
    gates = []
if gate not in gates:
    gates.append(gate)
config["land_allowed_gates"] = gates
with open(config_path, "w", encoding="utf-8") as stream:
    json.dump(config, stream)
    stream.write("\n")
PY
}

printf '{"land_allowed_gates": []}\n' >"${RUNTIME_CONFIG}"
export MOGUI_INSTANCE_RUNTIME_CONFIG="${RUNTIME_CONFIG}"

set +e
crlf_probe_output="$(MOGUI_PYTHON="${crlf_python}" "${LAND}" \
  --repo "${WORK_DIR}" --gate "${PROBE_GATE}" "${PROBE_COMMIT}" 2>&1)"
crlf_probe_rc=$?
set -u
if [ "${crlf_probe_rc}" -eq 2 ] \
  && printf '%s\n' "${crlf_probe_output}" | grep -qF "land: ${WORK_DIR} is not a git repository" \
  && ! printf '%s\n' "${crlf_probe_output}" | grep -qF 'did not produce allowed'; then
  ok "a carriage return after allowed is accepted before repository validation"
else
  fail "a carriage return after allowed is rejected: rc=${crlf_probe_rc} output=${crlf_probe_output}"
fi

# Isolate git from the operator's own global config (signing, default
# branch, aliases) so the fixture behaves the same on every machine.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

git_id() {
  # $1 repo path
  git -C "$1" config user.email "land-test@example.invalid"
  git -C "$1" config user.name "land test"
  git -C "$1" config commit.gpgsign false
}

# Build a fresh bare origin + clone pair under "$WORK_DIR/$1", seeded with
# one commit on main. Echoes the clone path.
new_fixture() {
  local name="$1" bare clone
  bare="${WORK_DIR}/${name}-origin.git"
  clone="${WORK_DIR}/${name}-clone"
  git init --quiet --bare --initial-branch=main "${bare}"
  git clone --quiet "${bare}" "${clone}" 2>/dev/null
  # An older git's clone default branch can still be "master" regardless of
  # the bare repo's own default; land assumes "main", so the fixture pins it.
  git -C "${clone}" symbolic-ref HEAD refs/heads/main
  git_id "${clone}"
  echo "base" >"${clone}/file.txt"
  git -C "${clone}" add file.txt
  git -C "${clone}" commit --quiet -m "base"
  git -C "${clone}" push --quiet origin main
  echo "${clone}"
}

# A detached worktree used as the "worker" side: branches off the clone's
# current main, commits go here, and land's job is to carry them from here
# onto the clone's main and push.
make_commit() {
  # $1 clone (acts as the worker checkout too, on a side branch) $2 file $3 content $4 message
  local clone="$1" file="$2" content="$3" msg="$4"
  echo "${content}" >"${clone}/${file}"
  git -C "${clone}" add "${file}"
  git -C "${clone}" commit --quiet -m "${msg}"
  git -C "${clone}" rev-parse HEAD
}

remote_sha() {
  # $1 bare origin path -> sha of refs/heads/main there
  git -C "$1" rev-parse refs/heads/main
}

gate_stub() {
  # $1 destination path $2 exit code $3 last line
  cat >"$1" <<EOF
#!/usr/bin/env bash
echo "${3}"
exit ${2}
EOF
  chmod +x "$1"
  write_runtime_config "${RUNTIME_CONFIG}" "$1"
}

# --- Case (a): gate exits 0 -------------------------------------------------
clone_a="$(new_fixture a)"
bare_a="${WORK_DIR}/a-origin.git"
start_a="$(git -C "${clone_a}" rev-parse HEAD)"
git -C "${clone_a}" checkout --quiet -b work
sha_a="$(make_commit "${clone_a}" change-a.txt one "commit a")"
git -C "${clone_a}" checkout --quiet main
gate_stub "${WORK_DIR}/gate-pass.sh" 0 "pass"

out=$(cd "${clone_a}" && "${LAND}" --repo "${clone_a}" --gate "${WORK_DIR}/gate-pass.sh" "${sha_a}" 2>&1)
rc=$?
head_a="$(git -C "${clone_a}" rev-parse HEAD)"
remote_a="$(remote_sha "${bare_a}")"
content_a="$(cat "${clone_a}/change-a.txt" 2>/dev/null || true)"
# cherry-pick always writes a new commit object (a fresh committer date),
# so the landed sha differs from the work-branch sha even with no
# conflict; what must match is the content and that local equals remote.
if [ "${rc}" -eq 0 ] && [ "${head_a}" = "${remote_a}" ] && [ "${content_a}" = "one" ] && git -C "${clone_a}" merge-base --is-ancestor "${start_a}" HEAD; then
  ok "gate passes: pushed, remote equals local"
else
  fail "gate passes: rc=${rc} head=${head_a} remote=${remote_a} content=${content_a}"
  echo "       output: ${out}"
fi

# --- Case (b): gate exits nonzero while its last line says "pass" ----------
clone_b="$(new_fixture b)"
bare_b="${WORK_DIR}/b-origin.git"
start_b="$(git -C "${clone_b}" rev-parse HEAD)"
git -C "${clone_b}" checkout --quiet -b work
sha_b="$(make_commit "${clone_b}" change-b.txt one "commit b")"
git -C "${clone_b}" checkout --quiet main
gate_stub "${WORK_DIR}/gate-lying.sh" 1 "pass"

out=$(cd "${clone_b}" && "${LAND}" --repo "${clone_b}" --gate "${WORK_DIR}/gate-lying.sh" "${sha_b}" 2>&1)
rc=$?
head_b="$(git -C "${clone_b}" rev-parse HEAD)"
remote_b="$(remote_sha "${bare_b}")"
log_path_b="$(printf '%s\n' "${out}" | rg -o '/[^ ]*land-gate[^ ,;]*' | head -1)"
if [ "${rc}" -eq 1 ] && [ "${head_b}" = "${start_b}" ] && [ "${remote_b}" = "${start_b}" ] \
  && [ -n "${log_path_b}" ] && [ -f "${log_path_b}" ] && rg -q "pass" "${log_path_b}"; then
  ok "gate's exit code is trusted over its last printed line: nothing pushed, checkout reset, log kept"
else
  fail "gate's exit code was not trusted: rc=${rc} head=${head_b} remote=${remote_b} want=${start_b} log=${log_path_b}"
  echo "       output: ${out}"
fi

# --- Case (c): cherry-pick conflict -----------------------------------------
clone_c="$(new_fixture c)"
bare_c="${WORK_DIR}/c-origin.git"
start_c="$(git -C "${clone_c}" rev-parse HEAD)"
# Conflicting edit on main after the branch point, so the worker's commit on
# the same line cannot cherry-pick cleanly.
echo "main-side-edit" >"${clone_c}/file.txt"
git -C "${clone_c}" add file.txt
git -C "${clone_c}" commit --quiet -m "main edits file.txt"
git -C "${clone_c}" push --quiet origin main
start_c="$(git -C "${clone_c}" rev-parse HEAD)"
git -C "${clone_c}" checkout --quiet -b work "${start_c}^"
sha_c="$(make_commit "${clone_c}" file.txt worker-side-edit "commit c, conflicts with main")"
git -C "${clone_c}" checkout --quiet main

out=$(cd "${clone_c}" && "${LAND}" --repo "${clone_c}" --gate "${WORK_DIR}/gate-pass.sh" "${sha_c}" 2>&1)
rc=$?
head_c="$(git -C "${clone_c}" rev-parse HEAD)"
remote_c="$(remote_sha "${bare_c}")"
cherry_in_progress=0
# A single-commit cherry-pick conflict leaves CHERRY_PICK_HEAD, not the
# multi-pick sequencer state, so that is what an unaborted conflict leaves
# behind here.
git -C "${clone_c}" rev-parse --quiet --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && cherry_in_progress=1
porcelain_c="$(git -C "${clone_c}" status --porcelain)"
if [ "${rc}" -eq 1 ] && [ "${head_c}" = "${start_c}" ] && [ "${remote_c}" = "${start_c}" ] \
  && [ "${cherry_in_progress}" -eq 0 ] && [ -z "${porcelain_c}" ]; then
  ok "cherry-pick conflict: aborted cleanly, nothing pushed"
else
  fail "cherry-pick conflict not handled: rc=${rc} head=${head_c} remote=${remote_c} want=${start_c} sequencer=${cherry_in_progress} porcelain=[${porcelain_c}]"
  echo "       output: ${out}"
fi

# --- Case (c2): a multi-commit cherry-pick, conflicting on the second ------
# A multi-commit pick leaves real sequencer state (not just CHERRY_PICK_HEAD)
# if the abort does not clean it up; this is the case that state is checked.
clone_c2="$(new_fixture c2)"
bare_c2="${WORK_DIR}/c2-origin.git"
echo "main-side-edit-2" >"${clone_c2}/file.txt"
git -C "${clone_c2}" add file.txt
git -C "${clone_c2}" commit --quiet -m "main edits file.txt"
git -C "${clone_c2}" push --quiet origin main
start_c2="$(git -C "${clone_c2}" rev-parse HEAD)"
git -C "${clone_c2}" checkout --quiet -b work "${start_c2}^"
sha_c2_1="$(make_commit "${clone_c2}" ok.txt fine "commit c2-1, no conflict")"
sha_c2_2="$(make_commit "${clone_c2}" file.txt worker-side-edit-2 "commit c2-2, conflicts with main")"
git -C "${clone_c2}" checkout --quiet main

out=$(cd "${clone_c2}" && "${LAND}" --repo "${clone_c2}" --gate "${WORK_DIR}/gate-pass.sh" "${sha_c2_1}" "${sha_c2_2}" 2>&1)
rc=$?
head_c2="$(git -C "${clone_c2}" rev-parse HEAD)"
remote_c2="$(remote_sha "${bare_c2}")"
sequencer_in_progress=0
[ -d "${clone_c2}/.git/sequencer" ] && sequencer_in_progress=1
git -C "${clone_c2}" rev-parse --quiet --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && sequencer_in_progress=1
porcelain_c2="$(git -C "${clone_c2}" status --porcelain)"
if [ "${rc}" -eq 1 ] && [ "${head_c2}" = "${start_c2}" ] && [ "${remote_c2}" = "${start_c2}" ] \
  && [ "${sequencer_in_progress}" -eq 0 ] && [ -z "${porcelain_c2}" ]; then
  ok "multi-commit cherry-pick conflict on the second commit: aborted cleanly, no sequencer state, nothing pushed"
else
  fail "multi-commit cherry-pick conflict not handled: rc=${rc} head=${head_c2} remote=${remote_c2} want=${start_c2} sequencer=${sequencer_in_progress} porcelain=[${porcelain_c2}]"
  echo "       output: ${out}"
fi

# --- Case (d): dirty checkout ------------------------------------------------
clone_d="$(new_fixture d)"
bare_d="${WORK_DIR}/d-origin.git"
start_d="$(git -C "${clone_d}" rev-parse HEAD)"
git -C "${clone_d}" checkout --quiet -b work
sha_d="$(make_commit "${clone_d}" change-d.txt one "commit d")"
git -C "${clone_d}" checkout --quiet main
echo "uncommitted" >"${clone_d}/dirty.txt"

out=$(cd "${clone_d}" && "${LAND}" --repo "${clone_d}" --gate "${WORK_DIR}/gate-pass.sh" "${sha_d}" 2>&1)
rc=$?
head_d="$(git -C "${clone_d}" rev-parse HEAD)"
remote_d="$(remote_sha "${bare_d}")"
if [ "${rc}" -eq 1 ] && [ "${head_d}" = "${start_d}" ] && [ "${remote_d}" = "${start_d}" ] && [ -f "${clone_d}/dirty.txt" ] && [ "$(cat "${clone_d}/dirty.txt")" = "uncommitted" ]; then
  ok "dirty checkout: refused before any change, dirty file survives"
else
  fail "dirty checkout not refused cleanly: rc=${rc} head=${head_d} remote=${remote_d}"
  echo "       output: ${out}"
fi

# --- Case (g): checkout on a branch other than main -------------------------
clone_g="$(new_fixture g)"
bare_g="${WORK_DIR}/g-origin.git"
start_g="$(git -C "${clone_g}" rev-parse HEAD)"
git -C "${clone_g}" checkout --quiet -b not-main

out_g=$(cd "${clone_g}" && "${LAND}" --repo "${clone_g}" --gate "${WORK_DIR}/gate-pass.sh" "${start_g}" 2>&1)
rc_g=$?
head_g="$(git -C "${clone_g}" rev-parse HEAD)"
remote_g="$(remote_sha "${bare_g}")"
if [ "${rc_g}" -eq 1 ] && [ "${head_g}" = "${start_g}" ] && [ "${remote_g}" = "${start_g}" ]; then
  ok "checkout on a branch other than main: refused, nothing pushed"
else
  fail "wrong-branch checkout not refused cleanly: rc=${rc_g} head=${head_g} remote=${remote_g}"
  echo "       output: ${out_g}"
fi

# --- Case (h): local main diverged from origin/main -------------------------
clone_h="$(new_fixture h)"
bare_h="${WORK_DIR}/h-origin.git"
echo "local-only" >"${clone_h}/local-only.txt"
git -C "${clone_h}" add local-only.txt
git -C "${clone_h}" commit --quiet -m "local commit, never pushed"
start_h="$(git -C "${clone_h}" rev-parse HEAD)"
remote_before_h="$(remote_sha "${bare_h}")"

out_h=$(cd "${clone_h}" && "${LAND}" --repo "${clone_h}" --gate "${WORK_DIR}/gate-pass.sh" "${start_h}" 2>&1)
rc_h=$?
head_h="$(git -C "${clone_h}" rev-parse HEAD)"
remote_h="$(remote_sha "${bare_h}")"
if [ "${rc_h}" -eq 1 ] && [ "${head_h}" = "${start_h}" ] && [ "${remote_h}" = "${remote_before_h}" ]; then
  ok "local main diverged from origin/main: refused, nothing pushed"
else
  fail "diverged main not refused cleanly: rc=${rc_h} head=${head_h} remote=${remote_h} want_remote=${remote_before_h}"
  echo "       output: ${out_h}"
fi

# --- Case (i): gate commits an extra change, moving HEAD past picked -------
clone_i="$(new_fixture i)"
bare_i="${WORK_DIR}/i-origin.git"
start_i="$(git -C "${clone_i}" rev-parse HEAD)"
git -C "${clone_i}" checkout --quiet -b work
sha_i="$(make_commit "${clone_i}" change-i.txt one "commit i")"
git -C "${clone_i}" checkout --quiet main
cat >"${WORK_DIR}/gate-sneaky-commit.sh" <<'EOF'
#!/usr/bin/env bash
git commit --allow-empty -q -m sneaky
exit 0
EOF
chmod +x "${WORK_DIR}/gate-sneaky-commit.sh"
write_runtime_config "${RUNTIME_CONFIG}" "${WORK_DIR}/gate-sneaky-commit.sh"

out_i=$(cd "${clone_i}" && "${LAND}" --repo "${clone_i}" --gate "${WORK_DIR}/gate-sneaky-commit.sh" "${sha_i}" 2>&1)
rc_i=$?
head_i="$(git -C "${clone_i}" rev-parse HEAD)"
remote_i="$(remote_sha "${bare_i}")"
if [ "${rc_i}" -eq 1 ] && [ "${head_i}" = "${start_i}" ] && [ "${remote_i}" = "${start_i}" ]; then
  ok "gate commits an extra change after the cherry-pick: nothing pushed, checkout reset"
else
  fail "gate's extra commit was not caught: rc=${rc_i} head=${head_i} remote=${remote_i} want=${start_i}"
  echo "       output: ${out_i}"
fi

# --- Case (j): gate checks out a different, already-pushed branch ----------
clone_j="$(new_fixture j)"
bare_j="${WORK_DIR}/j-origin.git"
start_j="$(git -C "${clone_j}" rev-parse HEAD)"
git -C "${clone_j}" checkout --quiet -b work
sha_j="$(make_commit "${clone_j}" change-j.txt one "commit j")"
git -C "${clone_j}" checkout --quiet main
git -C "${clone_j}" checkout --quiet -b other "${start_j}"
other_sha_j="$(make_commit "${clone_j}" other.txt other "other branch commit")"
git -C "${clone_j}" push --quiet origin other
git -C "${clone_j}" checkout --quiet main
cat >"${WORK_DIR}/gate-checkout-other.sh" <<EOF
#!/usr/bin/env bash
git -C "${clone_j}" checkout --quiet other
exit 0
EOF
chmod +x "${WORK_DIR}/gate-checkout-other.sh"
write_runtime_config "${RUNTIME_CONFIG}" "${WORK_DIR}/gate-checkout-other.sh"

out_j=$(cd "${clone_j}" && "${LAND}" --repo "${clone_j}" --gate "${WORK_DIR}/gate-checkout-other.sh" "${sha_j}" 2>&1)
rc_j=$?
remote_main_j="$(remote_sha "${bare_j}")"
head_j="$(git -C "${clone_j}" rev-parse HEAD)"
branch_j="$(git -C "${clone_j}" branch --show-current)"
if [ "${rc_j}" -eq 1 ] && [ "${remote_main_j}" = "${start_j}" ] \
  && [ "${head_j}" = "${start_j}" ] && [ "${branch_j}" = "main" ]; then
  ok "gate checks out a different branch: nothing pushed, main on the remote untouched, local checkout back on main at the start sha"
else
  fail "gate's branch switch was not caught: rc=${rc_j} remote_main=${remote_main_j} head=${head_j} branch=${branch_j} want=${start_j} other_sha=${other_sha_j}"
  echo "       output: ${out_j}"
fi

# --- Case (k): gate edits a tracked file without committing, then fails ----
clone_k="$(new_fixture k)"
bare_k="${WORK_DIR}/k-origin.git"
start_k="$(git -C "${clone_k}" rev-parse HEAD)"
git -C "${clone_k}" checkout --quiet -b work
sha_k="$(make_commit "${clone_k}" change-k.txt one "commit k")"
git -C "${clone_k}" checkout --quiet main
cat >"${WORK_DIR}/gate-dirty-edit.sh" <<'EOF'
#!/usr/bin/env bash
echo "edited-by-gate" > file.txt
exit 1
EOF
chmod +x "${WORK_DIR}/gate-dirty-edit.sh"
write_runtime_config "${RUNTIME_CONFIG}" "${WORK_DIR}/gate-dirty-edit.sh"

out_k=$(cd "${clone_k}" && "${LAND}" --repo "${clone_k}" --gate "${WORK_DIR}/gate-dirty-edit.sh" "${sha_k}" 2>&1)
rc_k=$?
content_k="$(cat "${clone_k}/file.txt" 2>/dev/null)"
remote_k="$(remote_sha "${bare_k}")"
if [ "${rc_k}" -eq 2 ] && [ "${content_k}" = "edited-by-gate" ] && [ "${remote_k}" = "${start_k}" ] \
  && printf '%s' "${out_k}" | rg -q "${start_k}" && printf '%s' "${out_k}" | rg -q "NOT reset"; then
  ok "gate leaves an uncommitted tracked-file edit then fails: exit 2, edit survives, nothing pushed"
else
  fail "gate's uncommitted edit was not protected: rc=${rc_k} content=[${content_k}] remote=${remote_k} want_remote=${start_k}"
  echo "       output: ${out_k}"
fi

# --- Case (m): gate leaves its own cherry-pick conflicted, then fails ------
# Exercises the order inside reset_to_start itself: the dirty check must
# run before any `cherry-pick --abort`, or a conflict the gate leaves
# behind is discarded before land ever notices it was there.
clone_m="$(new_fixture m2)"
bare_m="${WORK_DIR}/m2-origin.git"
start_m="$(git -C "${clone_m}" rev-parse HEAD)"
git -C "${clone_m}" checkout --quiet -b work
sha_m="$(make_commit "${clone_m}" file.txt worker-edit "commit m2, edits file.txt")"
git -C "${clone_m}" checkout --quiet main
# A commit, off the same base, that edits file.txt differently; cherry-
# picking it onto the worker's edit above is what the gate leaves conflicted.
git -C "${clone_m}" checkout --quiet -b conflict-source "${start_m}"
conflict_sha_m="$(make_commit "${clone_m}" file.txt conflict-source-edit "conflicting edit")"
git -C "${clone_m}" checkout --quiet main
cat >"${WORK_DIR}/gate-leave-conflict.sh" <<EOF
#!/usr/bin/env bash
git -C "${clone_m}" cherry-pick "${conflict_sha_m}" >/dev/null 2>&1
exit 1
EOF
chmod +x "${WORK_DIR}/gate-leave-conflict.sh"
write_runtime_config "${RUNTIME_CONFIG}" "${WORK_DIR}/gate-leave-conflict.sh"

out_m=$(cd "${clone_m}" && "${LAND}" --repo "${clone_m}" --gate "${WORK_DIR}/gate-leave-conflict.sh" "${sha_m}" 2>&1)
rc_m=$?
cherry_in_progress_m=0
git -C "${clone_m}" rev-parse --quiet --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && cherry_in_progress_m=1
remote_m="$(remote_sha "${bare_m}")"
if [ "${rc_m}" -eq 2 ] && [ "${cherry_in_progress_m}" -eq 1 ] && [ "${remote_m}" = "${start_m}" ] \
  && printf '%s' "${out_m}" | rg -q "NOT reset"; then
  ok "gate leaves its own cherry-pick conflicted then fails: not silently aborted, exit 2, nothing pushed"
else
  fail "gate's own conflict was not protected: rc=${rc_m} cherry_in_progress=${cherry_in_progress_m} remote=${remote_m} want_remote=${start_m}"
  echo "       output: ${out_m}"
fi

# --- Case (n): gate resolves its own conflict to match HEAD, never
# continues, and exits 0 -----------------------------------------------------
# `git status --porcelain` is clean once a resolution matches HEAD exactly,
# but CHERRY_PICK_HEAD is still there: the operation never finished. A dirty
# check that only looks at `status` would miss this and let a seemingly
# clean push go out, or a seemingly clean reset finish discarding it.
clone_n="$(new_fixture n)"
bare_n="${WORK_DIR}/n-origin.git"
start_n="$(git -C "${clone_n}" rev-parse HEAD)"
git -C "${clone_n}" checkout --quiet -b work
sha_n="$(make_commit "${clone_n}" file.txt worker-edit-n "commit n, edits file.txt")"
git -C "${clone_n}" checkout --quiet main
git -C "${clone_n}" checkout --quiet -b conflict-source-n "${start_n}"
conflict_sha_n="$(make_commit "${clone_n}" file.txt conflict-edit-n "conflicting edit n")"
git -C "${clone_n}" checkout --quiet main
cat >"${WORK_DIR}/gate-resolve-to-ours.sh" <<EOF
#!/usr/bin/env bash
git -C "${clone_n}" cherry-pick "${conflict_sha_n}" >/dev/null 2>&1
git -C "${clone_n}" checkout --ours -- file.txt
git -C "${clone_n}" add file.txt
exit 0
EOF
chmod +x "${WORK_DIR}/gate-resolve-to-ours.sh"
write_runtime_config "${RUNTIME_CONFIG}" "${WORK_DIR}/gate-resolve-to-ours.sh"

out_n=$(cd "${clone_n}" && "${LAND}" --repo "${clone_n}" --gate "${WORK_DIR}/gate-resolve-to-ours.sh" "${sha_n}" 2>&1)
rc_n=$?
cherry_in_progress_n=0
git -C "${clone_n}" rev-parse --quiet --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && cherry_in_progress_n=1
remote_n="$(remote_sha "${bare_n}")"
if [ "${rc_n}" -eq 2 ] && [ "${cherry_in_progress_n}" -eq 1 ] && [ "${remote_n}" = "${start_n}" ] \
  && printf '%s' "${out_n}" | rg -q "NOT reset"; then
  ok "gate resolves its own conflict to match HEAD and never continues: still caught, exit 2, nothing pushed"
else
  fail "gate's unfinished cherry-pick was not caught: rc=${rc_n} cherry_in_progress=${cherry_in_progress_n} remote=${remote_n} want_remote=${start_n}"
  echo "       output: ${out_n}"
fi

# --- Case (o): gate leaves a tracked-file edit uncommitted, exits 0 -------
# Distinct from (k): the gate itself "passes" (exit 0), so this is step 4's
# own clean check catching the dirt, not step 3 reacting to a gate failure.
clone_o="$(new_fixture o)"
bare_o="${WORK_DIR}/o-origin.git"
start_o="$(git -C "${clone_o}" rev-parse HEAD)"
git -C "${clone_o}" checkout --quiet -b work
sha_o="$(make_commit "${clone_o}" change-o.txt one "commit o")"
git -C "${clone_o}" checkout --quiet main
cat >"${WORK_DIR}/gate-dirty-pass.sh" <<'EOF'
#!/usr/bin/env bash
echo "edited-by-gate" > file.txt
exit 0
EOF
chmod +x "${WORK_DIR}/gate-dirty-pass.sh"
write_runtime_config "${RUNTIME_CONFIG}" "${WORK_DIR}/gate-dirty-pass.sh"

out_o=$(cd "${clone_o}" && "${LAND}" --repo "${clone_o}" --gate "${WORK_DIR}/gate-dirty-pass.sh" "${sha_o}" 2>&1)
rc_o=$?
content_o="$(cat "${clone_o}/file.txt" 2>/dev/null)"
remote_o="$(remote_sha "${bare_o}")"
if [ "${rc_o}" -eq 2 ] && [ "${content_o}" = "edited-by-gate" ] && [ "${remote_o}" = "${start_o}" ] \
  && printf '%s' "${out_o}" | rg -q "NOT reset"; then
  ok "gate leaves a tracked-file edit uncommitted and exits 0: step 4 catches it, exit 2, nothing pushed"
else
  fail "gate's passing-but-dirty run was not caught: rc=${rc_o} content=[${content_o}] remote=${remote_o} want_remote=${start_o}"
  echo "       output: ${out_o}"
fi

# --- Case (p): a pre-existing sequencer dir, checked from another cwd -----
# sequencer_active resolves `git rev-parse --git-path sequencer` against
# root, not the caller's own directory; running land from a different cwd
# than the clone (unlike every other case here, which cd's into it first)
# is what actually exercises that path join.
clone_p="$(new_fixture p)"
mkdir -p "${clone_p}/.git/sequencer"
out_p=$("${LAND}" --repo "${clone_p}" --gate "${WORK_DIR}/gate-pass.sh" "$(git -C "${clone_p}" rev-parse HEAD)" 2>&1)
rc_p=$?
if [ "${rc_p}" -eq 1 ] && printf '%s' "${out_p}" | rg -q "dirty"; then
  ok "a pre-existing sequencer dir is caught from another cwd, before any change"
else
  fail "sequencer dir was not caught from another cwd: rc=${rc_p}"
  echo "       output: ${out_p}"
fi
rm -rf "${clone_p:?}/.git/sequencer"

# --- Case (q): the gate command is itself a pipeline -----------------------
# Neither case (b) nor the failability mutant below ever runs a pipeline as
# the gate; this is what would catch `set -o pipefail` being dropped from
# the gate subshell, the shape of bug issue #318 was actually filed over.
clone_q="$(new_fixture q)"
bare_q="${WORK_DIR}/q-origin.git"
start_q="$(git -C "${clone_q}" rev-parse HEAD)"
git -C "${clone_q}" checkout --quiet -b work
sha_q="$(make_commit "${clone_q}" change-q.txt one "commit q")"
git -C "${clone_q}" checkout --quiet main
write_runtime_config "${RUNTIME_CONFIG}" "false | cat"

out_q=$(cd "${clone_q}" && "${LAND}" --repo "${clone_q}" --gate "false | cat" "${sha_q}" 2>&1)
rc_q=$?
head_q="$(git -C "${clone_q}" rev-parse HEAD)"
remote_q="$(remote_sha "${bare_q}")"
if [ "${rc_q}" -eq 1 ] && [ "${head_q}" = "${start_q}" ] && [ "${remote_q}" = "${start_q}" ]; then
  ok "a gate command that is itself a pipeline still fails on its first stage: nothing pushed, checkout reset"
else
  fail "pipeline gate was not caught: rc=${rc_q} head=${head_q} remote=${remote_q} want=${start_q}"
  echo "       output: ${out_q}"
fi

# --- Case (l): --gate made of only whitespace exits 2 ----------------------
clone_l="$(new_fixture l)"
bare_l="${WORK_DIR}/l-origin.git"
start_l="$(git -C "${clone_l}" rev-parse HEAD)"
git -C "${clone_l}" checkout --quiet -b work
sha_l="$(make_commit "${clone_l}" change-l.txt one "commit l")"
git -C "${clone_l}" checkout --quiet main
write_runtime_config "${RUNTIME_CONFIG}" "   "

out_l=$(cd "${clone_l}" && "${LAND}" --repo "${clone_l}" --gate "   " "${sha_l}" 2>&1)
rc_l=$?
head_l="$(git -C "${clone_l}" rev-parse HEAD)"
remote_l="$(remote_sha "${bare_l}")"
if [ "${rc_l}" -eq 2 ] && [ "${head_l}" = "${start_l}" ] && [ "${remote_l}" = "${start_l}" ]; then
  ok "a whitespace-only --gate is rejected like an empty one: exits 2, nothing pushed"
else
  fail "whitespace-only --gate was accepted: rc=${rc_l} head=${head_l} remote=${remote_l} want=${start_l}"
  echo "       output: ${out_l}"
fi

# --- Cases (r), (s), and (t): no-op gate spellings exit 2 ------------------
for no_op_case in r s t; do
  clone_no_op="$(new_fixture "${no_op_case}")"
  bare_no_op="${WORK_DIR}/${no_op_case}-origin.git"
  start_no_op="$(git -C "${clone_no_op}" rev-parse HEAD)"
  git -C "${clone_no_op}" checkout --quiet -b work
  sha_no_op="$(make_commit "${clone_no_op}" "change-${no_op_case}.txt" one "commit ${no_op_case}")"
  git -C "${clone_no_op}" checkout --quiet main
  case "${no_op_case}" in
    r) no_op_gate="true" ;;
    s) no_op_gate=":" ;;
    t) no_op_gate="# no-op" ;;
  esac
  write_runtime_config "${RUNTIME_CONFIG}" "${no_op_gate}"
  out_no_op=$(cd "${clone_no_op}" && "${LAND}" --repo "${clone_no_op}" --gate "${no_op_gate}" "${sha_no_op}" 2>&1)
  rc_no_op=$?
  head_no_op="$(git -C "${clone_no_op}" rev-parse HEAD)"
  remote_no_op="$(remote_sha "${bare_no_op}")"
  if [ "${rc_no_op}" -eq 2 ] && [ "${head_no_op}" = "${start_no_op}" ] && [ "${remote_no_op}" = "${start_no_op}" ] \
    && [ "${out_no_op}" = "${NO_OP_REFUSAL_PREFIX}${no_op_gate}" ]; then
    ok "a no-op gate (${no_op_gate}) is rejected: exits 2, nothing pushed"
  else
    fail "no-op gate (${no_op_gate}) was accepted or diagnostic changed: rc=${rc_no_op} head=${head_no_op} remote=${remote_no_op} want=${start_no_op}"
    echo "       output: ${out_no_op}"
  fi
done

# --- Cases (v), (w), (x), and (y): decorated no-op gates exit 2 -----------
run_no_op_case() {
  local case_name="$1" no_op_gate="$2"
  local clone_no_op bare_no_op start_no_op no_op_file sha_no_op
  local out_no_op rc_no_op head_no_op remote_no_op
  clone_no_op="$(new_fixture "${case_name}")"
  bare_no_op="${WORK_DIR}/${case_name}-origin.git"
  start_no_op="$(git -C "${clone_no_op}" rev-parse HEAD)"
  git -C "${clone_no_op}" checkout --quiet -b work
  no_op_file="change-${case_name}.txt"
  sha_no_op="$(make_commit "${clone_no_op}" "${no_op_file}" one "commit ${case_name}")"
  git -C "${clone_no_op}" checkout --quiet main
  write_runtime_config "${RUNTIME_CONFIG}" "${no_op_gate}"

  out_no_op="$(cd "${clone_no_op}" && "${LAND}" --repo "${clone_no_op}" --gate "${no_op_gate}" "${sha_no_op}" 2>&1)"
  rc_no_op=$?
  head_no_op="$(git -C "${clone_no_op}" rev-parse HEAD)"
  remote_no_op="$(remote_sha "${bare_no_op}")"
  if [ "${rc_no_op}" -eq 2 ] && [ "${head_no_op}" = "${start_no_op}" ] && [ "${remote_no_op}" = "${start_no_op}" ] \
    && [ "${out_no_op}" = "${NO_OP_REFUSAL_PREFIX}${no_op_gate}" ]; then
    ok "decorated no-op gate (${no_op_gate}) is refused: exits 2, nothing pushed"
  else
    fail "decorated no-op gate (${no_op_gate}) was accepted: rc=${rc_no_op} head=${head_no_op} remote=${remote_no_op} want=${start_no_op}"
    echo "       output: ${out_no_op}"
  fi
}

run_no_op_case "v" "true # comment"
run_no_op_case "w" "true;"
run_no_op_case "x" ": # x"
run_no_op_case "y" "exit 0"
run_no_op_case "z" $'\ntrue'
run_no_op_case "aa" $'true #\tc'
run_no_op_case "ab" $'# c\ntrue'

# --- Allowed-gate config rows (ac-af, aj-ak) fail closed --------------------
run_config_failure_case() {
  local case_name="$1" config_body="$2"
  local land_script="${3:-${LAND}}"
  local config_path="${WORK_DIR}/${case_name}-instance-runtime.json"
  local clone_config bare_config start_config out_config rc_config
  local head_config remote_config
  if [ "${config_body}" != "__missing__" ]; then
    printf '%s\n' "${config_body}" >"${config_path}"
  fi
  clone_config="$(new_fixture "${case_name}")"
  bare_config="${WORK_DIR}/${case_name}-origin.git"
  start_config="$(git -C "${clone_config}" rev-parse HEAD)"
  out_config="$(MOGUI_INSTANCE_RUNTIME_CONFIG="${config_path}" "${land_script}" --repo "${clone_config}" --gate "${WORK_DIR}/gate-pass.sh" "${start_config}" 2>&1)"
  rc_config=$?
  head_config="$(git -C "${clone_config}" rev-parse HEAD)"
  remote_config="$(remote_sha "${bare_config}")"
  if [ "${rc_config}" -eq 2 ] && [ "${head_config}" = "${start_config}" ] \
    && [ "${remote_config}" = "${start_config}" ] \
    && printf '%s' "${out_config}" | rg -Fq "land_allowed_gates"; then
    ok "${case_name} config: exits 2, explains how to register gates, nothing pushed"
  else
    fail "${case_name} config did not fail closed: rc=${rc_config} head=${head_config} remote=${remote_config} want=${start_config}"
    echo "       output: ${out_config}"
  fi
}

run_config_failure_case "ac-missing" "__missing__"
run_config_failure_case "ad-missing-key" '{}'
run_config_failure_case "ae-empty" '{"land_allowed_gates": []}'
run_config_failure_case "af-malformed" '{'
run_config_failure_case "aj-non-string-item" "{\"land_allowed_gates\":[\"${WORK_DIR}/gate-pass.sh\",7]}"
run_config_failure_case "ak-empty-item" "{\"land_allowed_gates\":[\"${WORK_DIR}/gate-pass.sh\",\"\"]}"

# --- Failability: per-item allow-list validation must reject malformed rows
ITEM_CHECK_MUTANT="${WORK_DIR}/land.item-check-mutant"
sed '/    or any(not isinstance(item, str) or not item for item in allowed)/d' "${LAND}" >"${ITEM_CHECK_MUTANT}"
if cmp -s "${LAND}" "${ITEM_CHECK_MUTANT}"; then
  fail "failability: per-item allow-list mutant was not generated"
else
  chmod +x "${ITEM_CHECK_MUTANT}"
  for item_case in non-string empty; do
    item_clone="$(new_fixture "item-${item_case}")"
    item_bare="${WORK_DIR}/item-${item_case}-origin.git"
    item_start="$(git -C "${item_clone}" rev-parse HEAD)"
    git -C "${item_clone}" checkout --quiet -b "item-${item_case}-work"
    item_sha="$(make_commit "${item_clone}" "item-${item_case}.txt" one "commit item-${item_case}")"
    git -C "${item_clone}" checkout --quiet main
    item_config="${WORK_DIR}/item-${item_case}-instance-runtime.json"
    case "${item_case}" in
      non-string)
        printf '{"land_allowed_gates":["%s",7]}\n' "${WORK_DIR}/gate-pass.sh" >"${item_config}"
        ;;
      empty)
        printf '{"land_allowed_gates":["%s",""]}\n' "${WORK_DIR}/gate-pass.sh" >"${item_config}"
        ;;
    esac
    real_out_item="$(MOGUI_INSTANCE_RUNTIME_CONFIG="${item_config}" "${LAND}" --repo "${item_clone}" --gate "${WORK_DIR}/gate-pass.sh" "${item_sha}" 2>&1)"
    real_rc_item=$?
    real_item_head="$(git -C "${item_clone}" rev-parse HEAD)"
    real_item_remote="$(remote_sha "${item_bare}")"
    if [ "${real_rc_item}" -eq 2 ] && [ "${real_item_head}" = "${item_start}" ] && [ "${real_item_remote}" = "${item_start}" ]; then
      ok "${item_case} allow-list row rejects its malformed item before any push"
    else
      fail "${item_case} allow-list row did not fail on its malformed item: rc=${real_rc_item} head=${real_item_head} remote=${real_item_remote} start=${item_start}"
      echo "       output: ${real_out_item}"
    fi
    out_item="$(MOGUI_INSTANCE_RUNTIME_CONFIG="${item_config}" "${ITEM_CHECK_MUTANT}" --repo "${item_clone}" --gate "${WORK_DIR}/gate-pass.sh" "${item_sha}" 2>&1)"
    rc_item=$?
    item_head="$(git -C "${item_clone}" rev-parse HEAD)"
    item_remote="$(remote_sha "${item_bare}")"
    if [ "${rc_item}" -eq 0 ] && [ "${item_head}" != "${item_start}" ] && [ "${item_remote}" = "${item_head}" ]; then
      ok "failability: ${item_case} allow-list mutant pushes the malformed item without per-item validation"
    else
      fail "failability: ${item_case} allow-list mutant did not push: rc=${rc_item} head=${item_head} remote=${item_remote} start=${item_start}"
      echo "       output: ${out_item}"
    fi
  done
fi

# --- Case (ag): an unlisted gate is refused before any fetch or cherry-pick
clone_unlisted="$(new_fixture ag)"
bare_unlisted="${WORK_DIR}/ag-origin.git"
start_unlisted="$(git -C "${clone_unlisted}" rev-parse HEAD)"
unlisted_config="${WORK_DIR}/ag-instance-runtime.json"
printf '{"land_allowed_gates": ["echo registered"]}\n' >"${unlisted_config}"
# Side-effect counters: a git wrapper counts every fetch, and the refused gate would create a
# marker file if it ran. Both must stay at zero, so a refusal that fetched or ran the gate first
# cannot pass on an unchanged HEAD and remote alone.
git_bin_ag="$(command -v git)"
fetch_count_ag="${WORK_DIR}/ag-fetch-count"
gate_marker_ag="${WORK_DIR}/ag-gate-ran"
printf '0\n' >"${fetch_count_ag}"
git_bin_dir_ag="${WORK_DIR}/ag-bin"
mkdir -p "${git_bin_dir_ag}"
cat >"${git_bin_dir_ag}/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\${arg}" = fetch ]; then
    printf '%s\n' "\$(( \$(cat "${fetch_count_ag}") + 1 ))" >"${fetch_count_ag}"
    break
  fi
done
exec "${git_bin_ag}" "\$@"
EOF
chmod +x "${git_bin_dir_ag}/git"
out_unlisted="$(PATH="${git_bin_dir_ag}:${PATH}" MOGUI_INSTANCE_RUNTIME_CONFIG="${unlisted_config}" "${LAND}" --repo "${clone_unlisted}" --gate "true&&touch ${gate_marker_ag}" "${start_unlisted}" 2>&1)"
rc_unlisted=$?
head_unlisted="$(git -C "${clone_unlisted}" rev-parse HEAD)"
remote_unlisted="$(remote_sha "${bare_unlisted}")"
if [ "${rc_unlisted}" -eq 2 ] && [ "${head_unlisted}" = "${start_unlisted}" ] \
  && [ "${remote_unlisted}" = "${start_unlisted}" ] \
  && [ "$(cat "${fetch_count_ag}")" = "0" ] && [ ! -e "${gate_marker_ag}" ] \
  && printf '%s' "${out_unlisted}" | rg -Fq "true&&touch" \
  && printf '%s' "${out_unlisted}" | rg -Fq "land_allowed_gates"; then
  ok "unlisted gate is refused before fetch or cherry-pick: exits 2, nothing pushed, no fetch, gate not run"
else
  fail "unlisted gate was accepted or had side effects: rc=${rc_unlisted} head=${head_unlisted} remote=${remote_unlisted} want=${start_unlisted} fetches=$(cat "${fetch_count_ag}") gate_ran=$([ -e "${gate_marker_ag}" ] && echo yes || echo no)"
  echo "       output: ${out_unlisted}"
fi

# --- Case (u): post-push fetch failure preserves local main ----------------
clone_u="$(new_fixture u)"
bare_u="${WORK_DIR}/u-origin.git"
start_u="$(git -C "${clone_u}" rev-parse HEAD)"
git -C "${clone_u}" checkout --quiet -b work
sha_u="$(make_commit "${clone_u}" change-u.txt one "commit u")"
git -C "${clone_u}" checkout --quiet main
git_real="$(command -v git)"
fetch_count_u="${WORK_DIR}/u-fetch-count"
push_args_u="${WORK_DIR}/u-push-args"
git_bin_dir_u="${WORK_DIR}/u-bin"
git_wrapper_u="${git_bin_dir_u}/git"
mkdir -p "${git_bin_dir_u}"
cat >"${git_wrapper_u}" <<EOF
#!/usr/bin/env bash
set -u
real_git="${git_real}"
count_file="${fetch_count_u}"
args_file="${push_args_u}"
is_fetch=0
is_push=0
for arg in "\$@"; do
  [ "\$arg" = fetch ] && is_fetch=1
  [ "\$arg" = push ] && is_push=1
done
if [ "\$is_push" -eq 1 ]; then
  printf '%s\\n' "\$@" >"\$args_file"
fi
if [ "\$is_fetch" -eq 1 ]; then
  count=0
  [ -f "\$count_file" ] && count="\$(cat "\$count_file")"
  count=\$((count + 1))
  printf '%s\\n' "\$count" >"\$count_file"
  if [ "\$count" -ge 2 ]; then
    echo 'forced post-push fetch failure' >&2
    exit 1
  fi
fi
exec "\$real_git" "\$@"
EOF
chmod +x "${git_wrapper_u}"
out_u=$(cd "${clone_u}" && PATH="${git_bin_dir_u}:${PATH}" "${LAND}" --repo "${clone_u}" --gate "${WORK_DIR}/gate-pass.sh" "${sha_u}" 2>&1)
rc_u=$?
head_u="$(git -C "${clone_u}" rev-parse HEAD)"
remote_u="$(remote_sha "${bare_u}")"
branch_u="$(git -C "${clone_u}" branch --show-current)"
if [ "${rc_u}" -eq 1 ] && [ "${branch_u}" = "main" ] && [ "${head_u}" != "${start_u}" ] && [ "${head_u}" = "${remote_u}" ] \
  && printf '%s' "${out_u}" | rg -q "local main remains at ${head_u}" \
  && printf '%s' "${out_u}" | rg -q "push to ${head_u} may already have landed" \
  && rg -q 'refs/heads/main' "${push_args_u}" \
  && ! rg -q -- '^(\+|-f$|--force)' "${push_args_u}"; then
  ok "post-push fetch failure preserves local main and uses a non-forced explicit main refspec"
else
  fail "post-push fetch failure did not preserve local main: rc=${rc_u} branch=${branch_u} head=${head_u} remote=${remote_u} want_start=${start_u}"
  echo "       output: ${out_u}"
fi

# --- Case (ah): post-push confirmation failure keeps local main ------------
# The second fetch succeeds but leaves origin/main at the start sha, so the
# confirmation fails after the push went out. Local main must stay at the
# pushed sha instead of being reset behind origin.
clone_ah="$(new_fixture ah)"
bare_ah="${WORK_DIR}/ah-origin.git"
start_ah="$(git -C "${clone_ah}" rev-parse HEAD)"
git -C "${clone_ah}" checkout --quiet -b work
sha_ah="$(make_commit "${clone_ah}" change-ah.txt one "commit ah")"
git -C "${clone_ah}" checkout --quiet main
git_bin_ah="$(command -v git)"
fetch_count_ah="${WORK_DIR}/ah-fetch-count"
printf '0\n' >"${fetch_count_ah}"
git_bin_dir_ah="${WORK_DIR}/ah-bin"
mkdir -p "${git_bin_dir_ah}"
cat >"${git_bin_dir_ah}/git" <<EOF
#!/usr/bin/env bash
set -u
if [ "\${1:-}" = "-C" ] && [ "\${3:-}" = "fetch" ]; then
  count=\$(( \$(cat "${fetch_count_ah}") + 1 ))
  printf '%s\\n' "\${count}" >"${fetch_count_ah}"
  if [ "\${count}" -eq 2 ]; then
    "${git_bin_ah}" -C "\${2}" update-ref refs/remotes/origin/main "${start_ah}"
    exit 0
  fi
fi
exec "${git_bin_ah}" "\$@"
EOF
chmod +x "${git_bin_dir_ah}/git"
out_ah="$(cd "${clone_ah}" && PATH="${git_bin_dir_ah}:${PATH}" "${LAND}" --repo "${clone_ah}" --gate "${WORK_DIR}/gate-pass.sh" "${sha_ah}" 2>&1)"
rc_ah=$?
head_ah="$(git -C "${clone_ah}" rev-parse HEAD)"
remote_ah="$(remote_sha "${bare_ah}")"
if [ "${rc_ah}" -eq 1 ] && [ "${head_ah}" = "${remote_ah}" ] && [ "${head_ah}" != "${start_ah}" ] \
  && printf '%s' "${out_ah}" | rg -q "post-push confirmation failed" \
  && printf '%s' "${out_ah}" | rg -q "local main remains at ${head_ah}"; then
  ok "post-push confirmation failure keeps local main at the pushed sha"
else
  fail "post-push confirmation failure reset or misreported: rc=${rc_ah} head=${head_ah} remote=${remote_ah} start=${start_ah}"
  echo "       output: ${out_ah}"
fi

# --- Case (e): usage error (no arguments) exits 2 --------------------------
out_e=$("${LAND}" 2>&1)
rc_e=$?
if [ "${rc_e}" -eq 2 ]; then
  ok "usage error (no arguments) exits 2"
else
  fail "usage error exited ${rc_e}, want 2"
  echo "       output: ${out_e}"
fi

# --- Case (f): a commit argument that does not resolve exits 2 -------------
clone_f="$(new_fixture f)"
out_f=$(cd "${clone_f}" && "${LAND}" --repo "${clone_f}" --gate "${WORK_DIR}/gate-pass.sh" "deadbeef0000000000000000000000000000dead" 2>&1)
rc_f=$?
if [ "${rc_f}" -eq 2 ]; then
  ok "a commit that does not resolve exits 2, before any change is made"
else
  fail "unresolved commit exited ${rc_f}, want 2"
  echo "       output: ${out_f}"
fi

# --- Failability: ignoring the gate's exit code must make case (b) fail ----
MUT="${WORK_DIR}/land.mutant"
sed 's/gate_rc=\$?/gate_rc=0/' "${LAND}" >"${MUT}"
if [ "$(cat "${MUT}")" = "$(cat "${LAND}")" ]; then
  fail "failability: mutant text 'gate_rc=\$?' not found in ${LAND}"
else
  chmod +x "${MUT}"
  clone_m="$(new_fixture m)"
  bare_m="${WORK_DIR}/m-origin.git"
  start_m="$(git -C "${clone_m}" rev-parse HEAD)"
  git -C "${clone_m}" checkout --quiet -b work
  sha_m="$(make_commit "${clone_m}" change-m.txt one "commit m")"
  git -C "${clone_m}" checkout --quiet main
  out_m=$(cd "${clone_m}" && "${MUT}" --repo "${clone_m}" --gate "${WORK_DIR}/gate-lying.sh" "${sha_m}" 2>&1)
  rc_m=$?
  remote_m="$(remote_sha "${bare_m}")"
  if [ "${rc_m}" -eq 0 ] && [ "${remote_m}" != "${start_m}" ]; then
    ok "failability: a mutant that ignores the gate's exit code pushes on case (b), proving the real script's check matters"
  else
    fail "failability: mutant did not push on case (b) (rc=${rc_m} remote=${remote_m}); the real check may not be what guards this"
  fi
fi

echo "----"
[ "${F}" -eq 0 ] && echo "pass" || echo "fail"
exit "${F}"
