#!/usr/bin/env bash
#
# cleanups/caches.sh
# User caches cleanup
#


# Module context contract (Task 9.1): the 11 globals this module reads are
# declared by mdoctor_context_init in lib/context.sh. Fail loudly when a
# caller sources this file without the initializer instead of running on
# uncontrolled defaults.
# Required cleanups inputs: DRY_RUN, DAYS_OLD, LOGFILE, STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi
# _caches_running_app NAME — rc 0 and prints the process name when the app
# owning cache entry NAME is running. Candidates (issue #261): NAME itself,
# the last segment of a bundle id (com.apple.Safari -> Safari) and the
# first word of a hyphenated tool name (claude-cli-nodejs -> claude).
# Candidates with regex characters are dropped (pgrep -x takes a pattern).
# A missing pgrep fails open (rc 1), as in cleanups/browser.sh.
_caches_running_app() {
  command -v pgrep >/dev/null 2>&1 || return 1
  local name="${1-}" cand seen=" " bundle_app=""
  # Only a reverse-DNS name (two dots or more) yields its last segment.
  case "$name" in
    *.*.*) bundle_app="${name##*.}" ;;
  esac
  for cand in "$name" "$bundle_app" "${name%%-*}"; do
    case "$cand" in
      ''|?|??|*[!A-Za-z0-9_-]*) continue ;;
    esac
    case "$seen" in
      *" ${cand} "*) continue ;;
    esac
    seen="${seen}${cand} "
    if pgrep -x "$cand" >/dev/null 2>&1; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

# _caches_skip_entry PATH — safe_remove_children skip hook: rc 0 keeps
# PATH. Deleting a cache under a running app can break that app, so its
# cache is skipped and reported (issue #261). Homebrew's cache is left to
# `brew cleanup`, which dev_caches runs (issue #262) — on macOS and for
# Linuxbrew (~/.cache/Homebrew) alike.
_caches_skip_entry() {
  local entry="${1-}" name proc=""
  name="${entry##*/}"
  if [ "$name" = "Homebrew" ] && command -v brew >/dev/null 2>&1; then
    log "Skipping ${entry}: left to brew cleanup."
    return 0
  fi
  # App caches are directories; a loose file has no owning app to probe.
  [ -d "$entry" ] && [ ! -L "$entry" ] || return 1
  proc="$(_caches_running_app "$name")" || return 1
  log "Skipping ${entry}: ${proc} is running."
  safety_record_skip "$entry" "app running (${proc})"
  return 0
}

clean_user_caches() {
  local rc=0
  local cache_dir
  cache_dir="$(platform_cache_dir)"
  header "Cleaning user caches (${cache_dir})"
  if [ -d "$cache_dir" ]; then
    local _MDOCTOR_SAFETY_SKIP_FN=_caches_skip_entry
    safe_remove_children "$cache_dir" || rc=$?
  else
    log "No cache directory found at ${cache_dir}."
  fi
  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'caches' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'caches')"
  return "$rc"
}
