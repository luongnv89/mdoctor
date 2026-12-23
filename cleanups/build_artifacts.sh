#!/usr/bin/env bash
#
# cleanups/build_artifacts.sh
# Remove idle build output from projects: Rust and Maven target/, SwiftPM
# .build/, Flutter and Gradle build/, .dart_tool/ and Next.js .next/.
#
# Everything here is rebuilt by the next build. A directory is removed only
# when ALL of these hold; anything in doubt is kept, with the reason:
#   - its name and the project file beside it match (lib/safety.sh
#     _is_build_artifact_dir: target + Cargo.toml, .build + Package.swift, …)
#   - git ignores it, and tracks no file inside it
#   - nothing in it changed in the last DAYS_OLD days (default 7)
#   - no running program was started from it or works in it
#   - it is not whitelisted and not excluded by the cleanup scope
#
# Discovery: cleanup_scope_get_project_roots (lib/cleanup_scope.sh).

# Module context contract (Task 9.1): fail loudly when sourced without the
# initializer instead of running on uncontrolled defaults.
# Required cleanups inputs: DRY_RUN, DAYS_OLD, LOGFILE, STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi

if ! declare -f space_scan_rows >/dev/null 2>&1; then
  _SPACE_MODULE_DIR="${BASH_SOURCE[0]%/*}"
  [ "$_SPACE_MODULE_DIR" = "${BASH_SOURCE[0]}" ] && _SPACE_MODULE_DIR="."
  # shellcheck source=/dev/null
  source "${_SPACE_MODULE_DIR}/../lib/space_scan.sh"
  unset _SPACE_MODULE_DIR
fi

# _build_artifact_keep_reason DIR — why DIR must be kept, or nothing.
_build_artifact_keep_reason() {
  local dir="$1" parent="${1%/*}" name="${1##*/}"
  if ! command -v git >/dev/null 2>&1; then
    echo "git not found, cannot tell whether it is ignored"; return 0
  fi
  if [ "$(space_git -C "$parent" rev-parse --is-inside-work-tree)" != true ]; then
    echo "not in a git repository"; return 0
  fi
  if ! space_git -C "$parent" check-ignore -q "$name"; then
    echo "not ignored by git"; return 0
  fi
  if [ -n "$(space_git -C "$parent" ls-files -- "$name" | head -n 1)" ]; then
    echo "holds files tracked by git"; return 0
  fi
  local days="${DAYS_OLD:-7}"
  space_keep_reason_common "$dir" "$days"
}

# build_artifacts_preflight FORMAT — scan, record the plan, print it. Sets
# SPACE_PREVIEW_KB. Call it bare: the plan must reach the caller's shell.
build_artifacts_preflight() {
  space_scan_rows space_scan_build_dirs _build_artifact_keep_reason
  BUILD_ARTIFACTS_PLAN="$SPACE_ROWS"
  space_preflight "$BUILD_ARTIFACTS_PLAN" "$1" "Build output"
}

clean_build_artifacts() {
  local rc=0
  header "Cleaning project build output idle for more than ${DAYS_OLD:-7} days"
  # The pre-flight records the plan, for a dry run too. Without one a forced
  # run has shown the user nothing, so it removes nothing.
  if [ -z "${BUILD_ARTIFACTS_PLAN+x}" ]; then
    local _dry_rc=0
    is_dry_run || _dry_rc=$?
    if [ "$_dry_rc" -eq 1 ]; then
      log "[ERROR] No plan was recorded by a pre-flight scan; nothing was removed. Run 'mdoctor clean -m build_artifacts', which scans first."
      return "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE"
    fi
    space_scan_rows space_scan_build_dirs _build_artifact_keep_reason
    BUILD_ARTIFACTS_PLAN="$SPACE_ROWS"
  fi
  local plan="$BUILD_ARTIFACTS_PLAN"
  unset BUILD_ARTIFACTS_PLAN

  if [ -z "$plan" ]; then
    log "No build output found under the project folders."
    return 0
  fi
  space_clean "$plan" _build_artifact_keep_reason "Build output" || rc=$?

  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'build_artifacts' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'build_artifacts')"
  return "$rc"
}
