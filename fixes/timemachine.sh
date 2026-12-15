#!/usr/bin/env bash
#
# fixes/timemachine.sh
# Time Machine backup repair and verification
# Risk: MED — verification may take a long time
#


# Module context contract (Task 9.1): the 11 globals this module reads are
# declared by mdoctor_context_init in lib/context.sh. Fail loudly when a
# caller sources this file without the initializer instead of running on
# uncontrolled defaults.
# Required fixes inputs: DRY_RUN, DAYS_OLD, LOGFILE, STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi
fix_timemachine() {
  header "Time Machine Repair"

  if ! is_macos; then
    echo "${YELLOW}Time Machine fix is macOS-only (tmutil) — skipping on $(platform_name).${RESET}" >&2
    return 1
  fi

  say "${YELLOW}[MED RISK] This operation verifies Time Machine backup integrity.${RESET}"
  say "${YELLOW}It may take a significant amount of time depending on backup size.${RESET}"
  echo

  # Show destination info (read-only probes)
  local dest_info
  dest_info=$(tmutil destinationinfo 2>/dev/null || true)
  if [ -z "$dest_info" ] || echo "$dest_info" | grep -qi "no destinations"; then
    status_fail "No Time Machine destination configured."
    say "Set up Time Machine in System Settings > General > Time Machine."
    return 1
  fi

  say "Time Machine destination:"
  echo "$dest_info"
  echo

  # Last backup date (read-only probe)
  local last_backup
  last_backup=$(tmutil latestbackup 2>/dev/null || echo "")
  if [ -n "$last_backup" ]; then
    say "Latest backup: ${last_backup}"
  else
    say "No completed backups found."
  fi
  echo

  say "Verifying Time Machine backup integrity..."
  if run_cmd_args sudo tmutil verifychecksums / 2>/dev/null; then
    status_fix_completion "Time Machine verification" "Time Machine repair check complete."
    return 0
  else
    status_warn "Verification completed with errors (some are expected for in-use files)."
    return 1
  fi
}
