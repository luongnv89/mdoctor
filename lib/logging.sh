#!/usr/bin/env bash
#
# lib/logging.sh
# Logging, markdown report generation, and persistent operation logging
#

# run_cmd_args needs is_dry_run (Task 1.6), md_init needs
# mdoctor_mktemp_file (Task 4.3), the oplog rotation bound needs is_uint
# (issue #113). Engines load lib/common.sh first, but cmd_fix and
# standalone sourcing may not — pull it in. Zero-fork (issue #102): the
# lib dir is the literal directory part of ${BASH_SOURCE[0]} — no
# $(dirname)/cd probe. The variable is named per-file because a sourced
# dependency unsets the shared _mdoctor_lib_dir name (issue #113).
_mdoctor_logging_lib_dir="${BASH_SOURCE[0]%/*}"
if [ "$_mdoctor_logging_lib_dir" = "${BASH_SOURCE[0]}" ]; then
  _mdoctor_logging_lib_dir="."
fi
if ! declare -f is_dry_run >/dev/null 2>&1 || ! declare -f mdoctor_mktemp_file >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_logging_lib_dir}/common.sh"
fi
if ! declare -f is_uint >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_logging_lib_dir}/constants.sh"
fi
unset _mdoctor_logging_lib_dir

########################################
# MARKDOWN REPORT
########################################

md_append() {
  local line="${1-}"
  [ -z "${REPORT_MD:-}" ] && return
  printf '%s\n' "$line" >> "$REPORT_MD"
}

md_init() {
  # Deterministic report path (issue #74): automation and tests set
  # MDOCTOR_REPORT_MD to assert on the report's location and content.
  # Otherwise a fresh secure temp file is used, as before.
  if [ -n "${MDOCTOR_REPORT_MD:-}" ]; then
    REPORT_MD="$MDOCTOR_REPORT_MD"
  else
    REPORT_MD="$(mdoctor_mktemp_file mdoctor-report)"
  fi
  : > "$REPORT_MD"  # truncate/create
  md_append "# mdoctor System Health Report"
  md_append ""
  md_append "- Platform: **${MDOCTOR_OS_NAME:-$(uname -s)}**"
  md_append "- Generated on: **$(date)**"
  md_append "- Hostname: **$(hostname)**"
  md_append ""
}

########################################
# BASE LOGGING
########################################

# --- Fork-free timestamps (issue #99) -------------------------------------
# The issue proposed printf '%(...)T', but that conversion is Bash 4.2+ and
# the 3.2 floor is an invariant, so timestamps are derived without any
# per-call process: a single `date '+%s %z'` exec seeds the epoch and the
# local UTC offset, SECONDS supplies per-call deltas, and a civil-from-days
# conversion (Hinnant's algorithm) renders local time in pure arithmetic.
# Cost per call between seeds: zero forks, zero execs.
# DST (issue #256): the seed is re-taken when the epoch enters a new
# 15-minute UTC slot. Every real-world UTC offset change happens on such
# a boundary (offsets are whole quarter-hours, transitions fall on them),
# so the first line after a transition already uses the new offset, at
# a cost of one `date` exec per 15 minutes of wall time.
_MDOCTOR_TS_RESEED_SLOT_SECS=900
_MDOCTOR_TS_SEED_EPOCH=""
_MDOCTOR_TS_SEED_SECONDS=""
_MDOCTOR_TS_SEED_SLOT=""
_MDOCTOR_TS_OFFSET=""
_MDOCTOR_TS_EPOCH=""
_MDOCTOR_TS_FMT=""
_MDOCTOR_TS_FMT_EPOCH=""

# One `date '+%s %z'` exec: epoch + offset (e.g. "1789247417 +0200").
# Returns 1 when `date` is unavailable so callers fall back to exec'ing it.
_mdoctor_ts_seed() {
  local out epoch z zd sign hh mm secs
  out="$(date '+%s %z' 2>/dev/null)"
  secs=$SECONDS
  epoch="${out%% *}"
  case "$epoch" in
    ''|*[!0-9]*) return 1 ;;
  esac
  z="${out##* }"
  sign=1
  case "$z" in
    -*) sign=-1; zd="${z#-}" ;;
    +*) zd="${z#+}" ;;
    *)  zd="" ;;
  esac
  zd="${zd//:/}"
  while [ "${#zd}" -lt 4 ] && [ -n "$zd" ]; do zd="0$zd"; done
  case "$zd" in
    ''|*[!0-9]*) _MDOCTOR_TS_OFFSET=0 ;;
    *)
      if [ "${#zd}" -eq 4 ]; then
        hh="10#${zd%??}"
        mm="10#${zd#??}"
        _MDOCTOR_TS_OFFSET=$(( sign * (hh * 3600 + mm * 60) ))
      else
        _MDOCTOR_TS_OFFSET=0
      fi
      ;;
  esac
  # Seed state changes only on success: a failed exec leaves the previous
  # seed whole, so the next call still lands in a new slot and retries.
  _MDOCTOR_TS_SEED_SECONDS=$secs
  _MDOCTOR_TS_SEED_EPOCH=$epoch
  _MDOCTOR_TS_SEED_SLOT=$(( epoch / _MDOCTOR_TS_RESEED_SLOT_SECS ))
  _MDOCTOR_TS_FMT_EPOCH=""
  return 0
}

# Current epoch from the seed + SECONDS delta (pure arithmetic).
_mdoctor_ts_epoch_now() {
  if [ -z "$_MDOCTOR_TS_SEED_EPOCH" ]; then
    _mdoctor_ts_seed || return 1
  fi
  local now=$(( _MDOCTOR_TS_SEED_EPOCH + SECONDS - _MDOCTOR_TS_SEED_SECONDS ))
  if [ "$now" -lt "$_MDOCTOR_TS_SEED_EPOCH" ]; then
    # SECONDS was reset under us — reseed rather than print garbage.
    _mdoctor_ts_seed || return 1
    now=$(( _MDOCTOR_TS_SEED_EPOCH + SECONDS - _MDOCTOR_TS_SEED_SECONDS ))
  elif [ $(( now / _MDOCTOR_TS_RESEED_SLOT_SECS )) -ne "$_MDOCTOR_TS_SEED_SLOT" ]; then
    # New 15-minute slot: a UTC offset change (DST) can only happen on
    # this boundary, so re-read the offset. The slot is taken from the
    # fresh epoch, so a derived clock running slightly ahead re-seeds
    # once more when the real clock crosses, never on every call.
    _mdoctor_ts_seed || return 1
    now=$(( _MDOCTOR_TS_SEED_EPOCH + SECONDS - _MDOCTOR_TS_SEED_SECONDS ))
  fi
  _MDOCTOR_TS_EPOCH=$now
  return 0
}

# Civil-from-days on the local-shifted epoch (Hinnant's algorithm),
# rendered by one printf builtin into _MDOCTOR_TS_FMT.
_mdoctor_ts_format() {
  local l days sod hh mm ss zd era doe yoe y doy mp d m
  l=$(( _MDOCTOR_TS_EPOCH + _MDOCTOR_TS_OFFSET ))
  days=$(( l / 86400 ))
  sod=$(( l - days * 86400 ))
  if [ "$sod" -lt 0 ]; then
    days=$(( days - 1 ))
    sod=$(( sod + 86400 ))
  fi
  hh=$(( sod / 3600 ))
  mm=$(( (sod % 3600) / 60 ))
  ss=$(( sod % 60 ))
  zd=$(( days + 719468 ))
  if [ "$zd" -ge 0 ]; then
    era=$(( zd / 146097 ))
  else
    era=$(( (zd - 146096) / 146097 ))
  fi
  doe=$(( zd - era * 146097 ))
  yoe=$(( (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 ))
  y=$(( yoe + era * 400 ))
  doy=$(( doe - (365 * yoe + yoe / 4 - yoe / 100) ))
  mp=$(( (5 * doy + 2) / 153 ))
  d=$(( doy - (153 * mp + 2) / 5 + 1 ))
  if [ "$mp" -lt 10 ]; then
    m=$(( mp + 3 ))
  else
    m=$(( mp - 9 ))
  fi
  if [ "$m" -le 2 ]; then
    y=$(( y + 1 ))
  fi
  printf -v _MDOCTOR_TS_FMT '%04d-%02d-%02d %02d:%02d:%02d' \
    "$y" "$m" "$d" "$hh" "$mm" "$ss"
}

# Refresh the formatted timestamp when the second ticked (per-second cache).
_mdoctor_ts_now() {
  _mdoctor_ts_epoch_now || return 1
  if [ "$_MDOCTOR_TS_EPOCH" != "$_MDOCTOR_TS_FMT_EPOCH" ]; then
    _mdoctor_ts_format
    _MDOCTOR_TS_FMT_EPOCH=$_MDOCTOR_TS_EPOCH
  fi
  return 0
}

# _mdoctor_ts VAR — assign "YYYY-MM-DD HH:MM:SS" to VAR with no fork.
# Falls back to a `date` exec only when seeding is impossible.
_mdoctor_ts() {
  if _mdoctor_ts_now; then
    printf -v "$1" '%s' "$_MDOCTOR_TS_FMT"
  else
    printf -v "$1" '%s' "$(date '+%Y-%m-%d %H:%M:%S')"
  fi
}

timestamp() {
  local _ts
  _mdoctor_ts _ts
  printf '%s\n' "$_ts"
}

log() {
  local _ts line
  if _mdoctor_ts_now; then
    _ts="$_MDOCTOR_TS_FMT"
  else
    _ts="$(date '+%Y-%m-%d %H:%M:%S')"
  fi
  line="[${_ts}] $*"
  # Per-module change counts (lib/clean_view.sh) hold in every view.
  case "$*" in
    "[DRY RUN]"*|"[RUN] "*|"[SAFE][REMOVED] "*) LOG_VIEW_ACTIONS=$((LOG_VIEW_ACTIONS + 1)) ;;
  esac
  # Plain append replaces echo|tee -a (issue #99): two builtins, one
  # open/append/close, zero forks — stdout copy first, like tee.
  if [ -n "$_LOG_VIEW" ]; then
    _log_view_emit "$*" "$line"
  else
    printf '%s\n' "$line"
  fi
  _logfile_write "$line"
}

########################################
# STYLED LOG VIEW (clean / fix)
########################################
# Off by default: log() prints the historical "[ts] msg" line. An engine
# that owns a styled run calls log_view_begin; on a styled terminal the
# console copy of every log line is then condensed — the timestamp
# dropped, the [DRY RUN]/[SAFE][...] tags turned into a status glyph and
# a few words ("→ would run: …") — while LOGFILE keeps the full line.
# MDOCTOR_VERBOSE=true keeps the full timestamped lines (wrapped, dim).
# Pure Bash, no forks: this sits on the per-line path.

# Kept across a re-source (fix modules source this file again mid-run).
_LOG_VIEW="${_LOG_VIEW:-}"
# Changes logged as "[DRY RUN]", "[RUN]" or "[SAFE][REMOVED]", counted by
# log() (the clean view's per-module counts read the deltas).
LOG_VIEW_ACTIONS="${LOG_VIEW_ACTIONS:-0}"

# log_to_file MSG — the "[ts] msg" line to LOGFILE only (the styled views
# show the same fact in a box; the audit copy keeps the line).
log_to_file() {
  local _ts
  _mdoctor_ts _ts
  _logfile_write "[${_ts}] $*"
}

# log_view_begin — choose the console view for this process. Never fails.
log_view_begin() {
  _LOG_VIEW=""
  is_truthy "${UI_STYLED:-false}" || return 0
  declare -f _status_line >/dev/null 2>&1 || return 0
  if is_truthy "${MDOCTOR_VERBOSE:-false}"; then
    _LOG_VIEW=verbose
  else
    _LOG_VIEW=condensed
  fi
  return 0
}

# _log_view_arrow TEXT — one "→ text" line in the dim role.
_log_view_arrow() {
  _status_line "${UI_C_DIM}${UI_G_ARROW}${UI_C_RESET}" "$1"
}

# _log_view_emit MSG LINE — the console form of one log line.
_log_view_emit() {
  local msg="$1" rest
  if [ "$_LOG_VIEW" = verbose ]; then
    ui_sanitize "${2//$'\n'/ }"
    ui_wrap $(( UI_WIDTH - 2 )) "$_UI_S"
    local l
    for l in "${_UI_WRAP[@]}"; do
      _status_emit "  ${UI_C_DIM}${l}${UI_C_RESET}"
    done
    return 0
  fi
  case "$msg" in
    "[DRY RUN][SAFE_REMOVE] "*) _log_view_arrow "would remove: ${msg#*\] }" ;;
    "[DRY RUN] "*)  _log_view_arrow "would run: ${msg#\[DRY RUN\] }" ;;
    "[RUN] "*)      _log_view_arrow "run: ${msg#\[RUN\] }" ;;
    "[SAFE][REMOVED] "*) _status_line "$CHECK" "removed: ${msg#*\] }" ;;
    "    Fix: "*)         _status_line " " "fix: ${msg#    Fix: }" ;;
    "[SAFE][SKIP:WHITELIST] "*)
      _status_line "$INFO" "kept (whitelisted): ${msg#*\] }"
      ;;
    "[SAFE][HINT:"*)
      rest="${msg#\[SAFE\]\[HINT:*\] }"
      _status_line " " "hint: ${rest}"
      ;;
    "[SAFE][ERROR:"*)
      rest="${msg#\[SAFE\]\[ERROR:*\]\[code=*\] }"
      # A dry run deletes nothing: a policy block is a preview, not a
      # failure (the same rule safety_record_failure applies).
      local _dry_rc=0
      is_dry_run || _dry_rc=$?
      if [ "$_dry_rc" -eq 1 ]; then
        _status_line "$CROSS" "$rest"
      else
        _status_line "$WARN" "$rest"
      fi
      ;;
    "[ERROR] "*)
      _status_line "$CROSS" "${msg#\[ERROR\] }"
      ;;
    "[SAFE]["*"] "*) _status_line "$INFO" "${msg#\[SAFE\]\[*\] }" ;;
    "[SAFE] "*)      _status_line "$INFO" "${msg#\[SAFE\] }" ;;
    *)               _status_line "$INFO" "$msg" ;;
  esac
  return 0
}

# _logfile_write LINE — append LINE to ${LOGFILE:-/tmp/cleanup.log}.
# Best-effort (issue #113): the log file is an audit copy of lines already
# printed to stdout, so an unwritable path warns once and is skipped — it
# must never abort a run under `set -e` (cleanup.sh's deliberate errexit
# posture; see CONTRIBUTING.md "Errexit posture").
_MDOCTOR_LOG_WRITE_FAILED=""
_logfile_write() {
  [ -n "$_MDOCTOR_LOG_WRITE_FAILED" ] && return 0
  if printf '%s\n' "${1-}" >> "${LOGFILE:-/tmp/cleanup.log}" 2>/dev/null; then
    return 0
  fi
  _MDOCTOR_LOG_WRITE_FAILED=true
  echo "warning: cannot write log file '${LOGFILE:-/tmp/cleanup.log}' — continuing without file logging" >&2
  return 0
}

debug_enabled() {
  # One truthy predicate (Task 9.5): true/1/yes/y accepted alike, so
  # MDOCTOR_DEBUG=1 enables debug logging everywhere consistently.
  is_truthy "${MDOCTOR_DEBUG:-false}"
}

debug_log() {
  debug_enabled || return 0
  local msg="$*"
  local _ts line
  _mdoctor_ts _ts
  line="[${_ts}] [DEBUG] ${msg}"
  echo "$line" >&2
  _logfile_write "$line"
  if declare -f op_record >/dev/null 2>&1; then
    op_record "DEBUG" "mdoctor" "$msg"
  fi
}

########################################
# PERSISTENT OPERATION LOG
########################################

OPLOGFILE="${OPLOGFILE:-${HOME}/.config/mdoctor/operations.log}"
OPLOG_ENABLED="${OPLOG_ENABLED:-true}"

OP_SESSION_NAME=""
OP_SESSION_START_EPOCH=""
OP_ACTION_COUNT=0
OP_ERROR_COUNT=0

oplog_enabled() {
  is_truthy "${OPLOG_ENABLED:-true}"
}

oplog_timestamp() {
  timestamp
}

# Set to the OPLOGFILE path once its directory/permissions have been
# ensured this process (issue #99): oplog_ensure_file used to fork
# `dirname` plus a mkdir/stat pass on EVERY write.
_MDOCTOR_OPLOG_READY=""

# _oplog_disable REASON — turn the operations log off for this process
# with a stderr warning (issue #113). The oplog is a best-effort audit
# trail: any failure to create, rotate or write it disables logging and
# returns 0 so a state problem can never abort a run — under cleanup.sh's
# `set -e` posture an unchecked failure here used to kill the whole
# cleanup (F-BUG-008).
_oplog_disable() {
  OPLOG_ENABLED=false
  echo "warning: operations log disabled — ${1:-write failure} (${OPLOGFILE})" >&2
  return 0
}

# _oplog_file_size PATH — byte size via GNU stat, BSD stat fallback.
_oplog_file_size() {
  stat -c %s "${1-}" 2>/dev/null || stat -f %z "${1-}" 2>/dev/null || echo 0
}

oplog_ensure_file() {
  oplog_enabled || return 0
  # Once per OPLOGFILE per process: hoisted to op_session_start and gated
  # here so session-less callers (tests, debug_log) still get one ensure.
  # The -f test keeps the gate honest when the file is deleted mid-session:
  # fall through to recreate it (0600) rather than letting the append in
  # oplog_write re-create it at umask permissions (Task 3.4 guarantee).
  if [ "$_MDOCTOR_OPLOG_READY" = "$OPLOGFILE" ] && [ -f "$OPLOGFILE" ]; then
    return 0
  fi
  local dir
  dir="$(dirname "$OPLOGFILE")"
  # Task 3.4: state is private at creation (0700 dirs, 0600 files).
  # Create-only (not unconditional chmod). Every step is guarded so a
  # failure disables logging with a warning instead of aborting the run
  # under `set -e` (issue #113).
  if [ ! -d "$dir" ]; then
    if ! mkdir -p "$dir" 2>/dev/null; then
      _oplog_disable "cannot create log directory '${dir}'"
      return 0
    fi
    chmod 700 "$dir" 2>/dev/null || true
  fi
  if [ ! -f "$OPLOGFILE" ]; then
    # stderr redirect first so a failed open redirection stays silent.
    if ! ( : > "$OPLOGFILE" ) 2>/dev/null; then
      _oplog_disable "cannot create operations log"
      return 0
    fi
    chmod 600 "$OPLOGFILE" 2>/dev/null || true
  fi
  # Size-bounded (issue #113): rotate to ${OPLOGFILE}.1 (one generation
  # kept) once the log exceeds MDOCTOR_OPLOG_MAX_BYTES. A missing or
  # non-numeric cap falls back to the derived default — never to a bare
  # literal (the 1 MiB literal is single-sourced in lib/constants.sh).
  local _size _cap
  _size="$(_oplog_file_size "$OPLOGFILE")"
  _cap="${MDOCTOR_OPLOG_MAX_BYTES:-}"
  if ! is_uint "$_cap"; then
    _cap=$(( ${MDOCTOR_KB_PER_MB:-1024} * ${MDOCTOR_BYTES_PER_KB:-1024} ))
  else
    # 10# forces decimal — is_uint accepts "08"/"09", invalid octal to
    # arithmetic contexts.
    _cap=$((10#$_cap))
  fi
  if is_uint "$_size" && [ "$_cap" -gt 0 ] && [ "$_size" -gt "$_cap" ]; then
    if mv -- "$OPLOGFILE" "${OPLOGFILE}.1" 2>/dev/null && ( : > "$OPLOGFILE" ) 2>/dev/null; then
      chmod 600 "$OPLOGFILE" 2>/dev/null || true
    else
      _oplog_disable "cannot rotate operations log"
      return 0
    fi
  fi
  _MDOCTOR_OPLOG_READY="$OPLOGFILE"
}

oplog_write() {
  oplog_enabled || return 0
  # Issue #99: the dirname/mkdir ensure is once per OPLOGFILE, not per
  # write — steady state is the builtin gate inside oplog_ensure_file
  # (which also catches a mid-session file deletion) plus this append.
  oplog_ensure_file
  # The ensure may have just disabled logging (unwritable dir/file).
  oplog_enabled || return 0
  if ! printf '%s\n' "$*" >> "$OPLOGFILE" 2>/dev/null; then
    _oplog_disable "cannot write operations log"
  fi
}

op_session_start() {
  oplog_enabled || return 0
  local name="${1:-cleanup}"

  OP_SESSION_NAME="$name"
  if _mdoctor_ts_epoch_now; then
    OP_SESSION_START_EPOCH="$_MDOCTOR_TS_EPOCH"
  else
    OP_SESSION_START_EPOCH="$(date +%s 2>/dev/null || echo "")"
  fi
  OP_ACTION_COUNT=0
  OP_ERROR_COUNT=0

  local _ts
  _mdoctor_ts _ts
  oplog_ensure_file
  oplog_write ""
  oplog_write "# === session start: ${name} @ ${_ts} ==="
}

op_record() {
  oplog_enabled || return 0

  local action="${1:-UNKNOWN}"
  local target="${2:-}"
  local detail="${3:-}"

  # Only real removals (dry or forced) count as changes: a whitelist
  # skip or an empty scan is recorded but changes nothing.
  case "$action" in
    SKIP_*|NO_DELETE_CANDIDATE) ;;
    *) OP_ACTION_COUNT=$((OP_ACTION_COUNT + 1)) ;;
  esac

  local _ts line
  if _mdoctor_ts_now; then
    _ts="$_MDOCTOR_TS_FMT"
  else
    _ts="$(date '+%Y-%m-%d %H:%M:%S')"
  fi
  line="[${_ts}] [ACTION] ${action}"
  [ -n "$target" ] && line+=" target=${target}"
  [ -n "$detail" ] && line+=" detail=${detail}"

  oplog_write "$line"
}

op_error() {
  oplog_enabled || return 0

  local category="${1:-UNKNOWN}"
  local target="${2:-}"
  local detail="${3:-}"

  OP_ERROR_COUNT=$((OP_ERROR_COUNT + 1))

  local _ts line
  if _mdoctor_ts_now; then
    _ts="$_MDOCTOR_TS_FMT"
  else
    _ts="$(date '+%Y-%m-%d %H:%M:%S')"
  fi
  line="[${_ts}] [ERROR] ${category}"
  [ -n "$target" ] && line+=" target=${target}"
  [ -n "$detail" ] && line+=" detail=${detail}"

  oplog_write "$line"
}

op_session_end() {
  oplog_enabled || return 0

  local status="${1:-ok}"
  local end_epoch
  if _mdoctor_ts_epoch_now; then
    end_epoch="$_MDOCTOR_TS_EPOCH"
  else
    end_epoch="$(date +%s 2>/dev/null || echo "")"
  fi

  local duration="unknown"
  if [[ "$OP_SESSION_START_EPOCH" =~ ^[0-9]+$ ]] && [[ "$end_epoch" =~ ^[0-9]+$ ]]; then
    duration=$((end_epoch - OP_SESSION_START_EPOCH))
  fi

  local _ts
  _mdoctor_ts _ts
  oplog_write "# === session end: ${OP_SESSION_NAME:-cleanup} status=${status} duration_s=${duration} actions=${OP_ACTION_COUNT} errors=${OP_ERROR_COUNT} @ ${_ts} ==="
}

########################################
# COMMAND RUNNERS
########################################

_format_cmd_for_log() {
  local out=""
  local arg=""

  for arg in "$@"; do
    local quoted
    quoted=$(printf "%q" "$arg")
    if [ -z "$out" ]; then
      out="$quoted"
    else
      out="$out $quoted"
    fi
  done

  printf '%s' "$out"
}

run_cmd_args() {
  if [ "$#" -eq 0 ]; then
    log "[ERROR] run_cmd_args called without command"
    op_error "CMD_INVALID" "run_cmd_args" "called without command"
    return 1
  fi

  local cmd_display
  cmd_display=$(_format_cmd_for_log "$@")

  # Central fail-closed predicate (Task 1.6): only rc 1 (explicit
  # false/0/no/n) executes; unset/truthy/invalid values stay dry.
  local _dry_rc=0
  is_dry_run || _dry_rc=$?
  if [ "$_dry_rc" -ne 1 ]; then
    log "[DRY RUN] $cmd_display"
    debug_log "run_cmd_args dry-run command=${cmd_display}"
    op_record "DRY_RUN_CMD" "$cmd_display"
    return 0
  fi

  log "[RUN] $cmd_display"
  debug_log "run_cmd_args exec command=${cmd_display}"
  "$@"
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    log "[ERROR] command failed (exit $rc): $cmd_display"
    # The "[RUN]" line counted a change that did not happen.
    LOG_VIEW_ACTIONS=$((LOG_VIEW_ACTIONS - 1))
    if declare -f safety_record_command_failure >/dev/null 2>&1; then
      safety_record_command_failure "$rc" "$@"
    fi
    debug_log "run_cmd_args failed exit=${rc} command=${cmd_display}"
    op_error "CMD_FAIL" "$cmd_display" "exit=$rc"
  else
    debug_log "run_cmd_args success command=${cmd_display}"
    op_record "RUN_CMD" "$cmd_display" "exit=0"
  fi
  return "$rc"
}

header() {
  if [ -n "$_LOG_VIEW" ]; then
    # Styled: inside a cleanup step the step rule already names the
    # work, so the header becomes a dim detail line; on its own (fix
    # targets) it opens a section rule. LOGFILE keeps the full line.
    local _ts
    _mdoctor_ts _ts
    if [ "$_LOG_VIEW" = verbose ] || [ "${STEP_CURRENT:-0}" -gt 0 ] 2>/dev/null; then
      _log_view_emit "$*" "[${_ts}] ========== $* =========="
    else
      ui_emit ""
      ui_rule "$*"
    fi
    _logfile_write "[${_ts}] ========== $* =========="
    return 0
  fi
  echo
  log "========== $* =========="
}
