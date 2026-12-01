#!/usr/bin/env bash

# Print the owner/repository slug from a supported GitHub remote URL.
# Return 2 when the URL names github.com but its owner/repository cannot be parsed.
repo_slug() {
  [ "$#" -eq 1 ] || return 1
  local remote_url authority_path authority host host_without_port port path owner repository
  remote_url=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$remote_url" in
    *://*)
      authority_path="${remote_url#*://}"
      case "$authority_path" in
        */*)
          authority="${authority_path%%/*}"
          path="${authority_path#*/}"
          ;;
        *)
          authority="$authority_path"
          path=""
          ;;
      esac
      host="${authority##*@}"
      host_without_port="${host%%:*}"
      case "$host_without_port" in
        github.com|www.github.com|ssh.github.com) ;;
        *) return 1 ;;
      esac
      case "$host" in
        "$host_without_port") ;;
        "$host_without_port":*)
          port="${host#${host_without_port}:}"
          case "$port" in
            ''|*[!0-9]*) return 2 ;;
          esac
          ;;
        *) return 2 ;;
      esac
      ;;
    git@github.com:*|git@www.github.com:*|git@ssh.github.com:*)
      authority_path="${remote_url#git@}"
      host="${authority_path%%:*}"
      path="${authority_path#*:}"
      case "$host" in
        github.com|www.github.com|ssh.github.com) ;;
        *) return 1 ;;
      esac
      ;;
    *) return 1 ;;
  esac
  path="${path%.git}"
  case "$path" in
    */*) ;;
    *) return 2 ;;
  esac
  case "$path" in
    ''|/*|*/|*//*|*/*/*) return 2 ;;
  esac
  owner="${path%%/*}"
  repository="${path#*/}"
  [ -n "$owner" ] && [ -n "$repository" ] || return 2
  case "$owner$repository" in
    *[!A-Za-z0-9_.-]*) return 2 ;;
  esac
  case "$repository" in .|..) return 2 ;; esac
  printf '%s/%s\n' "$owner" "$repository"
}
