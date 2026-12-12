#!/usr/bin/env bash
#
# lib/check_view.sh
# Styled renderers for the check audit (full and single-module): the
# header box, the health box with its score meter, the "needs attention"
# table, and the next-steps box. Plain output never comes through here —
# the callers keep the historical line report for pipes and files.
#
# Sourcing contract: lib/ui.sh (via lib/constants.sh mdoctor_term_init)
# and lib/common.sh (tallies: OK_COUNT INFO_COUNT WARN_COUNT FAIL_COUNT,
# _CHK_* arrays, ACTIONS) are loaded first. Bash 3.2 compatible.
#

if is_truthy "${_MDOCTOR_CHECK_VIEW_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_CHECK_VIEW_LOADED=true

# check_view_header TITLE MODULE_COUNT — the run's opening box.
check_view_header() {
  local title="$1" count="$2" ver="${MDOCTOR_VERSION_FULL:-${MDOCTOR_VERSION:-}}"
  local arch host
  arch="$(uname -m 2>/dev/null || echo unknown)"
  host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo localhost)"
  ui_border check
  ui_box_top "$title" "${ver:+v${ver}}"
  local unit="modules"
  [ "$count" -eq 1 ] && unit="module"
  ui_box_text "" 0 "${MDOCTOR_OS_NAME:-$(platform_name 2>/dev/null)}${UI_G_SEP}${arch}${UI_G_SEP}${host}${UI_G_SEP}${count} ${unit}${UI_G_SEP}read-only, changes nothing"
  ui_box_bottom
}

# _check_view_level SCORE — level color for a score (high is good), into _UI_T.
_check_view_level() {
  if [ "$1" -ge 75 ]; then
    _UI_T="$UI_C_LOW"
  elif [ "$1" -ge 50 ]; then
    _UI_T="$UI_C_MID"
  else
    _UI_T="$UI_C_HIGH"
  fi
}

# _check_view_pack ITEM... — lay ITEMs (styled, short) onto box rows,
# three spaces apart, starting a new row when the next one would overflow.
_check_view_pack() {
  ui_box_inner
  local inner="$_UI_LEN" line="" item ll=0
  for item in "$@"; do
    ui_len "$item"
    if [ -z "$line" ]; then
      line="$item"; ll=$_UI_LEN
    elif [ $(( ll + 3 + _UI_LEN )) -le "$inner" ]; then
      line="${line}   ${item}"; ll=$(( ll + 3 + _UI_LEN ))
    else
      ui_box_line "$line"
      line="$item"; ll=$_UI_LEN
    fi
  done
  [ -n "$line" ] && ui_box_line "$line"
  return 0
}

# check_view_summary SCORE RATING SHOW_TABLE — health box, the modules
# needing attention (SHOW_TABLE=true), next steps, then report pointers.
check_view_summary() {
  local score="$1" rating="$2" show_table="${3:-true}"
  local r="$UI_C_RESET" d="$UI_C_DIM"
  ui_border check
  ui_emit ""
  ui_box_top "health"
  ui_box_inner
  local inner="$_UI_LEN"
  _check_view_level "$score"
  local lvl="$_UI_T"
  local num="${score}/100"
  # "score  <meter>  84/100  Good": the meter takes what is left, 5-20 cells.
  local cells=$(( inner - 7 - 2 - ${#num} - 2 - ${#rating} ))
  local rating_inline=true
  if [ "$cells" -lt 5 ]; then
    rating_inline=false
    cells=$(( inner - 7 - 2 - ${#num} ))
  fi
  [ "$cells" -gt 20 ] && cells=20
  local line="${d}score${r}  "
  if [ "$cells" -ge 5 ]; then
    ui_meter "$score" "$cells" "$lvl"
    line="${line}${_UI_M}  "
  fi
  line="${line}${UI_C_BOLD}${lvl}${num}${r}"
  if is_truthy "$rating_inline"; then
    ui_box_line "${line}  ${rating}"
  else
    ui_box_line "$line"
    ui_box_text "       " 7 "$rating"
  fi
  ui_glyph ok;   local g_ok="$_UI_G"
  ui_glyph warn; local g_warn="$_UI_G"
  ui_glyph fail; local g_fail="$_UI_G"
  ui_glyph info; local g_info="$_UI_G"
  _check_view_pack "${g_ok} ${OK_COUNT:-0} ok" "${g_warn} ${WARN_COUNT:-0} warn" \
    "${g_fail} ${FAIL_COUNT:-0} fail" "${g_info} ${INFO_COUNT:-0} info"
  ui_box_bottom

  if is_truthy "$show_table"; then
    local i n=${#_CHK_MODS[@]} bad=0 ok_mods=0 w f o
    _UI_TH=(module status warn fail ok)
    _UI_TP=(1 1 2 2 3)
    _UI_TA=(l l r r r)
    _UI_TROWS=()
    _UI_THINT="mdoctor check --json"
    for (( i = 0; i < n; i++ )); do
      w="${_CHK_WARN[$i]:-0}" f="${_CHK_FAIL[$i]:-0}" o="${_CHK_OK[$i]:-0}"
      if [ "$f" -gt 0 ]; then
        _UI_TROWS+=("${_CHK_MODS[$i]}${UI_US}${g_fail} fail${UI_US}${w}${UI_US}${f}${UI_US}${o}")
        bad=$((bad + 1))
      elif [ "$w" -gt 0 ]; then
        _UI_TROWS+=("${_CHK_MODS[$i]}${UI_US}${g_warn} warn${UI_US}${w}${UI_US}${f}${UI_US}${o}")
        bad=$((bad + 1))
      else
        ok_mods=$((ok_mods + 1))
      fi
    done
    if [ "$bad" -gt 0 ]; then
      ui_table "needs attention" "${bad} need attention${UI_G_SEP}${ok_mods} modules ok"
    else
      ui_box_top "modules"
      ui_box_line "${g_ok} all ${n} modules ok"
      ui_box_bottom
    fi
  fi

  local na=${#ACTIONS[@]}
  if [ "$na" -gt 0 ]; then
    ui_box_top "next steps"
    local k=1 a first sub w2 prefix
    w2=${#na}
    for a in "${ACTIONS[@]}"; do
      first=true
      while IFS= read -r sub || [ -n "$sub" ]; do
        if is_truthy "$first"; then
          printf -v prefix "%${w2}d  " "$k"
          ui_box_text "${UI_C_BOLD}${prefix}${r}" $(( w2 + 2 )) "$sub"
          first=false
        else
          ui_rep " " $(( w2 + 2 ))
          ui_box_text "$_UI_R" $(( w2 + 2 )) "$sub"
        fi
      done <<< "$a"
      k=$((k + 1))
    done
    local unit="actions"
    [ "$na" -eq 1 ] && unit="action"
    ui_box_bottom "${na} ${unit}"
  else
    ui_box_top "next steps"
    ui_box_text "${g_ok} " 2 "No immediate actions detected. Your system/dev setup looks healthy."
    ui_box_bottom
  fi
}

# check_view_pointer LABEL VALUE — a dim-labelled line under the boxes
# (report path, log count); $HOME shortens to ~.
check_view_pointer() {
  local label="$1" value="$2"
  case "$value" in
    "$HOME"/*) value="~${value#"$HOME"}" ;;
  esac
  ui_pad "$label" 6
  ui_sanitize "$value"
  ui_wrap $(( UI_WIDTH - 10 )) "$_UI_S"
  local first=true l
  for l in "${_UI_WRAP[@]}"; do
    if is_truthy "$first"; then
      ui_emit "  ${UI_C_DIM}${_UI_P}${UI_C_RESET}  ${l}"
      first=false
    else
      ui_emit "          ${l}"
    fi
  done
}
