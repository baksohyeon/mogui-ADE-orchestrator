# Shared worktree-path check for the four *-worker-pretrust scripts.
# Source this file; call pretrust_require_worktree_path before touching any file.
# Refuses (exit 2, one stderr line) an empty or relative path, a line break,
# glob characters, "." or ".." segments, the filesystem root (typed or reached
# through a symlink), and the home directory or any ancestor of it (typed or by
# real path). Existence is not checked here: each script keeps its own
# host-specific checks. A full worktree-root allowlist is not enforced here.

pretrust_refuse() {
  printf 'ERROR worktree path %s\n' "$1" >&2
  exit 2
}

# bash keeps exactly two leading slashes in pwd -P; collapse them so "//x"
# compares as "/x".
pretrust_collapse_slashes() {
  local value=$1
  while [[ "$value" == //* ]]; do value=${value#/}; done
  printf '%s' "$value"
}

pretrust_real_dir() {
  local resolved
  resolved=$(cd -P -- "$1" 2>/dev/null && pwd -P) || resolved=$1
  pretrust_collapse_slashes "$resolved"
}

pretrust_require_worktree_path() {
  local path=$1 home real_home real_path candidate home_form
  [[ -n "$path" ]] || pretrust_refuse 'must not be empty'
  [[ "$path" != *$'\n'* && "$path" != *$'\r'* ]] || pretrust_refuse 'must not contain a line break'
  [[ "$path" == /* ]] || pretrust_refuse "must be absolute: $path"
  case "$path" in
    */.|*/..|*/./*|*/../*) pretrust_refuse 'must not contain . or .. components' ;;
    *[\*\?\[\]]*) pretrust_refuse 'must not contain glob characters' ;;
  esac
  while [[ "$path" == */ ]]; do path=${path%/}; done
  [[ -n "$path" ]] || pretrust_refuse 'must not be the filesystem root'
  path=$(pretrust_collapse_slashes "$path")
  real_path=$(pretrust_real_dir "$path")
  [[ "$path" != / && "$real_path" != / ]] || pretrust_refuse 'must not be the filesystem root'
  PRETRUST_WORKTREE_PATH=$path

  home=${HOME:-}
  # With HOME unset or empty, bash resolves ~ through the passwd entry, so the
  # home refusal still has a directory to compare against.
  [[ -n "$home" ]] || home=$(unset HOME; printf '%s' ~)
  while [[ "$home" == */ ]]; do home=${home%/}; done
  [[ -z "$home" || "$home" != /* ]] && return 0
  home=$(pretrust_collapse_slashes "$home")
  real_home=$(pretrust_real_dir "$home")
  # A path equal to home, or a prefix of it, is the home directory or an ancestor.
  for candidate in "$path" "$real_path"; do
    for home_form in "$home" "$real_home"; do
      if [[ "$home_form/" == "$candidate/"* ]]; then
        pretrust_refuse 'must not be the home directory or one of its ancestors'
      fi
    done
  done
  return 0
}
