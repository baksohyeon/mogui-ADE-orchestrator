#!/usr/bin/env bash
# Test the redaction scan's text views and placeholder allowlist. Each group
# pins one invariant and fails if the piece that makes it true is reverted:
#   1. Every tracked file's text is scanned, whatever its name, extension or
#      first bytes, in tracked mode and in --range mode. gitleaks allowlists
#      paths by name (.bin, .svg, .pdf, package-lock.json) and skips a file
#      whose first bytes look like a known binary (%PDF, MZ, BZh, SQLite); a
#      NUL-prefixed file with an ordinary name is NOT skipped. The text views in
#      scripts/redaction-scan.sh cover the rest, including UTF-16 and a token
#      delimited by control bytes.
#   2. A text-view finding is the file's own finding: reported under the real
#      path, exempted by the same path allowlists and .gitleaksignore
#      fingerprints, in tracked and range mode.
#   3. A placeholder excuses only a whole fake value, never a word elsewhere on
#      the line or inside a key name.
#   4. A file that cannot be read is exit 2, never a clean pass.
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
# A random-looking value for the generic rules.
REAL_VALUE="k9X2mQ7vL4pR8sT1wZ5cB3nY6hJ0fD2a"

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
# line names that file and that rule; no output ever shows a view name.
check_scan() {
  local label="$1" want="$2" rule="$3" file="$4" out rc=0
  shift 4
  out="$("${SCAN}" --repo-root "${CASE}" "$@" 2>&1)" || rc=$?
  if [ "${rc}" -ne "${want}" ]; then
    fail "${label} (exit ${rc}, expected ${want})"
    printf '%s\n' "${out}" | sed 's/^/       /' | head -6
    return
  fi
  if [ -n "${rule}" ] && ! printf '%s\n' "${out}" | grep -F "  ${file}:" | grep -q "\[${rule}\]"; then
    fail "${label} (no ${rule} finding reported under the path ${file})"
    printf '%s\n' "${out}" | sed 's/^/       /' | head -6
    return
  fi
  if printf '%s\n' "${out}" | grep -Eq 'v[12]/[0-9]+\.txt|scan\.txt'; then
    fail "${label} (a text view name reached the output)"
    return
  fi
  ok "${label}"
}

# found_both <label> <rule> <file>: tracked mode and range mode both find it.
found_both() {
  check_scan "${1} (tracked)" 1 "$2" "$3"
  check_scan "${1} (range)" 1 "$2" "$3" --range HEAD~1..HEAD
}

# --- 1. every tracked file's text is scanned ---------------------------------

new_case
printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/plain.txt"
commit_all
found_both "a token alone on a line is found" aws_access_key plain.txt

for name in plain.bin icon.svg package-lock.json doc.pdf archive.zip; do
  new_case
  printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/${name}"
  commit_all
  found_both "a token in a plain-text ${name} is found" aws_access_key "${name}"
done

new_case
printf '%%PDF-1.4\naws = %s\n' "${REAL_KEY}" > "${CASE}/pdfhead.txt"
printf 'MZ\220\0aws = %s\n' "${REAL_KEY}" > "${CASE}/mzhead.txt"
printf 'BZh9aws = %s\n' "${REAL_KEY}" > "${CASE}/bzhead.txt"
printf 'SQLite format 3\0aws = %s\n' "${REAL_KEY}" > "${CASE}/sqlite.txt"
commit_all
for name in pdfhead.txt mzhead.txt bzhead.txt sqlite.txt; do
  found_both "a token in ${name}, whose first bytes look like a binary, is found" aws_access_key "${name}"
done

new_case
printf '\0\0\0\0aws = %s\n' "${REAL_KEY}" > "${CASE}/nul.bin"
printf '\0\0\0\0aws = %s\n' "${REAL_KEY}" > "${CASE}/nul.dat"
commit_all
found_both "a token in a NUL-prefixed .bin is found" aws_access_key nul.bin
found_both "a token in a NUL-prefixed .dat is found" aws_access_key nul.dat

new_case
{ printf '\377\376'; printf 'aws = %s\n' "${REAL_KEY}" | iconv -f UTF-8 -t UTF-16LE; } > "${CASE}/utf16le.txt"
printf 'aws = %s\n' "${REAL_KEY}" | iconv -f UTF-8 -t UTF-16BE > "${CASE}/utf16be.txt"
commit_all
found_both "a token in UTF-16LE with a BOM is found" aws_access_key utf16le.txt
found_both "a token in UTF-16BE without a BOM is found" aws_access_key utf16be.txt

new_case
printf 'name\0%s\0next\n' "HF""-1234" > "${CASE}/glued.bin"
printf 'name\0%s\0next\n' "192.168"".10.20" > "${CASE}/glued-ip.bin"
commit_all
found_both "a ticket id delimited by NUL bytes is found" jira_hf glued.bin
found_both "an address delimited by NUL bytes is found" internal_ip glued-ip.bin

# The reported line is the file's own line.
new_case
printf 'first\nsecond\naws = %s\n' "${REAL_KEY}" > "${CASE}/lines.bin"
commit_all
out="$("${SCAN}" --repo-root "${CASE}" 2>&1)"
if printf '%s\n' "${out}" | grep -q '  lines.bin:3  \[aws_access_key\]'; then
  ok "a view finding is reported on the file's own line"
else
  fail "a view finding was not reported as lines.bin:3"
  printf '%s\n' "${out}" | sed 's/^/       /' | head -6
fi

# --- 2. a view finding is the file's own finding -----------------------------

# The config's path allowlist applies to a finding read from a view, by the
# file's real path. scripts/redaction-allowlist.txt is listed in the global
# `paths`; scripts/other.txt is not.
new_case
mkdir -p "${CASE}/scripts"
printf '\0\0aws = %s\n' "${REAL_KEY}" > "${CASE}/scripts/redaction-allowlist.txt"
printf '\0\0aws = %s\n' "${REAL_KEY}" > "${CASE}/scripts/other.txt"
commit_all
for mode_args in "" "--range HEAD~1..HEAD"; do
  # shellcheck disable=SC2086
  out="$("${SCAN}" --repo-root "${CASE}" ${mode_args} 2>&1)"
  if printf '%s\n' "${out}" | grep -q 'scripts/redaction-allowlist.txt'; then
    fail "a path allowlist did not exempt a view finding (${mode_args:-tracked})"
    printf '%s\n' "${out}" | sed 's/^/       /' | head -6
  elif printf '%s\n' "${out}" | grep -q 'scripts/other.txt'; then
    ok "a path allowlist exempts a view finding in the listed path only (${mode_args:-tracked})"
  else
    fail "the unlisted path scripts/other.txt was not reported (${mode_args:-tracked})"
  fi
done

# A .gitleaksignore fingerprint for the real path exempts a view finding.
new_case
printf 'aws = %s\n' "${REAL_KEY}" > "${CASE}/plain.bin"
printf 'plain.bin:aws_access_key:1\nplain.bin:aws-access-token:1\n' > "${CASE}/.gitleaksignore"
commit_all
check_scan "a fingerprint for the real path exempts a view finding (tracked)" 0 "" ""
check_scan "a fingerprint for the real path exempts a view finding (range)" 0 "" "" --range HEAD~1..HEAD

# The same fingerprint does not exempt a different line.
new_case
printf 'first\naws = %s\n' "${REAL_KEY}" > "${CASE}/plain.bin"
printf 'plain.bin:aws_access_key:1\nplain.bin:aws-access-token:1\n' > "${CASE}/.gitleaksignore"
commit_all
check_scan "a fingerprint for another line does not exempt the finding (tracked)" 1 aws_access_key plain.bin
check_scan "a fingerprint for another line does not exempt the finding (range)" 1 aws_access_key plain.bin --range HEAD~1..HEAD

# --- 3. a placeholder excuses only a whole fake value ------------------------

# The upper-case word is written in two parts so the source audit does not read it as a task marker.
for word in todo xxx dummy TO""DO; do
  new_case
  printf '%s aws = %s\n' "${word}" "${REAL_KEY}" > "${CASE}/word.txt"
  commit_all
  check_scan "a token on a line that says '${word}' is found" 1 aws_access_key word.txt
done

new_case
printf 'dummy_token: %s\n' "${REAL_VALUE}" > "${CASE}/keyname.txt"
commit_all
check_scan "a real value under a key named dummy_token is found" 1 generic-api-key keyname.txt

new_case
printf 'password = "%s"\n' "Changeme2024!x" > "${CASE}/pw.txt"
commit_all
check_scan "a password that merely starts with changeme is found" 1 assignment_secret pw.txt

new_case
printf 'fake_credential = "%s"\n' "${REAL_VALUE}" > "${CASE}/fakekey.txt"
commit_all
check_scan "a real value under a key named fake_credential is found" 1 generic-api-key fakekey.txt

FAKES=(
  "AKIA""IOSFODNN7EXAMPLE"
  "ghp_""exampleexampleexample"
  "xoxb-""example-token-value"
  "sk-ant-""api03-test-fixture-value"
)
for fake in "${FAKES[@]}"; do
  new_case
  printf 'value = %s\n' "${fake}" > "${CASE}/fake.txt"
  commit_all
  check_scan "the whole fake value ${fake:0:12}... is still excused" 0 "" ""
done
for fake in your_api_key changeme replace_me; do
  new_case
  printf 'api_key = "%s"\n' "${fake}" > "${CASE}/fake.txt"
  commit_all
  check_scan "an assignment whose value is exactly ${fake} is still excused" 0 "" ""
done

# --- 4. fail closed ----------------------------------------------------------

new_case
printf 'plain data\n' > "${CASE}/locked.txt"
commit_all
chmod 000 "${CASE}/locked.txt"
check_scan "a tracked file that cannot be read is exit 2" 2 "" ""
chmod 644 "${CASE}/locked.txt"

new_case
printf '\0\0\0\0plain data, nothing secret\n' > "${CASE}/clean.bin"
commit_all
check_scan "a NUL-prefixed file without a token is clean" 0 "" ""

echo "----"
[ "${F}" -eq 0 ] && echo "pass" || echo "fail"
exit "${F}"
