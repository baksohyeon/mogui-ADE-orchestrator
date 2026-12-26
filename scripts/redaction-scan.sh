#!/usr/bin/env bash
# redaction-scan.sh — fail-closed pre-push / CI scan for secrets and internal identifiers.
#
# gitleaks is the matching engine. This script is what gitleaks does not do: scope
# the scan to tracked content, scan commit messages, translate the organization
# rules file into a gitleaks config, and state what was covered.
#
# Usage:
#   scripts/redaction-scan.sh                 # all tracked files (default)
#   scripts/redaction-scan.sh --staged        # index / staged only
#   scripts/redaction-scan.sh --range A..B    # files changed in a range, and those commits' messages
#   scripts/redaction-scan.sh --history REV   # every commit reachable from REV, root included, and their messages
#   scripts/redaction-scan.sh --range A..B --allow-large  # (or --history REV --allow-large) proceed past the size limit
#   scripts/redaction-scan.sh --commit-messages A..B   # message scan in any mode
#   scripts/redaction-scan.sh --repo-root PATH         # scan PATH's repository instead of this one
#   REDACTION_REPO_ROOT=PATH scripts/redaction-scan.sh # same, when a flag cannot be passed
#   REDACTION_MAX_RANGE_BYTES=BYTES                  # override the 1 GiB range preflight limit
#   REDACTION_ALLOW_LARGE=1                          # continue an oversized --range or --history scan
#   REDACTION_DISABLE_PRIORITY=1                     # keep the engine at normal priority
#   An empty REDACTION_REPO_ROOT is treated as unset (today's behaviour); an empty
#   or missing --repo-root operand is a usage error (exit 2).
#   scripts/redaction-scan.sh --help
#
# Exit: 0 clean, 1 findings, 2 cannot decide (missing tool, missing required rules, usage),
#       3 range exceeds REDACTION_MAX_RANGE_BYTES (use --allow-large)
#
# Organization-specific rules (REDACTION_EXTRA_PATTERNS)
#   Real company, product, and personal identifiers are deliberately not committed
#   here: this repository is public, so committing them would publish what they
#   protect. Supply them per checkout, one rule per line:
#
#     id|description|regex
#
#   Blank lines and lines beginning with # are skipped. Only the first two pipes
#   separate fields, so a regex may contain a pipe. Every regex must compile.
#   When REDACTION_EXTRA_PATTERNS is unset or empty, the loader checks the
#   workspace-root .redaction-extra.txt first, then ~/.config/redaction-extra.txt.
#   REDACTION_WORKSPACE_ROOT overrides the detected workspace root when a host's
#   checkout layout cannot expose its main checkout location.
#   REDACTION_PROFILE accepts internal or export and defaults to export; internal
#   skips workspace_ rules and counts them as export-only-skipped. A non-empty
#   value outside those choices exits 2.
#   With REDACTION_REQUIRE_EXTRA=1, a missing or empty file exits 2 instead of
#   scanning with generic rules only.
#
# Exemptions use gitleaks' own mechanisms: a .gitleaksignore fingerprint for one
# finding, or config/gitleaks.toml for a whole class.
set -euo pipefail

# Inherited GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_COMMON_DIR,
# GIT_OBJECT_DIRECTORY, or GIT_ALTERNATE_OBJECT_DIRECTORIES would make every git
# call below use the caller's repository, or its object store, instead of the
# resolved target's.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BASE_CONFIG="${REPO_ROOT}/config/gitleaks.toml"
LEGACY_ALLOWLIST="${REDACTION_ALLOWLIST:-${SCRIPT_DIR}/redaction-allowlist.txt}"
MODE="tracked"
RANGE=""
HISTORY_MODE=0
RANGE_SELECTED=0
RANGE_CONFLICT_MESSAGE="redaction-scan: --range and --history cannot be combined or repeated"
RANGE_BASE=""
RANGE_RIGHT=""
RANGE_TIP=""
RANGE_DIFF_MERGES="--diff-merges=first-parent"
COMMIT_RANGE=""
VERBOSE=0
REQUIRE_EXTRA="${REDACTION_REQUIRE_EXTRA:-0}"
DEFAULT_MAX_RANGE_BYTES=1073741824
MAX_RANGE_BYTES="${REDACTION_MAX_RANGE_BYTES:-${DEFAULT_MAX_RANGE_BYTES}}"
ALLOW_LARGE="${REDACTION_ALLOW_LARGE:-0}"
ALLOW_LARGE_FLAG=0
TARGET_ROOT_INPUT="${REDACTION_REPO_ROOT:-}"
COMMIT_MESSAGES_SCANNED="not-scanned"
EXTRA_RULE_COUNT=0
EXTRA_UNUSABLE=0
EXTRA_CONSIDERED=0
EXTRA_EXPORT_ONLY_SKIPPED=0
EXTRA_SOURCE="none"
REDACTION_PROFILE="${REDACTION_PROFILE:-export}"
case "${REDACTION_PROFILE}" in
  internal|export) ;;
  *)
    echo "redaction-scan: REDACTION_PROFILE must be internal or export (received: ${REDACTION_PROFILE})" >&2
    exit 2
    ;;
esac

resolve_user_path() {
  local value="$1"
  local invocation_pwd="$2"
  case "${value}" in
    "~") printf '%s\n' "${HOME:-}" ;;
    "~/"*) printf '%s/%s\n' "${HOME:-}" "${value#\~/}" ;;
    /*) printf '%s\n' "${value}" ;;
    *) printf '%s/%s\n' "${invocation_pwd}" "${value}" ;;
  esac
}

resolve_workspace_root() {
  local target_root="$1"
  local invocation_pwd="$2"
  local common_dir
  local main_checkout
  if [[ -n "${REDACTION_WORKSPACE_ROOT:-}" ]]; then
    resolve_user_path "${REDACTION_WORKSPACE_ROOT}" "${invocation_pwd}"
  elif common_dir="$(git -C "${target_root}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
    && [[ -n "${common_dir}" ]]; then
    main_checkout="$(dirname "${common_dir}")"
    printf '%s\n' "$(dirname "${main_checkout}")"
  else
    printf '%s\n' "$(dirname "${target_root}")"
  fi
}

usage() {
  sed -n '2,47p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --staged) MODE="staged"; shift ;;
    --range)
      if [[ "${RANGE_SELECTED}" == "1" ]]; then
        echo "${RANGE_CONFLICT_MESSAGE}" >&2
        exit 2
      fi
      RANGE_SELECTED=1
      MODE="range"
      RANGE="${2:-}"
      if [[ -z "${RANGE}" || "${RANGE}" != *..* ]]; then
        echo "redaction-scan: --range requires A..B" >&2
        exit 2
      fi
      shift 2
      ;;
    --history)
      if [[ "${RANGE_SELECTED}" == "1" ]]; then
        echo "${RANGE_CONFLICT_MESSAGE}" >&2
        exit 2
      fi
      RANGE_SELECTED=1
      MODE="range"
      HISTORY_MODE=1
      RANGE="${2:-}"
      if [[ -z "${RANGE}" || "${RANGE}" == *..* || "${RANGE}" == ^* || "${RANGE}" == -* ]]; then
        echo "redaction-scan: --history requires one revision, not a range or an exclusion" >&2
        exit 2
      fi
      shift 2
      ;;
    --allow-large) ALLOW_LARGE_FLAG=1; shift ;;
    --commit-messages)
      COMMIT_RANGE="${2:-}"
      if [[ -z "${COMMIT_RANGE}" ]]; then
        echo "redaction-scan: --commit-messages requires a git range" >&2
        exit 2
      fi
      shift 2
      ;;
    --allowlist)
      LEGACY_ALLOWLIST="${2:-}"
      shift 2
      ;;
    --repo-root)
      if [[ -z "${2:-}" ]]; then
        echo "redaction-scan: --repo-root requires a path" >&2
        exit 2
      fi
      TARGET_ROOT_INPUT="${2}"
      shift 2
      ;;
    --require-extra) REQUIRE_EXTRA=1; shift ;;
    -v|--verbose) VERBOSE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "redaction-scan: unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ "${ALLOW_LARGE_FLAG}" == "1" && "${MODE}" != "range" ]]; then
  echo "redaction-scan: --allow-large requires --range or --history" >&2
  exit 2
fi

# The target to scan: this script's own repository unless told otherwise. The
# gitleaks config (config/gitleaks.toml) stays anchored to REPO_ROOT, since that
# is the scanner's own policy and the target cannot be expected to carry it.
TARGET_ROOT="${REPO_ROOT}"
if [[ -n "${TARGET_ROOT_INPUT}" ]]; then
  if ! TARGET_ROOT="$(git -C "${TARGET_ROOT_INPUT}" rev-parse --show-toplevel 2>/dev/null)"; then
    echo "redaction-scan: --repo-root (or REDACTION_REPO_ROOT) is not inside a git work tree: ${TARGET_ROOT_INPUT}" >&2
    exit 2
  fi
fi

INVOCATION_PWD="${PWD}"
WORKSPACE_ROOT="$(resolve_workspace_root "${TARGET_ROOT}" "${INVOCATION_PWD}")"
WORKSPACE_EXTRA="${WORKSPACE_ROOT}/.redaction-extra.txt"
LEGACY_EXTRA="${HOME:-}/.config/redaction-extra.txt"
if [[ -n "${REDACTION_EXTRA_PATTERNS:-}" ]]; then
  EXTRA_SOURCE="env"
elif [[ -f "${WORKSPACE_EXTRA}" ]]; then
  REDACTION_EXTRA_PATTERNS="${WORKSPACE_EXTRA}"
  EXTRA_SOURCE="workspace-root"
elif [[ -f "${LEGACY_EXTRA}" ]]; then
  REDACTION_EXTRA_PATTERNS="${LEGACY_EXTRA}"
  EXTRA_SOURCE="legacy-home"
else
  REDACTION_EXTRA_PATTERNS=""
fi

# A relative REDACTION_EXTRA_PATTERNS, --allowlist, or REDACTION_PYTHON value
# is what the caller typed at the invocation directory, not at REPO_ROOT or
# TARGET_ROOT: resolve all three before the cd below changes what a relative
# path would mean. A REDACTION_PYTHON with no slash is a bare command name
# (for example python3.11) and stays as-is so it keeps resolving through PATH.
if [[ -n "${REDACTION_EXTRA_PATTERNS:-}" && "${REDACTION_EXTRA_PATTERNS}" != /* ]]; then
  REDACTION_EXTRA_PATTERNS="$(resolve_user_path "${REDACTION_EXTRA_PATTERNS}" "${INVOCATION_PWD}")"
fi
if [[ "${LEGACY_ALLOWLIST}" != /* ]]; then
  LEGACY_ALLOWLIST="${INVOCATION_PWD}/${LEGACY_ALLOWLIST}"
fi
if [[ -n "${REDACTION_PYTHON:-}" && "${REDACTION_PYTHON}" == */* && "${REDACTION_PYTHON}" != /* ]]; then
  REDACTION_PYTHON="${INVOCATION_PWD}/${REDACTION_PYTHON}"
fi
cd "${TARGET_ROOT}"

# Resolve gitleaks once to a real executable. A mise shim resolves the global
# mise config and can spawn rustup before it execs, which stalls a scan for
# minutes on a loaded host, so PATH entries under a mise shims directory are
# skipped; if only a shim exists, ask mise for the real binary. Every engine
# call (shell and Python) goes through the wrapper, which swaps the name
# "gitleaks" for this one path.
resolve_gitleaks() {
  local dir candidate found
  local -a path_dirs
  IFS=: read -r -a path_dirs <<< "${PATH}"
  for dir in "${path_dirs[@]}"; do
    # An empty entry means the current directory; a relative one resolves
    # against it, as command -v did.
    if [[ -z "${dir}" ]]; then
      dir="${PWD}"
    elif [[ "${dir}" != /* ]]; then
      dir="$(cd -- "${dir}" 2>/dev/null && pwd -P)" || continue
    fi
    [[ "${dir}" != */mise/shims && "${dir}" != */mise/shims/* ]] || continue
    candidate="${dir}/gitleaks"
    if [[ -f "${candidate}" && -x "${candidate}" ]]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done
  if command -v mise >/dev/null 2>&1; then
    found="$(mise which gitleaks 2>/dev/null)" || found=""
    if [[ "${found}" == /* && "${found}" != */mise/shims/* && -x "${found}" ]]; then
      printf '%s\n' "${found}"
      return 0
    fi
  fi
  return 1
}
if ! REDACTION_GITLEAKS_BIN="$(resolve_gitleaks)"; then
  echo "redaction-scan: FAIL — gitleaks is not on PATH; install it (brew install gitleaks) or see https://gitleaks.io" >&2
  exit 2
fi
export REDACTION_GITLEAKS_BIN

# Resolve one interpreter for every heredoc call below. REDACTION_PYTHON lets
# a caller that already knows which interpreter to use say so (a relative path
# in it was already anchored to the invocation directory above). Absent an
# override, fall back to python3, unless that name -- or the python fallback
# -- resolves under WindowsApps, which opens an installer prompt instead of
# running; the match is case-insensitive because Windows paths are.
PYTHON="${REDACTION_PYTHON:-}"
if [[ -z "${PYTHON}" ]]; then
  PYTHON="python3"
  if command -v python3 >/dev/null 2>&1; then
    case "$(command -v python3)" in
      */[Ww][Ii][Nn][Dd][Oo][Ww][Ss][Aa][Pp][Pp][Ss]/python3*)
        PYTHON="python"
        if command -v python >/dev/null 2>&1; then
          case "$(command -v python)" in
            */[Ww][Ii][Nn][Dd][Oo][Ww][Ss][Aa][Pp][Pp][Ss]/python*) PYTHON="" ;;
          esac
        fi
        ;;
    esac
  else
    PYTHON="python"
  fi
fi
if [[ -z "${PYTHON}" ]]; then
  echo "redaction-scan: FAIL - no usable python3 is on PATH (python3 and python both resolve under WindowsApps); install Python 3 or set REDACTION_PYTHON" >&2
  exit 2
fi
if ! command -v "${PYTHON}" >/dev/null 2>&1; then
  echo "redaction-scan: FAIL - ${PYTHON} is not on PATH (python3, or REDACTION_PYTHON); install Python 3 (e.g. brew install python or apt install python3)" >&2
  exit 2
fi
if ! "${PYTHON}" -I -c 'import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1; then
  echo "redaction-scan: FAIL - could not decide: ${PYTHON} did not run a basic Python 3 check" >&2
  exit 2
fi

if [[ ! -f "${BASE_CONFIG}" ]]; then
  echo "redaction-scan: FAIL — missing ${BASE_CONFIG}" >&2
  exit 2
fi

# The previous allowlist format is no longer interpreted. Refuse loudly rather
# than ignore it: an installation whose exemptions stopped applying should hear it
# from the gate, not discover it when a finding it had accepted comes back.
if [[ -f "${LEGACY_ALLOWLIST}" ]] \
  && grep -qvE '^[[:space:]]*(#|$)' "${LEGACY_ALLOWLIST}" 2>/dev/null; then
  echo "redaction-scan: FAIL — ${LEGACY_ALLOWLIST} has entries in the retired format." >&2
  echo "redaction-scan: migrate each to a .gitleaksignore fingerprint, or to an allowlist in config/gitleaks.toml, then empty this file." >&2
  exit 2
fi

list_scan_files() {
  case "${MODE}" in
    tracked) git ls-files -z ;;
    staged)  git diff --cached --name-only -z --diff-filter=ACMRT ;;
    # History mode has no base to diff against: the commit-aware scans cover
    # every commit, root included, so there is no separate tip file list.
    range)
      [[ "${HISTORY_MODE}" == "1" ]] \
        || git diff --no-renames --name-only -z --diff-filter=ACMRT "${RANGE}" ;;
  esac
}

# A range endpoint that cannot resolve is not an empty range. Git can print a
# fatal to stderr while returning no commits, which must never read as clean.
# A range that cannot be enumerated is exit 2 with a named reason.
if [[ -n "${RANGE}" ]] && ! git rev-list --max-count=0 "${RANGE}" >/dev/null 2>&1; then
  echo "redaction-scan: FAIL — range does not resolve in this repository: ${RANGE}" >&2
  exit 2
fi
if [[ "${MODE}" == "range" ]]; then
  if [[ "${HISTORY_MODE}" == "1" ]]; then
    # Every commit reachable from the tip, root included. No base: the merge
    # commit base diff and the base evidence lookup stay off (RANGE_BASE empty).
    RANGE_RIGHT="${RANGE}"
  elif [[ "${RANGE}" == *...* ]]; then
    RANGE_LEFT="${RANGE%%...*}"
    RANGE_RIGHT="${RANGE#*...}"
    if [[ -z "${RANGE_LEFT}" || -z "${RANGE_RIGHT}" ]] \
      || ! RANGE_BASE="$(git merge-base "${RANGE_LEFT}" "${RANGE_RIGHT}" 2>/dev/null)" \
      || [[ -z "${RANGE_BASE}" ]]; then
      echo "redaction-scan: FAIL — could not resolve the merge base for range ${RANGE}" >&2
      exit 2
    fi
  else
    RANGE_LEFT="${RANGE%%..*}"
    RANGE_RIGHT="${RANGE#*..}"
    [[ -z "${RANGE_RIGHT}" ]] && RANGE_RIGHT="HEAD"
    if [[ -z "${RANGE_LEFT}" ]]; then
      echo "redaction-scan: FAIL — could not resolve the base revision for range ${RANGE}" >&2
      exit 2
    fi
    if ! RANGE_BASE="$(git rev-parse --verify "${RANGE_LEFT}^{commit}" 2>/dev/null)" \
      || [[ -z "${RANGE_BASE}" ]]; then
      echo "redaction-scan: FAIL — could not resolve the base revision for range ${RANGE}" >&2
      exit 2
    fi
  fi
  if ! RANGE_TIP="$(git rev-parse --verify "${RANGE_RIGHT}^{commit}" 2>/dev/null)" \
    || [[ -z "${RANGE_TIP}" ]]; then
    echo "redaction-scan: FAIL — could not resolve the tip revision for range ${RANGE}" >&2
    exit 2
  fi

  if [[ ! "${MAX_RANGE_BYTES}" =~ ^[0-9]+$ ]]; then
    echo "redaction-scan: FAIL — REDACTION_MAX_RANGE_BYTES must be a non-negative integer (received: ${MAX_RANGE_BYTES})" >&2
    exit 2
  fi
  if [[ "${ALLOW_LARGE}" != "0" && "${ALLOW_LARGE}" != "1" ]]; then
    echo "redaction-scan: FAIL — REDACTION_ALLOW_LARGE must be 0 or 1 in --range mode (received: ${ALLOW_LARGE})" >&2
    exit 2
  fi
  if [[ "${ALLOW_LARGE_FLAG}" == "1" ]]; then
    ALLOW_LARGE="1"
  fi

  RANGE_STATS="$("${PYTHON}" -I - "${RANGE}" "${RANGE_DIFF_MERGES}" "${MAX_RANGE_BYTES}" <<'PY'
import subprocess
import sys

range_spec, diff_merges, limit = sys.argv[1:]
ENUMERATION_ERROR = "could not enumerate range"
GITLINK_MODE = "160000"
ZERO_OID = "0" * 40
ZERO_MODE = "000000"
raw_log = subprocess.run(
    ["git", "log", "--raw", "--root", "--no-renames", "--no-abbrev", "-z", "--format=", diff_merges, range_spec],
    capture_output=True,
    check=False,
)
if raw_log.returncode != 0:
    detail = raw_log.stderr.decode("utf-8", errors="replace").strip()
    print(f"{ENUMERATION_ERROR}{(': ' + detail) if detail else ''}", file=sys.stderr)
    raise SystemExit(1)

raw_parts = raw_log.stdout.split(b"\0")
if raw_parts and raw_parts[-1] == b"":
    raw_parts.pop()
if len(raw_parts) % 2:
    print("could not parse range raw diff output", file=sys.stderr)
    raise SystemExit(1)
regular_paths = set()
blob_oids = set()
blob_paths = {}
for index in range(0, len(raw_parts), 2):
    try:
        fields = raw_parts[index].strip().decode("utf-8").split()
        path = raw_parts[index + 1].decode("utf-8")
        old_mode, new_mode = fields[0].lstrip(":"), fields[1]
        old_oid, new_oid = fields[2], fields[3]
    except (UnicodeDecodeError, IndexError, ValueError):
        print("could not parse range raw diff output", file=sys.stderr)
        raise SystemExit(1)
    if new_mode != GITLINK_MODE and new_mode != ZERO_MODE and new_oid != ZERO_OID:
        regular_paths.add(path)
        blob_oids.add(new_oid)
        blob_paths.setdefault(new_oid, set()).add(path)
    elif old_mode != GITLINK_MODE and old_mode != ZERO_MODE and old_oid != ZERO_OID:
        regular_paths.add(path)
        blob_oids.add(old_oid)
        blob_paths.setdefault(old_oid, set()).add(path)

blob_sizes = {}
if blob_oids:
    cat_file = subprocess.run(
        ["git", "cat-file", "--batch-check"],
        input=b"".join(f"{oid}\n".encode("ascii") for oid in sorted(blob_oids)),
        capture_output=True,
        check=False,
    )
    if cat_file.returncode != 0:
        detail = cat_file.stderr.decode("utf-8", errors="replace").strip()
        print(f"could not inspect range blobs{(': ' + detail) if detail else ''}", file=sys.stderr)
        raise SystemExit(1)
    for record in cat_file.stdout.splitlines():
        fields = record.split()
        if len(fields) != 3 or fields[1] != b"blob":
            print("could not resolve blob size for range content", file=sys.stderr)
            raise SystemExit(1)
        try:
            blob_sizes[fields[0].decode("ascii")] = int(fields[2])
        except (UnicodeDecodeError, ValueError):
            print("could not parse range blob size", file=sys.stderr)
            raise SystemExit(1)
    if set(blob_sizes) != blob_oids:
        print("could not resolve every range blob size", file=sys.stderr)
        raise SystemExit(1)

file_count = len(regular_paths)
total_bytes = sum(blob_sizes.values())

is_large = int(total_bytes > int(limit))
print(file_count, total_bytes, is_large)
for size, oid in sorted(
    ((blob_sizes[oid], oid) for oid in blob_oids), reverse=True
)[:5]:
    print(f"{size}\t{', '.join(sorted(blob_paths[oid]))}")
PY
)" || {
    echo "redaction-scan: FAIL — could not preflight range ${RANGE}" >&2
    exit 2
  }
  RANGE_SUMMARY="${RANGE_STATS%%$'\n'*}"
  RANGE_LARGEST="${RANGE_STATS#*$'\n'}"
  read -r RANGE_FILE_COUNT RANGE_BYTES RANGE_IS_LARGE <<< "${RANGE_SUMMARY}"
  echo "redaction-scan: range preflight: files=${RANGE_FILE_COUNT}, bytes=${RANGE_BYTES}, limit=${MAX_RANGE_BYTES}"
  if [[ "${RANGE_IS_LARGE}" != "0" && "${RANGE_IS_LARGE}" != "1" ]]; then
    echo "redaction-scan: FAIL — range preflight returned an invalid size result: ${RANGE_IS_LARGE}" >&2
    exit 2
  fi
  if [[ "${RANGE_IS_LARGE}" == "1" && "${ALLOW_LARGE}" == "0" ]]; then
    echo "redaction-scan: FAIL — range preflight blocked ${RANGE_FILE_COUNT} file(s), ${RANGE_BYTES} bytes (limit ${MAX_RANGE_BYTES} from REDACTION_MAX_RANGE_BYTES); review the range, then pass --allow-large or set REDACTION_ALLOW_LARGE=1 to continue (exit 3)" >&2
    echo "redaction-scan: largest blobs:" >&2
    while IFS=$'\t' read -r largest_size largest_paths; do
      [[ -z "${largest_size}" ]] && continue
      echo "  ${largest_size} bytes: ${largest_paths}" >&2
    done <<< "${RANGE_LARGEST}"
    exit 3
  elif [[ "${RANGE_IS_LARGE}" == "1" ]]; then
    if [[ "${ALLOW_LARGE_FLAG}" == "1" && "${REDACTION_ALLOW_LARGE:-0}" == "1" ]]; then
      echo "redaction-scan: range size limit bypassed by --allow-large and REDACTION_ALLOW_LARGE=1" >&2
    elif [[ "${ALLOW_LARGE_FLAG}" == "1" ]]; then
      echo "redaction-scan: range size limit bypassed by --allow-large" >&2
    else
      echo "redaction-scan: range size limit bypassed by REDACTION_ALLOW_LARGE=1" >&2
    fi
  fi

  # The binary count is informational. Run it only after the size gate has
  # accepted the range, so counting every changed blob cannot add work to the
  # bounded rejection path.
  RANGE_BINARY_COUNT="$(${PYTHON} -I - "${RANGE}" "${RANGE_DIFF_MERGES}" <<'PY'
import subprocess
import sys

range_spec, diff_merges = sys.argv[1:]
numstat = subprocess.run(
    ["git", "log", "--numstat", "--root", "--no-renames", "--no-abbrev", "-z", "--format=", diff_merges, range_spec],
    capture_output=True,
    check=False,
)
if numstat.returncode != 0:
    detail = numstat.stderr.decode("utf-8", errors="replace").strip()
    print(f"could not enumerate range{(': ' + detail) if detail else ''}", file=sys.stderr)
    raise SystemExit(1)

binary_paths = set()
for record in numstat.stdout.split(b"\0"):
    if not record:
        continue
    try:
        additions, deletions, path_bytes = record.split(b"\t", 2)
        if additions == b"-" or deletions == b"-":
            binary_paths.add(path_bytes.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        print("could not parse range numstat output", file=sys.stderr)
        raise SystemExit(1)
print(len(binary_paths))
PY
  )" || {
    echo "redaction-scan: FAIL — could not count binary files in range ${RANGE}" >&2
    exit 2
  }
  echo "redaction-scan: range preflight: binary-files=${RANGE_BINARY_COUNT}"
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT
CONFIG="${BASE_CONFIG}"
# Every gitleaks call names its ignore file, because the engine otherwise reads
# .gitleaksignore from the current folder. EMPTY_IGNORE holds no fingerprints.
# SCAN_IGNORE is the file the mode trusts for its own findings: the root
# working-tree file in tracked and staged mode; in range mode the empty one,
# since only the tip's committed file counts there (apply_tip_fingerprints).
EMPTY_IGNORE="${WORK_DIR}/empty.gitleaksignore"
: > "${EMPTY_IGNORE}"
SCAN_IGNORE="${EMPTY_IGNORE}"
if [[ "${MODE}" != "range" ]]; then
  # Range mode checks the tip's committed file the same way, below.
  if [[ -L "${TARGET_ROOT}/.gitleaksignore" ]]; then
    echo "redaction-scan: FAIL — .gitleaksignore is a symlink and is refused; commit the fingerprints as a regular file" >&2
    exit 1
  fi
  if [[ -f "${TARGET_ROOT}/.gitleaksignore" ]]; then
    SCAN_IGNORE="${TARGET_ROOT}/.gitleaksignore"
  fi
fi
# gitleaks_stdin <ignore file> <args...>: the engine's stdin command also reads
# a .gitleaksignore from the current folder after the file it is given
# (measured, gitleaks 8.30.1), so every stdin call runs from the scratch folder,
# which holds none. Config and report paths are absolute.
gitleaks_stdin() {
  local ignore="$1"
  shift
  (cd "${WORK_DIR}" && run_engine gitleaks stdin --gitleaks-ignore-path "${ignore}" "$@")
}

# Keep priority changes on the engine process. The wrapper is a file so the
# Python probes below use the same platform behavior as the shell calls.
ENGINE_WRAPPER="${WORK_DIR}/redaction-engine"
ENGINE_SHELL="${BASH:-bash}"
NICE_PRIORITY_ARGS="-n 19"
IONICE_PRIORITY_ARGS="-c3"
export REDACTION_NICE_PRIORITY_ARGS="${NICE_PRIORITY_ARGS}"
export REDACTION_IONICE_PRIORITY_ARGS="${IONICE_PRIORITY_ARGS}"
PRIORITY_MODE="normal"
PLATFORM="$(uname -s)"
if [[ "${REDACTION_DISABLE_PRIORITY:-0}" == "1" ]]; then
  echo "redaction-scan: priority lowering disabled by REDACTION_DISABLE_PRIORITY=1" >&2
elif [[ "${PLATFORM}" == "Darwin" ]]; then
  if command -v taskpolicy >/dev/null 2>&1 && taskpolicy -b true >/dev/null 2>&1; then
    PRIORITY_MODE="taskpolicy"
  else
    echo "redaction-scan: taskpolicy is unavailable; running the scan engine at normal priority" >&2
  fi
elif [[ "${PLATFORM}" == "Linux" ]]; then
  if command -v nice >/dev/null 2>&1 && command -v ionice >/dev/null 2>&1 \
    && nice ${NICE_PRIORITY_ARGS} ionice ${IONICE_PRIORITY_ARGS} true >/dev/null 2>&1; then
    PRIORITY_MODE="nice-ionice"
  elif command -v nice >/dev/null 2>&1 && nice ${NICE_PRIORITY_ARGS} true >/dev/null 2>&1; then
    PRIORITY_MODE="nice"
  else
    echo "redaction-scan: nice cannot lower priority; running the scan engine at normal priority" >&2
  fi
else
  echo "redaction-scan: priority lowering is unavailable; running the scan engine at normal priority" >&2
fi
export REDACTION_PRIORITY_MODE="${PRIORITY_MODE}"
cat > "${ENGINE_WRAPPER}" <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "gitleaks" ]]; then
  shift
  set -- "${REDACTION_GITLEAKS_BIN}" "$@"
fi

case "${REDACTION_PRIORITY_MODE:-normal}" in
  taskpolicy) exec taskpolicy -b "$@" ;;
  nice-ionice) exec nice ${REDACTION_NICE_PRIORITY_ARGS} ionice ${REDACTION_IONICE_PRIORITY_ARGS} "$@" ;;
  nice) exec nice ${REDACTION_NICE_PRIORITY_ARGS} "$@" ;;
  normal) exec "$@" ;;
  *)
    echo "redaction-scan: unknown priority mode; running the scan engine at normal priority" >&2
    exec "$@"
    ;;
esac
WRAPPER
run_engine() {
  "${ENGINE_SHELL}" "${ENGINE_WRAPPER}" "$@"
}

# Translate the organization rules file into a gitleaks config that extends the
# committed one. The operator-facing format does not change, so no host has to
# convert anything, and the patterns stay outside version control.
if [[ -n "${REDACTION_EXTRA_PATTERNS:-}" && -f "${REDACTION_EXTRA_PATTERNS}" ]]; then
  ORG_CONFIG="${WORK_DIR}/org.toml"
  if "${PYTHON}" -I - "${REDACTION_EXTRA_PATTERNS}" "${BASE_CONFIG}" "${ORG_CONFIG}" "${REDACTION_PROFILE}" > "${WORK_DIR}/counts" <<'PY'
import json
import os
import re
import sys

source, base, target, profile = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]


def toml_string(value):
    # TOML basic strings preserve regex backslashes and can represent a regex
    # containing three single quotes, which a TOML literal cannot hold.
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


rules, unusable, considered, export_only_skipped = [], 0, 0, 0
with open(source, encoding="utf-8") as handle:
    for line in handle:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        considered += 1
        parts = line.split("|", 2)
        if len(parts) != 3:
            unusable += 1
            continue
        rule_id, description, regex = (part.strip() for part in parts)
        if profile == "internal" and rule_id.startswith("workspace_"):
            export_only_skipped += 1
            continue
        try:
            re.compile(regex)
        except re.error:
            unusable += 1
            continue
        rules.append((rule_id or f"org_rule_{len(rules)}", description, regex))


def rule_block(rule_id, description, regex):
    return "[[rules]]\nid = %s\ndescription = %s\nregex = %s\n\n" % (
        toml_string(rule_id), toml_string(description), toml_string(regex)
    )


with open(target, "w", encoding="utf-8") as out:
    out.write('title = "organization rules"\n\n')
    out.write("[extend]\npath = %s\n\n" % toml_string(base))
    for rule_id, description, regex in rules:
        out.write(rule_block(rule_id, description, regex))

# The self-test uses the same writer so its result isolates engine rejection
# without reintroducing a second TOML format.
probe_dir = os.path.join(os.path.dirname(target), "probes")
os.makedirs(probe_dir, exist_ok=True)
for index, (rule_id, description, regex) in enumerate(rules):
    with open(os.path.join(probe_dir, "%04d.toml" % index), "w", encoding="utf-8") as out:
        out.write('title = "single rule probe"\n\n' + rule_block(rule_id, description, regex))
    with open(os.path.join(probe_dir, "%04d.id" % index), "w", encoding="utf-8") as out:
        out.write(rule_id)

# Only literal characters can express native script in a rule that actually
# scans: this loader's re.compile gate rejects RE2's brace and property forms
# (backslash x brace, backslash p brace), and the engine canary rejects
# Python's backslash u form, so no escape spelling survives both gates.
native = sum(
    1 for _, _, regex in rules if any(ord(ch) > 127 for ch in regex)
)

# Counts only. This file's contents are what the scan protects, so nothing from it
# is printed here or anywhere else.
print(f"{len(rules)} {unusable} {considered} {native} {export_only_skipped}")
PY
  then
    read -r EXTRA_RULE_COUNT EXTRA_UNUSABLE EXTRA_CONSIDERED EXTRA_NATIVE EXTRA_EXPORT_ONLY_SKIPPED < "${WORK_DIR}/counts"
  else
    echo "redaction-scan: FAIL — could not read the organization rules file" >&2
    exit 2
  fi
  if [[ "${EXTRA_RULE_COUNT}" -gt 0 ]]; then
    CONFIG="${ORG_CONFIG}"
  else
    # The count describes what was loaded, never what the file happened to hold.
    # Reporting a number the scan did not use is the same defect this gate exists
    # to catch, one level up.
    EXTRA_RULE_COUNT=0
  fi
  if [[ "${EXTRA_UNUSABLE}" -gt 0 ]]; then
    echo "redaction-scan: WARNING — ${EXTRA_UNUSABLE} of ${EXTRA_CONSIDERED} organization rule lines are unusable and were skipped" >&2
  fi
  if [[ "${EXTRA_RULE_COUNT}" -gt 0 && "${EXTRA_NATIVE:-0}" -eq 0 ]]; then
    # A romanization only rule set misses the same identifier in its native
    # spelling; measured live when a Korean name passed a scan whose rules
    # only knew its romanization.
    echo "redaction-scan: WARNING — organization rules contain no native script pattern; romanization only identifier rules miss native spellings" >&2
  fi
fi

# The organization rules were validated by Python's re, and Python is not the
# engine. gitleaks compiles RE2, which rejects constructs Python accepts
# (lookarounds, most visibly), and it rejects them by panicking at config load.
# Every scan under a panicking config finds nothing, which reads as clean.
# Measured live: a lookbehind rule turned the whole scan into a green no-op
# while the summary reported the rules as loaded. So the merged config is
# proven against the actual engine before anything is scanned, and a failure
# names the rule ids only, never the patterns they protect.
if [[ "${CONFIG}" != "${BASE_CONFIG}" ]]; then
  engine_rc=0
  SELFTEST_ERROR="${WORK_DIR}/selftest.err"
  printf 'redaction-scan engine self-test\n' \
    | gitleaks_stdin "${EMPTY_IGNORE}" --config "${CONFIG}" --no-banner --exit-code 0 >/dev/null 2>"${SELFTEST_ERROR}" \
    || engine_rc=$?
  if [[ "${engine_rc}" -ne 0 ]]; then
    if grep -q 'While parsing config' "${SELFTEST_ERROR}"; then
      echo "redaction-scan: FAIL — the merged config does not parse as TOML (not a regex problem); check ${BASE_CONFIG}" >&2
      exit 2
    fi
    # Each rule was written alone beside the merged config; probing them one
    # by one isolates the rules the engine rejects. Ids only, never patterns.
    re2_ids=$("${PYTHON}" -I - "${WORK_DIR}/probes" "${ENGINE_WRAPPER}" "${ENGINE_SHELL}" "${EMPTY_IGNORE}" <<'PY'
import os
import pathlib
import subprocess
import sys

probe_dir, engine, engine_shell, empty = sys.argv[1:]
bad = []
for probe in sorted(pathlib.Path(probe_dir).glob("*.toml")):
    result = subprocess.run(
        [
            engine_shell,
            engine,
            "gitleaks",
            "stdin",
            "--gitleaks-ignore-path",
            empty,
            "--config",
            str(probe),
            "--no-banner",
            "--exit-code",
            "0",
        ],
        input="x\n",
        capture_output=True,
        text=True,
        cwd=os.path.dirname(empty),  # a folder with no .gitleaksignore
    )
    if result.returncode != 0:
        bad.append(probe.with_suffix(".id").read_text(encoding="utf-8"))
print(" ".join(bad))
PY
    )
    re2_ids="${re2_ids:+ ${re2_ids}}"
    echo "redaction-scan: FAIL — the merged config crashes the engine; organization rule(s) not supported by RE2:${re2_ids:- (rule not isolated; test the file rule by rule)}" >&2
    echo "redaction-scan: rewrite those regexes without lookarounds or other non-RE2 constructs, then re-run." >&2
    exit 2
  fi
fi

# A green scan must not imply coverage it does not have.
if [[ "${EXTRA_RULE_COUNT}" -eq 0 ]]; then
  if [[ "${EXTRA_SOURCE}" == "none" ]]; then
    echo "redaction-scan: WARNING - organization-specific rules not loaded (REDACTION_EXTRA_PATTERNS unset or empty; looked at ${WORKSPACE_EXTRA} and ${LEGACY_EXTRA}); this scan covers generic patterns only" >&2
  else
    echo "redaction-scan: WARNING - organization-specific rules not loaded (source=${EXTRA_SOURCE}, profile=${REDACTION_PROFILE}); this scan covers generic patterns only" >&2
  fi
  if [[ "${REQUIRE_EXTRA}" == "1" ]]; then
    echo "redaction-scan: FAIL — required organization rules were not loaded" >&2
    exit 2
  fi
fi

if [[ -n "${COMMIT_RANGE}" && "${COMMIT_RANGE}" != "${RANGE}" ]] \
  && ! git rev-list --max-count=0 "${COMMIT_RANGE}" >/dev/null 2>&1; then
  echo "redaction-scan: FAIL — message range does not resolve: ${COMMIT_RANGE}" >&2
  exit 2
fi

REPORTS="${WORK_DIR}/reports"
mkdir -p "${REPORTS}"
report_index=0
RANGE_IGNORE_SCANNED=0

annotate_report() {
  local report_path="$1"
  local origin="$2"
  local file_label="${3:-}"
  "${PYTHON}" -I - "${report_path}" "${origin}" "${file_label}" <<'PY'
import json
import sys

path, origin, file_label = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    rows = json.load(handle)
for row in rows:
    row["Origin"] = origin
    if file_label:
        row["File"] = file_label
with open(path, "w", encoding="utf-8") as handle:
    json.dump(rows, handle)
PY
}

IGNORE_SCAN_ROOT="${WORK_DIR}/ignore-scan"

# The root .gitleaksignore holds path:rule:line fingerprints. A rule whose id
# embeds the literal it matches would flag its own exemption line, so the rule
# id of a fingerprint line is not scanned when that id is loaded. The commit and
# path parts remain scan content. Comments, blank lines, malformed fingerprints,
# and fingerprints naming an unknown rule are scanned or reported as findings.
scan_fingerprint_file() {
  local scan_root="${1:-}"
  local source_path="${TARGET_ROOT}/.gitleaksignore"
  [[ -n "${scan_root}" ]] && source_path="${scan_root}/.gitleaksignore"
  [[ -f "${source_path}" ]] || return 0
  mkdir -p "${IGNORE_SCAN_ROOT}"
  report_index=$((report_index + 1))
  if ! "${PYTHON}" - "${source_path}" "${IGNORE_SCAN_ROOT}/.gitleaksignore" "${REPORTS}/${report_index}.json" "${CONFIG}" "${ENGINE_WRAPPER}" "${ENGINE_SHELL}" "${EMPTY_IGNORE}" <<'PY'
import json
import os
import re
import subprocess
import sys

source, filtered, report, config, engine, engine_shell, empty = sys.argv[1:]
FINGERPRINT = re.compile(
    r"^(?:(?P<commit>[0-9a-f]{7,64}):)?(?P<path>[^\s:]*):(?P<rule>[^\s:]+):[0-9]+$"
)
loaded = {}


def rule_is_loaded(rule_id):
    if "," in rule_id:
        return False
    if rule_id not in loaded:
        probe = subprocess.run(
            [
                engine_shell,
                engine,
                "gitleaks",
                "stdin",
                "--gitleaks-ignore-path",
                empty,
                "--config",
                config,
                "--no-banner",
                "--exit-code",
                "0",
                "--enable-rule=" + rule_id,
            ],
            input="x\n",
            capture_output=True,
            text=True,
            cwd=os.path.dirname(empty),  # a folder with no .gitleaksignore
        )
        loaded[rule_id] = probe.returncode == 0
    return loaded[rule_id]


def finding(number, rule, description):
    return {
        "File": ".gitleaksignore",
        "StartLine": number,
        "RuleID": rule,
        "Description": description,
        "Match": "",
        "Origin": "file_content",
    }


kept, findings = [], []
with open(source, "rb") as handle:
    lines = handle.read().decode("utf-8", errors="replace").splitlines()
for number, line in enumerate(lines, start=1):
    text = line.strip()
    parsed = FINGERPRINT.match(text) if text and not text.startswith("#") else None
    if not text or text.startswith("#"):
        kept.append(line)
    elif parsed is None:
        kept.append("")
        findings.append(
            finding(
                number,
                "gitleaksignore_format",
                "line is neither a comment nor a path:rule:line fingerprint",
            )
        )
    elif not rule_is_loaded(parsed.group("rule")):
        kept.append("")
        findings.append(
            finding(
                number,
                "gitleaksignore_unknown_rule",
                "fingerprint names a rule id that is not loaded for this scan",
            )
        )
    else:
        kept.append(
            " ".join(
                part for part in (parsed.group("commit"), parsed.group("path")) if part
            )
        )
with open(filtered, "w", encoding="utf-8") as out:
    # A leading space moves the first line off byte 0, so a path part that
    # starts with MZ or %PDF is not skipped as a binary; line numbers hold.
    out.write(" " + "".join(line + "\n" for line in kept))
with open(report, "w", encoding="utf-8") as out:
    json.dump(findings, out)
PY
  then
    echo "redaction-scan: FAIL — could not check .gitleaksignore" >&2
    exit 2
  fi
  scan_path ".gitleaksignore" "${IGNORE_SCAN_ROOT}"
}

apply_tip_fingerprints() {
  [[ "${RANGE_TIP_IGNORE_TYPE:-}" == "blob" ]] || return 0
  if ! "${PYTHON}" - "${RANGE_GIT_REPORT}" "${REPORTS}" "${RANGE_TIP_IGNORE_ROOT}/.gitleaksignore" "${RANGE_TIP}" "${CONFIG}" "${ENGINE_WRAPPER}" "${ENGINE_SHELL}" "${EMPTY_IGNORE}" "${WORK_DIR}/tip-check" "${TEXT_VIEWS_PY}" <<'PY'
import json
import pathlib
import re
import shutil
import subprocess
import sys

report_path, reports, ignore_path, tip, config, engine, engine_shell, empty_ignore, work, views_py = sys.argv[1:]
sys.path.insert(0, str(pathlib.Path(views_py).parent))
import text_views
FINGERPRINT = re.compile(
    r"^(?:(?P<commit>[0-9a-f]{7,64}):)?(?P<path>[^\s:]+):(?P<rule>[^\s:]+):(?P<line>[0-9]+)$"
)
ignore_file = pathlib.Path(ignore_path)
work_root = pathlib.Path(work)
fingerprints = []
for raw in ignore_file.read_text(encoding="utf-8", errors="replace").splitlines():
    text = raw.strip()
    parsed = FINGERPRINT.match(text) if text and not text.startswith("#") else None
    if parsed:
        fingerprints.append(
            (
                parsed.group("commit"),
                parsed.group("path").replace("\\", "/").removeprefix("./"),
                parsed.group("rule"),
                int(parsed.group("line")),
            )
        )

tip_findings = {}


def tip_has(path):
    """Return (rule, line, secret) triples present in the committed tip path."""
    if path in tip_findings:
        return tip_findings[path]
    found = set()
    relative = pathlib.PurePosixPath(path)
    if relative.is_absolute() or ".." in relative.parts:
        tip_findings[path] = found
        return found
    blob = subprocess.run(
        ["git", "show", f"{tip}:{path}"], capture_output=True, check=False
    )
    if blob.returncode == 0:
        if work_root.exists():
            shutil.rmtree(work_root)
        # The copy under check and the engine's report live in different
        # folders, so no tracked path (report.json, view.txt) can be the report.
        files_root = work_root / "files"
        target = files_root / pathlib.Path(path)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(blob.stdout)
        report = work_root / "out" / "report.json"
        report.parent.mkdir(parents=True, exist_ok=True)
        run = subprocess.run(
            [
                engine_shell,
                engine,
                "gitleaks",
                "dir",
                "--gitleaks-ignore-path",
                empty_ignore,
                "--config",
                config,
                "--no-banner",
                "--exit-code",
                "0",
                "--report-format",
                "json",
                "--report-path",
                str(report),
                "--",
                path,
            ],
            cwd=files_root,
            capture_output=True,
            check=False,
        )
        if run.returncode != 0 or not report.is_file():
            print(
                f"redaction-scan: FAIL — gitleaks failed on tip copy of {path} (engine error, not a finding)",
                file=sys.stderr,
            )
            raise SystemExit(2)
        for row in json.loads(report.read_text(encoding="utf-8")):
            found.add((row.get("RuleID"), row.get("StartLine"), row.get("Secret", "")))
        shutil.rmtree(work_root)
        # The same text views the range scan read, so a finding that came from
        # a view is matched against the tip's view of the file.
        for number, body in enumerate(text_views.variants(blob.stdout), 1):
            view_dir = work_root / f"tip-view-{number}"
            view_dir.mkdir(parents=True, exist_ok=True)
            report.parent.mkdir(parents=True, exist_ok=True)
            (view_dir / "view.txt").write_bytes(body)
            run = subprocess.run(
                [engine_shell, engine, "gitleaks", "dir", "--gitleaks-ignore-path", empty_ignore,
                 "--config", config, "--no-banner", "--exit-code", "0", "--report-format", "json",
                 "--report-path", str(report), "--", "view.txt"],
                cwd=view_dir, capture_output=True, check=False,
            )
            if run.returncode != 0 or not report.is_file():
                print(
                    f"redaction-scan: FAIL — gitleaks failed on the tip text view of {path} (engine error, not a finding)",
                    file=sys.stderr,
                )
                raise SystemExit(2)
            for row in json.loads(report.read_text(encoding="utf-8")):
                found.add((row.get("RuleID"), row.get("StartLine"), row.get("Secret", "")))
            shutil.rmtree(work_root)
    tip_findings[path] = found
    return found


def commit_matches(expected, actual):
    if not expected:
        return True
    observed = str(actual or "").lower()
    expected = expected.lower()
    return bool(observed) and (expected.startswith(observed) or observed.startswith(expected))


report_paths = [pathlib.Path(report_path)] + sorted(
    path for path in pathlib.Path(reports).glob("*.json")
    if path != pathlib.Path(report_path)
)
for report in report_paths:
    rows = json.loads(report.read_text(encoding="utf-8"))
    kept = []
    for row in rows:
        path = str(row.get("File", "")).replace("\\", "/").removeprefix("./")
        if path.startswith("commit:") or path == ".gitleaksignore":
            kept.append(row)
            continue
        key = (path, row.get("RuleID"), row.get("StartLine"))
        tip_values = tip_has(path)
        exempt = False
        for commit, fingerprint_path, rule, line in fingerprints:
            if (
                key == (fingerprint_path, rule, line)
                and commit_matches(commit, row.get("Commit"))
                and (row.get("RuleID"), row.get("StartLine"), row.get("Secret", ""))
                in tip_values
            ):
                exempt = True
                break
        if not exempt:
            kept.append(row)
    if len(kept) != len(rows):
        report.write_text(json.dumps(kept), encoding="utf-8")
PY
  then
    echo "redaction-scan: FAIL — could not apply the tip's .gitleaksignore" >&2
    exit 2
  fi
}

scan_path() {
  # One path per invocation. gitleaks scopes a single path argument reliably and
  # falls back to the whole directory when given several, which would drag in
  # untracked files and make a tracked scan depend on local scratch.
  local path="$1"
  local scan_root="${2:-}"
  if [[ "${path}" == ".gitleaksignore" && "${scan_root}" != "${IGNORE_SCAN_ROOT}" ]]; then
    [[ "${MODE}" == "range" && "${RANGE_IGNORE_SCANNED}" == "1" ]] && return 0
    scan_fingerprint_file "${scan_root}"
    return 0
  fi
  local source_path="${path}"
  [[ -n "${scan_root}" ]] && source_path="${scan_root}/${path}"
  [[ -f "${source_path}" ]] || return 0
  report_index=$((report_index + 1))

  # Git's -diff attribute makes gitleaks dir treat a text path as a binary
  # patch. Read the working-tree bytes through stdin for that path so the tip
  # scan still observes the content, while preserving the real path in output.
  local diff_attribute=""
  if [[ -z "${scan_root}" && "${MODE}" == "range" ]]; then
    if ! diff_attribute="$(git check-attr diff -- "${path}" 2>/dev/null)"; then
      echo "redaction-scan: FAIL — could not determine diff attribute for ${path}" >&2
      exit 2
    fi
  fi
  if [[ "${diff_attribute}" == *": diff: unset" ]]; then
    engine_rc=0
    gitleaks_stdin "${SCAN_IGNORE}" \
      --config "${CONFIG}" \
      --no-banner \
      --exit-code 0 \
      --report-format json \
      --report-path "${REPORTS}/${report_index}.json" \
      < "${source_path}" \
      >/dev/null 2>&1 || engine_rc=$?
    if [[ "${engine_rc}" -ne 0 ]]; then
      echo "redaction-scan: FAIL — gitleaks failed on ${path} (engine error, not a finding)" >&2
      exit 2
    fi
    if grep -q '"RuleID"' "${REPORTS}/${report_index}.json"; then
      annotate_report "${REPORTS}/${report_index}.json" "file_content" "${path}"
    fi
    return 0
  fi

  # gitleaks honors -- as the end-of-options marker, so a path that starts with
  # a dash is a path; the repository-relative path stays unchanged so anchored
  # path allowlists see the real path. The filtered fingerprint copy is scanned
  # with no fingerprints at all, so no line of it can exempt another.
  local ignore_path="${SCAN_IGNORE}"
  [[ "${scan_root}" == "${IGNORE_SCAN_ROOT}" ]] && ignore_path="${EMPTY_IGNORE}"
  engine_rc=0
  ( cd "${scan_root:-.}" && run_engine gitleaks dir \
    --gitleaks-ignore-path "${ignore_path}" \
    --config "${CONFIG}" \
    --no-banner \
    --exit-code 0 \
    --report-format json \
    --report-path "${REPORTS}/${report_index}.json" \
    -- "${path}" \
    >/dev/null 2>&1 ) || engine_rc=$?
  if [[ "${engine_rc}" -ne 0 ]]; then
    # --exit-code 0 makes findings exit 0, so nonzero here is the engine
    # failing, and a failed engine must not read as a clean file.
    echo "redaction-scan: FAIL — gitleaks failed on ${path} (engine error, not a finding)" >&2
    exit 2
  fi
  if grep -q '"RuleID"' "${REPORTS}/${report_index}.json"; then
    annotate_report "${REPORTS}/${report_index}.json" "file_content"
  fi
}

# Text views. gitleaks does not read every file it is given: its default config
# allowlists paths by name (.bin, .svg, .pdf, node_modules, package-lock.json
# and others), and the engine skips a file whose first bytes carry a known
# binary signature (%PDF, MZ, BZh, SQLite). A token in such a file passed.
# Measured with 8.30.1. So every scanned file's bytes are also scanned as text,
# under a neutral name that no skip rule matches:
#   v1  a leading space (moves the signature off byte 0, keeps every line
#       number) and the control bytes deleted, which reads UTF-16 as ASCII;
#   v2  the same without the leading space, so a rule anchored at the start of
#       the text still matches a file the engine skips by name;
#   v3  only when control bytes exist: v1 with each control byte turned into a
#       space, so a NUL-delimited token is not glued to its neighbours.
# The views are built and read back by text_views.py, which reports each finding
# under the file's real path and line, exempted by the path allowlists in the
# config and by the same .gitleaksignore fingerprints as a finding in the file
# itself. Any file that cannot be read, any view that cannot be written, and any
# engine failure is exit 2.
# Limit: a view is named N.txt, so a rule scoped by `path` (the default
# hashicorp-tf-password reads only .tf and .hcl) cannot fire on a view, only on the real file.
TEXT_VIEWS_DIR="${WORK_DIR}/text-views"
TEXT_VIEWS_PY="${WORK_DIR}/text_views.py"
cat > "${TEXT_VIEWS_PY}" <<'PY'
import json
import os
import re
import sys

CONTROL = bytes(list(range(0, 9)) + [11] + list(range(14, 32)))
TO_SPACE = bytes.maketrans(CONTROL, b" " * len(CONTROL))
FINGERPRINT = re.compile(r"^(?P<path>[^\s:]+):(?P<rule>[^\s:]+):(?P<line>[0-9]+)$")


def fail(message):
    print(f"redaction-scan: FAIL: {message}", file=sys.stderr)
    raise SystemExit(2)


def variants(data):
    """The byte strings one file is scanned as, besides the file itself."""
    deleted = data.translate(None, CONTROL)
    out = [b" " + deleted, deleted]
    spaced = data.translate(TO_SPACE)
    if spaced != data:
        out.append(b" " + spaced)
    return out


def write_views(directory, index, data):
    for number, body in enumerate(variants(data), 1):
        folder = os.path.join(directory, f"v{number}")
        try:
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, f"{index}.txt"), "wb") as handle:
                handle.write(body)
        except OSError as exc:
            fail(f"cannot write the text view of file {index}: {exc}")


def build(root, listfile, directory):
    """Write the views of every listed file under root; remember path by index."""
    try:
        os.makedirs(directory, exist_ok=True)
        mapfile = os.path.join(directory, "map.jsonl")
        index = 0
        if os.path.exists(mapfile):
            with open(mapfile, encoding="utf-8") as handle:
                index = sum(1 for _ in handle)
        with open(listfile, "rb") as handle:
            names = handle.read().split(b"\0")
    except OSError as exc:
        fail(f"cannot prepare the text views: {exc}")
    entries = []
    for raw in names:
        if not raw:
            continue
        rel = os.fsdecode(raw)
        source = os.path.join(root, rel)
        # The fingerprint file is checked line by line elsewhere. A symlink is
        # read as its stored target text, which is what a push publishes and what
        # range mode extracts from the commit.
        linked = os.path.islink(source)
        if rel == ".gitleaksignore" or not (linked or os.path.isfile(source)):
            continue
        try:
            if linked:
                data = os.fsencode(os.readlink(source))
            else:
                with open(source, "rb") as handle:
                    data = handle.read()
        except OSError as exc:
            fail(f"cannot read {rel} to scan it as text: {exc}")
        index += 1
        write_views(directory, index, data)
        entries.append({"i": index, "path": rel})
    try:
        with open(mapfile, "a", encoding="utf-8") as handle:
            for entry in entries:
                handle.write(json.dumps(entry) + "\n")
    except OSError as exc:
        fail(f"cannot record the text views: {exc}")


TOML_TOKEN = re.compile(
    r"'''(?P<literal_lines>.*?)'''"
    r'|"""(?P<basic_lines>(?:\\.|[^\\])*?)"""'
    r"|'(?P<literal>[^'\n]*)'"
    r'|"(?P<basic>(?:\\.|[^"\\\n])*)"'
    r"|(?P<comment>#[^\n]*)"
    r"|(?P<newline>\n)"
    r"|(?P<code>[^'\"#\n]+|['\"])",
    re.S,
)


TOML_ESCAPE = re.compile(
    r"\\(?:(?P<char>[btnfr\"\\])|u(?P<short>[0-9A-Fa-f]{4})|U(?P<long>[0-9A-Fa-f]{8})"
    r"|(?P<trim>[ \t]*\r?\n[ \t\r\n]*)|(?P<other>.?))",
    re.S,
)
TOML_CHARS = {"b": "\b", "t": "\t", "n": "\n", "f": "\f", "r": "\r", '"': '"', "\\": "\\"}


def toml_unescape(match):
    """One TOML basic-string escape; a line-ending backslash trims to the next text."""
    if match.group("char"):
        return TOML_CHARS[match.group("char")]
    code = match.group("short") or match.group("long")
    if code and int(code, 16) <= 0x10FFFF:
        return chr(int(code, 16))
    if match.group("trim") is not None:
        return ""
    fail("a basic string in the config uses an escape this reader cannot decode")


def toml_value(match):
    """A string token decoded: a literal as written, a basic string with its escapes."""
    kind = match.lastgroup
    value = match.group(kind)
    if kind.endswith("_lines") and value.startswith(("\n", "\r\n")):
        # TOML drops a newline that directly follows the opening quotes.
        value = value.split("\n", 1)[1]
    if kind.startswith("basic"):
        value = TOML_ESCAPE.sub(toml_unescape, value)
    return value


def toml_lines(text):
    """Each line of a TOML text as (its code, its strings decoded).

    The code is the line without its comment, each string written as "". A
    multi-line string stays on the line that opens it, so no line inside it is
    read as code, and a `#` or a quote inside a string is never a comment.
    """
    lines, code, strings = [], [], []
    for match in TOML_TOKEN.finditer(text):
        kind = match.lastgroup
        if kind == "newline":
            lines.append(("".join(code).strip(), strings))
            code, strings = [], []
        elif kind == "code":
            code.append(match.group(kind))
        elif kind != "comment":
            code.append('""')
            strings.append(toml_value(match))
    lines.append(("".join(code).strip(), strings))
    return lines


def path_allowlists(config):
    """(global path regexes, {rule id: path regexes}) of a config and what it extends.

    A rule the extending config defines again replaces the extended rule, with
    its allowlist, as gitleaks does; only the extended rules it leaves alone
    keep their path allowlists. An allowlist with condition AND exempts a path
    only together with its regexes, stopwords or commits, which this reader does
    not check, so such a table's paths exempt nothing here: a view finding under
    them is kept, and a .gitleaksignore fingerprint is what clears it.
    """
    global_paths, rule_paths = [], {}
    table, rule, collecting, base = None, None, None, None
    defined = set()
    tables = []
    with open(config, encoding="utf-8") as handle:
        lines = toml_lines(handle.read())
    for text, strings in lines:
        if re.match(r'^path\s*=\s*""$', text) and table == "extend":
            base = strings[0]
            continue
        if collecting is not None:
            collecting.extend(strings)
            if "]" in text:
                collecting = None
            continue
        # A header may carry spaces inside its brackets; its comment is already gone.
        header = re.match(r"^\[\[?\s*([A-Za-z_.]+)\s*\]\]?$", text)
        if header:
            name = header.group(1)
            if name == "rules":
                table, rule = "rule", None
            elif name.startswith("rules.allowlist"):
                table = "rule-allow"
            elif name == "allowlists":
                table = "global"
            elif name == "extend":
                table = "extend"
            else:
                table = None
            if table in ("global", "rule-allow"):
                target = global_paths if table == "global" else rule_paths.setdefault(rule, [])
                tables.append({"target": target, "paths": [], "and": False, "other": False})
            continue
        if re.match(r'^id\s*=\s*""$', text) and table == "rule" and rule is None:
            rule = strings[0]
            defined.add(rule)
            continue
        if table not in ("global", "rule-allow"):
            continue
        if re.match(r"^condition\s*=", text):
            tables[-1]["and"] = [value.strip().upper() for value in strings] == ["AND"]
        elif re.match(r"^(regexes|stopwords|commits)\s*=", text):
            tables[-1]["other"] = True
        elif re.match(r"^paths\s*=\s*\[", text):
            tables[-1]["paths"].extend(strings)
            if "]" not in text.split("[", 1)[1]:
                collecting = tables[-1]["paths"]
    for found in tables:
        if not (found["and"] and found["other"]):
            found["target"].extend(found["paths"])
    if base:
        base_global, base_rules = path_allowlists(base)
        global_paths = global_paths + base_global
        for name, patterns in base_rules.items():
            if name not in defined:
                rule_paths.setdefault(name, []).extend(patterns)
    return global_paths, rule_paths


def finish(directory, config, reports, ignore, with_fingerprints):
    """Rewrite the view findings as the files' own findings; write one report."""
    mapfile = os.path.join(directory, "map.jsonl")
    paths = {}
    with open(mapfile, encoding="utf-8") as handle:
        for raw in handle:
            entry = json.loads(raw)
            paths[entry["i"]] = entry["path"]
    global_paths, rule_paths = path_allowlists(config)
    fingerprints = set()
    if with_fingerprints and ignore:
        with open(ignore, encoding="utf-8", errors="replace") as handle:
            for raw in handle:
                parsed = FINGERPRINT.match(raw.strip())
                if parsed:
                    # gitleaks reads a backslash in a fingerprint path as a slash.
                    path = parsed["path"].replace("\\", "/").removeprefix("./")
                    fingerprints.add((path, parsed["rule"], int(parsed["line"])))
    # Every finding before the fingerprints are applied, for the stale-fingerprint
    # check: a fingerprint that only a view's finding matches is still in use.
    kept, unfiltered = [], []
    for number in (1, 2, 3):
        report = os.path.join(directory, f"v{number}.json")
        if not os.path.isfile(report):
            continue
        try:
            with open(report, encoding="utf-8") as handle:
                rows = json.load(handle)
        except (OSError, json.JSONDecodeError) as exc:
            fail(f"invalid gitleaks report {report} for the text views: {exc}")
        if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
            fail(f"invalid gitleaks report {report} for the text views: not a list of findings")
        for row in rows:
            match = re.search(r"([0-9]+)\.txt$", row.get("File", ""))
            if not match or int(match.group(1)) not in paths:
                fail("a text view finding names a file that is not in the view map")
            path = paths[int(match.group(1))]
            rule = row.get("RuleID")
            if any(re.search(p, path) for p in global_paths + rule_paths.get(rule, [])):
                continue
            row["File"] = path
            row["Fingerprint"] = f"{path}:{rule}:{row.get('StartLine')}"
            row["Origin"] = "file_content"
            unfiltered.append(row)
            if (path, rule, row.get("StartLine")) in fingerprints:
                continue
            kept.append(row)
    with open(os.path.join(reports, "text-views.json"), "w", encoding="utf-8") as handle:
        json.dump(kept, handle)
    with open(os.path.join(directory, "unfiltered.json"), "w", encoding="utf-8") as handle:
        json.dump(unfiltered, handle)


def message(variant):
    """A commit object read from stdin, as the text of its message on stdout.

    The headers end at the first empty line. The message is taken from the
    object itself, which keeps everything after a NUL byte (a log format cuts
    the message there). The variants "plain" and "spaced" are the raw bytes:
    "spaced" adds a leading space, which moves the first bytes off byte 0 so a
    message that starts with MZ, %PDF or BZh is not skipped as a binary;
    "plain" keeps a rule anchored at the start matching. The variants "decoded"
    and "decoded-spaced" are the same two readings of the text as git shows it
    (decoded first, then the space added), for a message with an `encoding`
    header: a
    charset name Python accepts and git does not convert (u16, cp273) can turn
    ASCII into other characters, so the decoded text only adds a view and never
    replaces the raw bytes. An unknown or undecodable charset is exit 2.
    """
    head, _, body = sys.stdin.buffer.read().partition(b"\n\n")
    if variant.startswith("decoded"):
        charset = None
        for line in head.split(b"\n"):
            if line.startswith(b"encoding "):
                charset = line[len(b"encoding "):].strip().decode("ascii", "replace")
        if charset:
            try:
                body = body.decode(charset).encode("utf-8")
            except (LookupError, UnicodeError) as exc:
                fail(f"cannot decode a commit message as {charset}: {exc}")
    spaced = variant in ("spaced", "decoded-spaced")
    sys.stdout.buffer.write((b" " if spaced else b"") + body)


if __name__ == "__main__":
    command = sys.argv[1]
    if command == "message":
        message(sys.argv[2])
    elif command == "build":
        build(sys.argv[2], sys.argv[3], sys.argv[4])
    elif command == "finish":
        finish(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6] == "1")
    else:
        fail(f"unknown text views command {command}")
PY

build_text_views() {
  # <root> <NUL-separated list of repository-relative paths under root>
  if ! "${PYTHON}" -I "${TEXT_VIEWS_PY}" build "$1" "$2" "${TEXT_VIEWS_DIR}"; then
    exit 2
  fi
}

scan_text_views() {
  [[ -f "${TEXT_VIEWS_DIR}/map.jsonl" ]] || return 0
  local view report
  for view in v1 v2 v3; do
    [[ -d "${TEXT_VIEWS_DIR}/${view}" ]] || continue
    report="${TEXT_VIEWS_DIR}/${view}.json"
    engine_rc=0
    ( cd "${TEXT_VIEWS_DIR}" && run_engine gitleaks dir \
        --gitleaks-ignore-path "${EMPTY_IGNORE}" \
        --config "${CONFIG}" \
        --no-banner \
        --exit-code 0 \
        --report-format json \
        --report-path "${report}" \
        -- "${view}" >/dev/null 2>&1 ) || engine_rc=$?
    if [[ "${engine_rc}" -ne 0 || ! -f "${report}" ]]; then
      echo "redaction-scan: FAIL — gitleaks failed on the text views (engine error, not a finding)" >&2
      exit 2
    fi
  done
  # Tracked and staged mode apply the working-tree fingerprints here; range mode
  # applies the tip's, together with its own findings, in apply_tip_fingerprints.
  local with_fingerprints=0 ignore=""
  if [[ "${MODE}" != "range" ]]; then
    with_fingerprints=1
    [[ -f "${TARGET_ROOT}/.gitleaksignore" ]] && ignore="${TARGET_ROOT}/.gitleaksignore"
  fi
  if ! "${PYTHON}" -I "${TEXT_VIEWS_PY}" finish "${TEXT_VIEWS_DIR}" "${CONFIG}" "${REPORTS}" "${ignore}" "${with_fingerprints}"; then
    exit 2
  fi
}

scan_commit_tree() {
  local sha="$1"
  local tree_root="${WORK_DIR}/tree-${sha}"
  local files_path="${WORK_DIR}/tree-${sha}.files"
  local path object_type target_path
  mkdir -p "${tree_root}"
  # Combined diff lists a merge path only when it differs from every parent, so
  # content brought in unchanged from one side is not charged to the merge.
  if ! git diff-tree -r --root --no-commit-id -c -z --diff-filter=AMT --name-only "${sha}" > "${files_path}"; then
    echo "redaction-scan: FAIL — cannot list changed blobs for commit ${sha:0:12}" >&2
    exit 2
  fi
  # A blob that equals one parent is not necessarily present at the range base:
  # a merge can restore a file from a side branch that an earlier commit
  # deleted, and a later commit can delete it again, leaving it in no diff and
  # no endpoint tree. For a merge, also list every path that differs from the
  # range base tree. A side that is the range start itself matches the base
  # blob and stays uncharged.
  if [[ -n "${RANGE_BASE}" ]] && git rev-parse --verify --quiet "${sha}^2" >/dev/null; then
    if ! git diff-tree -r -z --diff-filter=AMT --name-only "${RANGE_BASE}" "${sha}" >> "${files_path}"; then
      echo "redaction-scan: FAIL — cannot list blobs of merge ${sha:0:12} against the range base" >&2
      exit 2
    fi
  fi
  sort -z -u -o "${files_path}" "${files_path}"
  while IFS= read -r -d '' path; do
    [[ -z "${path}" ]] && continue
    object_type="$(git cat-file -t "${sha}:${path}" 2>/dev/null)" || {
      echo "redaction-scan: FAIL — cannot inspect ${sha:0:12}:${path}" >&2
      exit 2
    }
    [[ "${object_type}" == "blob" ]] || continue
    target_path="${tree_root}/${path}"
    mkdir -p "$(dirname "${target_path}")"
    if ! git show "${sha}:${path}" > "${target_path}"; then
      echo "redaction-scan: FAIL — cannot extract ${sha:0:12}:${path}" >&2
      exit 2
    fi
    scan_path "${path}" "${tree_root}"
  done < "${files_path}"
  build_text_views "${tree_root}" "${files_path}"
  rm -rf "${tree_root:?}"
}

scan_commit_trees() {
  local range="$1"
  local sha_list="${WORK_DIR}/commits-to-scan-trees"
  local list_rc=0 sha
  git log --format=%H "${range}" > "${sha_list}" 2>/dev/null || list_rc=$?
  if [[ "${list_rc}" -ne 0 ]]; then
    echo "redaction-scan: FAIL — cannot list commit trees for range=${range} (git exit ${list_rc})" >&2
    exit 2
  fi
  while IFS= read -r sha; do
    [[ -z "${sha}" ]] && continue
    scan_commit_tree "${sha}"
  done < "${sha_list}"
}

commit_message_variants() {
  # Sets COMMIT_MESSAGE_VARIANTS to the views of one commit's message
  # (text_views.py message): the raw bytes twice, and the decoded text twice
  # more when an encoding header exists. scan_commit_messages and the staleness
  # check share this one list. The object is read to a file first, so awk reads
  # all of it (no SIGPIPE on a large message under pipefail) and a git failure
  # is exit 2 rather than a missing header.
  local sha="$1" object="${WORK_DIR}/commit-object"
  if ! git cat-file commit "${sha}" > "${object}"; then
    echo "redaction-scan: FAIL: cannot read commit ${sha:0:12}" >&2
    exit 2
  fi
  COMMIT_MESSAGE_VARIANTS="plain spaced"
  # LC_ALL=C: a message body that is not valid in the locale (EUC-KR, EBCDIC)
  # must not stop awk before it answers.
  if LC_ALL=C awk '/^$/ { in_body = 1 } !in_body && /^encoding / { found = 1 } END { exit !found }' "${object}"; then
    COMMIT_MESSAGE_VARIANTS="plain spaced decoded decoded-spaced"
  fi
}

scan_commit_messages() {
  # gitleaks does not read commit messages: a key present only in a message
  # returns no findings while the same key in file content is found. Measured,
  # which is why this loop exists. Each message is the commit object's own text
  # (text_views.py message) and scanned as its raw bytes twice: as is, so a rule
  # anchored at the start of the message still matches, and with a leading
  # space, because the engine skips input whose first bytes look like a binary
  # (MZ, %PDF, BZh). A message with an encoding header is scanned a third time
  # as the text git shows. A log format cuts a message at a NUL byte, so the
  # object is read directly.
  local range="$1"
  local count=0 sha variant
  local sha_list="${WORK_DIR}/commits-to-scan"
  local list_rc=0
  git log --format=%H "${range}" > "${sha_list}" 2>/dev/null || list_rc=$?
  if [[ "${list_rc}" -ne 0 ]]; then
    echo "redaction-scan: FAIL: cannot list commits for range=${range} (git exit ${list_rc})" >&2
    exit 2
  fi
  while IFS= read -r sha; do
    [[ -z "${sha}" ]] && continue
    commit_message_variants "${sha}"
    for variant in ${COMMIT_MESSAGE_VARIANTS}; do
      report_index=$((report_index + 1))
      engine_rc=0
      git cat-file commit "${sha}" \
        | "${PYTHON}" -I "${TEXT_VIEWS_PY}" message "${variant}" \
        | gitleaks_stdin "${SCAN_IGNORE}" \
            --config "${CONFIG}" \
            --no-banner \
            --exit-code 0 \
            --report-format json \
            --report-path "${REPORTS}/${report_index}.json" \
            >/dev/null 2>&1 || engine_rc=$?
      if [[ "${engine_rc}" -ne 0 ]]; then
        # A message that cannot be decoded has named its charset just above.
        echo "redaction-scan: FAIL — could not scan commit ${sha:0:12} message (engine error, not a finding)" >&2
        exit 2
      fi
      if [[ -s "${REPORTS}/${report_index}.json" ]]; then
        annotate_report "${REPORTS}/${report_index}.json" "commit_message" "commit:${sha:0:12}"
      fi
    done
    count=$((count + 1))
  done < "${sha_list}"
  COMMIT_MESSAGES_SCANNED="${count}"
}

if [[ -z "${COMMIT_RANGE}" && "${MODE}" == "range" ]]; then
  COMMIT_RANGE="${RANGE}"
fi
if [[ -n "${COMMIT_RANGE}" ]]; then
  scan_commit_messages "${COMMIT_RANGE}"
fi

FILES_LIST="${WORK_DIR}/files-to-scan"
list_rc=0
list_scan_files > "${FILES_LIST}" || list_rc=$?
if [[ "${list_rc}" -ne 0 ]]; then
  echo "redaction-scan: FAIL: cannot list files for mode=${MODE} (git exit ${list_rc})" >&2
  exit 2
fi

# Range mode uses gitleaks' commit-aware scan for the blocking set. The tip
# file scan below supplies a warning only when the finding's secret is present
# in the same path at the range base revision.
RANGE_GIT_REPORT="${WORK_DIR}/range-git.json"
if [[ "${MODE}" == "range" ]]; then
  RANGE_TIP_IGNORE_ROOT="${WORK_DIR}/range-tip-ignore"
  RANGE_TIP_IGNORE_TYPE="$(git cat-file -t "${RANGE_TIP}:.gitleaksignore" 2>/dev/null || true)"
  if [[ "${RANGE_TIP_IGNORE_TYPE}" == "blob" ]]; then
    if [[ "$(git ls-tree "${RANGE_TIP}" -- .gitleaksignore | cut -c1-6)" == "120000" ]]; then
      echo "redaction-scan: FAIL — range tip .gitleaksignore is a symlink and is refused; commit the fingerprints as a regular file" >&2
      exit 1
    fi
    mkdir -p "${RANGE_TIP_IGNORE_ROOT}"
    if ! git show "${RANGE_TIP}:.gitleaksignore" > "${RANGE_TIP_IGNORE_ROOT}/.gitleaksignore"; then
      echo "redaction-scan: FAIL — could not read the range tip .gitleaksignore blob" >&2
      exit 2
    fi
  elif [[ -n "${RANGE_TIP_IGNORE_TYPE}" ]]; then
    echo "redaction-scan: FAIL — range tip .gitleaksignore is not a blob" >&2
    exit 2
  fi
  # Merge commits are excluded here: any --diff-merges value either charges a
  # merge for a file pulled in unchanged from one parent (first-parent) or
  # misses a secret introduced by the conflict resolution itself (combined,
  # which gitleaks does not parse). scan_commit_trees below covers merges
  # instead, via diff-tree -c, which lists only paths that actually differ
  # from every parent.
  engine_rc=0
  run_engine gitleaks git \
    --log-opts="${RANGE} --no-merges --text --no-textconv" \
    --gitleaks-ignore-path "${EMPTY_IGNORE}" \
    --config "${CONFIG}" \
    --no-banner \
    --exit-code 0 \
    --report-format json \
    --report-path "${RANGE_GIT_REPORT}" \
    "${TARGET_ROOT}" \
    >/dev/null 2>&1 || engine_rc=$?
  if [[ "${engine_rc}" -ne 0 ]]; then
    echo "redaction-scan: FAIL — gitleaks git could not scan range ${RANGE} (engine error, not a finding)" >&2
    exit 2
  fi
  if [[ ! -f "${RANGE_GIT_REPORT}" ]]; then
    echo "redaction-scan: FAIL — gitleaks git returned no report for range ${RANGE}" >&2
    exit 2
  fi

  # Git treats a deleted path marked -diff as binary, so gitleaks git may have
  # no finding to report even when the path held a secret in an earlier commit.
  # There is no tip blob to compare for positive base evidence in this case.
  DIFF_ATTRIBUTE_ERROR="${WORK_DIR}/diff-attribute-error"
  DIFF_ATTRIBUTE_PATHS="${WORK_DIR}/deleted-diff-paths"
  if ! "${PYTHON}" -I - "${RANGE}" "${RANGE_GIT_REPORT}" > "${DIFF_ATTRIBUTE_PATHS}" 2>"${DIFF_ATTRIBUTE_ERROR}" <<'PY'
import json
import subprocess
import sys

range_spec = sys.argv[1]
range_report_path = sys.argv[2]
try:
    with open(range_report_path, encoding="utf-8") as handle:
        range_rows = json.load(handle)
except (OSError, UnicodeError, json.JSONDecodeError):
    range_rows = None
reported_paths = set()
if isinstance(range_rows, list):
    reported_paths = {
        str(row.get("File", "")).replace("\\", "/").removeprefix("./")
        for row in range_rows
        if isinstance(row, dict) and row.get("File")
    }
deleted = subprocess.run(
    ["git", "log", "--format=", "--name-only", "-z", "--diff-filter=D", "--no-renames", range_spec],
    capture_output=True,
    check=False,
)
if deleted.returncode != 0:
    print(f"could not list deleted paths (git exit {deleted.returncode})", file=sys.stderr)
    raise SystemExit(1)

for path_bytes in deleted.stdout.split(b"\0"):
    if not path_bytes:
        continue
    path = path_bytes.decode("utf-8")
    attrs = subprocess.run(
        ["git", "check-attr", "-z", "diff", "--", path],
        capture_output=True,
        check=False,
    )
    if attrs.returncode != 0:
        print(f"could not read diff attribute for {path} (git exit {attrs.returncode})", file=sys.stderr)
        raise SystemExit(1)
    fields = attrs.stdout.split(b"\0")
    if (
        isinstance(range_rows, list)
        and len(fields) >= 3
        and fields[2] == b"unset"
        and path not in reported_paths
    ):
        print(path)
PY
  then
    reason="$(cat "${DIFF_ATTRIBUTE_ERROR}" 2>/dev/null)"
    echo "redaction-scan: FAIL — could not determine deleted -diff paths${reason:+: ${reason}}" >&2
    exit 2
  fi
  if [[ -s "${DIFF_ATTRIBUTE_PATHS}" ]]; then
    echo "redaction-scan: FAIL — cannot decide: gitleaks git may skip deleted path(s) marked -diff; inspect ${DIFF_ATTRIBUTE_PATHS}" >&2
    cat "${DIFF_ATTRIBUTE_PATHS}" >&2
    exit 2
  fi
  scan_commit_trees "${RANGE}"
fi

if [[ "${MODE}" == "range" ]]; then
  # gitleaks git reads the root ignore file as an exemption list, so its range
  # report can contain a finding from the file itself even when a loaded-rule
  # fingerprint should converge. Validate the selected tip blob through the
  # same filtered scan as tracked mode, then drop only that commit's rows for
  # this path. Earlier range-history rows remain blocking findings.
  if [[ "${RANGE_TIP_IGNORE_TYPE}" == "blob" ]]; then
    scan_fingerprint_file "${RANGE_TIP_IGNORE_ROOT}"
    if ! "${PYTHON}" - "${RANGE_GIT_REPORT}" "${RANGE_TIP}" <<'PY'
import json
import sys

report = sys.argv[1]
tip = sys.argv[2].lower()
with open(report, encoding="utf-8") as handle:
    rows = json.load(handle)
if not isinstance(rows, list):
    raise SystemExit(1)


def is_tip_commit(value):
    commit = str(value or "").lower()
    return bool(commit) and (tip.startswith(commit) or commit.startswith(tip))


rows = [
    row
    for row in rows
    if not (
        isinstance(row, dict)
        and str(row.get("File", "")).replace("\\", "/").removeprefix("./")
        == ".gitleaksignore"
        and is_tip_commit(row.get("Commit"))
    )
]
with open(report, "w", encoding="utf-8") as handle:
    json.dump(rows, handle)
PY
    then
      echo "redaction-scan: FAIL — could not filter the range tip .gitleaksignore report" >&2
      exit 2
    fi
  fi
  RANGE_IGNORE_SCANNED=1
fi

file_count=0
while IFS= read -r -d '' path; do
  [[ -z "${path}" ]] && continue
  file_count=$((file_count + 1))
  # A tracked symlink is judged by its stored target text, in every mode, in
  # one place: build_text_views reads the link target (range mode extracts the
  # committed blob, which is that text). The engine does not follow a link.
  scan_path "${path}"
done < "${FILES_LIST}"
# Range mode built the views of every commit's files in scan_commit_tree.
if [[ "${MODE}" != "range" ]]; then
  build_text_views "${TARGET_ROOT}" "${FILES_LIST}"
fi
scan_text_views

if [[ "${MODE}" == "range" && "${RANGE_TIP_IGNORE_TYPE}" == "blob" ]]; then
  apply_tip_fingerprints
fi

# Stale .gitleaksignore fingerprints (tracked mode only; a staged or range
# subset would make an untouched file's still-valid fingerprint read as
# stale purely because this run never scanned that file). A fingerprint is
# path:rule:line: it drifts as soon as a line above it shifts, so this reruns
# the same files — and, when this run also scanned commit messages, those
# same commits — with ignore-matching turned off, and reports any listed
# fingerprint that now matches nothing live. This never fails the scan on
# its own: the finding the drift exposes, if any, already fails on its own
# in the normal pass above, uncovered by any fingerprint that still matches
# it. A malformed .gitleaksignore (for example, a non-UTF-8 byte) is a
# distinct problem from drift and fails closed with its own named reason.
GITLEAKSIGNORE="${TARGET_ROOT}/.gitleaksignore"
STALE_FINGERPRINTS_FILE="${WORK_DIR}/stale-fingerprints.txt"
: > "${STALE_FINGERPRINTS_FILE}"
if [[ "${MODE}" == "tracked" && -f "${GITLEAKSIGNORE}" ]] \
  && grep -qvE '^[[:space:]]*(#|$)' "${GITLEAKSIGNORE}"; then
  UNFILTERED_REPORTS="${WORK_DIR}/reports-unfiltered"
  mkdir -p "${UNFILTERED_REPORTS}"
  ufi_index=0
  while IFS= read -r -d '' path; do
    [[ -z "${path}" ]] && continue
    [[ -f "${path}" ]] || continue
    ufi_index=$((ufi_index + 1))
    engine_rc=0
    run_engine gitleaks dir \
      --gitleaks-ignore-path "${EMPTY_IGNORE}" \
      --config "${CONFIG}" \
      --no-banner \
      --exit-code 0 \
      --report-format json \
      --report-path "${UNFILTERED_REPORTS}/${ufi_index}.json" \
      -- "${path}" \
      >/dev/null 2>&1 || engine_rc=$?
    if [[ "${engine_rc}" -ne 0 ]]; then
      echo "redaction-scan: FAIL — gitleaks failed on ${path} during the fingerprint-staleness check (engine error, not a finding)" >&2
      exit 2
    fi
    if grep -q '"RuleID"' "${UNFILTERED_REPORTS}/${ufi_index}.json"; then
      annotate_report "${UNFILTERED_REPORTS}/${ufi_index}.json" "file_content"
    fi
  done < "${FILES_LIST}"
  # A file the engine skips is found only through its text views, whose findings
  # text_views.py finish kept before applying the fingerprints.
  if [[ -f "${TEXT_VIEWS_DIR}/unfiltered.json" ]]; then
    cp "${TEXT_VIEWS_DIR}/unfiltered.json" "${UNFILTERED_REPORTS}/text-views.json" || {
      echo "redaction-scan: FAIL — could not read the text-view findings for the fingerprint-staleness check" >&2
      exit 2
    }
  fi

  # Commit-message findings (scan_commit_messages above) use gitleaks' stdin
  # fingerprint shape (no file, so "" instead of a path) and never appear in
  # the dir rescan above: without this, every .gitleaksignore entry exempting
  # one would always read as stale, even while actively suppressing a live
  # secret in the same run (measured with --commit-messages). The stdin
  # command reads the current folder's .gitleaksignore as well as the one it
  # is given (measured with -l debug, two "found .gitleaksignore file"
  # lines), so gitleaks_stdin runs it from the scratch folder with the empty
  # file, which is what actually disables it.
  if [[ -n "${COMMIT_RANGE}" ]]; then
    ufm_index=0
    while IFS= read -r sha; do
      [[ -z "${sha}" ]] && continue
      # The same readings of the message as scan_commit_messages.
      commit_message_variants "${sha}"
      for variant in ${COMMIT_MESSAGE_VARIANTS}; do
        ufm_index=$((ufm_index + 1))
        engine_rc=0
        git cat-file commit "${sha}" \
          | "${PYTHON}" -I "${TEXT_VIEWS_PY}" message "${variant}" \
          | gitleaks_stdin "${EMPTY_IGNORE}" \
              --config "${CONFIG}" \
              --no-banner \
              --exit-code 0 \
              --report-format json \
              --report-path "${UNFILTERED_REPORTS}/commit-${ufm_index}.json" \
              >/dev/null 2>&1 || engine_rc=$?
        if [[ "${engine_rc}" -ne 0 ]]; then
          echo "redaction-scan: FAIL — could not scan commit ${sha:0:12} message during the fingerprint-staleness check (engine error, not a finding)" >&2
          exit 2
        fi
        if grep -q '"RuleID"' "${UNFILTERED_REPORTS}/commit-${ufm_index}.json"; then
          annotate_report "${UNFILTERED_REPORTS}/commit-${ufm_index}.json" "commit_message" "commit:${sha:0:12}"
        fi
      done
    done < "${WORK_DIR}/commits-to-scan"
  fi

  STALE_CHECK_ERROR="${WORK_DIR}/stale-check-error"
  if ! "${PYTHON}" -I - "${GITLEAKSIGNORE}" "${UNFILTERED_REPORTS}" "${STALE_FINGERPRINTS_FILE}" \
    "${COMMIT_RANGE:+1}" \
    > "${STALE_CHECK_ERROR}" <<'PY'
import json
import pathlib
import sys

ignore_path, reports_dir, out_path = (
    pathlib.Path(sys.argv[1]),
    pathlib.Path(sys.argv[2]),
    pathlib.Path(sys.argv[3]),
)
commit_messages_scanned = len(sys.argv) > 4 and sys.argv[4] == "1"

try:
    ignore_text = ignore_path.read_text(encoding="utf-8")
except (OSError, UnicodeDecodeError) as exc:
    print(f"cannot read {ignore_path}: {exc}")
    sys.exit(1)

listed = []
for line in ignore_text.splitlines():
    stripped = line.strip()
    if not stripped or stripped.startswith("#"):
        continue
    # A commit-message fingerprint has no file, so it starts with the
    # separator (":rule:line"). This run only rescans commit messages when
    # it scanned them in the first place: without that, such an entry
    # cannot be told apart from stale, so it is left unchecked rather than
    # reported stale on an absence this run never looked at (the same
    # principle a staged/range file subset already gets, above).
    if stripped.startswith(":") and not commit_messages_scanned:
        continue
    path, separator, remainder = stripped.partition(":")
    normalized = f"{path.replace(chr(92), '/')}{separator}{remainder}"
    listed.append((stripped, normalized))

live = set()
for report in sorted(pathlib.Path(reports_dir).glob("*.json")):
    try:
        rows = json.loads(report.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        continue
    for row in rows:
        fingerprint = row.get("Fingerprint")
        if fingerprint:
            path, separator, remainder = fingerprint.partition(":")
            live.add(f"{path.replace(chr(92), '/')}{separator}{remainder}")

stale = [original for original, normalized in listed if normalized not in live]
out_path.write_text("".join(f"{fp}\n" for fp in stale), encoding="utf-8")
PY
  then
    reason="$(cat "${STALE_CHECK_ERROR}" 2>/dev/null)"
    echo "redaction-scan: FAIL — could not check .gitleaksignore for stale fingerprints${reason:+: ${reason}}" >&2
    exit 2
  fi
fi

STALE_COUNT="$(wc -l < "${STALE_FINGERPRINTS_FILE}" | tr -d ' ')"
if [[ "${STALE_COUNT}" -gt 0 ]]; then
  echo "redaction-scan: WARNING — ${STALE_COUNT} .gitleaksignore fingerprint(s) match no current finding (stale; the exempted line likely shifted or was removed); review ${GITLEAKSIGNORE}:" >&2
  cat "${STALE_FINGERPRINTS_FILE}" >&2
fi

FINDINGS_FILE="${WORK_DIR}/findings.txt"
PREEXISTING_FILE="${WORK_DIR}/preexisting.txt"
BASE_EVIDENCE_DIR="${WORK_DIR}/base-evidence"
mkdir -p "${BASE_EVIDENCE_DIR}"
CLASSIFY_ERROR="${WORK_DIR}/classify-error"
classify_rc=0
"${PYTHON}" -I - "${REPORTS}" "${FINDINGS_FILE}" "${PREEXISTING_FILE}" "${MODE}" "${RANGE_GIT_REPORT}" "${RANGE_BASE}" "${CONFIG}" "${BASE_EVIDENCE_DIR}" "${ENGINE_WRAPPER}" "${ENGINE_SHELL}" "${EMPTY_IGNORE}" > /dev/null 2>"${CLASSIFY_ERROR}" <<'PY' || classify_rc=$?
import hashlib
import json
import pathlib
import re
import subprocess
import sys

reports, findings_path, preexisting_path, mode, range_report_path, range_base, config, evidence_dir, engine, engine_shell, empty_ignore = (
    pathlib.Path(sys.argv[1]),
    pathlib.Path(sys.argv[2]),
    pathlib.Path(sys.argv[3]),
    sys.argv[4],
    pathlib.Path(sys.argv[5]),
    sys.argv[6],
    pathlib.Path(sys.argv[7]),
    pathlib.Path(sys.argv[8]),
    sys.argv[9],
    sys.argv[10],
    sys.argv[11],
)
MASKS = (
    (re.compile(r"(AKIA)[0-9A-Z]{16}"), r"\1****************"),
    (re.compile(r"(gh[pousr]_)[A-Za-z0-9]{8,}"), r"\1********"),
    (re.compile(r"(xox[baprs]-)[A-Za-z0-9-]{8,}"), r"\1********"),
    (re.compile(r"(sk-ant-)[A-Za-z0-9_-]{8,}"), r"\1********"),
    (re.compile(r"(sk-)[A-Za-z0-9]{8,}"), r"\1********"),
    (re.compile(r"(Bearer )[A-Za-z0-9._-]{8,}"), r"\1********"),
    (re.compile(r"""(=\s*["'])[^"']{8,}(["'])"""), r"\1***\2"),
)


def canonical_path(value):
    value = (value or "").replace("\\", "/")
    while value.startswith("./"):
        value = value[2:]
    return value


def finding_key(row):
    fingerprint = row.get("Fingerprint")
    commit = row.get("Commit")
    if isinstance(fingerprint, str) and fingerprint:
        if isinstance(commit, str) and commit and fingerprint.startswith(commit + ":"):
            fingerprint = fingerprint[len(commit) + 1 :]
        return ("fingerprint", canonical_path(fingerprint))

    # Gitleaks normally supplies Fingerprint. Keep a fail-closed fallback for
    # engine output that omits it, while avoiding the secret in the key itself.
    secret = row.get("Secret")
    secret_hash = hashlib.sha256(str(secret).encode("utf-8")).hexdigest()
    return (
        "fields",
        canonical_path(row.get("File")),
        row.get("RuleID"),
        row.get("StartLine"),
        row.get("EndLine"),
        secret_hash,
    )


def render(row):
    file_ = row.get("File", "?")
    start_value = row.get("StartLine")
    start = start_value if isinstance(start_value, int) and not isinstance(start_value, bool) else 0
    snippet = (row.get("Match") or "").strip()
    for pattern, replacement in MASKS:
        snippet = pattern.sub(replacement, snippet)
    return "  {file}:{line}  [{rule}] {desc}  :: {snippet}".format(
        file=file_,
        line=start,
        rule=row.get("RuleID", "?"),
        desc=row.get("Description", ""),
        snippet=snippet[:160],
    )


def load_range_json(path, label):
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        print(f"could not parse {label}: {error}", file=sys.stderr)
        raise SystemExit(1)
    if not isinstance(value, list):
        print(f"could not parse {label}: expected a JSON array", file=sys.stderr)
        raise SystemExit(1)
    return value


range_rows = []
if mode == "range":
    range_rows = load_range_json(range_report_path, "range gitleaks report")
    if any(not isinstance(row, dict) for row in range_rows):
        print("could not parse range gitleaks report: expected finding objects", file=sys.stderr)
        raise SystemExit(1)
    if any(not isinstance(row.get("File"), str) or not row["File"] for row in range_rows):
        print(
            "could not parse range gitleaks report: expected non-empty File fields",
            file=sys.stderr,
        )
        raise SystemExit(1)
range_keys = {finding_key(row) for row in range_rows if row.get("File")}

blocking = set()
preexisting = set()
base_findings_by_path = {}


def base_findings(file_):
    """Scan each base path once with the same generated gitleaks config."""
    if file_ in base_findings_by_path:
        return base_findings_by_path[file_]

    try:
        base_blob = subprocess.run(
            ["git", "show", f"{range_base}:{file_}"],
            capture_output=True,
            check=False,
        )
    except OSError as error:
        print(f"could not read base blob for {file_}: {error}", file=sys.stderr)
        raise SystemExit(1)

    if base_blob.returncode != 0:
        base_findings_by_path[file_] = set()
        return base_findings_by_path[file_]

    base_path = evidence_dir / file_
    try:
        base_path.parent.mkdir(parents=True, exist_ok=True)
        base_path.write_bytes(base_blob.stdout)
    except OSError as error:
        print(f"could not materialize base blob for {file_}: {error}", file=sys.stderr)
        raise SystemExit(1)

    report_path = evidence_dir / f"{hashlib.sha256(file_.encode('utf-8')).hexdigest()}.json"
    try:
        base_scan = subprocess.run(
            [
                engine_shell,
                engine,
                "gitleaks",
                "dir",
                # A base .gitleaksignore materialized here earlier must not
                # exempt the evidence of another path.
                "--gitleaks-ignore-path",
                empty_ignore,
                "--config",
                str(config),
                "--no-banner",
                "--exit-code",
                "0",
                "--report-format",
                "json",
                "--report-path",
                str(report_path),
                "--",
                file_,
            ],
            cwd=evidence_dir,
            capture_output=True,
            check=False,
        )
    except OSError as error:
        print(f"could not scan base blob for {file_}: {error}", file=sys.stderr)
        raise SystemExit(1)
    if base_scan.returncode != 0:
        print(f"gitleaks failed while scanning base blob for {file_}", file=sys.stderr)
        raise SystemExit(1)

    try:
        rows = json.loads(report_path.read_text(encoding="utf-8")) if report_path.exists() else []
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        print(f"could not parse base gitleaks report for {file_}: {error}", file=sys.stderr)
        raise SystemExit(1)
    if not isinstance(rows, list):
        print(f"could not parse base gitleaks report for {file_}: expected a JSON array", file=sys.stderr)
        raise SystemExit(1)

    base_findings_by_path[file_] = {
        (row.get("RuleID"), row.get("Secret"))
        for row in rows
        if isinstance(row, dict) and row.get("RuleID") and isinstance(row.get("Secret"), str)
    }
    return base_findings_by_path[file_]

# The gitleaks git report is part of the blocking set. This includes findings in
# files that were added and deleted inside the range, which the tip scan cannot
# see.
if mode == "range":
    for row in range_rows:
        if row.get("File"):
            blocking.add(render(row))

for report in sorted(reports.glob("*.json")):
    try:
        rows = json.loads(report.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        continue
    for row in rows:
        line_text = render(row)
        if mode != "range" or row.get("Origin") == "commit_message":
            blocking.add(line_text)
            continue

        file_ = canonical_path(row.get("File"))
        if finding_key(row) in range_keys:
            blocking.add(line_text)
            continue

        secret = row.get("Secret")
        if not isinstance(secret, str) or not secret or not file_ or not range_base:
            blocking.add(line_text)
            continue

        if (row.get("RuleID"), secret) in base_findings(file_):
            preexisting.add(line_text)
        else:
            blocking.add(line_text)

findings_path.write_text(
    "".join(f"{line}\n" for line in sorted(blocking)), encoding="utf-8"
)
preexisting_path.write_text(
    "".join(f"{line}\n" for line in sorted(preexisting)), encoding="utf-8"
)
PY
if [[ "${classify_rc}" -ne 0 ]]; then
  reason="$(cat "${CLASSIFY_ERROR}" 2>/dev/null)"
  echo "redaction-scan: FAIL — could not classify range findings${reason:+: ${reason}}" >&2
  exit 2
fi

FINDINGS="$(wc -l < "${FINDINGS_FILE}" | tr -d ' ')"
PREEXISTING_COUNT="$(wc -l < "${PREEXISTING_FILE}" | tr -d ' ')"

if [[ "${VERBOSE}" -eq 1 ]]; then
  echo "redaction-scan: mode=${MODE} range=${RANGE:-none} files=${file_count} commit-messages=${COMMIT_MESSAGES_SCANNED} org-rules=${EXTRA_RULE_COUNT} org-rules-source=${EXTRA_SOURCE} profile=${REDACTION_PROFILE} export-only-skipped=${EXTRA_EXPORT_ONLY_SKIPPED} pre-existing=${PREEXISTING_COUNT} stale-fingerprints=${STALE_COUNT} config=$(basename "${CONFIG}") engine=$(run_engine gitleaks version 2>/dev/null | head -1) root=${TARGET_ROOT}"
fi

if [[ "${PREEXISTING_COUNT}" -gt 0 ]]; then
  echo "redaction-scan: WARNING — ${PREEXISTING_COUNT} pre-existing finding(s) found in the range base blob (not blocking in range mode, still exempt only via .gitleaksignore):" >&2
  cat "${PREEXISTING_FILE}" >&2
fi

if [[ "${FINDINGS}" -gt 0 ]]; then
  echo "redaction-scan: FAIL: ${FINDINGS} finding(s) (profile=${REDACTION_PROFILE}, fail-closed, pre-existing=${PREEXISTING_COUNT}, stale-fingerprints=${STALE_COUNT}, root=${TARGET_ROOT})" >&2
  cat "${FINDINGS_FILE}" >&2
  echo "redaction-scan: fix, or exempt with a .gitleaksignore fingerprint, then re-run." >&2
  exit 1
fi

echo "redaction-scan: OK: 0 findings (mode=${MODE}, files=${file_count}, commit-messages=${COMMIT_MESSAGES_SCANNED}, org-rules=${EXTRA_RULE_COUNT}, org-rules-source=${EXTRA_SOURCE}, profile=${REDACTION_PROFILE}, export-only-skipped=${EXTRA_EXPORT_ONLY_SKIPPED}, pre-existing=${PREEXISTING_COUNT}, stale-fingerprints=${STALE_COUNT}, read-proof-tokens ack-<12 hex> are allowlisted, root=${TARGET_ROOT})"
exit 0
