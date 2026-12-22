#!/usr/bin/env bash
#
# lib/clean_view.sh
# Styled renderers for cleanup runs (full engine, `clean -m`) and fix
# runs: the mode box that opens a run, per-module change counts, and the
# summary box that closes it. Plain output never comes through here —
# the callers keep the historical line report for pipes and files.
#
# Sourcing contract: lib/ui.sh (via lib/constants.sh mdoctor_term_init),
# lib/common.sh and lib/logging.sh (LOG_VIEW_* tallies) are loaded first.
# Bash 3.2 compatible; errexit-safe (every function returns 0).
#

if is_truthy "${_MDOCTOR_CLEAN_VIEW_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_CLEAN_VIEW_LOADED=true

if ! declare -f check_view_pointer >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${BASH_SOURCE[0]%/*}/check_view.sh"
fi

# Per-module rows: name, changes, failed targets, skipped targets, exit
# code, note ("report-only" for a module that never deletes). Failed/skipped come from the safety ledger (lib/safety.sh), the
# record of real outcomes — not from console lines, which a module may
# discard (a validation pre-check run with its output to /dev/null).
_CV_MODS=() _CV_ACT=() _CV_FAIL=() _CV_SKIP=() _CV_RC=() _CV_NOTE=()
_CV_A0=0 _CV_F0=0 _CV_S0=0

# _clean_view_ledger — FAIL and SKIP record counts, into _CV_LF / _CV_LS.
_clean_view_ledger() {
  _CV_LF=0 _CV_LS=0
  local kind _rest
  [ -n "${_MDOCTOR_SAFETY_LEDGER:-}" ] || return 0
  while IFS=$'\t' read -r kind _rest; do
    case "$kind" in
      FAIL) _CV_LF=$((_CV_LF + 1)) ;;
      SKIP) _CV_LS=$((_CV_LS + 1)) ;;
    esac
  done <<< "$_MDOCTOR_SAFETY_LEDGER"
  return 0
}

# clean_view_mode_word MODE — the mode label in its level color, into _UI_S.
# Force is the destructive mode, so it takes the high role.
clean_view_mode_word() {
  case "$1" in
    force)       _UI_S="${UI_C_BOLD}${UI_C_HIGH}FORCE${UI_C_RESET}" ;;
    report-only) _UI_S="${UI_C_BOLD}report-only${UI_C_RESET}" ;;
    fix)         _UI_S="${UI_C_BOLD}${UI_C_MID}APPLY${UI_C_RESET}" ;;
    *)           _UI_S="${UI_C_BOLD}${UI_C_LOW}DRY-RUN${UI_C_RESET}" ;;
  esac
}

# clean_view_header TITLE MODE COUNT [KIND] — the run's opening box: the
# mode first (what will happen to files), then platform and module count.
# KIND picks the border color (clean, default; fix).
clean_view_header() {
  local title="$1" mode="$2" count="${3:-0}" kind="${4:-clean}"
  local ver="${MDOCTOR_VERSION_FULL:-${MDOCTOR_VERSION:-}}" what unit
  ui_border "$kind"
  ui_box_top "$title" "${ver:+v${ver}}"
  case "$mode" in
    force)       what="this run DELETES files" ;;
    report-only) what="reports only, never deletes" ;;
    fix)         what="this run CHANGES system settings" ;;
    *)           what="preview only, nothing is deleted" ;;
  esac
  case "$kind/$mode" in
    fix/dry-run) what="preview only, nothing is changed" ;;
  esac
  clean_view_mode_word "$mode"
  ui_box_text "${_UI_S}  " 2 "$what"
  unit="modules"
  [ "$kind" = fix ] && unit="targets"
  if [ "$count" -eq 1 ] 2>/dev/null; then
    unit="${unit%s}"
  fi
  ui_box_text "" 0 "${MDOCTOR_OS_NAME:-$(platform_name 2>/dev/null)}${UI_G_SEP}${count} ${unit}"
  if [ "$mode" = dry-run ]; then
    _clean_view_apply_hint "$kind"
    ui_box_bottom "$_UI_S"
  else
    ui_box_bottom
  fi
  return 0
}

# _clean_view_apply_hint KIND — how to leave dry-run, into _UI_S.
_clean_view_apply_hint() {
  if [ "$1" = fix ]; then
    # mdoctor fix previews only (DRY_RUN=true from mdoctor_context_init).
    _UI_S="commands shown, never run"
  else
    _UI_S="re-run with --force to apply"
  fi
}

# clean_view_mod_begin — snapshot the tallies before a module runs.
clean_view_mod_begin() {
  _clean_view_ledger
  _CV_A0="${LOG_VIEW_ACTIONS:-0}" _CV_F0="$_CV_LF" _CV_S0="$_CV_LS"
  _CV_W0="${WARN_COUNT:-0}"
  return 0
}

# clean_view_mod_end NAME RC [NOTE] — record the module's deltas.
clean_view_mod_end() {
  local i=${#_CV_MODS[@]}
  _CV_MODS[$i]="$1"
  _clean_view_ledger
  _CV_ACT[$i]=$(( ${LOG_VIEW_ACTIONS:-0} - _CV_A0 ))
  _CV_FAIL[$i]=$(( _CV_LF - _CV_F0 ))
  _CV_SKIP[$i]=$(( _CV_LS - _CV_S0 ))
  _CV_RC[$i]="${2:-0}"
  _CV_NOTE[$i]="${3-}"
  _CV_WARN[$i]=$(( ${WARN_COUNT:-0} - ${_CV_W0:-0} ))
  return 0
}

# clean_view_modules_plain MODE — the plain-output counterpart of the
# per-module table: which modules were cleaned (previewed in dry-run) with
# their change count, then the ones with failures.
clean_view_modules_plain() {
  local mode="$1" n=${#_CV_MODS[@]} i line verb="cleaned" unit="change(s)"
  local ok="" bad="" n_ok=0 n_bad=0
  if [ "$mode" != force ]; then
    verb="previewed"
    unit="change(s) would apply"
  fi
  for (( i = 0; i < n; i++ )); do
    if [ "${_CV_NOTE[$i]}" = report-only ]; then
      line="report only, never deletes"
    elif [ "${_CV_ACT[$i]}" -gt 0 ]; then
      line="${_CV_ACT[$i]} ${unit}"
    elif [ "${_CV_FAIL[$i]}" -gt 0 ] || [ "${_CV_RC[$i]}" -ne 0 ]; then
      line="nothing changed"
    else
      line="nothing to clean"
    fi
    [ "${_CV_FAIL[$i]}" -gt 0 ] && line="${line}, ${_CV_FAIL[$i]} failed"
    [ "${_CV_SKIP[$i]}" -gt 0 ] && line="${line}, ${_CV_SKIP[$i]} skipped"
    line="  - ${_CV_MODS[$i]}: ${line}"
    if [ "${_CV_RC[$i]}" -ne 0 ] || [ "${_CV_FAIL[$i]}" -gt 0 ]; then
      n_bad=$((n_bad + 1))
      bad="${bad}${line}"$'\n'
    else
      n_ok=$((n_ok + 1))
      ok="${ok}${line}"$'\n'
    fi
  done
  log "Modules ${verb} (${n_ok} of ${n}):"
  while IFS= read -r line; do
    [ -z "$line" ] || log "$line"
  done <<< "$ok"
  [ "$n_bad" -gt 0 ] || return 0
  log "Modules with failures (${n_bad} of ${n}, fixes listed below):"
  while IFS= read -r line; do
    [ -z "$line" ] || log "$line"
  done <<< "$bad"
  return 0
}

# _clean_view_disk_line — "disk  <meter>  91% used" box row (skipped
# when df gives no answer).
_clean_view_disk_line() {
  local lw="$1" pct=""
  if declare -f disk_used_pct_root >/dev/null 2>&1; then
    pct="$(disk_used_pct_root 2>/dev/null)" || pct=""
  fi
  case "$pct" in ""|*[!0-9]*) return 0 ;; esac
  ui_box_inner
  local cells=$(( _UI_LEN - lw - 2 - 11 ))
  [ "$cells" -gt 20 ] && cells=20
  if [ "$cells" -ge 5 ]; then
    ui_meter "$pct" "$cells"
    ui_kv "disk" "${_UI_M}  ${pct}% used" "$lw"
  else
    ui_kv "disk" "${pct}% used" "$lw"
  fi
  return 0
}

# clean_view_summary MODE RC ESTIMATE_KB FREED_KB FAILED [KIND] — the
# per-module table (two or more modules), then the summary box: mode,
# change count, the reclaim estimate (or the df delta under force), disk
# use and failing modules. ESTIMATE_KB/FREED_KB may be empty.
clean_view_summary() {
  local mode="$1" rc="${2:-0}" est="${3-}" freed="${4-}" failed="${5-}" kind="${6:-clean}"
  local n=${#_CV_MODS[@]} i total=0 fails=0 skips=0 g_ok g_warn g_fail
  ui_border "$kind"
  ui_glyph ok;   g_ok="$_UI_G"
  ui_glyph warn; g_warn="$_UI_G"
  ui_glyph fail; g_fail="$_UI_G"
  for (( i = 0; i < n; i++ )); do
    total=$(( total + _CV_ACT[i] ))
    fails=$(( fails + _CV_FAIL[i] ))
    skips=$(( skips + _CV_SKIP[i] ))
  done
  local col_changes="changes"
  [ "$mode" = dry-run ] && col_changes="would apply"
  ui_emit ""
  if [ "$n" -gt 1 ]; then
    local unit=modules
    [ "$kind" = fix ] && unit=targets
    # Fix targets never touch the deletion ledger: no failed/skipped columns.
    if [ "$kind" = fix ]; then
      _UI_TH=(target "$col_changes" status)
      _UI_TP=(1 1 1)
      _UI_TA=(l r l)
    else
      _UI_TH=(module "$col_changes" failed skipped status)
      _UI_TP=(1 1 2 2 1)
      _UI_TA=(l r r r l)
    fi
    _UI_TROWS=()
    _UI_THINT="--verbose"
    local st row
    for (( i = 0; i < n; i++ )); do
      if [ "${_CV_RC[$i]}" -ne 0 ]; then
        st="${g_fail} failed"
      elif [ "${_CV_FAIL[$i]}" -gt 0 ]; then
        st="${g_warn} partial"
      elif [ "$kind" = fix ] && [ "${_CV_ACT[$i]}" -eq 0 ] && [ "${_CV_WARN[$i]:-0}" -gt 0 ]; then
        # A fix target that warned and previewed nothing did nothing.
        st="${g_warn} skipped"
      elif [ "${_CV_NOTE[$i]:-}" = report-only ]; then
        st="${g_ok} report only"
      else
        st="${g_ok} ok"
      fi
      row="${_CV_MODS[$i]}${UI_US}${_CV_ACT[$i]}"
      if [ "$kind" != fix ]; then
        row="${row}${UI_US}${_CV_FAIL[$i]}${UI_US}${_CV_SKIP[$i]}"
      fi
      _UI_TROWS+=("${row}${UI_US}${st}")
    done
    ui_table "$unit" "${n} ${unit}${UI_G_SEP}${total} ${col_changes}"
  fi

  local lw=7
  ui_box_top "summary"
  clean_view_mode_word "$mode"
  local word="$_UI_S" note
  case "$mode" in
    force)       note="files were deleted" ;;
    report-only) note="nothing was deleted" ;;
    fix)         note="changes were applied" ;;
    *)           note="nothing was deleted" ;;
  esac
  [ "$kind/$mode" = fix/dry-run ] && note="nothing was changed"
  ui_pad "mode" "$lw"
  local mlabel="${UI_C_DIM}${_UI_P}${UI_C_RESET}  "
  ui_len "$word"
  # The colored word only when the note still gets a usable line.
  if [ $(( UI_WIDTH - lw - _UI_LEN )) -ge 34 ]; then
    ui_box_text "${mlabel}${word}  " $(( lw + 2 )) "$note"
  else
    ui_box_text "$mlabel" $(( lw + 2 )) "${mode}: ${note}"
  fi
  case "$mode" in
    dry-run) ui_kv "changes" "${total} would apply" "$lw" ;;
    report-only) ;;
    *) ui_kv "changes" "${total} applied" "$lw" ;;
  esac
  if [ -n "$freed" ]; then
    local fl
    fl="$(human_readable_kb "$freed")"
    if [ -n "$est" ]; then
      fl="${fl} (estimate ~$(human_readable_kb "$est"))"
    fi
    ui_kv "freed" "$fl" "$lw"
  elif [ -n "$est" ]; then
    ui_kv "reclaim" "~$(human_readable_kb "$est") could be freed" "$lw"
  fi
  if [ "$fails" -gt 0 ] || [ "$skips" -gt 0 ]; then
    ui_kv "targets" "${fails} failed${UI_G_SEP}${skips} skipped (listed above$([ "$fails" -eq 0 ] || printf ', with fixes'))" "$lw"
  fi
  [ "$kind" = fix ] || _clean_view_disk_line "$lw"
  if [ -n "$failed" ]; then
    ui_kv "failed" "$failed" "$lw"
  fi
  local foot=""
  if [ "$rc" -ne 0 ]; then
    foot="finished with errors (exit ${rc})"
  elif [ "$mode" = dry-run ]; then
    _clean_view_apply_hint "$kind"
    foot="$_UI_S"
  else
    foot="done"
  fi
  ui_box_bottom "$foot"
  if [ -n "${LOGFILE:-}" ]; then
    check_view_pointer "log" "$LOGFILE"
  fi
  return 0
}
