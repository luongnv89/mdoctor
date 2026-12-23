#!/usr/bin/env bash
#
# cleanup.sh
# Generic manual cleanup script for macOS / Linux (Debian) with progress + summary.
#
# Default: DRY RUN (shows what would be deleted, nothing actually removed).
# Usage:
#   ./cleanup.sh            # dry run
#   ./cleanup.sh --dry-run  # dry run (explicit; same as no flag)
#   ./cleanup.sh --force    # actually delete
#   ./cleanup.sh --debug    # dry run + structured debug diagnostics
#   ./cleanup.sh --verbose  # styled terminal: full timestamped log lines
#

# Errexit posture (issue #113): `set -e` is DELIBERATE here — an
# unexpected failure aborts the run before further deletions. Shared
# modules sourced below are therefore required to be posture-agnostic:
# they must handle their own errors and must never let a best-effort
# state write (operations log, whitelist/scope config, history, LOGFILE)
# trip errexit. See CONTRIBUTING.md "Errexit posture".
set -euo pipefail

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
source "${SCRIPT_DIR}/lib/preflight.sh"
source "${SCRIPT_DIR}/lib/safety.sh"
source "${SCRIPT_DIR}/lib/cleanup_scope.sh"
source "${SCRIPT_DIR}/lib/clean_view.sh"

# Module context contract (Task 9.1): initialized BEFORE any module is
# sourced — every cleanups/* file fails loudly without it. DRY_RUN/DAYS_OLD
# defaults come from here; --force/--debug below override them.
mdoctor_context_init

# Source cleanup modules
source "${SCRIPT_DIR}/cleanups/trash.sh"
source "${SCRIPT_DIR}/cleanups/caches.sh"
source "${SCRIPT_DIR}/cleanups/logs.sh"
source "${SCRIPT_DIR}/cleanups/downloads.sh"
source "${SCRIPT_DIR}/cleanups/crash_reports.sh"
if is_macos; then
  source "${SCRIPT_DIR}/cleanups/ios_backups.sh"
  source "${SCRIPT_DIR}/cleanups/xcode.sh"
fi
source "${SCRIPT_DIR}/cleanups/browser.sh"
source "${SCRIPT_DIR}/cleanups/worktrees.sh"
source "${SCRIPT_DIR}/cleanups/dev_caches.sh"
source "${SCRIPT_DIR}/cleanups/reclaim.sh"
# The worktrees step covers reclaim's worktree half (cleanups/reclaim.sh).
_RECLAIM_FULL_RUN=true
source "${SCRIPT_DIR}/lib/space_scan.sh"
source "${SCRIPT_DIR}/cleanups/build_artifacts.sh"
source "${SCRIPT_DIR}/cleanups/agent_scratch.sh"
source "${SCRIPT_DIR}/cleanups/large_items.sh"
# A full run lists the large items and never deletes one.
_LARGE_ITEMS_FULL_RUN=true
if is_debian; then
  source "${SCRIPT_DIR}/cleanups/apt.sh"
fi
if is_arch; then
  source "${SCRIPT_DIR}/cleanups/pacman.sh"
fi

########################################
# CONFIGURATION
########################################

LOGFILE="$(platform_log_dir)/mdoctor_cleanup.log"

_cleanup_saw_force=false
_cleanup_saw_dry_run=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --force|-f)
      DRY_RUN=false
      _cleanup_saw_force=true
      shift
      ;;
    --dry-run|-n)
      # Explicit form of the default (issue #106): accepted so the
      # safe mode can be declared by name. Issue #288: combined with
      # --force (either order) it is an error, checked after the loop.
      _cleanup_saw_dry_run=true
      shift
      ;;
    --debug)
      MDOCTOR_DEBUG=true
      export MDOCTOR_DEBUG
      shift
      ;;
    --verbose)
      MDOCTOR_VERBOSE=true
      export MDOCTOR_VERBOSE
      shift
      ;;
    --help|-h)
      echo "Usage: ./cleanup.sh [--dry-run|--force] [--debug] [--verbose]"
      echo
      echo "  --dry-run, -n   Preview only — the default; nothing is deleted"
      echo "  --force, -f     Actually delete files (default is dry-run)"
      echo "  --debug         Enable structured debug diagnostics"
      echo "  --verbose       Styled terminal: show every log line in full"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: ./cleanup.sh [--dry-run|--force] [--debug] [--verbose]" >&2
      exit 1
      ;;
  esac
done
if is_truthy "$_cleanup_saw_force" && is_truthy "$_cleanup_saw_dry_run"; then
  echo "Use either --dry-run or --force, not both." >&2
  exit 1
fi
unset _cleanup_saw_force _cleanup_saw_dry_run

########################################
# PROGRESS HANDLING
########################################

# Full-run module list (issue #89): STEP_TOTAL derives from this list —
# never a hand-maintained literal. Keep it mirrored with the step calls
# in main() below. Progress rendering itself lives in lib/common.sh step().
# It holds every registered cleanup module (tests/test_clean_all_modules.bats
# compares it with lib/registry.sh). reclaim runs before dev_caches, whose
# image prune would otherwise empty the plan reclaim's pre-flight listed.
CLEANUP_STEPS=(trash caches logs downloads crash_reports)
if is_macos; then
  CLEANUP_STEPS+=(ios_backups xcode)
fi
CLEANUP_STEPS+=(browser worktrees reclaim dev_caches build_artifacts agent_scratch large_items)
if is_debian; then
  CLEANUP_STEPS+=(apt)
fi
if is_arch; then
  CLEANUP_STEPS+=(pacman)
fi

export STEP_CURRENT=0
export STEP_TOTAL="${#CLEANUP_STEPS[@]}"

########################################
# OPERATION SESSION LIFECYCLE
########################################

OP_SESSION_ACTIVE=false

_finish_cleanup_session() {
  # Invoked via the ordered exit-hook list with the script's exit
  # status as $1 (falls back to $? for direct calls).
  local rc="${1:-$?}"
  progress_stop || true
  if is_truthy "$OP_SESSION_ACTIVE" && declare -f op_session_end >/dev/null 2>&1; then
    if [ "$rc" -eq 0 ]; then
      op_session_end "ok"
    else
      op_session_end "error:${rc}"
    fi
  fi
}

# Ordered exit hook (Task 4.7): a bare `trap ... EXIT` here would be
# silently replaced by the first spinner start, losing the session-end
# record. register_exit_hook stacks instead of replacing.
register_exit_hook _finish_cleanup_session


# Pre-flight reclaim total in KB (issue #263), set by
# cleanup_force_preflight_summary; reset here so the environment never
# supplies it.
CLEANUP_ESTIMATE_KB=0

cleanup_force_preflight_summary() {
  local days="${DAYS_OLD:-7}"
  local total_kb=0

  echo
  echo "${BOLD:-}${YELLOW:-}== Pre-flight Safety Summary (force mode) ==${RESET:-}"

  # downloads and large_items only report here, so a destructive pre-flight
  # never names them.
  local _m _touched=""
  for _m in "${CLEANUP_STEPS[@]}"; do
    case "$_m" in downloads|large_items) continue ;; esac
    _touched="${_touched}${_touched:+, }${_m}"
  done
  echo "Modules touched: ${_touched}"
  echo "Touched targets:"
  preflight_absent_reset

  local path

  # Common cross-platform dev cache paths. Each path is sized at most
  # once per process through the keyed size cache (Task 11.2): a path
  # nested inside an already-measured parent is neither re-measured nor
  # counted in the estimate — its bytes are already in the parent total.
  for path in \
    "$(platform_trash_dir)" \
    "$(platform_cache_dir)" \
    "${HOME}/.npm" \
    "${HOME}/.cache/pip" \
    "${HOME}/.m2/repository" \
    "${HOME}/.gradle/caches" \
    "${HOME}/go/pkg/mod/cache" \
    "${HOME}/.cargo/registry/cache" \
    "${HOME}/.cache/uv" \
    "${HOME}/.cache/pre-commit" \
    "${HOME}/.cache/puppeteer"; do
    preflight_size_path "$path"
    total_kb=$((total_kb + MDOCTOR_SIZE_ADD))
    # Issue #288: an absent path is counted, not listed.
    preflight_target_line "$path" "$MDOCTOR_SIZE_KB" "$MDOCTOR_SIZE_COVER" "  - %-45s" "$path"
  done

  # macOS-only paths
  if is_macos; then
    for path in \
      "${HOME}/Library/Developer/Xcode/DerivedData" \
      "${HOME}/Library/Developer/CoreSimulator/Caches"; do
      preflight_size_path "$path"
      total_kb=$((total_kb + MDOCTOR_SIZE_ADD))
      preflight_target_line "$path" "$MDOCTOR_SIZE_KB" "$MDOCTOR_SIZE_COVER" "  - %-45s" "$path"
    done
  fi

  # downloads is report-only (issue #112): it never deletes, so the
  # destructive pre-flight neither sizes nor names it.
  local logs_kb
  local log_dir
  log_dir="$(platform_user_log_dir)"
  logs_kb=$(preflight_find_kb "$log_dir" -type f -mtime "+${days}") || logs_kb=""
  total_kb=$((total_kb + ${logs_kb:-0}))

  preflight_target_line "$log_dir" "$logs_kb" "" "  - %-45s" "${log_dir} (files older than ${days}d)"

  # Platform-specific crash dirs. The run skips the ones outside the
  # deletion roots (issue #308), so they are neither sized nor named.
  local crash_dir crash_kb
  while IFS= read -r crash_dir; do
    is_deletable_path "$crash_dir" || continue
    crash_kb=$(preflight_find_kb "$crash_dir" -type f -mtime "+${days}") || crash_kb=""
    total_kb=$((total_kb + ${crash_kb:-0}))
    preflight_target_line "$crash_dir" "$crash_kb" "" "  - %-45s" "$crash_dir"
  done < <(platform_crash_dirs)

  if is_macos; then
    local ios_kb archives_kb
    ios_kb=$(preflight_find_kb "${HOME}/Library/Application Support/MobileSync/Backup" -mindepth 1 -maxdepth 1 -type d -mtime "+${days}") || ios_kb=""
    archives_kb=$(preflight_find_kb "${HOME}/Library/Developer/Xcode/Archives" -mindepth 1 -maxdepth 1 -type d -mtime "+${days}") || archives_kb=""
    total_kb=$((total_kb + ${ios_kb:-0} + ${archives_kb:-0}))
    preflight_target_line "${HOME}/Library/Application Support/MobileSync/Backup" "$ios_kb" "" \
      "  - %-45s" "${HOME}/Library/Application Support/MobileSync/Backup (> ${days}d)"
    preflight_target_line "${HOME}/Library/Developer/Xcode/Archives" "$archives_kb" "" \
      "  - %-45s" "${HOME}/Library/Developer/Xcode/Archives (> ${days}d)"
    echo "  - xcrun simctl delete unavailable (size estimate: n/a)"
    xcode_preview_old_simulators
    total_kb=$((total_kb + XCODE_PREVIEW_KB))
  fi

  if is_debian; then
    # Issue #288: only the .deb archives are sized, and the packages
    # autoremove would uninstall are named (shared with mdoctor's arm).
    local apt_kb=""
    apt_kb=$(preflight_find_kb "$APT_ARCHIVES_DIR" -maxdepth 1 -type f -name '*.deb') || apt_kb=""
    total_kb=$((total_kb + ${apt_kb:-0}))
    preflight_target_line "$APT_ARCHIVES_DIR" "$apt_kb" "" "  - %-45s" "${APT_ARCHIVES_DIR} (*.deb)"
    apt_preflight_autoremove_line "  - %s"
  fi

  if is_arch; then
    preflight_size_path "/var/cache/pacman/pkg"
    total_kb=$((total_kb + MDOCTOR_SIZE_ADD))
    preflight_target_line "/var/cache/pacman/pkg" "$MDOCTOR_SIZE_KB" "$MDOCTOR_SIZE_COVER" "  - %-45s" "/var/cache/pacman/pkg"
  fi

  # Worktrees that are safe to delete, then the containers and images
  # reclaim will remove — its plan is recorded here and clean_reclaim acts
  # on nothing else. `|| true`: an unrecorded plan makes reclaim fail
  # closed, so a scan problem must not abort the whole run.
  worktree_preflight "  - %-30s %s" || true
  total_kb=$((total_kb + WORKTREE_PREVIEW_KB))
  reclaim_preflight || true
  total_kb=$((total_kb + RECLAIM_LISTED_KB))

  build_artifacts_preflight "  - %-30s %s"
  total_kb=$((total_kb + SPACE_PREVIEW_KB))
  agent_scratch_preflight "  - %-30s %s"
  total_kb=$((total_kb + SPACE_PREVIEW_KB))

  # Docker tiers (issue #260): the safe tier with its reclaim estimate,
  # then the opt-in volume tier — shared with the dev_caches pre-flight.
  dev_caches_preview_docker
  total_kb=$((total_kb + DEV_CACHES_PREVIEW_KB))
  # Images reclaim listed are the ones the prune would report: count once.
  case $'\n'"${MDOCTOR_RECLAIM_PLAN-}" in
    *$'\n'image$'\t'*)
      if dev_caches_docker_safe_enabled; then
        total_kb=$((total_kb - ${DOCKER_RECLAIM_IMAGES_KB:-0}))
      fi
      ;;
  esac
  preflight_absent_note

  # Whitelist visibility (issue #106): the screen that enumerates paths
  # about to be deleted names the one mechanism that protects a path.
  echo
  echo "Whitelist file: ${MDOCTOR_CLEANUP_WHITELIST_FILE:-${HOME}/.config/mdoctor/cleanup_whitelist}"
  echo "  Paths listed there are never deleted — edit it to protect your own."
  echo
  # Issue #263: the total is also published for the dry-run footer and
  # the forced footer, so every report quotes this one figure.
  CLEANUP_ESTIMATE_KB="$total_kb"
  echo "Estimated reclaim size: ~$(human_readable_kb "$total_kb")"
  echo "${YELLOW:-}Note:${RESET:-} estimate is approximate and excludes dynamic command-based reclaim sizes."
  echo
}

########################################
# MAIN
########################################

# _cleanup_run_module NAME FUNC [NOTE] — run one module; its failure never
# stops the run. The first nonzero rc is kept in main()'s _cleanup_rc and every
# failing NAME is appended to _cleanup_failed_modules (issue #261). Both
# are main() locals, visible here through Bash's dynamic scoping.
_cleanup_run_module() {
  local name="$1" func="$2" rc=0 fail_before
  _MDOCTOR_CLEAN_MODULE="$name"
  fail_before="$(safety_ledger_failure_count)"
  clean_view_mod_begin
  "$func" || rc=$?
  safety_record_module_failure "$name" "$rc" "$fail_before"
  clean_view_mod_end "$name" "$rc" "${3-}"
  if [ "$rc" -ne 0 ]; then
    if [ "$_cleanup_rc" -eq 0 ]; then
      _cleanup_rc="$rc"
    fi
    _cleanup_failed_modules="${_cleanup_failed_modules}${_cleanup_failed_modules:+, }${name}"
  fi
  return 0
}

main() {
  # lib/common.sh step() renders with BOLD/RESET and appends to the
  # markdown report — both need initializing here (issue #89).
  init_colors
  # Styled terminal: condensed console log lines, the mode box and the
  # summary box (lib/clean_view.sh). Plain output is unchanged.
  log_view_begin
  local _styled=false
  [ -n "$_LOG_VIEW" ] && _styled=true
  if is_truthy "$_styled"; then
    local _hdr_rc=0 _hdr_mode=dry-run
    is_dry_run || _hdr_rc=$?
    [ "$_hdr_rc" -eq 1 ] && _hdr_mode=force
    clean_view_header "mdoctor clean" "$_hdr_mode" "$STEP_TOTAL"
  fi

  # Issue #113: the log dir/file are best-effort — an unwritable HOME
  # must warn-and-continue, never abort the run under `set -e`.
  mkdir -p "$(dirname "$LOGFILE")" 2>/dev/null || true
  _logfile_write ""

  local used_before_kb
  local used_after_kb
  local freed_kb
  local freed_hr

  used_before_kb=0
  local used_before_rc=0
  used_before_kb="$(disk_used_kb)" || used_before_rc=$?
  if [ "$used_before_rc" -ne 0 ] || [ -z "$used_before_kb" ]; then
    log "Disk usage: could not determine"
    used_before_kb=0
  fi

  if declare -f ensure_cleanup_whitelist_file >/dev/null 2>&1; then
    ensure_cleanup_whitelist_file
  fi
  if declare -f ensure_cleanup_scope_file >/dev/null 2>&1; then
    ensure_cleanup_scope_file
  fi

  # Central fail-closed predicate (Task 1.6): only rc 1 (explicit
  # false/0/no/n) deletes; unset/truthy/invalid values stay dry.
  local _dry_rc=0
  is_dry_run || _dry_rc=$?

  # Mode label (issue #106): every cleanup run opens and closes by
  # naming the mode — dry-run (default/preview) or force (destructive).
  local _run_mode="dry-run"
  if [ "$_dry_rc" -eq 1 ]; then
    _run_mode="force"
    # Issue #288: an unusable whitelist refuses the forced run before the
    # pre-flight, MDOCTOR_PREFLIGHT_ONLY and the confirmation prompt
    # (--yes cannot bypass it).
    cleanup_whitelist_force_gate || exit 1
    cleanup_force_preflight_summary
    # Pre-flight-only early exit (Task 0.1): lets the force test assert
    # on the pre-flight summary without executing any destructive step.
    # Set MDOCTOR_PREFLIGHT_ONLY=true to print the summary and stop.
    if is_truthy "${MDOCTOR_PREFLIGHT_ONLY:-false}"; then
      log "Pre-flight only (MDOCTOR_PREFLIGHT_ONLY=true) — exiting before destructive execution."
      exit 0
    fi
    # Confirmation gate (Task 0.5): y/N prompt, or refusal on a
    # non-tty unless MDOCTOR_ASSUME_YES=true.
    # Issue #288: a declined prompt is a cancel (exit 0); EOF refuses.
    local _confirm_rc=0
    confirm_destructive_execution "full cleanup" || _confirm_rc=$?
    if [ "$_confirm_rc" -eq "${MDOCTOR_RC_CANCELLED:-10}" ]; then
      exit 0
    elif [ "$_confirm_rc" -ne 0 ]; then
      exit 1
    fi
  else
    # Issue #263: a dry-run deletes nothing, so a df delta is always 0.
    # Size the same targets the force pre-flight sizes and keep only the
    # total (CLEANUP_ESTIMATE_KB). Called bare with stdout discarded —
    # never inside $(...) — so the keyed size cache it fills reaches the
    # module scans below.
    cleanup_force_preflight_summary >/dev/null
  fi

  if is_truthy "$_styled"; then
    log_to_file "========== Starting cleanup (${_run_mode} mode, DRY_RUN=${DRY_RUN}, platform=$(platform_name)) =========="
  else
    header "Starting cleanup (${_run_mode} mode, DRY_RUN=${DRY_RUN}, platform=$(platform_name))"
    # Issue #288 (clean-safety-7): the dry-run start names the whitelist
    # in effect (the force pre-flight already does).
    if [ "$_dry_rc" -ne 1 ]; then
      cleanup_whitelist_summary
    fi
  fi

  # Per-module accumulator (Task 9.3): a failing module must not abort its
  # siblings under `set -e`, but partial failures propagate in the exit code.
  # Issue #261: the FIRST failure sets the exit code (a later module can no
  # longer overwrite it), every failing module is named in the footer, and
  # the safety ledger lists each failed target with its reason.
  local _cleanup_rc=0
  local _cleanup_failed_modules=""
  safety_ledger_reset
  debug_log "cleanup.sh start dry_run=${DRY_RUN} days_old=${DAYS_OLD:-}"
  if is_truthy "$_styled"; then
    log_to_file "$(disk_usage)"
  else
    log "$(disk_usage)"
  fi

  # Core generic cleanups – safe-ish for any macOS user
  step "Emptying Trash"
  _cleanup_run_module trash clean_trash

  step "Cleaning user caches"
  _cleanup_run_module caches clean_user_caches

  step "Cleaning old logs"
  _cleanup_run_module logs clean_logs

  # Report-only (issue #112): lists large files, never deletes.
  step "Listing large downloads"
  _cleanup_run_module downloads clean_downloads_large_files report-only

  step "Cleaning crash reports"
  _cleanup_run_module crash_reports clean_crash_reports

  if is_macos; then
    step "Checking iOS backups"
    _cleanup_run_module ios_backups clean_ios_backups

    step "Xcode cleanup"
    _cleanup_run_module xcode clean_xcode
  fi

  step "Browser caches cleanup"
  _cleanup_run_module browser clean_browser_caches

  step "Git worktrees cleanup"
  _cleanup_run_module worktrees clean_git_worktrees

  step "Docker containers and images cleanup"
  _cleanup_run_module reclaim clean_reclaim

  step "Developer caches cleanup"
  _cleanup_run_module dev_caches clean_dev_caches

  step "Project build output cleanup"
  _cleanup_run_module build_artifacts clean_build_artifacts

  step "Agent scratch cleanup"
  _cleanup_run_module agent_scratch clean_agent_scratch

  # Report-only here: items are deleted by `clean -m large_items --items`.
  step "Listing large items to review"
  _cleanup_run_module large_items clean_large_items report-only

  if is_debian; then
    step "APT cache cleanup"
    _cleanup_run_module apt clean_apt_cache
  fi

  if is_arch; then
    step "Pacman cache cleanup"
    _cleanup_run_module pacman clean_pacman_cache
  fi

  # Stop spinner from last step
  progress_stop

  if [ "$_dry_rc" -ne 1 ]; then
    used_after_kb="$used_before_kb"
  else
    used_after_kb=0
    local used_after_rc=0
    used_after_kb="$(disk_used_kb)" || used_after_rc=$?
    if [ "$used_after_rc" -ne 0 ] || [ -z "$used_after_kb" ]; then
      log "Disk usage: could not determine"
      used_after_kb=0
    fi
  fi

  freed_kb=$((used_before_kb - used_after_kb))
  if ((freed_kb < 0)); then
    freed_kb=0
  fi

  freed_hr="$(human_readable_kb "$freed_kb")"

  is_truthy "$_styled" || clean_view_modules_plain "$_run_mode"
  safety_print_run_summary
  if is_truthy "$_styled"; then
    local _est_kb="${CLEANUP_ESTIMATE_KB:-0}" _freed_arg=""
    [ "$_dry_rc" -eq 1 ] && _freed_arg="$freed_kb"
    clean_view_summary "$_run_mode" "$_cleanup_rc" "$_est_kb" "$_freed_arg" "$_cleanup_failed_modules"
    log_to_file "Cleanup finished (${_run_mode} mode, rc=${_cleanup_rc})."
    log_to_file "$(disk_usage)"
    debug_log "cleanup.sh end dry_run=${DRY_RUN} freed=${freed_hr} rc=${_cleanup_rc}"
    return "$_cleanup_rc"
  fi
  if [ "$_cleanup_rc" -ne 0 ]; then
    log "Cleanup finished with errors from one or more modules (${_cleanup_failed_modules}; first failure code ${_cleanup_rc}: $(safety_error_name "$_cleanup_rc"))."
  else
    log "Cleanup finished (${_run_mode} mode)."
  fi
  log "$(disk_usage)"

  local estimate_hr
  estimate_hr="$(human_readable_kb "${CLEANUP_ESTIMATE_KB:-0}")"
  if [ "$_dry_rc" -ne 1 ]; then
    log "Estimated space that COULD be freed: ~${estimate_hr} (pre-flight estimate; dry-run mode – no actual changes made)."
  else
    log "Actual space freed (df before/after): ${freed_hr} (pre-flight estimate: ~${estimate_hr})."
  fi

  debug_log "cleanup.sh end dry_run=${DRY_RUN} freed=${freed_hr} estimate=${estimate_hr} rc=${_cleanup_rc}"
  return "$_cleanup_rc"
}

mdoctor_validate_days_env || exit 2

op_session_start "clean:full"
OP_SESSION_ACTIVE=true

main
