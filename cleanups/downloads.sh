#!/usr/bin/env bash
#
# cleanups/downloads.sh
# Large files in Downloads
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
clean_downloads_large_files() {
  local rc=0
  local days="${DAYS_OLD:-7}"
  header "Listing large files in Downloads (>500MB, older than ${days} days) — report only"
  # Issue #112: report-only by design. The deletion was never enabled (the
  # safe_find_delete call was commented out since import) and ~/Downloads
  # is outside the allowed deletion roots in lib/safety.sh, so this module
  # only ever lists matches. It is registered SAFE, runs no destructive
  # pre-flight, and is excluded from the engine's CLEANUP_STEPS. The
  # find runs directly (not via dry-run-gated run_cmd_args) so the report
  # is produced in every mode. -size uses the byte suffix: +524288000c is
  # 500 MiB on GNU/BSD find AND BusyBox find (which rejects the M suffix,
  # e.g. the bash:3.2 CI image) — issue #112 CI fix.
  if [ ! -d "${HOME}/Downloads" ]; then
    log "No ~/Downloads directory found."
    return 0
  fi

  # Issue #288 (clean-safety-8): each match is listed with its size and a
  # ~-abbreviated path, then a total, or an explicit empty state. NUL-
  # delimited (a name may contain a newline); no find -printf (BusyBox).
  # The find exit code rides in a sentinel record after the matches.
  local f kb shown total_kb=0 n=0 find_rc=0
  while IFS= read -r -d '' f; do
    case "$f" in
      _MDOCTOR_FIND_RC_*)
        find_rc="${f#_MDOCTOR_FIND_RC_}"
        continue
        ;;
    esac
    shown="$f"
    case "$shown" in
      "$HOME"/*) shown="~${shown#"$HOME"}" ;;
    esac
    kb="$(file_apparent_kb "$f")" || kb=""
    n=$((n + 1))
    if [ -n "$kb" ]; then
      total_kb=$((total_kb + kb))
      printf '  %10s  %s\n' "$(format_size_kb "$kb")" "$shown"
    else
      printf '  %10s  %s\n' "?" "$shown"
    fi
  done < <(
    find "${HOME}/Downloads" -type f -size +524288000c -mtime "+${days}" -print0 2>/dev/null
    printf '_MDOCTOR_FIND_RC_%s\0' "$?"
  )
  if [ "$n" -eq 0 ]; then
    log "No large files (>500MB, older than ${days}d) found in ~/Downloads."
  else
    log "Total: ${n} large file(s), $(format_size_kb "$total_kb") — review and delete them yourself."
  fi
  [ "$find_rc" -eq 0 ] || rc="$find_rc"
  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'downloads' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'downloads')"
  return "$rc"
}
