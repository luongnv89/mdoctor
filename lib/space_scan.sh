#!/usr/bin/env bash
#
# lib/space_scan.sh
# Shared scan behind the build_artifacts and agent_scratch cleanup modules
# and the storage check: find the directories, decide which must be kept,
# size the rest, then remove only what the pre-flight listed.
#
# Sourcing contract: lib/constants.sh, lib/platform.sh, lib/common.sh and
# lib/timeout.sh are loaded; the rest is pulled in here when missing.
# Rows (SPACE_ROWS and the modules' plans): one per line, tab-separated
#   ACTION KB PATH REASON
# ACTION is remove | keep | small (under MDOCTOR_SPACE_MIN_KB). No field is ever empty ("-" stands in), since
# `read` with IFS=tab collapses empty fields.
# Bash 3.2 compatible; errexit-safe.

_SPACE_LIB_DIR="${BASH_SOURCE[0]%/*}"
[ "$_SPACE_LIB_DIR" = "${BASH_SOURCE[0]}" ] && _SPACE_LIB_DIR="."
if ! declare -f _is_build_artifact_dir >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_SPACE_LIB_DIR}/safety.sh"
fi
if ! declare -f cleanup_scope_get_project_roots >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_SPACE_LIB_DIR}/cleanup_scope.sh"
fi
if ! declare -f size_cache_kb >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_SPACE_LIB_DIR}/disk.sh"
  # shellcheck source=/dev/null
  source "${_SPACE_LIB_DIR}/preflight.sh"
fi
unset _SPACE_LIB_DIR

SPACE_ROWS=""
SPACE_PREVIEW_KB=0
_SPACE_BUSY=""
_SPACE_BUSY_KNOWN=false

# space_scan_build_dirs — NUL-separated build output directories under the
# project roots. A directory counts only when lib/safety.sh recognises it
# by its name AND the project file beside it (target + Cargo.toml, …).
space_scan_build_dirs() {
  local root hit
  while IFS= read -r root; do
    [ -n "$root" ] && [ -d "$root" ] || continue
    while IFS= read -r -d '' hit; do
      if _is_build_artifact_dir "$hit"; then
        printf '%s\0' "$hit"
      fi
    done < <(mdoctor_timeout "$MDOCTOR_SPACE_FIND_TIMEOUT_S" find "$root" \
      -maxdepth "$MDOCTOR_BUILD_SCAN_DEPTH" \
      \( -name .git -o -name node_modules -o -name .venv -o -name venv \) -prune -o \
      -type d \( -name target -o -name .build -o -name build -o -name .dart_tool -o -name .next \) \
      -print0 -prune 2>/dev/null)
  done < <(cleanup_scope_get_project_roots)
  return 0
}

# space_agent_scratch_root — the directory Claude Code keeps its per-session
# scratch files in, resolved (/tmp is a link on macOS). Prints nothing when
# it is absent, a symlink, or another user's: /tmp is shared. The default is
# used only when HOME is the account's own home directory: it does not
# depend on HOME, so a run with a sandboxed HOME (every test) would
# otherwise delete the user's real scratch files.
space_agent_scratch_root() {
  local base="${MDOCTOR_AGENT_SCRATCH_ROOT:-}" user account_home=""
  if [ -z "$base" ]; then
    user="$(id -un)"
    case "$user" in
      ''|*[!A-Za-z0-9._-]*) return 0 ;;
    esac
    eval "account_home=~${user}" # tilde expansion reads the account database
    [ "$account_home" -ef "${HOME:-/nonexistent}" ] || return 0
    base="/tmp/claude-$(id -u)"
  fi
  if [ -d "$base" ] && [ ! -L "$base" ] && [ -O "$base" ]; then
    (cd "$base" 2>/dev/null && pwd -P) || true
  fi
  return 0
}

# space_scan_agent_dirs — NUL-separated session directories in that root:
# s/<session>, s<session> and <project>/<session>.
space_scan_agent_dirs() {
  local base d
  base="$(space_agent_scratch_root)"
  [ -n "$base" ] || return 0
  for d in "$base"/s/*/ "$base"/s[0-9]*/ "$base"/-*/*/; do
    d="${d%/}"
    if [ -d "$d" ] && [ ! -L "$d" ]; then
      printf '%s\0' "$d"
    fi
  done
  return 0
}

# space_scan_snapshot — record what running programs use: every command
# line, and the working directory of each of the user's processes. BusyBox
# ps knows neither -a nor -x and lists every process without them. When
# neither spelling works the snapshot is unknown, and nothing is removed.
space_scan_snapshot() {
  _SPACE_BUSY_KNOWN=true
  _SPACE_BUSY="$(mdoctor_timeout "$MDOCTOR_CMD_TIMEOUT_S" ps -axo args= 2>/dev/null)" ||
    _SPACE_BUSY="$(mdoctor_timeout "$MDOCTOR_CMD_TIMEOUT_S" ps -o args 2>/dev/null)" ||
    _SPACE_BUSY_KNOWN=false
  if command -v lsof >/dev/null 2>&1; then
    _SPACE_BUSY="${_SPACE_BUSY}"$'\n'"$(mdoctor_timeout "$MDOCTOR_NET_TIMEOUT_S" \
      lsof -w -a -u "$(id -u)" -d cwd -Fn 2>/dev/null | sed -n 's|^n\(/.*\)$|\1/|p')" || true
  fi
  return 0
}

# space_in_use DIR — true when the snapshot names something inside DIR.
# /private is dropped so a macOS /tmp path matches in either spelling.
space_in_use() {
  local needle="${1#/private}/"
  case "$_SPACE_BUSY" in
    *"$needle"*) return 0 ;;
  esac
  return 1
}

# space_recent DIR DAYS — 0 when something in DIR changed in the last DAYS
# days, 1 when nothing did, 2 when that could not be established.
space_recent() {
  local out="" rc=0
  [ "$2" -gt 0 ] || return 1
  out="$(mdoctor_timeout "$MDOCTOR_SPACE_FIND_TIMEOUT_S" \
    find "$1" -mtime "-$2" -print -quit 2>/dev/null)" || rc=$?
  [ -z "$out" ] || return 0
  [ "$rc" -eq 0 ] || return 2
  return 1
}

# space_keep_reason_common DIR DAYS — the rules every directory must pass;
# prints why DIR must be kept, or nothing.
space_keep_reason_common() {
  local dir="$1" days="$2" rc=0
  if is_whitelisted_cleanup_path "$dir"; then
    echo "whitelisted"; return 0
  fi
  if cleanup_whitelist_has_descendant "$dir"; then
    echo "contains a whitelisted path"; return 0
  fi
  if cleanup_scope_is_excluded "$dir"; then
    echo "excluded by cleanup scope"; return 0
  fi
  if ! is_truthy "$_SPACE_BUSY_KNOWN"; then
    echo "could not check for running programs"; return 0
  fi
  if space_in_use "$dir"; then
    echo "in use by a running program"; return 0
  fi
  space_recent "$dir" "$days" || rc=$?
  case "$rc" in
    0) echo "active within the last ${days} days" ;;
    2) echo "could not check for recent activity" ;;
  esac
  return 0
}

# space_git ARGS... — git for a repository found by a scan: read-only (no
# index refresh) and never running that repository's fsmonitor hook.
space_git() {
  git --no-optional-locks -c core.fsmonitor=false "$@" 2>/dev/null
}

# space_scan_rows LISTER KEEP_FN — fill SPACE_ROWS from the directories
# LISTER prints. KEEP_FN DIR prints why one must be kept. Call it bare, so
# the size cache and the rows reach the caller's shell.
space_scan_rows() {
  local lister="$1" keep_fn="$2" dir reason action kb
  SPACE_ROWS=""
  space_scan_snapshot
  load_cleanup_whitelist
  load_cleanup_scope
  while IFS= read -r -d '' dir; do
    case "$dir" in *$'\t'*|*$'\n'*) continue ;; esac
    # Nested INCLUDE_PATH roots can list one directory twice.
    case $'\n'"$SPACE_ROWS" in *$'\t'"$dir"$'\t'*) continue ;; esac
    # Build trees hold hundreds of thousands of files: a longer du cap.
    # Kept directories are sized too: the user may want to lower the age.
    MDOCTOR_DU_TIMEOUT_S="$MDOCTOR_SPACE_DU_TIMEOUT_S" size_cache_kb "$dir" || MDOCTOR_SIZE_KB=""
    kb="${MDOCTOR_SIZE_KB:--}"
    if is_uint "$kb" && [ "$kb" -lt "$MDOCTOR_SPACE_MIN_KB" ]; then
      action=small reason="under the size floor"
    else
      action=keep
      reason="$("$keep_fn" "$dir")"
      if [ -z "$reason" ]; then action=remove reason="idle"; fi
    fi
    SPACE_ROWS="${SPACE_ROWS}${action}"$'\t'"${kb}"$'\t'"${dir}"$'\t'"${reason}"$'\n'
  done < <("$lister")
  # Largest first; a size that is not known sorts last.
  SPACE_ROWS="$(printf '%s' "$SPACE_ROWS" | sort -t $'\t' -k2,2rn)"
  return 0
}

# space_display PATH — PATH with a leading $HOME shown as ~.
space_display() {
  # shellcheck disable=SC2088 # literal ~ is the intended display prefix
  case "$1" in
    "${HOME}/"*) printf '~/%s' "${1#"${HOME}"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# space_size_label KB — "~1.2 GB", or "size unknown" for "-".
space_size_label() {
  if is_uint "$1"; then
    printf '~%s' "$(human_readable_kb "$1")"
  else
    printf 'size unknown'
  fi
}

# space_preflight ROWS FORMAT LABEL — one pre-flight line per directory to
# remove; FORMAT lays out LABEL and the path. Sets SPACE_PREVIEW_KB.
space_preflight() {
  local rows="$1" fmt="$2" label="$3" action kb dir _reason n=0
  SPACE_PREVIEW_KB=0
  while IFS=$'\t' read -r action kb dir _reason; do
    [ "$action" = remove ] || continue
    n=$((n + 1))
    if is_uint "$kb"; then SPACE_PREVIEW_KB=$((SPACE_PREVIEW_KB + kb)); fi
    # shellcheck disable=SC2059 # FORMAT is the caller's layout, not data.
    printf "$fmt" "$label" "$dir"
    printf ' (%s)\n' "$(space_size_label "$kb")"
  done <<< "$rows"
  if [ "$n" -eq 0 ]; then echo "  (${label}: none to remove)"; fi
  return 0
}

# space_clean ROWS KEEP_FN NOUN — remove the planned directories. In force
# mode KEEP_FN is asked again first, against a fresh process snapshot, so
# one that came back into use since the pre-flight is kept.
space_clean() {
  local rows="$1" keep_fn="$2" noun="$3"
  local action kb dir reason rc=0 one n=0 total=0 kept=0 kept_kb=0 small=0
  local dry=true _dry_rc=0
  is_dry_run || _dry_rc=$?
  if [ "$_dry_rc" -eq 1 ]; then
    dry=false
    space_scan_snapshot
  fi
  while IFS=$'\t' read -r action kb dir reason; do
    [ -n "$action" ] || continue
    if [ "$action" = small ]; then
      small=$((small + 1))
      continue
    fi
    if [ "$action" = keep ]; then
      kept=$((kept + 1))
      if is_uint "$kb"; then kept_kb=$((kept_kb + kb)); fi
      log "Keeping: $(space_display "$dir") ($(space_size_label "$kb")) — ${reason}"
      continue
    fi
    if ! is_truthy "$dry"; then
      reason="$("$keep_fn" "$dir")"
      if [ -n "$reason" ]; then
        kept=$((kept + 1))
        log "Kept, changed since the pre-flight: $(space_display "$dir") — ${reason}"
        safety_record_skip "$(space_display "$dir")" "$reason"
        continue
      fi
    fi
    log "${noun}: $(space_display "$dir") ($(space_size_label "$kb"))"
    one=0
    safe_remove "$dir" || one=$?
    if [ "$one" -ne 0 ]; then
      rc="$one"
      continue
    fi
    n=$((n + 1))
    if is_uint "$kb"; then total=$((total + kb)); fi
  done <<< "$rows"
  if [ "$small" -gt 0 ]; then
    log "Left alone: ${small} under $(human_readable_kb "$MDOCTOR_SPACE_MIN_KB") each."
  fi
  if [ "$kept" -gt 0 ]; then
    log "Kept: ${kept}, ~$(human_readable_kb "$kept_kb"). To lower the idle age, set DAYS_OLD_OVERRIDE=N (days)."
  fi
  if is_truthy "$dry"; then
    log "Would remove: ${n}, ~$(human_readable_kb "$total")."
  else
    log "Removed: ${n}, ~$(human_readable_kb "$total")."
  fi
  return "$rc"
}
