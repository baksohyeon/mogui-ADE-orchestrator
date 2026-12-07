# Shared worktree-path check for the four *-worker-pretrust scripts.
# Source this file; call pretrust_require_worktree_path before touching any file.
# Refuses (exit 2, one stderr line) an empty or relative path, a line break,
# glob characters, "." or ".." segments, the filesystem root, and the home
# directory (as typed, and by resolved real path). Existence is not checked
# here: each script keeps its own host-specific checks.

pretrust_refuse() {
  printf 'ERROR worktree path %s\n' "$1" >&2
  exit 2
}

pretrust_require_worktree_path() {
  local path=$1 home real_home real_path
  [[ -n "$path" ]] || pretrust_refuse 'must not be empty'
  [[ "$path" == /* ]] || pretrust_refuse "must be absolute: $path"
  [[ "$path" != *$'\n'* && "$path" != *$'\r'* ]] || pretrust_refuse 'must not contain a line break'
  case "$path" in
    */.|*/..|*/./*|*/../*) pretrust_refuse 'must not contain . or .. components' ;;
    *[\*\?\[\]]*) pretrust_refuse 'must not contain glob characters' ;;
  esac
  while [[ "$path" == */ ]]; do path=${path%/}; done
  [[ -n "$path" ]] || pretrust_refuse 'must not be the filesystem root'

  home=${HOME:-}
  while [[ "$home" == */ ]]; do home=${home%/}; done
  [[ -z "$home" ]] && return 0
  real_home=$(cd -P -- "$home" 2>/dev/null && pwd -P) || real_home=$home
  real_path=$(cd -P -- "$path" 2>/dev/null && pwd -P) || real_path=$path
  if [[ "$path" == "$home" || "$path" == "$real_home" || "$real_path" == "$real_home" ]]; then
    pretrust_refuse 'must not be the home directory'
  fi
  return 0
}
