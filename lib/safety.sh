#!/usr/bin/env bash
#
# lib/safety.sh
# Centralized deletion safety primitives for cleanup operations
#

# safe_remove needs is_dry_run (Task 1.6). Engines load lib/common.sh
# first, but standalone sourcing may not — pull it in. Zero-fork
# (issue #102): the lib dir is the literal directory part of
# ${BASH_SOURCE[0]} — no $(dirname)/cd probe.
if ! declare -f is_dry_run >/dev/null 2>&1; then
  # The variable is named per-file because a sourced dependency unsets
  # the shared _mdoctor_lib_dir name mid-bootstrap (issue #113).
  _mdoctor_safety_lib_dir="${BASH_SOURCE[0]%/*}"
  if [ "$_mdoctor_safety_lib_dir" = "${BASH_SOURCE[0]}" ]; then
    _mdoctor_safety_lib_dir="."
  fi
  # shellcheck source=/dev/null
  source "${_mdoctor_safety_lib_dir}/common.sh"
  if ! declare -f is_truthy >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "${_mdoctor_safety_lib_dir}/constants.sh"
  fi
  unset _mdoctor_safety_lib_dir
fi

# -----------------------------------------------------------------------------
# Error taxonomy (destructive operations)
# -----------------------------------------------------------------------------
MDOCTOR_SAFE_ERR_INVALID_TARGET=21
MDOCTOR_SAFE_ERR_PROTECTED_TARGET=22
MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED=23
MDOCTOR_SAFE_ERR_PERMISSION_DENIED=24
MDOCTOR_SAFE_ERR_SIP_OR_READONLY=25
MDOCTOR_SAFE_ERR_RUNTIME_FAILURE=26

# Cleanup whitelist config
MDOCTOR_CLEANUP_WHITELIST_FILE="${MDOCTOR_CLEANUP_WHITELIST_FILE:-${HOME}/.config/mdoctor/cleanup_whitelist}"
_MDOCTOR_WHITELIST_LOADED=false
_MDOCTOR_WHITELIST=()
_MDOCTOR_WHITELIST_PROTECT_ALL=false
_MDOCTOR_WHITELIST_WARNED="${_MDOCTOR_WHITELIST_WARNED-}"

_safety_log() {
  if declare -f log >/dev/null 2>&1; then
    log "$*"
  else
    echo "$*"
  fi
}

safety_error_name() {
  local code="${1:-0}"
  # Driven by the named error constants above (Task 8.7), never bare numbers.
  case "$code" in
    "$MDOCTOR_SAFE_ERR_INVALID_TARGET") echo "INVALID_TARGET" ;;
    "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET") echo "PROTECTED_TARGET" ;;
    "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED") echo "SYMLINK_BLOCKED" ;;
    "$MDOCTOR_SAFE_ERR_PERMISSION_DENIED") echo "PERMISSION_DENIED" ;;
    "$MDOCTOR_SAFE_ERR_SIP_OR_READONLY") echo "SIP_OR_READONLY" ;;
    "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE") echo "RUNTIME_FAILURE" ;;
    *)  echo "UNKNOWN" ;;
  esac
}

# handle_cleanup_rc RC — Task 9.3 case distinguishing expected skips from
# real failures. Prints the mapped code (always returns 0, so callers under
# `set -e` can write rc="$(handle_cleanup_rc "$rc")"). In dry-run nothing
# is attempted, so every policy block maps to 0 (reported where it happens);
# in force mode failures propagate unchanged.
handle_cleanup_rc() {
  local rc="${1:-0}"
  if [ "$rc" -eq 0 ]; then
    echo 0
    return 0
  fi
  local _dry_rc=0
  is_dry_run || _dry_rc=$?
  if [ "$_dry_rc" -ne 1 ]; then
    echo 0
    return 0
  fi
  echo "$rc"
  return 0
}

safety_error_hint() {
  local code="${1:-0}"
  local path="${2:-target}"

  case "$code" in
    "$MDOCTOR_SAFE_ERR_INVALID_TARGET")
      echo "Use an absolute, non-traversal path. Re-check computed target: ${path}"
      ;;
    "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET")
      echo "Target is protected by safety policy. Choose a narrower cache/temp path instead: ${path}"
      ;;
    "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED")
      echo "Symlink deletion is blocked by default. Use explicit symlink-allow flow only when audited: ${path}"
      ;;
    "$MDOCTOR_SAFE_ERR_PERMISSION_DENIED")
      echo "Permission denied. Check ownership/permissions, Full Disk Access, or sudo policy for: ${path}"
      ;;
    "$MDOCTOR_SAFE_ERR_SIP_OR_READONLY")
      echo "Likely SIP/read-only restriction. Avoid protected/system paths or run from writable scope: ${path}"
      ;;
    "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE")
      echo "Runtime failure. Inspect previous error details and retry with a narrower path: ${path}"
      ;;
    *)
      echo "Unknown failure category. Check logs and command output for details."
      ;;
  esac
}

# safety_error_reason CODE — short lowercase reason for one-line summaries.
safety_error_reason() {
  case "${1:-0}" in
    "$MDOCTOR_SAFE_ERR_INVALID_TARGET") echo "invalid target" ;;
    "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET") echo "protected target" ;;
    "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED") echo "symlink blocked" ;;
    "$MDOCTOR_SAFE_ERR_PERMISSION_DENIED") echo "permission denied" ;;
    "$MDOCTOR_SAFE_ERR_SIP_OR_READONLY") echo "read-only or not permitted" ;;
    "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE") echo "runtime failure" ;;
    *) echo "unknown failure" ;;
  esac
}

# -----------------------------------------------------------------------------
# Run failure ledger (issues #261, #262)
# -----------------------------------------------------------------------------
# One newline-joined record per failed or skipped target:
#   KIND<TAB>NAME<TAB>TARGET<TAB>DETAIL<TAB>FIX   (KIND is FAIL or SKIP)
# FIX is the manual remedy printed under a failed target ("-" for a skip).
# Engines call safety_ledger_reset once per run and safety_print_run_summary
# at the end. The ${X-} defaults keep the ledger when this file is sourced
# again mid-run (run_single_cleanup_module re-sources it per module).
# Plain strings, no arrays: Bash 3.2 errors on an empty array under set -u.
_MDOCTOR_SAFETY_LEDGER="${_MDOCTOR_SAFETY_LEDGER-}"
# Error codes whose hint already printed this run (" 24 23 ").
_MDOCTOR_SAFETY_HINTED="${_MDOCTOR_SAFETY_HINTED-}"
# Aggregation state for safe_remove_children / safe_find_delete: while
# _MDOCTOR_SAFETY_AGG_TARGET is set, per-entry errors are counted instead of
# printed, then flushed as one line per error code.
_MDOCTOR_SAFETY_AGG_TARGET="${_MDOCTOR_SAFETY_AGG_TARGET-}"
_MDOCTOR_SAFETY_AGG_CODES="${_MDOCTOR_SAFETY_AGG_CODES-}"

safety_ledger_reset() {
  _MDOCTOR_SAFETY_LEDGER=""
  _MDOCTOR_SAFETY_HINTED=""
  return 0
}

_safety_ledger_add() {
  local kind="$1" name="$2" target="$3" detail="$4" fix="${5:--}"
  # Tabs and newlines would break the record format.
  target="${target//[$'\t\n']/ }"
  detail="${detail//[$'\t\n']/ }"
  fix="${fix//[$'\t\n']/ }"
  # `read` with IFS=tab collapses empty fields, so none may be empty.
  _MDOCTOR_SAFETY_LEDGER="${_MDOCTOR_SAFETY_LEDGER}${kind}"$'\t'"${name}"$'\t'"${target:--}"$'\t'"${detail:--}"$'\t'"${fix}"$'\n'
  return 0
}

# _safety_rerun_cmd — the command that retries the module running now
# (_MDOCTOR_CLEAN_MODULE, set by the engines), or the full run.
_safety_rerun_cmd() {
  printf 'mdoctor clean%s --force' "${_MDOCTOR_CLEAN_MODULE:+ -m ${_MDOCTOR_CLEAN_MODULE}}"
}

# safety_manual_fix CODE PATH — how to resolve a failed deletion by hand.
# Every suggestion inspects before it changes anything, and none of them
# is a ready-made recursive delete.
safety_manual_fix() {
  local code="${1:-0}" path="${2-}" q again
  printf -v q '%q' "$path"
  again="$(_safety_rerun_cmd)"
  case "$code" in
    "$MDOCTOR_SAFE_ERR_INVALID_TARGET")
      echo "check that the path is absolute and spelled as expected (ls -ld ${q}), then remove it yourself if you still want it gone"
      ;;
    "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET")
      echo "mdoctor never deletes this path; review it (ls -la ${q}) and remove only the files you recognise"
      ;;
    "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED")
      echo "list the links (find ${q} -type l), then remove each unwanted one with rm <link> (removes the link, not what it points to)"
      ;;
    "$MDOCTOR_SAFE_ERR_PERMISSION_DENIED")
      case "$path" in
        "${HOME:-/nonexistent}"/*)
          echo "take back ownership and write access, then retry: sudo chown -R \"\$(id -un)\" ${q} && chmod -R u+rwX ${q} && ${again}"
          ;;
        *)
          echo "the files belong to another user; review them (sudo ls -la ${q}) and remove the ones you do not need with sudo rm <file>"
          ;;
      esac
      ;;
    "$MDOCTOR_SAFE_ERR_SIP_OR_READONLY")
      if declare -f is_macos >/dev/null 2>&1 && is_macos; then
        echo "give your terminal Full Disk Access (System Settings > Privacy & Security), check for locked files (ls -lO ${q}), then retry: ${again}"
      else
        echo "check for a read-only mount (findmnt -T ${q}) or immutable files (lsattr -d ${q}; clear with sudo chattr -i <file>), then retry: ${again}"
      fi
      ;;
    *)
      echo "find what still uses it (lsof +D ${q}), close that program, then retry: ${again} (details: ${LOGFILE:-run with --debug})"
      ;;
  esac
}

# safety_command_fix RC ARGV... — how to resolve a failed cleanup command
# by hand: what to check first, then the exact command to run again.
safety_command_fix() {
  local rc="$1" cmd wt="" arg
  shift
  cmd="$(_format_cmd_for_log "$@")"
  if [ "$rc" -eq 127 ]; then
    [ "$1" = sudo ] && [ "$#" -gt 1 ] && shift
    echo "a command was not found; install ${1} or add it to PATH, then run: ${cmd}"
    return 0
  fi
  case "$*" in
    git*" worktree remove "*)
      for arg in "$@"; do wt="$arg"; done
      echo "see what git refused to lose (git -C $(printf '%q' "$wt") status), commit or stash it, then run: ${cmd}"
      ;;
    git*" worktree prune"*)
      echo "check the repository's worktrees (git ${2} worktree list), then run: ${cmd}"
      ;;
    "docker container rm "*)
      echo "see its state (docker ps -a --filter id=${4}); if it is running and unneeded, docker stop ${4}; then run: ${cmd}"
      ;;
    "docker image rm "*)
      echo "find the containers using it (docker ps -a --filter ancestor=${4}), remove them, then run: ${cmd}"
      ;;
    "docker volume rm "*)
      echo "find the containers using it (docker ps -a --filter volume=${4}), remove them, then run: ${cmd}"
      ;;
    "ollama "*)
      echo "make sure the Ollama server is running (ollama serve), then run: ${cmd}"
      ;;
    "docker "*)
      echo "check the daemon and your access to it (docker info), then run: ${cmd}" # advice text, never run: no timeout
      ;;
    *apt-get*)
      echo "wait for any other apt/dpkg to finish, repair an interrupted one (sudo dpkg --configure -a), then run: ${cmd}"
      ;;
    *pacman*|*paccache*)
      echo "make sure no other pacman is running, then run: ${cmd}"
      ;;
    "brew "*) # pattern only: no timeout
      echo "let Homebrew name the problem (brew doctor), then run: ${cmd}" # advice text, never run: no timeout
      ;;
    "xcrun "*)
      echo "check the Xcode command line tools (xcode-select -p), then run: ${cmd}"
      ;;
    *)
      echo "run it in a terminal to see the full error: ${cmd}"
      ;;
  esac
}

# safety_record_command_failure RC ARGV... — a command run_cmd_args
# executed and that failed. Force mode only, like safety_record_failure.
safety_record_command_failure() {
  local rc="$1" _dry_rc=0
  shift
  is_dry_run || _dry_rc=$?
  [ "$_dry_rc" -eq 1 ] || return 0
  _safety_ledger_add FAIL COMMAND_FAILED "$(_format_cmd_for_log "$@")" "exit ${rc}" \
    "$(safety_command_fix "$rc" "$@")"
}

# safety_record_module_failure MODULE RC BEFORE — a module that returned
# RC but recorded no failed target of its own (the ledger still counts
# BEFORE failures) is recorded itself, so no failure ends without a
# suggested fix.
safety_record_module_failure() {
  local module="$1" rc="$2" before="$3"
  [ "$rc" -ne 0 ] || return 0
  [ "$(safety_ledger_failure_count)" -eq "$before" ] || return 0
  safety_record_failure "$rc" "module ${module}" "exit ${rc}" \
    "see the reason with: mdoctor clean -m ${module} --debug, then retry: mdoctor clean -m ${module} --force"
}

# safety_record_failure CODE TARGET DETAIL [FIX] — force mode only: a dry
# run deletes nothing, so its policy blocks are previews, not failures.
# FIX defaults to the code's safety_manual_fix.
safety_record_failure() {
  local _dry_rc=0
  is_dry_run || _dry_rc=$?
  if [ "$_dry_rc" -ne 1 ]; then
    return 0
  fi
  _safety_ledger_add FAIL "$(safety_error_name "${1:-0}")" "${2-}" "${3-}" \
    "${4:-$(safety_manual_fix "${1:-0}" "${2-}")}"
}

# safety_record_skip TARGET REASON — a target left alone on purpose.
safety_record_skip() {
  _safety_ledger_add SKIP SKIP "${1-}" "${2-}"
}

# safety_ledger_failure_count — print the number of failed targets.
safety_ledger_failure_count() {
  local n=0 kind _rest
  while IFS=$'\t' read -r kind _rest; do
    if [ "$kind" = "FAIL" ]; then
      n=$((n + 1))
    fi
  done <<< "$_MDOCTOR_SAFETY_LEDGER"
  printf '%s\n' "$n"
}

# safety_print_run_summary — the end-of-run list of failed targets, each
# followed by its suggested manual fix, and of skipped targets. Prints nothing when the ledger is empty. Always returns 0.
safety_print_run_summary() {
  [ -n "$_MDOCTOR_SAFETY_LEDGER" ] || return 0
  local kind name target detail fix fails="" skips="" nf=0 ns=0
  while IFS=$'\t' read -r kind name target detail fix; do
    case "$kind" in
      FAIL)
        nf=$((nf + 1))
        fails="${fails}  - ${target} — ${name}: ${detail}"$'\n'"    Fix: ${fix}"$'\n'
        ;;
      SKIP)
        ns=$((ns + 1))
        skips="${skips}  - ${target} — ${detail}"$'\n'
        ;;
    esac
  done <<< "$_MDOCTOR_SAFETY_LEDGER"
  local line
  if [ "$nf" -gt 0 ]; then
    _safety_log "Failed targets (${nf}):"
    while IFS= read -r line; do
      if [ -n "$line" ]; then _safety_log "$line"; fi
    done <<< "$fails"
  fi
  if [ "$ns" -gt 0 ]; then
    _safety_log "Skipped targets (${ns}):"
    while IFS= read -r line; do
      if [ -n "$line" ]; then _safety_log "$line"; fi
    done <<< "$skips"
  fi
  return 0
}

# _safety_trail LINE — full detail kept off the console: the log file
# always, and stderr too under --debug (debug_log writes both).
_safety_trail() {
  if declare -f debug_enabled >/dev/null 2>&1 && debug_enabled; then
    debug_log "$*"
    return 0
  fi
  if declare -f _logfile_write >/dev/null 2>&1; then
    local _ts=""
    if declare -f _mdoctor_ts >/dev/null 2>&1; then
      _mdoctor_ts _ts
    fi
    _logfile_write "[${_ts}] $*"
  fi
  return 0
}

# _safety_hint_once CODE PATH — print a code's hint once per run.
_safety_hint_once() {
  local code="$1"
  case "$_MDOCTOR_SAFETY_HINTED" in
    *" ${code} "*) return 0 ;;
  esac
  _MDOCTOR_SAFETY_HINTED="${_MDOCTOR_SAFETY_HINTED} ${code} "
  _safety_log "[SAFE][HINT:$(safety_error_name "$code")] $(safety_error_hint "$code" "$2")"
}

# _safety_agg_begin TARGET — start counting per-entry errors for TARGET.
# Returns 1 when an outer call already aggregates (that caller flushes).
_safety_agg_begin() {
  [ -z "$_MDOCTOR_SAFETY_AGG_TARGET" ] || return 1
  _MDOCTOR_SAFETY_AGG_TARGET="${1-}"
  _MDOCTOR_SAFETY_AGG_CODES=""
  return 0
}

# _safety_agg_add CODE FILES ENTRY — count one failed ENTRY of FILES files.
_safety_agg_add() {
  local code="$1" files="${2:-1}" entry="${3-}"
  case "$code" in
    2[1-6]) ;;
    *) code="$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE" ;;
  esac
  case " $_MDOCTOR_SAFETY_AGG_CODES " in
    *" ${code} "*) ;;
    *)
      _MDOCTOR_SAFETY_AGG_CODES="${_MDOCTOR_SAFETY_AGG_CODES} ${code}"
      printf -v "_MDOCTOR_SAFETY_AGG_F_${code}" '%s' 0
      printf -v "_MDOCTOR_SAFETY_AGG_E_${code}" '%s' 0
      printf -v "_MDOCTOR_SAFETY_AGG_P_${code}" '%s' "${entry##*/}"
      ;;
  esac
  local fv="_MDOCTOR_SAFETY_AGG_F_${code}" ev="_MDOCTOR_SAFETY_AGG_E_${code}"
  printf -v "$fv" '%s' $(( ${!fv} + files ))
  printf -v "$ev" '%s' $(( ${!ev} + 1 ))
  return 0
}

# _safety_agg_flush — one console line per error code for the target,
# the hint once, one ledger record each; then stop aggregating.
_safety_agg_flush() {
  local target="$_MDOCTOR_SAFETY_AGG_TARGET" code fv ev pv files entries msg
  for code in $_MDOCTOR_SAFETY_AGG_CODES; do
    fv="_MDOCTOR_SAFETY_AGG_F_${code}"
    ev="_MDOCTOR_SAFETY_AGG_E_${code}"
    pv="_MDOCTOR_SAFETY_AGG_P_${code}"
    files="${!fv}"
    entries="${!ev}"
    msg="$(safety_error_reason "$code")"
    if [ "$entries" -gt 1 ]; then
      msg="${msg} (${entries} entries, first: ${!pv})"
    else
      msg="${msg} (${!pv})"
    fi
    _safety_log "[SAFE][ERROR:$(safety_error_name "$code")][code=${code}] ${files} file(s) not removed in ${target}: ${msg}"
    _safety_hint_once "$code" "$target"
    safety_record_failure "$code" "$target" "${files} file(s) not removed: ${msg}"
  done
  _MDOCTOR_SAFETY_AGG_TARGET=""
  _MDOCTOR_SAFETY_AGG_CODES=""
  return 0
}

# _safety_error CODE PATH DETAIL [FILES] [RAW] — report one safety failure.
# DETAIL is the one-line console text; FILES the number of files it covers
# (default 1); RAW the tool output (one line per file for rm), which goes to
# the log file, --debug and the operations log only, never the console
# (issue #262). Inside safe_remove_children / safe_find_delete the console
# line is deferred to one aggregated line per target.
_safety_error() {
  local code="${1:-$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE}"
  local path="${2:-unknown}"
  local detail="${3:-safety operation failed}"
  local files="${4:-1}"
  local raw="${5-}"

  local name
  name="$(safety_error_name "$code")"

  if [ -n "$_MDOCTOR_SAFETY_AGG_TARGET" ]; then
    _safety_trail "[SAFE][ERROR:${name}][code=${code}] ${detail}"
    _safety_agg_add "$code" "$files" "$path"
  else
    _safety_log "[SAFE][ERROR:${name}][code=${code}] ${detail}"
    _safety_hint_once "$code" "$path"
    # The summary line names the target already; drop it from the detail.
    safety_record_failure "$code" "$path" "${detail/ in "$path":/:}"
  fi
  if [ -n "$raw" ]; then
    _safety_trail "[SAFE][DETAIL:${name}] ${path}"$'\n'"${raw}"
  fi

  if declare -f op_error >/dev/null 2>&1; then
    op_error "$name" "$path" "${detail}${raw:+ | ${raw}}"
  fi
}

# _normalize_path PATH [OUTVAR] — collapse //, /./, trailing / and /.
# Issue #99: with OUTVAR the result is assigned in place via printf -v
# (pure parameter expansion, no command-substitution subshell — hot path
# inside safe_remove). Called with one argument it still prints, kept for
# install.sh/uninstall.sh cold-path callers. OUTVAR must be caller-scoped
# and must not collide with the _np_* locals below.
_normalize_path() {
  local _np_path="${1-}"
  local _np_out="${2-}"

  if [ -z "$_np_path" ]; then
    if [ -n "$_np_out" ]; then
      printf -v "$_np_out" '%s' ""
    else
      echo ""
    fi
    return 0
  fi

  # Collapse repeated slashes: // -> / (repeat until stable; Bash 3.2-safe)
  while [[ "$_np_path" == *"//"* ]]; do
    _np_path="${_np_path//\/\//\/}"
  done

  # Collapse /./ segments: /a/./b -> /a/b
  while [[ "$_np_path" == *"/./"* ]]; do
    _np_path="${_np_path//\/.\//\/}"
  done

  # Keep / intact; trim trailing slash and trailing /. otherwise
  if [ "$_np_path" != "/" ]; then
    while [ "${_np_path%/}" != "$_np_path" ]; do
      _np_path="${_np_path%/}"
    done
    if [ "${_np_path%/.}" != "$_np_path" ]; then
      _np_path="${_np_path%/.}"
      [ -z "$_np_path" ] && _np_path="/"
    fi
  fi

  if [ -n "$_np_out" ]; then
    printf -v "$_np_out" '%s' "$_np_path"
  else
    echo "$_np_path"
  fi
}

# cleanup_whitelist_state — the one verdict on MDOCTOR_CLEANUP_WHITELIST_FILE
# (issue #288). Returns 0 and prints nothing when the file is a readable
# regular file or is absent (an absent whitelist is an empty one, issue
# #113). Returns 1 and prints the reason when the path exists but cannot
# be read as a whitelist: the user configured protection mdoctor cannot
# honour, so a forced run must fail closed. -d/-f are tested before -r
# and the file is never opened here (a FIFO would block). An ancestor
# that is not searchable hides whether the file exists ([ -e ] is false),
# so it counts as invalid too rather than as "absent": walk up to the
# nearest ancestor that exists (every one above it was searched to reach
# it) and check that one. An absent file under searchable directories,
# including read-only (0500) ones, stays "absent" (issue #113).
cleanup_whitelist_state() {
  local file="${MDOCTOR_CLEANUP_WHITELIST_FILE-}"
  [ -n "$file" ] || return 0
  if [ -d "$file" ]; then
    echo "is a directory"
    return 1
  fi
  if [ -f "$file" ]; then
    [ -r "$file" ] && return 0
    echo "is unreadable"
    return 1
  fi
  if [ -e "$file" ]; then
    echo "is not a regular file"
    return 1
  fi
  local dir="$file"
  while :; do
    case "$dir" in
      */*)
        dir="${dir%/*}"
        [ -n "$dir" ] || dir="/"
        ;;
      *) dir="." ;;
    esac
    [ -e "$dir" ] && break
    case "$dir" in
      /|.) break ;;
    esac
  done
  if [ -d "$dir" ] && [ ! -x "$dir" ]; then
    echo "cannot be checked (a directory on its path is not searchable)"
    return 1
  fi
  return 0
}

# cleanup_whitelist_force_gate — refuse a forced (destructive) run when the
# whitelist exists but is unusable (issue #288). Called before the
# pre-flight and the confirmation prompt, so --yes cannot bypass it.
cleanup_whitelist_force_gate() {
  local why=""
  why="$(cleanup_whitelist_state)" && return 0
  echo "error: cleanup whitelist '${MDOCTOR_CLEANUP_WHITELIST_FILE}' ${why} — fix it or unset MDOCTOR_CLEANUP_WHITELIST_FILE; refusing --force." >&2
  return 1
}

# cleanup_whitelist_summary — one "Whitelist file: PATH (N entries)" line
# for the dry-run header (issue #288); "(not present)" or the verdict
# reason instead of a count when there is nothing to read. Call bare (not
# in $(...)) so the loaded whitelist is kept for the run.
cleanup_whitelist_summary() {
  local file="${MDOCTOR_CLEANUP_WHITELIST_FILE-}" why="" n=0
  if ! why="$(cleanup_whitelist_state)"; then
    echo "Whitelist file: ${file} (${why})"
    return 0
  fi
  if [ ! -f "$file" ]; then
    echo "Whitelist file: ${file} (not present)"
    return 0
  fi
  load_cleanup_whitelist
  n="${#_MDOCTOR_WHITELIST[@]}"
  if [ "$n" -eq 1 ]; then
    echo "Whitelist file: ${file} (1 entry)"
  else
    echo "Whitelist file: ${file} (${n} entries)"
  fi
}

ensure_cleanup_whitelist_file() {
  local file="$MDOCTOR_CLEANUP_WHITELIST_FILE"
  local dir

  # Issue #288: a path that exists but is not a readable regular file is
  # left alone — the create redirect below would fail with a raw bash
  # error ("Is a directory") before its 2>/dev/null applies. The verdict
  # is reported once by load_cleanup_whitelist and enforced by
  # cleanup_whitelist_force_gate.
  cleanup_whitelist_state >/dev/null || return 0
  dir="$(dirname "$file")"

  # Best-effort state (issue #113): an unwritable config dir warns once
  # and continues — under cleanup.sh's `set -e` an unchecked mkdir/chmod
  # here used to abort the whole run over a file the user may never have
  # customized. load_cleanup_whitelist treats a missing file as an empty
  # whitelist, which is the honest state when none could be created.
  if [ ! -d "$dir" ]; then
    if ! mkdir -p "$dir" 2>/dev/null; then
      echo "warning: cannot create config dir '${dir}' — cleanup whitelist unavailable" >&2
      return 0
    fi
    # Task 3.4: state is private (0700 dirs, 0600 files).
    chmod 700 "$dir" 2>/dev/null || true
  fi
  if [ ! -f "$file" ]; then
    if cat >"$file" 2>/dev/null <<'EOF'
# mdoctor cleanup whitelist
# One path per line. Blank lines and lines starting with # are ignored.
#
# Rules:
# - Exact path protects that path and its descendants.
# - Use trailing /* to protect the base path itself and its descendants.
# - A leading ~ is expanded to your home directory; a tilde anywhere
#   else in the path stays literal.
#
# Examples:
# ~/.ollama/models
# ~/.cache/huggingface
# ~/.m2/repository/*
EOF
    then
      chmod 600 "$file" 2>/dev/null || true
      # Issue #106: creation is announced, never silent — this file is the
      # user's only path-protection mechanism, so its appearance is surfaced.
      _safety_log "[SAFE][WHITELIST] created ${file} — add paths there to protect them from cleanup"
    else
      echo "warning: cannot create cleanup whitelist '${file}' — continuing without it" >&2
    fi
  fi
}

load_cleanup_whitelist() {
  if is_truthy "$_MDOCTOR_WHITELIST_LOADED"; then
    return 0
  fi

  ensure_cleanup_whitelist_file
  _MDOCTOR_WHITELIST=()
  _MDOCTOR_WHITELIST_PROTECT_ALL=false

  # Issue #288: a whitelist that exists but cannot be read is never
  # silently treated as empty when files can be deleted. A forced run is
  # refused up front by cleanup_whitelist_force_gate; this lazy path is
  # the backstop for any caller that skipped the gate: outside dry-run
  # every path counts as protected (nothing can be deleted against an
  # unknown whitelist). A dry-run deletes nothing, so its preview runs as
  # if the whitelist were empty, with one warning saying so. The loaded
  # flag stays unset here, so the verdict is re-read on every call: a
  # later DRY_RUN=false in the same process never deletes against the
  # empty list a preview used. _MDOCTOR_WHITELIST_WARNED keeps each
  # mode's warning to one line per process.
  local _wl_why=""
  if ! _wl_why="$(cleanup_whitelist_state)"; then
    local _wl_dry=0
    is_dry_run 2>/dev/null || _wl_dry=$?
    if [ "$_wl_dry" -eq 1 ]; then
      _MDOCTOR_WHITELIST_PROTECT_ALL=true
      if [ "$_MDOCTOR_WHITELIST_WARNED" != "protect" ]; then
        _MDOCTOR_WHITELIST_WARNED="protect"
        echo "warning: cleanup whitelist '${MDOCTOR_CLEANUP_WHITELIST_FILE}' ${_wl_why} — treating every path as protected" >&2
      fi
    elif [ "$_MDOCTOR_WHITELIST_WARNED" != "preview" ]; then
      _MDOCTOR_WHITELIST_WARNED="preview"
      echo "warning: cleanup whitelist '${MDOCTOR_CLEANUP_WHITELIST_FILE}' ${_wl_why} — this preview ignores it; --force will refuse to run until it is fixed" >&2
    fi
    return 0
  fi

  # Issue #113: a config dir that could not be created leaves no file to
  # read — `done < missing` would error and, under `set -e`, abort the
  # run. An absent whitelist is an empty whitelist.
  if [ ! -f "$MDOCTOR_CLEANUP_WHITELIST_FILE" ]; then
    _MDOCTOR_WHITELIST_LOADED=true
    return 0
  fi

  local line=""
  while IFS= read -r line || [ -n "$line" ]; do
    # trim leading/trailing spaces
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"

    [ -z "$line" ] && continue
    case "$line" in
      \#*) continue ;;
    esac

    # expand leading ~ only
    line="${line/#\~/$HOME}"
    _MDOCTOR_WHITELIST+=("$line")
  done <"$MDOCTOR_CLEANUP_WHITELIST_FILE"

  _MDOCTOR_WHITELIST_LOADED=true
}

# Public reload entry point: force a re-read of the whitelist file.
# Tests and long-lived shells use this instead of poking the private
# _MDOCTOR_WHITELIST_LOADED flag (renaming-safe surface).
reload_cleanup_whitelist() {
  _MDOCTOR_WHITELIST_LOADED=false
  load_cleanup_whitelist
}

is_whitelisted_cleanup_path() {
  # Empty input was the original early-out (no whitelist-file side
  # effects); normalization maps empty to empty, so test the raw arg.
  [ -z "${1-}" ] && return 1

  load_cleanup_whitelist
  is_truthy "$_MDOCTOR_WHITELIST_PROTECT_ALL" && return 0

  # Empty whitelist (the common case) can never match — skip the
  # normalization and the entry loop entirely (issue #99).
  if [ "${#_MDOCTOR_WHITELIST[@]}" -eq 0 ]; then
    return 1
  fi

  local path
  _normalize_path "${1-}" path

  [ -z "$path" ] && return 1

  local entry=""
  local entry_norm=""
  local base=""
  for entry in "${_MDOCTOR_WHITELIST[@]+"${_MDOCTOR_WHITELIST[@]}"}"; do
    _normalize_path "$entry" entry_norm
    [ -z "$entry_norm" ] && continue

    case "$entry_norm" in
      */\*)
        base="${entry_norm%/*}"
        _normalize_path "$base" base
        if [ "$path" = "$base" ] || [[ "$path" == "$base/"* ]]; then
          return 0
        fi
        ;;
      *)
        if [ "$path" = "$entry_norm" ] || [[ "$path" == "$entry_norm/"* ]]; then
          return 0
        fi
        ;;
    esac
  done

  return 1
}

# cleanup_whitelist_has_descendant PATH — true when a whitelist entry lies
# strictly below PATH, so removing PATH whole would delete a protected path.
cleanup_whitelist_has_descendant() {
  [ -z "${1-}" ] && return 1
  load_cleanup_whitelist
  is_truthy "$_MDOCTOR_WHITELIST_PROTECT_ALL" && return 0
  if [ "${#_MDOCTOR_WHITELIST[@]}" -eq 0 ]; then
    return 1
  fi

  local path entry="" entry_norm=""
  _normalize_path "${1-}" path
  [ -z "$path" ] && return 1

  for entry in "${_MDOCTOR_WHITELIST[@]+"${_MDOCTOR_WHITELIST[@]}"}"; do
    _normalize_path "$entry" entry_norm
    case "$entry_norm" in
      */\*) entry_norm="${entry_norm%/*}" ;;
    esac
    if [[ "$entry_norm" == "$path/"* ]]; then
      return 0
    fi
  done
  return 1
}

# Positive allowlist of deletion roots (Task 0.4). Every filesystem
# deletion must sit under one of these known cache/temp roots; the
# denylist in is_protected_deletion_path remains as a backstop. The same
# list is documented in docs/SAFETY.md ("Allowed deletion roots").
# The list assigns the _MDOCTOR_ALLOWED_ROOTS global, $HOME-resolved at
# call time so sandboxed test runs (overridden HOME) get matching roots;
# the printer wrapper keeps the line-per-root surface for callers/tests.
_mdoctor_allowed_deletion_roots_list() {
  local home="${HOME:-}"
  _MDOCTOR_ALLOWED_ROOTS=()
  [ -n "$home" ] || return 0
  _MDOCTOR_ALLOWED_ROOTS=(
    "${TMPDIR:-/tmp}"
    "/tmp"
    # macOS: /tmp is a link to it, and targets are checked once resolved.
    "/private/tmp"
    "/var/tmp"
    "/var/crash"
    "/var/lib/systemd/coredump"
    "$home/.Trash"
    "$home/.cache"
    "$home/.npm"
    "$home/.yarn"
    "$home/.m2"
    "$home/.gradle"
    "$home/.cargo"
    "$home/.local/share/Trash"
    "$home/.local/share/mdoctor"
    # Issue #113: mdoctor's own bounded state — history retention pruning
    # validates each entry through validate_deletion_path before removing
    # it. Only the history dir is carved out; the rest of ~/.mdoctor and
    # ~/.config/mdoctor stay outside the allowed roots.
    "$home/.mdoctor/history"
    "$home/.local/share/apport"
    "$home/.local/share/pnpm"
    "$home/Library/pnpm/store"
    "$home/.android/avd"
    "$home/Library/Caches"
    "$home/Library/Logs"
    "$home/Library/Developer"
    "$home/Library/Application Support/MobileSync"
    "$home/go"
    "$home/miniconda3"
    "$home/anaconda3"
  )
}

_mdoctor_allowed_deletion_roots() {
  _mdoctor_allowed_deletion_roots_list
  if [ "${#_MDOCTOR_ALLOWED_ROOTS[@]}" -gt 0 ]; then
    printf '%s\n' "${_MDOCTOR_ALLOWED_ROOTS[@]}"
  fi
}

# _is_build_artifact_dir PATH — true for a build output directory under
# $HOME: a known name AND the project file that makes it build output beside
# it. A folder merely called "build" or "target" never qualifies. PATH must
# be normalized. Whether it may go (ignored by git, idle) is decided by
# cleanups/build_artifacts.sh.
_is_build_artifact_dir() {
  local path="${1-}" home_norm parent f
  _normalize_path "${HOME:-}" home_norm
  [ -n "$home_norm" ] || return 1
  case "$path" in
    "$home_norm"/Library/*) return 1 ;;
    "$home_norm"/*/*) ;;
    *) return 1 ;;
  esac
  parent="${path%/*}"
  case "${path##*/}" in
    target) set -- Cargo.toml pom.xml ;;
    .build) set -- Package.swift ;;
    build) set -- pubspec.yaml build.gradle build.gradle.kts ;;
    .dart_tool) set -- pubspec.yaml ;;
    .next) set -- next.config.js next.config.mjs next.config.cjs next.config.ts ;;
    *) return 1 ;;
  esac
  for f in "$@"; do
    if [ -f "${parent}/${f}" ]; then return 0; fi
  done
  return 1
}

# Returns 0 when the (already normalized) path sits under an allowed root.
_is_under_allowed_root() {
  local path="${1-}"
  local root norm_root

  # Array iteration instead of a process-substitution pipeline — one less
  # subshell per safe_remove call (issue #99).
  _mdoctor_allowed_deletion_roots_list
  for root in "${_MDOCTOR_ALLOWED_ROOTS[@]+"${_MDOCTOR_ALLOWED_ROOTS[@]}"}"; do
    [ -z "$root" ] && continue
    _normalize_path "$root" norm_root
    [ -z "$norm_root" ] && continue
    if [ "$path" = "$norm_root" ] || [[ "$path" == "$norm_root/"* ]]; then
      return 0
    fi
  done

  # Stale node_modules cleanup (cleanups/dev_caches.sh) targets
  # "<project>/node_modules" at any depth under HOME. The basename rule
  # keeps this exception tight: only a directory literally named
  # node_modules, never its parents or siblings.
  local home_norm
  _normalize_path "${HOME:-}" home_norm
  if [ -n "$home_norm" ]; then
    case "$path" in
      "$home_norm"/*/node_modules)
        return 0
        ;;
    esac
  fi

  # Project build output (cleanups/build_artifacts.sh): the directory
  # itself, never its parents, siblings or contents.
  _is_build_artifact_dir "$path"
}

is_protected_deletion_path() {
  local path
  _normalize_path "${1-}" path

  # Fail closed: an empty or unset HOME (legal in cron, launchd, systemd
  # and containers; not caught by `set -u`) collapses every computed
  # target onto a system directory, so everything is protected.
  if [ -z "${HOME:-}" ]; then
    return 0
  fi

  # Carve-outs for legitimate module targets (Task 0.4): these sit under
  # broadly-protected parents but are allowlisted explicitly. The
  # allowlist check in validate_deletion_path still applies to them.
  # NOTE: /Library/Logs/DiagnosticReports is deliberately NOT carved out
  # (Task 0.4 acceptance): system-wide diagnostic reports are outside the
  # user-cleanup scope, so macOS crash cleanup covers the user domain only.
  # /var/lib/systemd/coredump joined the carve-outs with issue #109 — the
  # systemd-coredump crash path the Linux crash_reports module targets.
  case "$path" in
    /var/crash|/var/crash/*|/var/tmp|/var/tmp/*|/var/lib/systemd/coredump|/var/lib/systemd/coredump/*)
      return 1
      ;;
  esac

  case "$path" in
    /|/bin|/sbin|/usr|/usr/bin|/usr/sbin|/usr/lib|/System|/private|/private/etc|/private/var|/etc|/var|/Library|/Applications)
      return 0
      ;;
    /bin/*|/sbin/*|/usr/bin/*|/usr/sbin/*|/usr/lib/*|/System/*|/private/etc/*|/private/var/*|/etc/*|/var/*|/Library/*)
      return 0
      ;;
  esac

  local home_norm
  _normalize_path "$HOME" home_norm
  case "$path" in
    "$home_norm"|"$home_norm/Desktop"|"$home_norm/Documents"|"$home_norm/Library"|"$home_norm/.ssh"|"$home_norm/.gnupg"|"$home_norm/.local"|"$home_norm/.local/share"|"$home_norm/.config")
      return 0
      ;;
  esac

  # Linux system-critical paths
  case "$path" in
    /boot|/boot/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*)
      return 0
      ;;
    /snap|/snap/*|/lost+found|/lib|/lib/*|/lib64|/lib64/*)
      return 0
      ;;
  esac

  return 1
}

# validate_deletion_path PATH [CANON_OUT] — run every policy check against
# the canonical target. With CANON_OUT, the canonical (normalized) path
# computed mid-validation is assigned to that caller-scoped variable on
# success, so safe_remove/safe_remove_children reuse it instead of paying
# a second realpath fork per file (issue #99). CANON_OUT must not collide
# with the locals below.
validate_deletion_path() {
  local raw_path="${1-}"
  local _vd_canon_out="${2-}"
  local path
  _normalize_path "$raw_path" path

  if [ -z "$path" ]; then
    _safety_error "$MDOCTOR_SAFE_ERR_INVALID_TARGET" "$raw_path" "invalid deletion target: empty path"
    return "$MDOCTOR_SAFE_ERR_INVALID_TARGET"
  fi

  case "$path" in
    /*) ;;
    *)
      _safety_error "$MDOCTOR_SAFE_ERR_INVALID_TARGET" "$path" "invalid deletion target: must be absolute"
      return "$MDOCTOR_SAFE_ERR_INVALID_TARGET"
      ;;
  esac

  if [[ "$path" =~ (^|/)\.\.(/|$) ]]; then
    _safety_error "$MDOCTOR_SAFE_ERR_INVALID_TARGET" "$path" "invalid deletion target: traversal detected"
    return "$MDOCTOR_SAFE_ERR_INVALID_TARGET"
  fi

  if [[ "$path" == *$'\n'* ]] || [[ "$path" == *$'\r'* ]] || [[ "$path" == *$'\t'* ]]; then
    _safety_error "$MDOCTOR_SAFE_ERR_INVALID_TARGET" "$path" "invalid deletion target: control characters"
    return "$MDOCTOR_SAFE_ERR_INVALID_TARGET"
  fi

  # Task 3.2: canonicalize first (resolving symlinks, /./ and //), then
  # run every policy check against the canonical path — validation and
  # deletion can never disagree on what the target is. Traversal is
  # rejected above, before resolution could hide it.
  _canonical_path "$path" path
  _normalize_path "$path" path

  if is_protected_deletion_path "$path"; then
    _safety_error "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET" "$path" "blocked protected deletion target"
    return "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET"
  fi

  if ! _is_under_allowed_root "$path"; then
    _safety_error "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET" "$path" "deletion target is outside the allowed cache/temp roots (see docs/SAFETY.md)"
    return "$MDOCTOR_SAFE_ERR_PROTECTED_TARGET"
  fi

  if [ -n "$_vd_canon_out" ]; then
    printf -v "$_vd_canon_out" '%s' "$path"
  fi
  return 0
}

# is_deletable_path PATH — true when validate_deletion_path accepts PATH.
# For previews: a rejection is an answer here, not an error, so the
# subshell mutes _safety_error and nothing reaches a log or the ledger.
is_deletable_path() {
  (
    # shellcheck disable=SC2329 # called by validate_deletion_path
    _safety_error() { :; }
    validate_deletion_path "${1-}"
  )
}

safe_remove() {
  local path="${1-}"
  local allow_symlink=false

  if [ "${2-}" = "--allow-symlink" ]; then
    allow_symlink=true
  fi

  local canon_path=""
  validate_deletion_path "$path" canon_path || return $?

  if is_whitelisted_cleanup_path "$path"; then
    _safety_log "[SAFE][SKIP:WHITELIST] $path"
    if declare -f op_record >/dev/null 2>&1; then
      op_record "SKIP_WHITELIST" "$path"
    fi
    return 0
  fi

  if cleanup_whitelist_has_descendant "$path"; then
    _safety_log "[SAFE][SKIP:WHITELIST] $path (contains a whitelisted path)"
    if declare -f op_record >/dev/null 2>&1; then
      op_record "SKIP_WHITELIST" "$path"
    fi
    return 0
  fi

  if [ -L "$path" ] && ! is_truthy "$allow_symlink"; then
    _safety_error "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED" "$path" "blocked symlink deletion without explicit allow"
    return "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED"
  fi

  # Task 3.2: operate on the canonical path so validation and deletion
  # agree — except for the symlink itself: rm on a link removes the LINK,
  # so resolving first would redirect deletion onto the TARGET. The
  # canonical path validated above is reused verbatim (issue #99) — same
  # input, same realpath result, and provably the path that was checked.
  if [ ! -L "$path" ] && [ -n "$canon_path" ]; then
    path="$canon_path"
  fi

  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    return 0
  fi

  # Central fail-closed predicate (Task 1.6): only rc 1 removes.
  local _dry_rc=0
  is_dry_run || _dry_rc=$?
  if [ "$_dry_rc" -ne 1 ]; then
    _safety_log "[DRY RUN][SAFE_REMOVE] $path"
    if declare -f op_record >/dev/null 2>&1; then
      op_record "DRY_RUN_REMOVE" "$path"
    fi
    return 0
  fi

  local rm_out=""
  local rm_rc=0
  rm_out=$(rm -rf -- "$path" 2>&1) || rm_rc=$?

  if [ "$rm_rc" -ne 0 ]; then
    local mapped="$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE"

    case "$rm_out" in
      *"Read-only file system"*|*"Operation not permitted"*)
        mapped="$MDOCTOR_SAFE_ERR_SIP_OR_READONLY"
        ;;
      *"Permission denied"*)
        mapped="$MDOCTOR_SAFE_ERR_PERMISSION_DENIED"
        ;;
    esac

    # rm prints one line per file it could not remove; count them so the
    # console gets one line, not one per file (issue #262).
    local files=0 _line
    while IFS= read -r _line; do
      if [ -n "$_line" ]; then files=$((files + 1)); fi
    done <<< "$rm_out"
    [ "$files" -gt 0 ] || files=1
    _safety_error "$mapped" "$path" "${files} file(s) not removed in ${path}: $(safety_error_reason "$mapped")" "$files" "$rm_out"
    return "$mapped"
  fi

  _safety_log "[SAFE][REMOVED] $path"
  if declare -f op_record >/dev/null 2>&1; then
    op_record "REMOVE" "$path"
  fi
  return 0
}

# _mdoctor_path_link_free PATH — true only when PATH is absolute, already
# normalized (no //, /./ or .. segment) AND no component is a symlink.
# Only then is realpath's resolution provably the input string itself, so
# the realpath exec can be skipped on the overwhelmingly common path
# (issue #99). Any doubt falls back to the real exec below.
_mdoctor_path_link_free() {
  local rest="${1-}"
  local next
  case "$rest" in
    /*) ;;                                          # absolute only
    *) return 1 ;;
  esac
  case "$rest" in
    *//*|*/./*|*/../*|*/.|*/..|../*|..) return 1 ;; # not normalized
  esac
  while [ "$rest" != "/" ] && [ -n "$rest" ]; do
    if [ -L "$rest" ]; then
      return 1
    fi
    next="${rest%/*}"
    # Defensive stop for inputs without a further slash component.
    [ "$next" = "$rest" ] && break
    rest="$next"
  done
  return 0
}

# _canonical_path PATH [OUTVAR] — resolve symlinks / . / .. to a canonical
# absolute path (Task 3.1/3.2). Prefers realpath, falls back to
# readlink -f, then to the (normalized) input when neither can resolve
# (e.g. missing path). With OUTVAR the result is assigned in place; with
# one argument it prints (kept for external callers).
_canonical_path() {
  local _cp_in="${1-}"
  local _cp_out="${2-}"
  local _cp_res

  if [ -z "$_cp_in" ]; then
    _cp_res=""
  elif _mdoctor_path_link_free "$_cp_in"; then
    # No symlink component: resolution is the identity on an already
    # normalized path — same answer realpath would print, no exec.
    _cp_res="$_cp_in"
  elif command -v realpath >/dev/null 2>&1; then
    _cp_res="$(realpath "$_cp_in" 2>/dev/null)" || _cp_res=""
    [ -n "$_cp_res" ] || _cp_res="$_cp_in"
  elif _cp_res="$(readlink -f "$_cp_in" 2>/dev/null)" && [ -n "$_cp_res" ]; then
    :
  else
    _cp_res="$_cp_in"
  fi

  if [ -n "$_cp_out" ]; then
    printf -v "$_cp_out" '%s' "$_cp_res"
  else
    printf '%s' "$_cp_res"
  fi
}

safe_remove_children() {
  local dir="${1-}"
  local allow_symlink=false

  if [ "${2-}" = "--allow-symlink" ]; then
    allow_symlink=true
  fi

  # Task 3.1: a symlinked directory argument is rejected BEFORE any glob
  # expansion — otherwise "$dir"/* would enumerate (and delete) the
  # link TARGET's children. Explicit --allow-symlink opts in.
  if [ -L "$dir" ] && ! is_truthy "$allow_symlink"; then
    _safety_error "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED" "$dir" "blocked symlinked directory argument without explicit allow"
    return "$MDOCTOR_SAFE_ERR_SYMLINK_BLOCKED"
  fi

  # Task 3.1: canonicalize (resolving any remaining indirection) and
  # re-validate the canonical result before touching anything. Validation
  # already resolved it — take the exported canonical path (issue #99).
  local canon_dir=""
  validate_deletion_path "$dir" canon_dir || return $?
  if [ "$canon_dir" != "$dir" ]; then
    validate_deletion_path "$canon_dir" || return $?
    dir="$canon_dir"
  fi

  if [ ! -d "$dir" ]; then
    return 0
  fi

  local rc=0
  local item
  local _agg_owner=false
  if _safety_agg_begin "$dir"; then
    _agg_owner=true
  fi
  for item in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [ -e "$item" ] || [ -L "$item" ] || continue
    # Optional caller hook (issue #261): a caller sets the dynamically
    # scoped _MDOCTOR_SAFETY_SKIP_FN to a function that returns 0 to keep
    # an entry (it logs and records the skip itself).
    if [ -n "${_MDOCTOR_SAFETY_SKIP_FN-}" ] && "$_MDOCTOR_SAFETY_SKIP_FN" "$item"; then
      continue
    fi
    if is_truthy "$allow_symlink"; then
      safe_remove "$item" --allow-symlink || rc=$?
    else
      safe_remove "$item" || rc=$?
    fi
  done
  if is_truthy "$_agg_owner"; then
    _safety_agg_flush
  fi

  return "$rc"
}

safe_find_delete() {
  local base_dir="${1-}"
  shift || true

  # Task 3.2: symlink allowance is an explicit opt-in flag in $1 position
  # (before the find args), defaulting to blocked. Previously every match
  # was removed with --allow-symlink unconditionally.
  local allow_symlink=false
  if [ "${1-}" = "--allow-symlink" ]; then
    allow_symlink=true
    shift || true
  fi

  validate_deletion_path "$base_dir" || return $?

  if [ ! -d "$base_dir" ]; then
    return 0
  fi

  local -a find_cmd
  find_cmd=(find "$base_dir")

  if [ "$#" -gt 0 ]; then
    find_cmd+=("$@")
  else
    find_cmd+=(-mindepth 1)
  fi

  find_cmd+=(-print0)

  local matches_file
  local err_file
  matches_file=$(mktemp "${TMPDIR:-/tmp}/mdoctor-safe-find.matches.XXXXXX")
  err_file=$(mktemp "${TMPDIR:-/tmp}/mdoctor-safe-find.err.XXXXXX")

  if ! "${find_cmd[@]}" >"$matches_file" 2>"$err_file"; then
    local find_err
    find_err=$(tr '\n' ' ' <"$err_file" 2>/dev/null || true)
    rm -f "$matches_file" "$err_file"
    _safety_error "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE" "$base_dir" "failed to enumerate deletion candidates: ${find_err:-find error}"
    return "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE"
  fi

  local count=0
  local rc=0
  local match=""

  # Loop-invariant: evaluate the symlink allowance once, not per file.
  local _allow_symlink_rc=0
  is_truthy "$allow_symlink" || _allow_symlink_rc=$?

  local _agg_owner=false
  if _safety_agg_begin "$base_dir"; then
    _agg_owner=true
  fi
  while IFS= read -r -d '' match; do
    count=$((count + 1))
    if [ "$_allow_symlink_rc" -eq 0 ]; then
      safe_remove "$match" --allow-symlink || rc=$?
    else
      safe_remove "$match" || rc=$?
    fi
  done <"$matches_file"
  if is_truthy "$_agg_owner"; then
    _safety_agg_flush
  fi

  rm -f "$matches_file" "$err_file"

  if [ "$count" -eq 0 ]; then
    _safety_log "[SAFE] no deletion candidates in: $base_dir"
    if declare -f op_record >/dev/null 2>&1; then
      op_record "NO_DELETE_CANDIDATE" "$base_dir"
    fi
  fi

  return "$rc"
}
