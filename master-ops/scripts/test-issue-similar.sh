#!/bin/bash
# Regression checks for scripts/issue-similar against a stubbed `gh`, so no
# test here ever makes a real network call. Each case plants its own `gh` in
# a scratch bin/ directory and prepends it to PATH (never replaces PATH, so
# python3 and the rest of the toolchain stay reachable), runs the real
# script as a subprocess, and checks stdout/stderr/exit code.
set -eu

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/issue-similar}"
WORK_ROOT="$(mktemp -d)"
trap 'rm -rf "${WORK_ROOT:?}"' EXIT
REPO="acme/widgets"

run_with_stub() {  # gh-body work-dir -- args...
  local gh_body="$1" work="$2"
  shift 2
  # Each setup step is guarded: a silent failure here (an unwritable
  # scratch root, say) must stop the test rather than fall through to running
  # the real gh from PATH, which would break the no-network-call guarantee
  # without a single case noticing.
  mkdir -p "$work/bin" || return 1
  printf '%s\n' "$gh_body" > "$work/bin/gh-body" || return 1
  cat > "$work/bin/gh" <<'GH' || return 1
#!/bin/bash
if [ "$1" = "repo" ] && [ "$2" = "view" ]; then
  echo '{"name":"stub"}'
  exit 0
fi
exec bash "${BASH_SOURCE[0]}-body" "$@"
GH
  chmod +x "$work/bin/gh" || return 1
  # --query-delay 0 last, so it always overrides anything the caller passed
  # (argparse keeps the last value for a repeated flag) and no case here
  # pays the real default pacing delay.
  PATH="$work/bin:$PATH" python3 "$SCRIPT" "$@" --query-delay 0
}

# --- Case: a failed gh call exits 1 and names the reason. ------------------
failed_gh_call_test() (
  set +e
  local work out status
  work="$WORK_ROOT/failed"
  out=$(run_with_stub \
    '#!/bin/bash
echo "stub: network unreachable" >&2
exit 1' \
    "$work" --repo "$REPO" --title "alphaword betaword" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: a failed gh call should exit 1, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"gh search issues failed"*"network unreachable"*) ;;
    *) echo "FAIL: stderr missing the gh failure reason" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : a failed gh call exits 1 and names the reason"
)
failed_gh_call_test || exit 1

# --- Case: an invalid repository is reported before issue search. ---------
repository_validation_test() (
  set +e
  local work out status
  work="$WORK_ROOT/repository-validation"
  mkdir -p "$work/bin" || return 1
  cat > "$work/bin/gh" <<'BIN' || return 1
#!/bin/bash
if [ "$1" = "repo" ] && [ "$2" = "view" ]; then
  echo "stub: repository not found" >&2
  exit 1
fi
echo "stub: issue search should not run" >&2
exit 1
BIN
  chmod +x "$work/bin/gh" || return 1
  out=$(PATH="$work/bin:$PATH" python3 "$SCRIPT" --repo "$REPO" --title "alphaword" --query-delay 0 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: an invalid repository should exit 1, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"gh repo view failed"*"repository not found"*) ;;
    *) echo "FAIL: stderr should name the repository validation failure: $out" >&2; return 1 ;;
  esac
  case "$out" in
    *"issue search should not run"*) echo "FAIL: issue search ran after repository validation failed" >&2; return 1 ;;
  esac
  echo "ok   : an invalid repository is rejected before issue search"
)
repository_validation_test || exit 1

# --- Case: an empty response (gh exits 0, prints nothing) exits 1, never 0.-
empty_response_test() (
  set +e
  local work out status
  work="$WORK_ROOT/empty"
  out=$(run_with_stub \
    '#!/bin/bash
exit 0' \
    "$work" --repo "$REPO" --title "alphaword betaword" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: an empty gh response should exit 1 (never 0), got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"empty response"*) ;;
    *) echo "FAIL: stderr missing the empty-response reason" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : an empty gh response exits 1 (never 0) and names the reason"
)
empty_response_test || exit 1

# --- Case: an unparseable response exits 1, never 0. ------------------------
unparseable_response_test() (
  set +e
  local work out status
  work="$WORK_ROOT/unparseable"
  out=$(run_with_stub \
    '#!/bin/bash
echo "not valid json at all"' \
    "$work" --repo "$REPO" --title "alphaword betaword" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: an unparseable gh response should exit 1 (never 0), got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"unparseable response"*) ;;
    *) echo "FAIL: stderr missing the unparseable-response reason" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : an unparseable gh response exits 1 (never 0) and names the reason"
)
unparseable_response_test || exit 1

# --- Case: one of several queries failing still aborts the whole run, -----
# --- not just drops that query's results (a merge, not best-effort).      --
partial_query_failure_test() (
  set +e
  local work out status
  work="$WORK_ROOT/partial"
  # The title yields two distinct query terms; only the one containing
  # "zzzfailterm" fails, found by inspecting the stub's own last argument
  # rather than call order, so this does not depend on query ordering.
  out=$(run_with_stub \
    '#!/bin/bash
last="${@: -1}"
case "$last" in
  *zzzfailterm*) echo "stub: simulated failure on this term" >&2; exit 7 ;;
  *) echo "[]" ;;
esac' \
    "$work" --repo "$REPO" --title "harmlessalpha zzzfailterm" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: a partial query failure should still exit 1, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"zzzfailterm"*"simulated failure"*) ;;
    *) echo "FAIL: stderr missing the failing query's reason" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : one failing query among several aborts the run instead of silently shrinking the results"
)
partial_query_failure_test || exit 1

# --- Case: a valid empty list ([]) is a legitimate zero-match result, ------
# --- distinct from the "empty response" failure above, and exits 0.       --
no_match_test() (
  set +e
  local work out status
  work="$WORK_ROOT/nomatch"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[]"' \
    "$work" --repo "$REPO" --title "alphaword betaword" 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: a valid empty candidate list should exit 0, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"no candidates found"*) ;;
    *) echo "FAIL: expected the no-candidates message on stdout" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : a valid empty candidate list exits 0, distinct from an empty/unparseable gh response"
)
no_match_test || exit 1

# --- Case: a partial malformed skip is counted and fails the run. -----------
malformed_number_partial_skip_test() (
  set +e
  local work out status
  work="$WORK_ROOT/malformed-number"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": \"42\", \"title\": \"alphaword\", \"state\": \"open\", \"url\": \"https://example.invalid/42\", \"body\": \"\"}, {\"number\": 7, \"title\": \"alphaword\", \"state\": \"open\", \"url\": \"https://example.invalid/7\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "alphaword" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: a partial malformed candidate list should exit 1, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"skipped 1 candidate with malformed issue numbers"*) ;;
    *) echo "FAIL: stderr should count the malformed issue number: $out" >&2; return 1 ;;
  esac
  echo "ok   : a partial malformed skip is counted and fails the run"
)
malformed_number_partial_skip_test || exit 1

# --- Case: issue numbers below one are malformed and fail the run. ----------
number_below_one_test() (
  set +e
  local work out status
  work="$WORK_ROOT/number-below-one"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": 0, \"title\": \"alphaword\", \"state\": \"open\", \"url\": \"https://example.invalid/0\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "alphaword" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || { echo "FAIL: an issue number below one should exit 1, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"skipped 1 candidate with malformed issue numbers"*) ;;
    *) echo "FAIL: stderr should count the issue number below one: $out" >&2; return 1 ;;
  esac
  echo "ok   : issue numbers below one are malformed and fail the run"
)
number_below_one_test || exit 1

# --- Case: a strong match (score above threshold) exits 3. -----------------
strong_match_test() (
  set +e
  local work out status
  work="$WORK_ROOT/strong"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": 42, \"title\": \"zzzalpha zzzbeta zzzgamma reported again\", \"state\": \"open\", \"url\": \"https://example.invalid/42\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "zzzalpha zzzbeta zzzgamma" 2>&1)
  status=$?
  [ "$status" -eq 3 ] || { echo "FAIL: a strong match should exit 3, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"#42"*"score=3"*) ;;
    *) echo "FAIL: stdout missing the matched candidate and its score" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : three shared distinctive words clear the threshold and exit 3"
)
strong_match_test || exit 1

# --- Case: --exclude drops the named issue number from candidates, the ----
# --- mechanism the weekly sweep needs to avoid every issue matching itself.-
# The candidate clears the threshold on its own (three shared words, like
# strong_match_test above), so --exclude has to visibly flip exit 3 -> 0,
# not just remove a candidate that was never going to change the exit code.
exclude_drops_self_match_test() (
  set +e
  local work out status
  work="$WORK_ROOT/exclude"
  local gh_stub='#!/bin/bash
echo "[{\"number\": 99, \"title\": \"alphaword betaword gammaword also appears here\", \"state\": \"open\", \"url\": \"https://example.invalid/99\", \"body\": \"\"}]"'
  out=$(run_with_stub "$gh_stub" "$work" --repo "$REPO" --title "alphaword betaword gammaword" 2>&1)
  status=$?
  [ "$status" -eq 3 ] || { echo "FAIL: three shared words should clear the threshold without --exclude, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"#99"*) ;;
    *) echo "FAIL: candidate #99 should be listed without --exclude" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  local work2
  work2="$WORK_ROOT/exclude2"
  out=$(run_with_stub "$gh_stub" "$work2" --repo "$REPO" --title "alphaword betaword gammaword" --exclude 99 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: excluding the only (otherwise threshold-clearing) candidate should exit 0, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"#99"*) echo "FAIL: --exclude 99 should have dropped candidate #99" >&2; printf '%s\n' "$out" >&2; return 1 ;;
    *"no candidates found"*) ;;
    *) echo "FAIL: expected the no-candidates message once #99 is excluded" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : --exclude visibly flips exit 3 -> 0 for a candidate that would otherwise clear the threshold"
)
exclude_drops_self_match_test || exit 1

# --- Case: a title's own words outrank longer, generic body filler, so a ---
# --- --body-file does not crowd the title's words out of the bounded slice.-
body_does_not_crowd_out_title_words_test() (
  set +e
  local work out status
  work="$WORK_ROOT/bodycrowd"
  mkdir -p "$work"
  printf '%s' 'stepstoreproduceissue reproduceenvironment verboselogsattached screenshotattached' > "$work/body.txt"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": 11, \"title\": \"login fails safari\", \"state\": \"open\", \"url\": \"https://example.invalid/11\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "login fails safari" --body-file "$work/body.txt" --max-words 4 2>&1)
  status=$?
  [ "$status" -eq 3 ] || { echo "FAIL: the title's own 3 words should clear the threshold despite a longer body, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"#11"*"score=3"*) ;;
    *) echo "FAIL: stdout missing candidate #11 at score=3" >&2; printf '%s\n' "$out" >&2; return 1 ;;
  esac
  echo "ok   : title words are kept ahead of longer generic body words inside the bounded word slice"
)
body_does_not_crowd_out_title_words_test || exit 1

# --- Case: a title that is nothing but stopwords still yields real -------
# --- search/score terms instead of silently matching nothing.             --
stopword_only_title_fallback_test() (
  set +e
  local work out status
  work="$WORK_ROOT/stopword"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": 21, \"title\": \"the and is\", \"state\": \"open\", \"url\": \"https://example.invalid/21\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "the and is" --json 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: unexpected exit $status for a stopword-only title" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *'"words": []'*) echo "FAIL: a stopword-only title should still fall back to some query/score terms, not an empty word list" >&2; printf '%s\n' "$out" >&2; return 1 ;;
    *'"score": 2'*) ;;
    *) echo "FAIL: an exact stopword-only duplicate ('and' and 'the', 'is' is below the 3-char minimum) should score exactly 2: $out" >&2; return 1 ;;
  esac
  echo "ok   : a stopword-only title falls back to real terms and scores an exact duplicate above 0"
)
stopword_only_title_fallback_test || exit 1

# --- Case: a non-ASCII (Korean) title is not dropped by the ASCII-only -----
# --- word regex and scores an exact duplicate above 0.                     --
non_ascii_title_fallback_test() (
  set +e
  local work out status
  work="$WORK_ROOT/nonascii"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": 22, \"title\": \"이슈 제목이 한글로만 되어 있을 때\", \"state\": \"open\", \"url\": \"https://example.invalid/22\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "이슈 제목이 한글로만 되어 있을 때" --json 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: unexpected exit $status for a Korean title" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *'"words": []'*) echo "FAIL: a Korean title should still yield words, not an empty list" >&2; printf '%s\n' "$out" >&2; return 1 ;;
    *'"score": 2'*) ;;
    *) echo "FAIL: an exact Korean-title duplicate should score exactly 2 (two >=3-char words): $out" >&2; return 1 ;;
  esac
  echo "ok   : a non-ASCII title yields real words and scores its own exact duplicate above 0"
)
non_ascii_title_fallback_test || exit 1

# --- Case: the gh invocation itself carries --repo, --state, and a bare ----
# --- -- separator ahead of the query, so a regression dropping one of      --
# --- these would be caught even though every other case only checks the   --
# --- final exit code and printed candidates.                              --
gh_invocation_shape_test() (
  set +e
  local work out status
  work="$WORK_ROOT/ghshape"
  mkdir -p "$work/bin" || return 1
  cat > "$work/bin/gh" <<'BIN' || return 1
#!/bin/bash
if [ "$1" = "repo" ] && [ "$2" = "view" ]; then
  echo '{"name":"stub"}'
  exit 0
fi
printf '%s\n' "$*" >> "$MOGUI_TEST_ARGV_LOG"
echo "[]"
BIN
  chmod +x "$work/bin/gh" || return 1
  out=$(cd "$work" && MOGUI_TEST_ARGV_LOG="$work/argv.log" PATH="$work/bin:$PATH" \
        python3 "$SCRIPT" --repo "$REPO" --title "alphaword" --query-delay 0 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: unexpected exit $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  [ -f "$work/argv.log" ] || { echo "FAIL: gh was never invoked" >&2; return 1; }
  local logged
  logged=$(cat "$work/argv.log")
  case "$logged" in
    *"search issues --repo $REPO"*) ;;
    *) echo "FAIL: gh argv missing 'search issues --repo $REPO': $logged" >&2; return 1 ;;
  esac
  case "$logged" in
    *"--state open"*) ;;
    *) echo "FAIL: gh argv missing '--state open': $logged" >&2; return 1 ;;
  esac
  case "$logged" in
    *" -- alphaword"*) ;;
    *) echo "FAIL: gh argv missing a bare -- ahead of the query: $logged" >&2; return 1 ;;
  esac
  echo "ok   : the gh invocation carries --repo, --state open, and a bare -- ahead of the query"
)
gh_invocation_shape_test || exit 1

# --- Case: a short common slash-phrase or a date is not mistaken for a ----
# --- path/script-name term (that weight alone is enough to clear the      --
# --- threshold, so a false positive here is an expensive one).            --
short_slash_phrase_is_not_a_path_test() (
  set +e
  local work out status
  work="$WORK_ROOT/notpath"
  out=$(run_with_stub \
    '#!/bin/bash
echo "[{\"number\": 55, \"title\": \"fixed on 2026/11/17, read/write and/or CI/CD either way\", \"state\": \"open\", \"url\": \"https://example.invalid/55\", \"body\": \"\"}]"' \
    "$work" --repo "$REPO" --title "a bug happened on 2026/11/17, filed under and/or CI/CD" --json 2>&1)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: a date and short slash-phrases alone should not clear the threshold, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *'"code_terms": []'*) ;;
    *) echo "FAIL: 2026/11/17, and/or, and CI/CD should all be rejected as code terms: $out" >&2; return 1 ;;
  esac
  echo "ok   : a date and a short common slash-phrase are not mistaken for a path/script-name term"
)
short_slash_phrase_is_not_a_path_test || exit 1

# --- Case: a negative, NaN, or infinite --query-delay is a usage error, ---
# --- not an uncaught exception from time.sleep.                           --
invalid_query_delay_is_a_usage_error_test() (
  set +e
  local work out status
  work="$WORK_ROOT/baddelay"
  # Not run_with_stub: it always appends --query-delay 0 last, which would
  # override the very bad value under test (argparse keeps the last of a
  # repeated flag). Stubbed by hand instead, same as every other case: the
  # usage check must reject this before any gh call, never after.
  mkdir -p "$work/bin" || return 1
  cat > "$work/bin/gh" <<'BIN' || return 1
#!/bin/bash
echo "stub: gh should never be invoked for a usage error" >&2
exit 1
BIN
  chmod +x "$work/bin/gh" || return 1
  for bad in -1 nan inf; do
    out=$(PATH="$work/bin:$PATH" python3 "$SCRIPT" --repo "$REPO" --title "alphaword" --query-delay "$bad" 2>&1)
    status=$?
    [ "$status" -eq 2 ] || { echo "FAIL: --query-delay $bad should be a usage error (exit 2), got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
    case "$out" in
      *"--query-delay must be"*) ;;
      *) echo "FAIL: --query-delay $bad should name the bad flag, not raise: $out" >&2; return 1 ;;
    esac
  done
  echo "ok   : a negative, NaN, or infinite --query-delay is a clean usage error, not an uncaught exception"
)
invalid_query_delay_is_a_usage_error_test || exit 1

# --- Case: negative --max-words or --max-code-terms is a usage error, not --
# --- a negative Python slice that silently keeps nearly every term.        --
negative_term_limits_are_a_usage_error_test() (
  set +e
  local work out status
  work="$WORK_ROOT/negterms"
  # A stub that errors loudly if ever reached, same as every other case:
  # the usage check must reject both flags before any gh call, never after.
  local gh_stub='#!/bin/bash
echo "stub: gh should never be invoked for a usage error" >&2
exit 1'
  out=$(run_with_stub "$gh_stub" "$work" --repo "$REPO" --title "alphaword" --max-words -1 2>&1)
  status=$?
  [ "$status" -eq 2 ] || { echo "FAIL: --max-words -1 should be a usage error (exit 2), got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"--max-words must be"*) ;;
    *) echo "FAIL: --max-words -1 should name the bad flag, not slice with it: $out" >&2; return 1 ;;
  esac
  out=$(run_with_stub "$gh_stub" "$work" --repo "$REPO" --title "alphaword" --max-code-terms -1 2>&1)
  status=$?
  [ "$status" -eq 2 ] || { echo "FAIL: --max-code-terms -1 should be a usage error (exit 2), got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  case "$out" in
    *"--max-code-terms must be"*) ;;
    *) echo "FAIL: --max-code-terms -1 should name the bad flag, not slice with it: $out" >&2; return 1 ;;
  esac
  echo "ok   : a negative --max-words or --max-code-terms is a clean usage error, not a silent full scan"
)
negative_term_limits_are_a_usage_error_test || exit 1

# --- Case: zero-valued result limits are usage errors, never an empty scan. -
zero_result_limits_are_a_usage_error_test() (
  set +e
  local work out status flag
  work="$WORK_ROOT/zero-limits"
  mkdir -p "$work/bin"
  cat >"$work/bin/gh" <<'BIN'
#!/bin/bash
echo "stub: gh should never be invoked for a usage error" >&2
exit 1
BIN
  chmod +x "$work/bin/gh"
  for flag in --limit --max-words --max-code-terms; do
    out=$(PATH="$work/bin:$PATH" python3 "$SCRIPT" --repo "$REPO" --title "alphaword" "$flag" 0 2>&1)
    status=$?
    [ "$status" -eq 2 ] || { echo "FAIL: $flag 0 should exit 2, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
    case "$out" in
      *"$flag must be"*) ;;
      *) echo "FAIL: $flag 0 should name the invalid flag: $out" >&2; return 1 ;;
    esac
  done
  echo "ok   : zero --limit, --max-words, and --max-code-terms values are usage errors"
)
zero_result_limits_are_a_usage_error_test || exit 1

# --- Case: a backtick term shaped like a GitHub search qualifier -----------
# --- (label:wontfix) is never sent to gh as a query term, but still        --
# --- scores normally against the fetched candidate's own text.            --
qualifier_like_term_not_sent_to_gh_test() (
  set +e
  local work out status
  work="$WORK_ROOT/qualifier"
  mkdir -p "$work/bin" || return 1
  cat > "$work/bin/gh" <<'BIN' || return 1
#!/bin/bash
if [ "$1" = "repo" ] && [ "$2" = "view" ]; then
  echo '{"name":"stub"}'
  exit 0
fi
printf '%s\n' "$*" >> "$MOGUI_TEST_ARGV_LOG"
echo "[{\"number\": 77, \"title\": \"alphaword seen with label:wontfix in its body\", \"state\": \"open\", \"url\": \"https://example.invalid/77\", \"body\": \"\"}]"
BIN
  chmod +x "$work/bin/gh" || return 1
  out=$(cd "$work" && MOGUI_TEST_ARGV_LOG="$work/argv.log" PATH="$work/bin:$PATH" \
        python3 "$SCRIPT" --repo "$REPO" --title 'alphaword `label:wontfix`' --query-delay 0 --json 2>&1)
  status=$?
  [ "$status" -eq 3 ] || { echo "FAIL: the word plus the qualifier-shaped term should still clear the threshold, got $status" >&2; printf '%s\n' "$out" >&2; return 1; }
  [ -f "$work/argv.log" ] || { echo "FAIL: gh was never invoked" >&2; return 1; }
  if grep -q "label:wontfix" "$work/argv.log"; then
    echo "FAIL: label:wontfix reached a gh invocation; it must stay out of the query, only scored locally" >&2
    cat "$work/argv.log" >&2
    return 1
  fi
  case "$out" in
    *'"label:wontfix"'*) ;;
    *) echo "FAIL: label:wontfix should still appear as a matched scoring term: $out" >&2; return 1 ;;
  esac
  echo "ok   : a qualifier-shaped backtick term never reaches a gh query, but still scores locally"
)
qualifier_like_term_not_sent_to_gh_test || exit 1

# --- Case: is_gh_qualifier_like's own edge cases, unit-level: a qualifier --
# --- in a multi-word term's first token, a negated qualifier, and a URL  --
# --- that must NOT be mistaken for one.                                   --
qualifier_detection_edge_cases_test() (
  set +e
  local out status
  out=$(python3 - "$SCRIPT" <<'PY'
import importlib.machinery
import importlib.util
import sys

script_path = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("issue_similar", script_path)
spec = importlib.util.spec_from_loader("issue_similar", loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)

cases = [
    ("label:bug fix", True),       # qualifier in the first token of a multi-word term
    ("-label:wontfix", True),      # negated qualifier
    ("https://example.com", False),   # URL, must not be filtered out
    ("http://x.example/y", False),    # URL, must not be filtered out
    ("scripts/issue-similar", False),  # ordinary path, no colon at all
]
failures = [
    f"{term!r}: expected {expected}, got {module.is_gh_qualifier_like(term)}"
    for term, expected in cases
    if module.is_gh_qualifier_like(term) != expected
]
if failures:
    print("\n".join(failures))
    raise SystemExit(1)
PY
)
  status=$?
  [ "$status" -eq 0 ] || { echo "FAIL: is_gh_qualifier_like edge cases:" >&2; printf '%s\n' "$out" >&2; return 1; }
  echo "ok   : is_gh_qualifier_like catches a qualifier in a multi-word term and a negated qualifier, and spares URLs"
)
qualifier_detection_edge_cases_test || exit 1

echo "issue-similar regression tests passed"
