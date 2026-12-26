#!/usr/bin/env bash
# Test the redaction scan against the follow-ups to its text views. Each group
# pins one invariant and fails if the piece that makes it true is reverted:
#   1. A commit message is scanned whatever its first bytes (MZ, %PDF, BZh, a
#      NUL byte), and a key after a NUL byte in a message is found.
#   2. A tracked symlink is judged the same in tracked, staged and range mode:
#      its stored target text is scanned, which is what a push publishes.
#   3. The global path allowlist exempts only the three files it names, by
#      anchored path, and no build-product path.
#   4. A table header in the config with a trailing comment or extra spaces is
#      read as the table it names, so a path list lands where the config put it.
#   5. The range-mode tip check never writes over a file it checks: a tracked
#      root report.json with a fingerprinted finding is exempted.
#
# Every key is built from parts at run time so this committed file never holds
# a literal token; only a scratch repository, discarded on exit, does.
# REDACTION_SCAN_UNDER_TEST names another copy of the scanner (with its own
# ../config/gitleaks.toml), to run these rows against an older revision.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCAN="${REDACTION_SCAN_UNDER_TEST:-${SCRIPT_DIR}/redaction-scan.sh}"

if [ ! -f "${SCAN}" ]; then
  echo "SKIP: ${SCAN} not found; this test did not run"
  exit 0
fi
if ! command -v gitleaks >/dev/null 2>&1; then
  echo "SKIP: gitleaks not on PATH; this test did not run (install it with brew install gitleaks)"
  exit 0
fi

F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR:?}"' EXIT

# A fake AWS access key id: AKIA plus exactly 16 characters, none of them a placeholder.
REAL_KEY="AKIA""0IAMNOTAREALTEST"
# A key the engine's own default rule matches, for the rows that run on a config
# that holds no rule of this repository's (the key above has a 0 the default rule refuses).
DEFAULT_RULE_KEY="AKIA""Z7QWERTYUIOPAS23"
# A home path with a user name that no fixture allowlist excuses.
HOME_PATH="/Users/""realperson/project"

CASE_N=0
CASE=""
# new_case: a fresh repository with one empty commit; CASE is its root.
new_case() {
  CASE_N=$((CASE_N + 1))
  CASE="${WORK_DIR}/case-${CASE_N}"
  mkdir -p "${CASE}"
  git -C "${CASE}" init -q
  git -C "${CASE}" config user.email "test@example.com"
  git -C "${CASE}" config user.name "Test User"
  git -C "${CASE}" commit -q --allow-empty -m "chore: init"
}

commit_all() {
  git -C "${CASE}" add -A
  git -C "${CASE}" commit -q -m "test: add fixture"
}

# check_scan <label> <want-exit> <rule-or-empty> <file-or-empty> [scan args...]
# Pass: the exit code is <want-exit>; when a rule and file are given, a finding
# line names that file and that rule.
check_scan() {
  local label="$1" want="$2" rule="$3" file="$4" out rc=0
  shift 4
  out="$("${SCAN}" --repo-root "${CASE}" "$@" 2>&1)" || rc=$?
  if [ "${rc}" -ne "${want}" ]; then
    fail "${label} (exit ${rc}, expected ${want})"
    printf '%s\n' "${out}" | head -6 | sed 's/^/       /'
    return
  fi
  if [ -n "${rule}" ] && ! printf '%s\n' "${out}" | grep -F "  ${file}:" | grep -q "\[${rule}\]"; then
    fail "${label} (no ${rule} finding reported under ${file})"
    printf '%s\n' "${out}" | head -6 | sed 's/^/       /'
    return
  fi
  ok "${label}"
}

# found_both <label> <rule> <file>: tracked mode and range mode both find it.
found_both() {
  check_scan "${1} (tracked)" 1 "$2" "$3"
  check_scan "${1} (range)" 1 "$2" "$3" --range HEAD~1..HEAD
}

# clean_both <label>: tracked mode and range mode both pass.
clean_both() {
  check_scan "${1} (tracked)" 0 "" ""
  check_scan "${1} (range)" 0 "" "" --range HEAD~1..HEAD
}

# --- 1. a commit message is scanned whatever its first bytes ------------------

# message_case <label> <message file>: a repository whose last commit carries
# the message bytes in the file, then the scan of that one commit.
message_case() {
  local label="$1" message_file="$2" out rc=0
  new_case
  printf 'x\n' > "${CASE}/x.txt"
  git -C "${CASE}" add -A
  git -C "${CASE}" commit -q -F "${message_file}"
  out="$("${SCAN}" --repo-root "${CASE}" --range HEAD~1..HEAD 2>&1)" || rc=$?
  if [ "${rc}" -eq 1 ] && printf '%s\n' "${out}" | grep -F '  commit:' | grep -q '\[aws_access_key\]'; then
    ok "${label} (range)"
  else
    fail "${label} (range; exit ${rc}, expected 1 with an aws_access_key finding on the commit)"
  fi
  rc=0
  out="$("${SCAN}" --repo-root "${CASE}" --commit-messages HEAD~1..HEAD 2>&1)" || rc=$?
  if [ "${rc}" -eq 1 ] && printf '%s\n' "${out}" | grep -F '  commit:' | grep -q '\[aws_access_key\]'; then
    ok "${label} (--commit-messages)"
  else
    fail "${label} (--commit-messages; exit ${rc}, expected 1 with an aws_access_key finding on the commit)"
  fi
}

for head in "" "MZ" "%PDF" "BZh" "SQLite format 3"; do
  printf 'test: add fixture\n\n%saws = %s\n' "${head}" "${REAL_KEY}" > "${WORK_DIR}/body.txt"
  printf '%saws = %s\n' "${head}" "${REAL_KEY}" > "${WORK_DIR}/subject.txt"
  message_case "a key in a message body after '${head:-nothing}' is found" "${WORK_DIR}/body.txt"
  message_case "a key in a message that starts with '${head:-nothing}' is found" "${WORK_DIR}/subject.txt"
done

# A NUL byte: git commit refuses one, so the commit object is written whole.
nul_commit_case() {
  local label="$1" bytes="$2" tree commit out rc=0
  new_case
  tree="$(git -C "${CASE}" rev-parse 'HEAD^{tree}')"
  commit="$({
    printf 'tree %s\nparent %s\nauthor A <a@example.com> 1 +0000\ncommitter A <a@example.com> 1 +0000\n\n' \
      "${tree}" "$(git -C "${CASE}" rev-parse HEAD)"
    printf "${bytes}" "${REAL_KEY}"
  } | git -C "${CASE}" hash-object -t commit -w --stdin --literally)"
  git -C "${CASE}" update-ref HEAD "${commit}"
  out="$("${SCAN}" --repo-root "${CASE}" --range HEAD~1..HEAD 2>&1)" || rc=$?
  if [ "${rc}" -eq 1 ] && printf '%s\n' "${out}" | grep -F '  commit:' | grep -q '\[aws_access_key\]'; then
    ok "${label}"
  else
    fail "${label} (exit ${rc}, expected 1 with an aws_access_key finding on the commit)"
  fi
}
nul_commit_case "a key in a message that starts with a NUL byte is found" '\0aws = %s\n'
nul_commit_case "a key in a message after a NUL byte is found" 'subject\n\n\0\0aws = %s\n'
nul_commit_case "a key in a message that starts with MZ and holds a NUL byte is found" 'MZ\0aws = %s\n'

# scan_with_rules <rules-line> <scan args...>: a scan with one organization rule.
# Sets OUT and RC.
OUT=""
RC=0
scan_with_rules() {
  local rules_file="${WORK_DIR}/rules-${CASE_N}.txt"
  printf '%s\n' "$1" > "${rules_file}"
  shift
  RC=0
  OUT="$(REDACTION_EXTRA_PATTERNS="${rules_file}" "${SCAN}" --repo-root "${CASE}" "$@" 2>&1)" || RC=$?
}

# expect_commit_finding <label> <rule id>: the last scan found <rule id> on a commit.
expect_commit_finding() {
  if [ "${RC}" -eq 1 ] && printf '%s\n' "${OUT}" | grep -F '  commit:' | grep -q "\[$2\]"; then
    ok "$1"
  else
    fail "$1 (exit ${RC}, expected 1 with a $2 finding on the commit)"
  fi
}

# A message in another encoding: the commit records an encoding header and the
# bytes stay as written; the scan reads the message as git shows it.
HANGUL_WORD="$(printf '\353\271\204\353\260\200\353\213\250\354\226\264')"
new_case
printf 'x\n' > "${CASE}/x.txt"
git -C "${CASE}" add -A
printf 'test: add fixture\n\n%s\n' "${HANGUL_WORD}" | iconv -f UTF-8 -t EUC-KR > "${WORK_DIR}/euckr.txt"
git -C "${CASE}" -c i18n.commitEncoding=EUC-KR commit -q -F "${WORK_DIR}/euckr.txt"
if git -C "${CASE}" cat-file commit HEAD | grep -q '^encoding EUC-KR'; then
  scan_with_rules "org_word|organization word|${HANGUL_WORD}" --range HEAD~1..HEAD
  expect_commit_finding "an organization rule word in an EUC-KR message is found" org_word
else
  fail "the EUC-KR fixture commit has no encoding header"
fi

# A rule anchored at the start of the message still matches the subject.
new_case
printf 'x\n' > "${CASE}/x.txt"
git -C "${CASE}" add -A
printf 'ACME%sSECRET fixture\n' "-" > "${WORK_DIR}/anchored.txt"
git -C "${CASE}" commit -q -F "${WORK_DIR}/anchored.txt"
scan_with_rules "anchored|anchored rule|^ACME-SECRET" --range HEAD~1..HEAD
expect_commit_finding "a rule anchored at the start of a message matches its subject" anchored

# A clean message passes; an unknown encoding is exit 2.
new_case
printf 'x\n' > "${CASE}/x.txt"
git -C "${CASE}" add -A
git -C "${CASE}" commit -q -m "test: clean message"
check_scan "a clean message exits 0 (range)" 0 "" "" --range HEAD~1..HEAD
tree="$(git -C "${CASE}" rev-parse 'HEAD^{tree}')"
commit="$(printf 'tree %s\nparent %s\nauthor A <a@example.com> 1 +0000\ncommitter A <a@example.com> 1 +0000\nencoding no-such-charset\n\nsubject\n' \
  "${tree}" "$(git -C "${CASE}" rev-parse HEAD)" | git -C "${CASE}" hash-object -t commit -w --stdin --literally)"
git -C "${CASE}" update-ref HEAD "${commit}"
check_scan "a message in an unknown encoding is exit 2 (range)" 2 "" "" --range HEAD~1..HEAD

# The root .gitleaksignore is the other text this scan hands to the engine after
# editing it: a path part that starts with MZ must still be scanned.
new_case
printf 'MZ%s:aws_access_key:1\n' "${REAL_KEY}" > "${CASE}/.gitleaksignore"
commit_all
found_both "a key in the path part of a fingerprint line that starts with MZ is found" aws_access_key .gitleaksignore

# --- 2. a tracked symlink is judged the same in every mode --------------------

new_case
ln -s "${HOME_PATH}" "${CASE}/dangling-link"
commit_all
found_both "a symlink to a home path is found" home_path dangling-link
git -C "${CASE}" reset -q --hard HEAD~1
ln -s "${HOME_PATH}" "${CASE}/staged-link"
git -C "${CASE}" add -A
check_scan "a staged symlink to a home path is found (staged)" 1 home_path staged-link --staged

# A directory whose name starts with a dash.
new_case
mkdir -- "${CASE}/-d"
ln -s real.txt "${CASE}/-d/good-link"
commit_all
clean_both "a clean symlink under a directory starting with a dash is clean"
new_case
mkdir -- "${CASE}/-d"
ln -s "${HOME_PATH}" "${CASE}/-d/home-link"
commit_all
found_both "a home-path symlink under a directory starting with a dash is found" home_path -d/home-link

# A symlinked .gitleaksignore fails closed, and the message says why.
new_case
printf 'plain\n' > "${CASE}/real.txt"
ln -s real.txt "${CASE}/.gitleaksignore"
commit_all
for mode_args in "" "--range HEAD~1..HEAD"; do
  # shellcheck disable=SC2086
  out="$("${SCAN}" --repo-root "${CASE}" ${mode_args} 2>&1)" && rc=0 || rc=$?
  if [ "${rc}" -eq 1 ] && printf '%s\n' "${out}" | grep -q 'is a symlink and is refused' \
    && ! printf '%s\n' "${out}" | grep -q 'gitleaksignore_format'; then
    ok "a symlinked .gitleaksignore is refused with exit 1 and says so (${mode_args:-tracked})"
  else
    fail "a symlinked .gitleaksignore (${mode_args:-tracked}): exit ${rc}, expected 1 saying it is a symlink and is refused"
  fi
done

new_case
printf 'plain\n' > "${CASE}/real.txt"
ln -s real.txt "${CASE}/good-link"
ln -s "${REAL_KEY}" "${CASE}/key-link"
commit_all
found_both "a key in a symlink target is found" aws_access_key key-link

new_case
printf 'plain\n' > "${CASE}/real.txt"
ln -s real.txt "${CASE}/good-link"
commit_all
clean_both "a symlink to a tracked file is clean"

# --- 3. the global path allowlist exempts only what it names ------------------

for name in n.pyc __pycache__/n.txt .orca/n.txt scripts/redaction-scan.sh.bak \
  docs/scripts/redaction-scan.sh sub/config/gitleaks.toml scripts/redaction-allowlist.txt.old; do
  new_case
  mkdir -p "${CASE}/$(dirname "${name}")"
  printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/${name}"
  commit_all
  found_both "a key in tracked ${name} is found" aws_access_key "${name}"
done

for name in scripts/redaction-scan.sh scripts/redaction-allowlist.txt config/gitleaks.toml; do
  new_case
  mkdir -p "${CASE}/$(dirname "${name}")"
  printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/${name}"
  commit_all
  clean_both "a key in ${name}, a file that carries patterns, is exempt"
done

# --- 4. every table header the config can hold is read ------------------------

# A scanner copy with its own config, scanning a scratch repository. A UTF-16
# file is read by the text views only, so the views' own reading of the config's
# path lists decides whether it is reported.
config_case() {
  local label="$1" want="$2" file="$3" config_body="$4" root out rc=0
  root="${WORK_DIR}/cfg-${CASE_N}"
  mkdir -p "${root}/scripts" "${root}/config"
  cp "${SCAN}" "${root}/scripts/redaction-scan.sh"
  printf '%s\n' "${config_body}" > "${root}/config/gitleaks.toml"
  new_case
  mkdir -p "${CASE}/$(dirname "${file}")"
  printf 'aws = %s\n' "${DEFAULT_RULE_KEY}" | iconv -f UTF-8 -t UTF-16BE > "${CASE}/${file}"
  commit_all
  out="$("${root}/scripts/redaction-scan.sh" --repo-root "${CASE}" 2>&1)" || rc=$?
  if [ "${rc}" -ne "${want}" ]; then
    fail "${label} (exit ${rc}, expected ${want})"
    printf '%s\n' "${out}" | head -6 | sed 's/^/       /'
  else
    ok "${label}"
  fi
}

CONFIG_HEAD='title = "t"

[extend]
useDefault = true
'

config_case "a global table header with a trailing comment keeps its paths global" 0 gen/u.txt "${CONFIG_HEAD}
[[allowlists]]  # generated output
paths = ['''^gen/''']"

config_case "a global table header with extra spaces keeps its paths global" 0 gen/u.txt "${CONFIG_HEAD}
[[ allowlists ]]
paths = ['''^gen/''']"

config_case "a rule-scoped path list under a commented header stays scoped to its rule" 1 scoped.txt "${CONFIG_HEAD}
[[allowlists]]
paths = ['''^globalonly\.txt\$''']

[[rules]]  # fixture rule
id = \"home_path\"
description = \"home path\"
regex = '''/Users/[A-Za-z0-9._-]+'''
  [rules.allowlist]  # scoped to this rule
  paths = ['''^scoped\.txt\$''']"

config_case "a rule-scoped path list under a spaced header stays scoped to its rule" 1 scoped.txt "${CONFIG_HEAD}
[[allowlists]]
paths = ['''^globalonly\.txt\$''']

[[ rules ]]
id = \"home_path\"
description = \"home path\"
regex = '''/Users/[A-Za-z0-9._-]+'''
  [ rules.allowlist ]
  paths = ['''^scoped\.txt\$''']"

# --- 5. the range tip check never writes over a file it checks ---------------

new_case
printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/report.json"
printf 'report.json:aws_access_key:1\nreport.json:aws-access-token:1\n' > "${CASE}/.gitleaksignore"
commit_all
check_scan "a fingerprinted finding in a tracked root report.json is exempt (range)" 0 "" "" --range HEAD~1..HEAD
check_scan "a fingerprinted finding in a tracked root report.json is exempt (tracked)" 0 "" ""

new_case
printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/report.json"
printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/view.txt"
printf 'report.json:aws_access_key:1\nreport.json:aws-access-token:1\nview.txt:aws_access_key:1\nview.txt:aws-access-token:1\n' > "${CASE}/.gitleaksignore"
commit_all
check_scan "fingerprinted findings in tracked report.json and view.txt are exempt (range)" 0 "" "" --range HEAD~1..HEAD

new_case
printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/report.json"
commit_all
check_scan "an unfingerprinted finding in a tracked root report.json is still found (range)" 1 aws_access_key report.json --range HEAD~1..HEAD

if [ "${F}" -ne 0 ]; then
  echo "test-redaction-followups: FAIL"
  exit 1
fi
echo "test-redaction-followups: OK"
