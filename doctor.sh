#!/usr/bin/env bash
#
# doctor.sh
# macOS health & dev-environment audit script (read-only) with health score,
# package/module update hints, and a Markdown report output.
#
# Usage:
#   ./doctor.sh
#

# Errexit posture (issue #113): intentionally NO `set -e` — the audit is
# 20+ sequential read-only checks and one check's failure must never
# abort the rest of the report. Modules handle their own errors; shared
# libs are posture-agnostic. See CONTRIBUTING.md "Errexit posture".
set -uo pipefail

########################################
# SCRIPT DIRECTORY & MODULE LOADING
########################################

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source library modules
source "${SCRIPT_DIR}/lib/constants.sh"
source "${SCRIPT_DIR}/lib/context.sh"
source "${SCRIPT_DIR}/lib/platform.sh"
source "${SCRIPT_DIR}/lib/common.sh"
source "${SCRIPT_DIR}/lib/logging.sh"
source "${SCRIPT_DIR}/lib/disk.sh"
source "${SCRIPT_DIR}/lib/perf_probes.sh"
source "${SCRIPT_DIR}/lib/json.sh"
source "${SCRIPT_DIR}/lib/metadata.sh"
source "${SCRIPT_DIR}/lib/registry.sh"
source "${SCRIPT_DIR}/lib/history.sh"
source "${SCRIPT_DIR}/lib/check_view.sh"

# Module context contract (Task 9.1): all check modules read these globals.
mdoctor_context_init

# Source check modules — Hardware
# battery is sourced unconditionally since issue #109 — the module
# self-gates (pmset/ioreg on macOS, sysfs power_supply on Linux).
source "${SCRIPT_DIR}/checks/battery.sh"
source "${SCRIPT_DIR}/checks/hardware.sh"
if is_macos; then
  source "${SCRIPT_DIR}/checks/bluetooth.sh"
  source "${SCRIPT_DIR}/checks/usb.sh"
fi

# Source check modules — System
source "${SCRIPT_DIR}/checks/system.sh"
source "${SCRIPT_DIR}/checks/disk.sh"
source "${SCRIPT_DIR}/checks/updates.sh"
source "${SCRIPT_DIR}/checks/security.sh"
source "${SCRIPT_DIR}/checks/startup.sh"
source "${SCRIPT_DIR}/checks/network.sh"
source "${SCRIPT_DIR}/checks/performance.sh"
source "${SCRIPT_DIR}/checks/storage.sh"

# Source check modules — Software
if is_macos; then
  source "${SCRIPT_DIR}/checks/homebrew.sh"
fi
source "${SCRIPT_DIR}/checks/node.sh"
source "${SCRIPT_DIR}/checks/python.sh"
source "${SCRIPT_DIR}/checks/devtools.sh"
source "${SCRIPT_DIR}/checks/shell.sh"
source "${SCRIPT_DIR}/checks/apps.sh"
source "${SCRIPT_DIR}/checks/git_config.sh"
source "${SCRIPT_DIR}/checks/containers.sh"
if is_debian; then
  source "${SCRIPT_DIR}/checks/apt.sh"
fi
if is_arch; then
  source "${SCRIPT_DIR}/checks/pacman.sh"
fi

########################################
#######################################
# MODULE REGISTRATION
########################################

# Single source of truth (Task 8.1): the check registry lives in
# lib/registry.sh. doctor.sh reads the count from it — no local duplicate.
register_all_modules


########################################
# GLOBAL STATE
########################################

# Check modules only: _MOD_COUNT spans every registry type (check, clean,
# diagnose, fix), which showed "[1/41]" on a 20-module audit.
export STEP_TOTAL="$_REG_COUNT_CHECK"  # derived from the shared registry (Task 8.1)

ACTIONS=()


REPORT_MD=""

# _set_check_context MODULE — point the JSON accumulator at the check
# module about to run (issue #90). Category/risk are read back from the
# registry so the "checks" entries can never drift from register_module.
_set_check_context() {
  local mod="$1"
  local cat="" risk=""
  cat="$(get_module_category "$mod" check || true)"
  risk="$(get_module_risk "$mod" check || true)"
  json_set_context "$mod" "$cat" "$risk"
}

# _doctor_styled_tail SCORE RATING — the styled summary: health and
# next-steps boxes, then the report and log pointers. The markdown report
# gets the same sections the plain path writes.
_doctor_styled_tail() {
  check_view_summary "$1" "$2" true
  md_append "### Actionable next steps"
  md_append ""
  local i=1 action
  for action in ${ACTIONS[@]+"${ACTIONS[@]}"}; do
    md_append "${i}. ${action}"
    i=$((i + 1))
  done
  local j=0 n=${#LOG_PATHS[@]} nlogs=0
  if [ "$n" -gt 0 ]; then
    md_append ""
    md_append "### Detailed logs"
    md_append ""
  fi
  while (( j < n )); do
    if [ -f "${LOG_PATHS[$j]}" ]; then
      md_append "- \`${LOG_PATHS[$j]}\` — ${LOG_DESCS[$j]}"
      nlogs=$((nlogs + 1))
    fi
    j=$((j + 1))
  done
  md_append ""
  md_append "_End of report._"
  ui_emit ""
  check_view_pointer "report" "$REPORT_MD"
  if [ "$nlogs" -gt 0 ]; then
    check_view_pointer "logs" "${nlogs} files, listed in the report"
  fi
}

########################################
# MAIN
########################################

main() {
  # Initialize colors and UI
  init_colors
  debug_log "doctor.sh start json=${JSON_ENABLED:-false}"

  # Parallel probe prefetch (issue #101): the independent slow network/
  # daemon captures (registry listings, OS update lists, the shared
  # docker-info probe) start as background jobs here; each module joins
  # lazily on its own probe, so registration order and printed output are
  # unchanged — only the waits overlap.
  perf_prefetch_begin

  local json_mode=false
  if is_truthy "${JSON_ENABLED:-false}"; then
    json_mode=true
    # Keep stdout clean for JSON mode; restore before emitting JSON payload.
    exec 3>&1
    exec >/dev/null
  fi

  # Initialize markdown report
  md_init

  if is_truthy "$UI_STYLED"; then
    check_view_header "mdoctor check" "$STEP_TOTAL"
  else
    section_title "mdoctor – Full System Health Audit"
    echo "${INFO} This script is read-only: it does NOT change anything, only reports status."
  fi
  md_append "- This script is read-only: it does **not** modify your system."
  echo

  # Hardware checks — battery runs on every platform since issue #109
  # (the module self-gates: pmset/ioreg on macOS, sysfs on Linux).
  if is_macos; then
    debug_log "doctor.sh phase=hardware checks=4"
  else
    debug_log "doctor.sh phase=hardware checks=2"
  fi
  _set_check_context battery
  check_battery
  _set_check_context hardware
  check_hardware
  if is_macos; then
    _set_check_context bluetooth
    check_bluetooth
    _set_check_context usb
    check_usb
  fi

  # System checks
  debug_log "doctor.sh phase=system checks=8"
  _set_check_context system
  check_system
  _set_check_context disk
  check_disk
  _set_check_context updates
  check_updates_basic
  _set_check_context security
  check_security
  _set_check_context startup
  check_startup
  _set_check_context network
  check_network
  _set_check_context performance
  check_performance
  _set_check_context storage
  check_storage

  # Software checks
  if is_macos; then
    debug_log "doctor.sh phase=software checks=9"
    _set_check_context homebrew
    check_homebrew
  else
    debug_log "doctor.sh phase=software"
  fi
  _set_check_context node
  check_node_npm
  _set_check_context python
  check_python
  _set_check_context devtools
  check_dev_tools
  _set_check_context shell
  check_shell_configs
  _set_check_context apps
  check_apps
  _set_check_context git_config
  check_git_config
  _set_check_context containers
  check_containers
  if is_debian; then
    _set_check_context apt
    check_apt
  fi
  if is_arch; then
    _set_check_context pacman
    check_pacman
  fi

  # Stop spinner from last check step
  progress_stop

  # Reap any prefetched probe no module consumed (issue #101) — each is
  # bounded by its own cap, so this can never hang the summary.
  perf_prefetch_join

  # Summary
  if ! is_truthy "$json_mode" && ! is_truthy "$UI_STYLED"; then
    echo
    section_title "Summary"
  fi

  local MAX_SCORE=100
  local penalty
  local score
  penalty=$(( WARN_COUNT * 4 + FAIL_COUNT * 8 ))
  score=$(( MAX_SCORE - penalty ))
  if (( score < 0 )); then
    score=0
  fi

  local rating
  if (( score >= 90 )); then
    rating="Excellent"
  elif (( score >= 75 )); then
    rating="Good"
  elif (( score >= 50 )); then
    rating="Needs attention"
  else
    rating="Critical – fix issues ASAP"
  fi

  if ! is_truthy "$json_mode" && ! is_truthy "$UI_STYLED"; then
    echo "Health score: ${BOLD}${score}/100${RESET} (${rating})"
    echo "Warnings: ${WARN_COUNT}, Failures: ${FAIL_COUNT}"
    echo
  fi
  debug_log "doctor.sh summary score=${score} rating=${rating} warnings=${WARN_COUNT} failures=${FAIL_COUNT}"

  md_append ""
  md_append "## Summary"
  md_append ""
  md_append "- Health score: **${score}/100** (${rating})"
  md_append "- Warnings: **${WARN_COUNT}**, Failures: **${FAIL_COUNT}**"
  md_append ""

  # Save history
  history_save "$score" "$rating" "$WARN_COUNT" "$FAIL_COUNT"

  # JSON output: emit machine-readable payload only.
  if is_truthy "$json_mode"; then
    exec >&3
    exec 3>&-

    # The return below skips main's tail: close the markdown report here
    # so the artifact stays complete in JSON mode too (e2e report test).
    md_append ""
    md_append "_End of report._"

    local action
    for action in ${ACTIONS[@]+"${ACTIONS[@]}"}; do
      json_add_action "$action"
    done
    json_build_output "$score" "$rating" "$WARN_COUNT" "$FAIL_COUNT"
    return 0
  fi

  if is_truthy "$UI_STYLED"; then
    _doctor_styled_tail "$score" "$rating"
    return 0
  fi

  # Actionable next steps
  if ((${#ACTIONS[@]} > 0)); then
    echo "${BOLD}Actionable next steps:${RESET}"
    md_append "### Actionable next steps"
    md_append ""
    local i=1
    for action in "${ACTIONS[@]}"; do
      echo "  ${i}. ${action}"
      md_append "${i}. ${action}"
      i=$((i + 1))
    done
  else
    local msg="No immediate actions detected. Your system/dev setup looks healthy."
    echo "  ${CHECK} ${GREEN}${msg}${RESET}"
    md_append "### Actionable next steps"
    md_append ""
    md_append "- ✅ ${msg}"
  fi

  # Log files
  if ((${#LOG_PATHS[@]} > 0)); then
    echo
    echo "${BOLD}Detailed logs generated in this run:${RESET}"
    md_append ""
    md_append "### Detailed logs"
    md_append ""
    local j=0
    local n=${#LOG_PATHS[@]}
    while (( j < n )); do
      local p="${LOG_PATHS[$j]}"
      local d="${LOG_DESCS[$j]}"
      if [ -f "$p" ]; then
        printf "  %-32s # %s\n" "$p" "$d"
        md_append "- \`$p\` — ${d}"
      fi
      j=$((j + 1))
    done
  fi

  echo
  echo "${BOLD}Markdown report saved to:${RESET} ${REPORT_MD}"
  echo
  echo "${BOLD}Done.${RESET}"
  md_append ""
  md_append "_End of report._"
}

main
