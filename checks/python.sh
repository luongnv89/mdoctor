#!/usr/bin/env bash
#
# checks/python.sh
# Python and pip checks
#


# Module context contract (Task 9.1): the 11 globals this module reads are
# declared by mdoctor_context_init in lib/context.sh. Fail loudly when a
# caller sources this file without the initializer instead of running on
# uncontrolled defaults.
# Required checks inputs: STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG, ACTIONS, WARN_COUNT, FAIL_COUNT, LOG_PATHS, LOG_DESCS, LOGFILE.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi
check_python() {
  step "Python & pip"

  local has_py3=false

  if command -v python3 >/dev/null 2>&1; then
    status_ok "Python3: $(tcap_or "$MDOCTOR_CMD_TIMEOUT_S" "unknown" python3 --version)"   # timeout-capped probe
    has_py3=true
  else
    status_warn "python3 not found."
    add_action "Install Python 3 if needed (e.g., 'brew' 'install' 'python' or from python.org)."
  fi

  if command -v pip3 >/dev/null 2>&1; then
    status_ok "pip3: $(tcap_or "$MDOCTOR_CMD_TIMEOUT_S" "unknown" pip3 --version)"

    # pip3 check (dependency issues) — timeout-capped; served by the
    # parallel prefetch when doctor.sh warmed it, same cap inline (#101).
    local pip_check_log _pc_rc=0
    pip_check_log="$(mdoctor_mktemp_file pip3-check)"
    perf_probe_capture pip3_check "$pip_check_log" || _pc_rc=$?
    if [ "$_pc_rc" -eq 0 ]; then
      status_ok "pip3 check passed (no dependency issues detected in current environment)."
    elif [ "$_pc_rc" -eq 124 ]; then
      status_info "pip3 check timed out (timeout ${MDOCTOR_REGISTRY_TIMEOUT_S}s) — skipped."
    else
      status_warn "pip3 check reported issues – see ${pip_check_log}."
      add_action "Review pip dependency issues in ${pip_check_log} and resolve version conflicts."
    fi
    add_log_file "$pip_check_log" "pip3 dependency check output"

    # pip3 outdated – full list to file (timeout-capped probe)
    local pip_out_file _po_rc=0
    pip_out_file="$(mdoctor_mktemp_file pip3-outdated)"
    perf_probe_capture pip3_outdated "$pip_out_file" || _po_rc=$?
    if [ "$_po_rc" -eq 124 ]; then
      status_info "pip3 list --outdated timed out (timeout ${MDOCTOR_REGISTRY_TIMEOUT_S}s) — skipped."
    else
      local pip_count
      if grep -qE 'Package|Version|Latest' "$pip_out_file" 2>/dev/null; then
        pip_count=$(tail -n +3 "$pip_out_file" 2>/dev/null | wc -l | tr -d ' ')
      else
        pip_count=$(wc -l <"$pip_out_file" 2>/dev/null | tr -d ' ')
      fi

      if [[ -z "$pip_count" ]] || [[ "$pip_count" == "0" ]]; then
        status_ok "No outdated pip3 packages in the current environment."
      else
        status_warn "${pip_count} outdated pip3 package(s) in the current environment."
        status_info "Sample outdated Python packages:"
        head -n 8 "$pip_out_file" | out_raw_lines "    - "
        [ "$pip_count" -gt 8 ] && status_info "    … see full list in ${pip_out_file}"

        add_action "Update Python packages in this environment:
         - List outdated: 'pip3 list --outdated'
         - Update one:    'pip3 install --upgrade <package>'
         - Update many (be careful in system envs): 'pip3 list --outdated | awk \"NR>2 {print \\\$1}\" | xargs -n1 pip3 install -U'
         Full outdated list: ${pip_out_file}
         Tip: Prefer virtualenvs/poetry for per-project management."

        add_log_file "$pip_out_file" "Outdated Python packages (pip3, current env)"
      fi
    fi
  else
    status_warn "pip3 not found."
    if [ "$has_py3" = true ]; then
      add_action "Install pip3 for Python 3 (e.g., 'python3 -m ensurepip --upgrade')."
    fi
  fi
}
