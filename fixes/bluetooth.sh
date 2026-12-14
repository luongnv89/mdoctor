#!/usr/bin/env bash
#
# fixes/bluetooth.sh
# Reset Bluetooth module
# Risk: LOW — devices may need re-pairing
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
fix_bluetooth() {
  header "Resetting Bluetooth"

  say "${YELLOW}Note: Connected Bluetooth devices may need to be re-paired after reset.${RESET}"
  echo

  # Task 1.3: bluetoothd is BlueZ's daemon on Linux — signalling it would
  # bypass systemd supervision. macOS only.
  if ! is_macos; then
    echo "${YELLOW}Bluetooth fix is macOS-only — skipping on $(platform_name) (leaving the system Bluetooth daemon alone).${RESET}" >&2
    return 1
  fi

  say "Restarting Bluetooth daemon..."
  if run_cmd_args sudo pkill -HUP bluetoothd 2>/dev/null; then
    status_fix_completion "Bluetooth reset" "Bluetooth module reset. The daemon will auto-restart via launchd."
    say "If devices disconnect, re-pair them from System Settings > Bluetooth."
    return 0
  else
    status_warn "Could not reset the Bluetooth module."
    return 1
  fi
}
