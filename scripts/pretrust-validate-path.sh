# Shared worktree-path check for the four *-worker-pretrust scripts.
# Source this file; call pretrust_require_worktree_path before touching any file.
# Refuses (exit 2, one stderr line) an empty or relative path, a line break,
# glob characters, "." or ".." segments, the filesystem root (typed or reached
# through a symlink), the home directory or any ancestor of it (typed or by real
# path), and any path that is not the top level of a git work tree. The last
# check is measured with `git rev-parse --show-toplevel`, so a plain directory
# or a subdirectory of a repository is refused, while a repository root and a
# linked worktree are accepted. Existence of the directory is part of that
# measurement and needs `git` on PATH (a missing git is named as the cause);
# each script keeps its other host-specific checks.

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

# CDPATH= keeps cd from printing the directory it found through CDPATH. The
# external pwd asks the kernel for the directory (getcwd), so it returns the
# on-disk case on a case-insensitive volume, as git does; the builtin keeps the
# typed case and is only the fallback when no external pwd can run.
pretrust_real_dir() {
  local resolved
  resolved=$(CDPATH= cd -P -- "$1" 2>/dev/null && { env pwd -P 2>/dev/null || pwd -P; }) || resolved=$1
  pretrust_collapse_slashes "$resolved"
}

# Resolve the deepest existing ancestor of a path with pretrust_real_dir and put
# the missing tail back, so a home that does not exist yet is still compared by
# the on-disk spelling of the directory it would live in.
pretrust_real_path_or_prefix() {
  local probe=$1 tail=""
  while [[ "$probe" != / && ! -d "$probe" ]]; do
    tail="/${probe##*/}$tail"
    probe=${probe%/*}
    [[ -n "$probe" ]] || probe=/
  done
  pretrust_collapse_slashes "$(pretrust_real_dir "$probe")$tail"
}

# Refuse the home directory and every ancestor of it. With HOME unset or empty,
# bash resolves ~ through the passwd entry, so there is still a directory to
# compare against; with no absolute home at all there is nothing to refuse.
pretrust_refuse_home_or_ancestor() {
  local path=$1 real_path=$2 home real_home candidate home_form
  home=${HOME:-}
  [[ -n "$home" ]] || home=$(unset HOME; printf '%s' ~)
  while [[ "$home" == */ ]]; do home=${home%/}; done
  [[ -n "$home" && "$home" == /* ]] || return 0
  real_home=$(pretrust_real_path_or_prefix "$home")
  for candidate in "$path" "$real_path"; do
    for home_form in "$home" "$real_home"; do
      if [[ "$home_form/" == "$candidate/"* ]]; then
        pretrust_refuse 'must not be the home directory or one of its ancestors'
      fi
    done
  done
}

# Accept only the top level of a git work tree (a repository root or a linked
# worktree): git must report a top level and it must be the path itself.
pretrust_require_git_toplevel() {
  local path=$1 real_path=$2 top reason
  command -v git >/dev/null 2>&1 \
    || pretrust_refuse 'git was not found on PATH, which this check needs to confirm a git work tree'
  # Clears the variables that change which repository git reads: GIT_DIR,
  # GIT_WORK_TREE, GIT_INDEX_FILE, GIT_COMMON_DIR, GIT_OBJECT_DIRECTORY and
  # GIT_ALTERNATE_OBJECT_DIRECTORIES. GIT_CEILING_DIRECTORIES is
  # left alone: it only stops the upward search, so it can turn a subdirectory
  # into a refusal (already the verdict) and never makes a top level fail.
  top=$(unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES; git -C "$path" rev-parse --show-toplevel 2>/dev/null) || {
    # Keep one stderr line, but carry git's first line so a cause that is not the
    # path (for example "dubious ownership") is not reported as the path's fault.
    reason=$(unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES; git -C "$path" rev-parse --show-toplevel 2>&1 >/dev/null) || :
    reason=${reason%%$'\n'*}
    pretrust_refuse "must be the top level of a git work tree${reason:+ (git: $reason)}"
  }
  [[ "$(pretrust_real_dir "$top")" == "$real_path" ]] \
    || pretrust_refuse 'must be the top level of a git work tree, not a subdirectory'
}

pretrust_require_worktree_path() {
  local path=$1 real_path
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

  pretrust_refuse_home_or_ancestor "$path" "$real_path"
  pretrust_require_git_toplevel "$path" "$real_path"
}
