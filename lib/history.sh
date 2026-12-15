#!/usr/bin/env bash
#
# lib/history.sh
# History storage and trend display for health scores
#

# history_prune needs validate_deletion_path (issue #113): retention
# deletes route through the same lib/safety.sh validation every other
# deletion passes. is_uint comes from lib/constants.sh. The variable is
# named per-file because a sourced dependency unsets the shared
# _mdoctor_lib_dir name (issue #113).
_mdoctor_history_lib_dir="${BASH_SOURCE[0]%/*}"
if [ "$_mdoctor_history_lib_dir" = "${BASH_SOURCE[0]}" ]; then
  _mdoctor_history_lib_dir="."
fi
if ! declare -f is_uint >/dev/null 2>&1 || ! declare -f is_truthy >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_history_lib_dir}/constants.sh"
fi
if ! declare -f validate_deletion_path >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_history_lib_dir}/safety.sh"
fi
if ! declare -f ui_table >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_history_lib_dir}/ui.sh"
fi
unset _mdoctor_history_lib_dir

HISTORY_DIR="${HOME}/.mdoctor/history"

# Per-process sequence suffix for history filenames (issue #113): the
# second-resolution timestamp alone collides when two runs save inside
# the same second — PID plus this counter makes every name distinct.
_HISTORY_SEQ=0

########################################
# SAVE HISTORY
########################################

# history_save SCORE RATING WARNINGS FAILURES
# Saves a summary JSON to ~/.mdoctor/history/YYYYMMDD_HHMMSS-<pid>-<seq>.json
history_save() {
  local score="$1"
  local rating="$2"
  local warnings="$3"
  local failures="$4"

  # Best-effort state (issue #113): a directory we cannot create warns and
  # skips the save — it never aborts the run under `set -e`.
  if [ ! -d "$HISTORY_DIR" ]; then
    if ! mkdir -p "$HISTORY_DIR" 2>/dev/null; then
      echo "warning: cannot create history dir '${HISTORY_DIR}' — skipping history save" >&2
      return 0
    fi
    # Task 3.4: state dirs/files are private at creation.
    chmod 700 "$HISTORY_DIR" 2>/dev/null || true
  fi

  local ts
  ts="$(date +%Y%m%d_%H%M%S)"
  _HISTORY_SEQ=$((_HISTORY_SEQ + 1))
  local file="${HISTORY_DIR}/${ts}-$$-${_HISTORY_SEQ}.json"

  local esc_rating
  esc_rating="${rating//\"/\\\"}"

  if cat > "$file" <<HISTEOF
{"timestamp":"$(date -u +%Y-%m-%dT%H:%M:%SZ)","score":${score},"rating":"${esc_rating}","warnings":${warnings},"failures":${failures}}
HISTEOF
  then
    chmod 600 "$file" 2>/dev/null || true
  else
    echo "warning: cannot write history entry '${file}' — skipping history save" >&2
    return 0
  fi

  history_prune
}

# history_prune — bound the history directory to MDOCTOR_HISTORY_KEEP
# entries (issue #113). Filenames sort chronologically (timestamp prefix),
# so the oldest overflow is removed first. Candidates are the .json files
# this process's own state dir contains; each deletion is validated by
# lib/safety.sh's validate_deletion_path (~/.mdoctor/history is an allowed
# deletion root) and the canonical path is removed directly — never via
# safe_remove, whose dry-run gate would make the bound unreachable from
# `mdoctor check`, which always runs dry and has no --force flag.
# The cleanup whitelist is still honored (review #223): it is the user's
# declared protection list, and every other deletion path consults it.
# The consult is gated on the whitelist file already existing (or the
# engine having loaded it) so a dry-run check never creates the config
# file as a side effect of pruning.
history_prune() {
  [ -d "$HISTORY_DIR" ] || return 0

  local keep="${MDOCTOR_HISTORY_KEEP:-100}"
  is_uint "$keep" || keep=100
  # 10# forces decimal — is_uint accepts "08"/"09", which are invalid
  # octal to $(( )) and would abort the prune (and the save under -e).
  keep=$((10#$keep))

  local files=()
  local f
  while IFS= read -r f; do
    files+=("$f")
  done < <(find "$HISTORY_DIR" -name '*.json' -type f 2>/dev/null | sort)

  local total=${#files[@]}
  local excess=$((total - keep))
  if (( excess <= 0 )); then
    return 0
  fi

  # Issue #288: a whitelist that exists but cannot be read may protect
  # history entries we cannot see — skip pruning rather than guess.
  if declare -f cleanup_whitelist_state >/dev/null 2>&1 &&
    ! cleanup_whitelist_state >/dev/null 2>&1; then
    return 0
  fi

  local whitelist_active=false
  if declare -f is_whitelisted_cleanup_path >/dev/null 2>&1 &&
    { [ -f "${MDOCTOR_CLEANUP_WHITELIST_FILE:-}" ] ||
      is_truthy "${_MDOCTOR_WHITELIST_LOADED:-false}"; }; then
    whitelist_active=true
  fi

  # Walk oldest-first until `excess` entries are actually gone: a
  # whitelisted (or unremovable) entry counts toward the cap rather than
  # letting the directory grow past it.
  local i=0 removed=0 canon=""
  while (( i < total && removed < excess )); do
    f="${files[$i]}"
    canon=""
    if is_truthy "$whitelist_active" && is_whitelisted_cleanup_path "$f"; then
      if declare -f debug_log >/dev/null 2>&1; then
        debug_log "history prune: skipping whitelisted ${f}"
      fi
    elif validate_deletion_path "$f" canon >/dev/null 2>&1 && [ -n "$canon" ]; then
      if rm -f -- "$canon" 2>/dev/null; then
        removed=$((removed + 1))
        if declare -f debug_log >/dev/null 2>&1; then
          debug_log "history prune: removed ${canon}"
        fi
      fi
    fi
    i=$((i + 1))
  done
  return 0
}

# _history_is_uint VALUE — validates a parsed history field before any
# arithmetic or format use (Task 3.4). History files are user-writable
# state, not trusted input.
_history_is_uint() {
  case "${1-}" in
    ""|*[!0-9]*) return 1 ;;
  esac
  return 0
}

########################################
# DISPLAY HISTORY
########################################

# _history_read FILE — load FILE into _HISTORY_LINE with the read builtin
# (issue #293): a `$(cat)` per entry forked once per shown row, so the
# listing cost grew ~5-9 ms per entry. Trailing newlines are stripped to
# match `$(cat)`. Returns 1, with _HISTORY_LINE empty, when FILE cannot
# be opened; 2>/dev/null comes before the redirect it silences.
_HISTORY_LINE=""
_history_read() {
  _HISTORY_LINE=""
  { IFS= read -r -d '' _HISTORY_LINE; true; } 2>/dev/null < "$1" || return 1
  while [ "${_HISTORY_LINE%$'\n'}" != "$_HISTORY_LINE" ]; do
    _HISTORY_LINE="${_HISTORY_LINE%$'\n'}"
  done
  return 0
}

# history_show [COUNT]
# Displays recent health scores with trend arrows
history_show() {
  local count="${1:-10}"
  # 10# forces decimal — is_uint accepts "08"/"09", which are invalid
  # octal to (( )) and leaked an arithmetic error to stderr (issue #241).
  count=$((10#$count))
  local files=()
  local f
  local styled=false
  is_truthy "${UI_STYLED:-false}" && styled=true

  # Piped/plain: one tab-separated record per run, oldest first, no
  # header — timestamp  score  trend  rating  warnings  failures — with
  # notes on stderr so stdout stays records only. Styled: a table plus
  # a sparkline of the shown scores.
  if [ -d "$HISTORY_DIR" ]; then
    # Collect history files sorted by name (chronological)
    while IFS= read -r f; do
      files+=("$f")
    done < <(find "$HISTORY_DIR" -name '*.json' -type f 2>/dev/null | sort)
  fi

  local total=${#files[@]}
  if (( total == 0 )); then
    if is_truthy "$styled"; then
      ui_emit "No history yet. Run 'mdoctor check' first."
    else
      echo "No history yet. Run 'mdoctor check' first." >&2
    fi
    return 0
  fi

  # Calculate start index
  local start=0
  if (( total > count )); then
    start=$((total - count))
  fi

  local prev_score=-1 shown=0 skipped=0 scores=() g_up="" g_down="" g_same=""
  _UI_TROWS=()
  if is_truthy "$styled"; then
    g_up="${UI_C_LOW}${UI_G_UP}${UI_C_RESET}"
    g_down="${UI_C_HIGH}${UI_G_DOWN}${UI_C_RESET}"
    g_same="${UI_C_DIM}${UI_G_SAME}${UI_C_RESET}"
  fi
  # Issue #292 (history-8): `skipped` is tallied over ALL history files,
  # not just the displayed window [start, total), so the footer's
  # denominator and "(N skipped)" stay correct under a count limit.
  # The loop therefore starts at 0 and builds rows only for the window.
  local i=0
  while (( i < total )); do
    local file="${files[$i]}"
    local in_window=0
    if (( i >= start )); then in_window=1; fi
    local line
    # An unreadable file must still advance the index: `|| continue`
    # would jump back to the loop condition and retry the same entry
    # forever (Task 4.7).
    if ! _history_read "$file"; then
      skipped=$((skipped + 1))
      i=$((i + 1))
      continue
    fi
    line="$_HISTORY_LINE"

    # Parse JSON fields using parameter expansion (pure Bash)
    local ts score rating warnings failures

    # Extract timestamp
    ts="${line#*\"timestamp\":\"}"
    ts="${ts%%\"*}"

    # Extract score
    score="${line#*\"score\":}"
    score="${score%%,*}"
    score="${score%%\}*}"

    # Extract rating
    rating="${line#*\"rating\":\"}"
    rating="${rating%%\"*}"

    # Extract warnings
    warnings="${line#*\"warnings\":}"
    warnings="${warnings%%,*}"
    warnings="${warnings%%\}*}"

    # Extract failures
    failures="${line#*\"failures\":}"
    failures="${failures%%,*}"
    failures="${failures%%\}*}"

    # Task 3.4: history files are user-writable state — validate every
    # numeric field before any arithmetic or format use. A non-conforming
    # entry is rejected with a message, never evaluated.
    if ! _history_is_uint "$score"; then
      # Skip warnings stay scoped to the displayed window; the count
      # itself covers every file (issue #292, history-8).
      if (( in_window )); then
        echo "warning: skipping history entry with invalid score in ${file}" >&2
      fi
      skipped=$((skipped + 1))
      i=$((i + 1))
      continue
    fi
    if ! _history_is_uint "$warnings"; then
      if (( in_window )); then
        echo "warning: skipping history entry with invalid warnings in ${file}" >&2
      fi
      skipped=$((skipped + 1))
      i=$((i + 1))
      continue
    fi
    if ! _history_is_uint "$failures"; then
      if (( in_window )); then
        echo "warning: skipping history entry with invalid failures in ${file}" >&2
      fi
      skipped=$((skipped + 1))
      i=$((i + 1))
      continue
    fi
    score=$((10#$score))
    # Only window entries become rows: trend, sanitising and the shown
    # counter advance inside [start, total); entries before the window
    # are read solely to keep the skipped count honest (issue #292).
    if (( in_window )); then
      # Trend against the previous shown entry
      local trend="-" trend_s=""
      if (( prev_score >= 0 )); then
        if (( score > prev_score )); then
          trend="up" trend_s="${g_up} +$((score - prev_score))"
        elif (( score < prev_score )); then
          trend="down" trend_s="${g_down} -$((prev_score - score))"
        else
          trend="same" trend_s="$g_same"
        fi
      fi

      # Text fields are user-writable state: sanitized before display.
      ui_sanitize_field "$ts"; ts="$_UI_S"
      ui_sanitize_field "$rating"; rating="$_UI_S"
      if is_truthy "$styled"; then
        # Format timestamp for display (remove T and Z)
        local display_ts="${ts/T/ }"
        display_ts="${display_ts%Z}"
        _UI_TROWS+=("${display_ts}${UI_US}${score}${UI_US}${trend_s}${UI_US}${rating}${UI_US}${warnings}/${failures}")
      else
        _UI_TROWS+=("${ts}${UI_US}${score}${UI_US}${trend}${UI_US}${rating}${UI_US}${warnings}${UI_US}${failures}")
      fi
      scores+=("$score")
      shown=$((shown + 1))

      prev_score=$score
    fi
    i=$((i + 1))
  done

  if is_truthy "$styled"; then
    _UI_TH=(date score trend rating "w/f")
    _UI_TP=(1 1 2 3 2)
    _UI_TA=(l r l l r)
    _UI_THINT="mdoctor history | cat"
    ui_border check
    local unit="runs"
    # Issue #292 (history-8): pluralise on the readable denominator
    # (total - skipped), not on `shown` — `history 1` over 5 clean runs
    # must read "1 of 5 runs", not "1 of 5 run".
    [ $(( total - skipped )) -eq 1 ] && unit="run"
    # Issue #292 (history-7): the footer counts only readable entries;
    # skipped (corrupt/unreadable) entries are reported separately, so
    # "6 of 9 runs" after 3 skip warnings becomes "6 of 6 runs (3 skipped)".
    # `skipped` is counted over all files, window or not (history-8).
    local footer="${shown} of $(( total - skipped )) ${unit}"
    [ "$skipped" -gt 0 ] && footer="${footer} (${skipped} skipped)"
    ui_table "health history" "$footer"
    if [ "$shown" -gt 1 ]; then
      ui_spark ${scores[@]+"${scores[@]}"}
      [ -n "$_UI_M" ] && ui_emit "  ${UI_C_DIM}trend${UI_C_RESET}  ${_UI_M}"
    fi
  else
    ui_table ""
  fi

  # Detect regression
  if (( total >= 2 )); then
    local prev_file="${files[$((total - 2))]}"
    local last_file="${files[$((total - 1))]}"
    local prev_s last_s

    local prev_line last_line
    _history_read "$prev_file" || true
    prev_line="$_HISTORY_LINE"
    _history_read "$last_file" || true
    last_line="$_HISTORY_LINE"

    prev_s="${prev_line#*\"score\":}"
    prev_s="${prev_s%%,*}"
    prev_s="${prev_s%%\}*}"

    last_s="${last_line#*\"score\":}"
    last_s="${last_s%%,*}"
    last_s="${last_s%%\}*}"

    # Task 3.4: same validation for the regression comparison.
    if ! _history_is_uint "$prev_s" || ! _history_is_uint "$last_s"; then
      echo "warning: skipping regression check with invalid scores" >&2
      return
    fi
    prev_s=$((10#$prev_s)) last_s=$((10#$last_s))

    if (( last_s < prev_s )); then
      local diff=$((prev_s - last_s))
      local msg="Score dropped from ${prev_s} to ${last_s} (down ${diff} points) since last run."
      if is_truthy "$styled"; then
        ui_glyph warn
        ui_wrap $(( UI_WIDTH - 4 )) "$msg"
        local _wl _wfirst=true
        for _wl in "${_UI_WRAP[@]}"; do
          if is_truthy "$_wfirst"; then
            ui_emit "  ${_UI_G} ${_wl}"
            _wfirst=false
          else
            ui_emit "    ${_wl}"
          fi
        done
      else
        echo "Warning: ${msg}" >&2
      fi
    fi
  fi
}
