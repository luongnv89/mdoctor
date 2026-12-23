#!/usr/bin/env bash
#
# cleanups/agent_scratch.sh
# Remove idle Claude Code scratch directories (/tmp/claude-<uid>). Agents
# clone repositories and build in them, and nothing clears them until a
# reboot, so they can reach tens of GB.
#
# A session directory is removed only when ALL of these hold:
#   - it belongs to the user and is not a symlink
#   - nothing in it changed in the last DAYS_OLD days (default 3), nor since
#     the oldest running `claude` process started: that session may own it
#   - no running program was started from it or works in it
#   - no git checkout in it has uncommitted files or unpushed commits
#   - it is not whitelisted and not excluded by the cleanup scope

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

# _agent_scratch_days — the idle threshold: DAYS_OLD (default 3), raised to
# cover the oldest running claude process. Prints nothing when the running
# processes cannot be listed: then every directory is kept.
_agent_scratch_days() {
  local days="${DAYS_OLD:-3}" oldest procs
  procs="$(mdoctor_timeout "$MDOCTOR_CMD_TIMEOUT_S" ps -axo etime=,args= 2>/dev/null)" || return 0
  oldest="$(printf '%s\n' "$procs" | awk '
    { cmd = $2; sub(/.*\//, "", cmd); if (cmd != "claude") next
      d = (split($1, t, "-") == 2) ? t[1] + 1 : 1
      if (d > max) max = d }
    END { print max + 0 }')" || oldest=0
  if is_uint "$oldest" && [ "$oldest" -gt "$days" ]; then
    days="$oldest"
  fi
  printf '%s' "$days"
}

# _agent_scratch_repo_reason GITPATH — why the checkout holding GITPATH (a
# .git directory, or the .git file of a linked worktree) must be kept.
_agent_scratch_repo_reason() {
  local git_path="$1" top="${1%/.git}" status
  if ! status="$(space_git -C "$top" status --porcelain)"; then
    echo "git status failed in ${top##*/}"; return 0
  fi
  if [ -n "$status" ]; then
    echo "uncommitted files in ${top##*/}"; return 0
  fi
  # A repository without a remote was made for the session: nothing to push.
  if [ -d "$git_path" ] && [ -n "$(space_git -C "$top" remote)" ] &&
     [ -n "$(space_git -C "$top" log --branches HEAD --not --remotes --max-count=1 --format=%h)" ]; then
    echo "unpushed commits in ${top##*/}"; return 0
  fi
  # A linked worktree keeps its branches in the main repository; only a
  # detached HEAD no ref contains would be lost.
  if [ -f "$git_path" ] && [ -z "$(space_git -C "$top" for-each-ref --contains HEAD --count=1)" ]; then
    echo "commits on no branch in ${top##*/}"
  fi
  return 0
}

# _agent_scratch_keep_reason DIR — why DIR must be kept, or nothing.
_agent_scratch_keep_reason() {
  local dir="$1" reason git_path
  if [ ! -O "$dir" ] || [ -L "$dir" ]; then
    echo "not your directory"; return 0
  fi
  if [ -z "${_AGENT_SCRATCH_DAYS:-}" ]; then
    echo "could not check for running claude sessions"; return 0
  fi
  reason="$(space_keep_reason_common "$dir" "$_AGENT_SCRATCH_DAYS")"
  if [ -n "$reason" ]; then
    echo "$reason"; return 0
  fi
  if ! command -v git >/dev/null 2>&1; then
    return 0
  fi
  while IFS= read -r -d '' git_path; do
    reason="$(_agent_scratch_repo_reason "$git_path")"
    if [ -n "$reason" ]; then
      echo "$reason"; return 0
    fi
  done < <(find "$dir" -maxdepth 6 -name node_modules -prune -o -name .git -print0 -prune 2>/dev/null)
  return 0
}

_agent_scratch_scan() {
  _AGENT_SCRATCH_DAYS="$(_agent_scratch_days)"
  space_scan_rows space_scan_agent_dirs _agent_scratch_keep_reason
}

# agent_scratch_preflight FORMAT — scan, record the plan, print it. Sets
# SPACE_PREVIEW_KB. Call it bare: the plan must reach the caller's shell.
agent_scratch_preflight() {
  _agent_scratch_scan
  AGENT_SCRATCH_PLAN="$SPACE_ROWS"
  space_preflight "$AGENT_SCRATCH_PLAN" "$1" "Agent scratch"
}

clean_agent_scratch() {
  local rc=0
  header "Cleaning idle AI agent scratch directories"
  # The pre-flight records the plan, for a dry run too. Without one a forced
  # run has shown the user nothing, so it removes nothing.
  if [ -z "${AGENT_SCRATCH_PLAN+x}" ]; then
    local _dry_rc=0
    is_dry_run || _dry_rc=$?
    if [ "$_dry_rc" -eq 1 ]; then
      log "[ERROR] No plan was recorded by a pre-flight scan; nothing was removed. Run 'mdoctor clean -m agent_scratch', which scans first."
      return "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE"
    fi
    _agent_scratch_scan
    AGENT_SCRATCH_PLAN="$SPACE_ROWS"
  fi
  local plan="$AGENT_SCRATCH_PLAN"
  unset AGENT_SCRATCH_PLAN

  if [ -z "$plan" ]; then
    log "No agent scratch directories found."
    return 0
  fi
  if [ -n "${_AGENT_SCRATCH_DAYS:-}" ]; then
    log "Idle threshold: ${_AGENT_SCRATCH_DAYS} days (raised while an older claude session runs)."
  fi
  space_clean "$plan" _agent_scratch_keep_reason "Agent scratch" || rc=$?

  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'agent_scratch' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'agent_scratch')"
  return "$rc"
}
