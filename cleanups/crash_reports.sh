#!/usr/bin/env bash
#
# cleanups/crash_reports.sh
# Remove old crash/diagnostic reports
# Risk: LOW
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
clean_crash_reports() {
  local days="${DAYS_OLD:-30}"
  header "Cleaning crash reports older than ${days} days"

  local rc=0 blocked=0 attempted=0 blocked_dirs=""
  local dir
  while IFS= read -r dir; do
    if [ ! -d "$dir" ]; then
      log "Directory not found: ${dir} — skipping."
      continue
    fi

    # System-wide report dirs (e.g. /Library/Logs/DiagnosticReports) are
    # outside the allowed deletion roots (Task 0.4) — skip with a reason
    # instead of attempting deletion. Existence-gated: a missing dir is
    # simply nothing to clean, but an existing dir we may not touch is a
    # blocked target that must surface, never silent success (Task 9.3).
    # The probe runs in a subshell: a rejected path is recorded as a failed
    # target, and whether this one is a skip is known only after the loop.
    if ! (validate_deletion_path "$dir") >/dev/null 2>&1; then
      log "Skipping out-of-scope directory: ${dir} — outside the allowed deletion roots."
      blocked_dirs="${blocked_dirs}${dir}"$'\n'
      blocked=$((blocked + 1))
      continue
    fi

    attempted=$((attempted + 1))

    # Platform-correct filters (issue #109): the name patterns come from
    # platform_crash_name_patterns — .crash/.diag/.ips on macOS; on Linux
    # apport dirs match *.crash and the systemd-coredump dir matches
    # core.* files, so the module is no longer a no-op there.
    local -a name_args=()
    local _pattern _first=1
    while IFS= read -r _pattern; do
      [ -n "$_pattern" ] || continue
      if [ "$_first" -eq 1 ]; then
        name_args+=("(" -name "$_pattern")
        _first=0
      else
        name_args+=(-o -name "$_pattern")
      fi
    done < <(platform_crash_name_patterns "$dir")
    name_args+=(")")

    log "Scanning ${dir} for crash files older than ${days} days..."
    safe_find_delete "$dir" -type f "${name_args[@]}" -mtime "+${days}" || rc=$?
  done < <(platform_crash_dirs)

  if (( attempted == 0 && blocked > 0 )); then
    rc="$MDOCTOR_SAFE_ERR_PROTECTED_TARGET"
  fi
  # Dry-run maps every block to an expected skip (Task 9.3 case); force
  # mode propagates, so the message below only fires on real failures.
  rc="$(handle_cleanup_rc "$rc")"
  # A blocked dir is an expected skip, unless a forced run had none in
  # scope: then each one is the reason the module fails.
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    if [ "$attempted" -eq 0 ] && [ "$rc" -ne 0 ]; then
      safety_record_failure "$rc" "$dir" "outside the allowed deletion roots"
    else
      safety_record_skip "$dir" "outside the allowed deletion roots"
    fi
  done <<< "$blocked_dirs"
  if [ "$rc" -eq "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET" ]; then
    log "Module 'crash_reports' blocked: every crash directory is outside the allowed deletion roots — nothing was cleaned."
  elif [ "$rc" -ne 0 ]; then
    log "Module 'crash_reports' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'crash_reports')"
  fi
  return "$rc"
}
