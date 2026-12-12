#!/usr/bin/env bash
#
# lib/context.sh
# Explicit module context initializer (Task 9.1). Hidden globals are the
# de-facto parameter list of all 53 check/cleanup/fix modules, which take
# zero arguments — this file is the one greppable place declaring every
# required input with its type and default. All three entry points
# (mdoctor, cleanup.sh, doctor.sh) call mdoctor_context_init before sourcing
# any module; a module sourced without the initializer fails loudly naming
# _MDOCTOR_CONTEXT_READY instead of running with wrong defaults.
#
# No dependencies — source this file before every other lib file.
#


# TRUTHY_BOOTSTRAP (Task 9.5): is_truthy lives in constants.sh, the
# zero-dependency base lib. Source it before the guard so standalone
# sourcing of this file still sees the predicate.
# Zero-fork (issue #102): the lib dir is the literal directory part of
# ${BASH_SOURCE[0]} — parameter expansion replaces the old
# $(cd "$(dirname …)" && pwd) probe, and the declare -f guard skips the
# source entirely once the base lib is loaded.
_mdoctor_lib_dir="${BASH_SOURCE[0]%/*}"
if [ "$_mdoctor_lib_dir" = "${BASH_SOURCE[0]}" ]; then
  _mdoctor_lib_dir="."
fi
if ! declare -f is_truthy >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_lib_dir}/constants.sh"
fi
unset _mdoctor_lib_dir

# Guard against double-sourcing (the initializer itself is idempotent).
if is_truthy "${_MDOCTOR_CONTEXT_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_CONTEXT_LOADED=true

# Module context contract — all 11 inputs (name: type = default):
#   DRY_RUN        bool = true    fail-closed: only an explicit false deletes
#   DAYS_OLD       int = <module>  staleness threshold; unset = module's own
#                                  default (7/30/90 per cleanups/*.sh);
#                                  DAYS_OLD_OVERRIDE wins when set
#   LOGFILE        path = ""      run log; each entry point sets its own file
#   STEP_CURRENT   int = 0        progress numerator for the spinner
#   STEP_TOTAL     int = 1        progress denominator for the spinner
#   MDOCTOR_DEBUG  bool = false   structured debug diagnostics switch
#   ACTIONS        array = ()     actionable next steps collected per run
#   WARN_COUNT     int = 0        warning tally for the health score
#   FAIL_COUNT     int = 0        failure tally for the health score
#   LOG_PATHS      array = ()     detailed log files generated in this run
#   LOG_DESCS      array = ()     one description per LOG_PATHS entry
#
# mdoctor_context_init — declare the contract with defaults. Safe to call
# more than once; marks _MDOCTOR_CONTEXT_READY=true last.
mdoctor_context_init() {
  # Scalars are exported: every module in checks/, cleanups/ and fixes/
  # consumes them cross-file, which is exactly what the export declares.
  export DRY_RUN=true
  # Issue #94: export DAYS_OLD only when an override is present so each
  # cleanups/* module keeps its own documented ${DAYS_OLD:-N} default
  # reachable (a force-exported 7 shadowed the 30/90 module defaults).
  if [ -n "${DAYS_OLD_OVERRIDE:-}" ]; then
    export DAYS_OLD="${DAYS_OLD_OVERRIDE}"
  fi
  export LOGFILE="${LOGFILE:-}"
  export STEP_CURRENT=0
  export STEP_TOTAL=1
  export MDOCTOR_DEBUG="${MDOCTOR_DEBUG:-false}"
  export WARN_COUNT=0
  export FAIL_COUNT=0
  ACTIONS=()
  LOG_PATHS=()
  LOG_DESCS=()
  # Arrays cannot be meaningfully exported; reference them so the
  # declaration site is warning-clean without suppressions. The
  # ${arr[@]+"${arr[@]}"} form is the Bash 3.2-safe empty-array expansion.
  : "${ACTIONS[@]+"${ACTIONS[@]}"}" "${LOG_PATHS[@]+"${LOG_PATHS[@]}"}" "${LOG_DESCS[@]+"${LOG_DESCS[@]}"}"

  _MDOCTOR_CONTEXT_READY=true
  export _MDOCTOR_CONTEXT_READY
}

# mdoctor_validate_days_env — DAYS_OLD_OVERRIDE / DAYS_OLD_NODE_MODULES
# feed find -mtime +N: a non-integer breaks the scan and a negative
# selects every file, so anything but a whole number is refused (rc 2).
mdoctor_validate_days_env() {
  local _name _v
  for _name in DAYS_OLD_OVERRIDE DAYS_OLD_NODE_MODULES; do
    _v="${!_name:-}"
    case "$_v" in
      '') ;;
      *[!0-9]*)
        printf "Error: %s must be a whole number of days (got '%s')\n" "$_name" "$_v" >&2
        return 2
        ;;
    esac
  done
  return 0
}
