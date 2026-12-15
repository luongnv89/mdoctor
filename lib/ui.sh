#!/usr/bin/env bash
#
# lib/ui.sh
# Terminal style engine (btop-inspired): the output-mode decisions, the
# theme roles and the drawing primitives every command renders through.
#
# Decisions — made once per process by ui_init, or explicitly by
# ui_set_mode (tests render every path without a terminal):
#   UI_STYLED  true|false      styled terminal output vs plain text
#   UI_TIER    off|ansi|ansi256|rgb  color tier (off: no escape code at all)
#   UI_GLYPHS  unicode|ascii   box/meter/status glyph set
#   UI_WIDTH   cells (>= 20)   layout width; never affects plain output
#
# Stdout is plain for --json (MDOCTOR_UI_PLAIN / JSON_ENABLED), and for
# TERM=dumb or a non-tty unless FORCE_COLOR is set: a set FORCE_COLOR
# styles output even when TERM is dumb or unset (issue #295). NO_COLOR,
# MDOCTOR_NO_COLOR and the global --no-color flag (exported as
# MDOCTOR_NO_COLOR by mdoctor) force tier off and win over FORCE_COLOR;
# with TERM=dumb they also keep the output plain. Stderr gets its own
# decision (UI_ERR_STYLED / UI_ERR_TIER) for ui_error.
#
# Width counting: Bash counts characters with ${#s} only under a UTF-8
# locale (3.2 counts bytes under C), so the Unicode glyph set is chosen by
# the same locale test — byte counting only ever happens with ASCII
# glyphs, where it overestimates and lines stay inside the width.
# Double-width characters (CJK, emoji) in user text count as one cell.
#
# Results come back in _UI_* globals instead of \$(...) captures so the
# per-line paths never fork (issue #102). Bash 3.2 compatible.
#

_mdoctor_lib_dir="${BASH_SOURCE[0]%/*}"
if [ "$_mdoctor_lib_dir" = "${BASH_SOURCE[0]}" ]; then
  _mdoctor_lib_dir="."
fi
if ! declare -f is_truthy >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_lib_dir}/constants.sh"
fi
unset _mdoctor_lib_dir

if is_truthy "${_MDOCTOR_UI_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_UI_LOADED=true

UI_STYLED=false
UI_TIER=off
UI_GLYPHS=ascii
UI_WIDTH=80
UI_ERR_STYLED=false
UI_ERR_TIER=off
_UI_DECIDED=""

# Result registers (read right after the call that fills them).
_UI_S="" _UI_LEN=0 _UI_R="" _UI_P="" _UI_M="" _UI_G="" _UI_B="" _UI_T=""
_UI_WRAP=()
_UI_FRAMELESS=false

########################################
# DECISIONS
########################################

_ui_force_color() {
  case "${FORCE_COLOR:-}" in
    ""|0|false|no|off) return 1 ;;
  esac
  return 0
}

_ui_no_color() {
  [ -n "${NO_COLOR:-}" ] || [ -n "${MDOCTOR_NO_COLOR:-}" ]
}

# _ui_tier_decide — color tier for a styled stream, into _UI_T.
_ui_tier_decide() {
  if _ui_no_color; then
    _UI_T=off
    return 0
  fi
  case "${COLORTERM:-}" in
    truecolor|24bit) _UI_T=rgb; return 0 ;;
  esac
  case "${TERM:-}" in
    *256color*) _UI_T=ansi256; return 0 ;;
  esac
  _UI_T=ansi
}

# _ui_utf8 — the first set of LC_ALL, LC_CTYPE, LANG names UTF-8.
_ui_utf8() {
  local loc="${LC_ALL:-}"
  [ -n "$loc" ] || loc="${LC_CTYPE:-}"
  [ -n "$loc" ] || loc="${LANG:-}"
  case "$loc" in
    *UTF-8*|*utf-8*|*UTF8*|*utf8*) return 0 ;;
  esac
  return 1
}

# _ui_stream_styled FD — FORCE_COLOR, or a terminal that is not
# TERM=dumb. FORCE_COLOR wins over TERM=dumb unless NO_COLOR (or
# MDOCTOR_NO_COLOR / --no-color) is also set.
_ui_stream_styled() {
  if _ui_force_color; then
    if [ "${TERM:-}" = "dumb" ] && _ui_no_color; then
      return 1
    fi
    return 0
  fi
  [ "${TERM:-}" = "dumb" ] && return 1
  [ -t "$1" ]
}

# ui_init — decide stdout and stderr modes once per process.
ui_init() {
  [ -n "$_UI_DECIDED" ] && return 0
  _UI_DECIDED=true
  local styled=false tier=off glyphs=ascii width=""
  if is_truthy "${MDOCTOR_UI_PLAIN:-}" || is_truthy "${JSON_ENABLED:-}"; then
    styled=false
  elif _ui_stream_styled 1; then
    styled=true
  fi
  _ui_tier_decide
  tier="$_UI_T"
  if _ui_utf8; then
    glyphs=unicode
  fi
  case "${COLUMNS:-}" in
    ""|*[!0-9]*) ;;
    *) [ "$COLUMNS" -gt 0 ] 2>/dev/null && width="$COLUMNS" ;;
  esac
  if [ -z "$width" ] && is_truthy "$styled" && [ -t 1 ] \
    && command -v tput >/dev/null 2>&1; then
    width="$(tput cols 2>/dev/null)" || width=""
    case "$width" in ""|*[!0-9]*) width="" ;; esac
  fi
  [ -n "$width" ] || width=80
  if _ui_stream_styled 2; then
    UI_ERR_STYLED=true
    UI_ERR_TIER="$tier"
  else
    UI_ERR_STYLED=false
    UI_ERR_TIER=off
  fi
  ui_set_mode "$styled" "$tier" "$glyphs" "$width"
}

# ui_set_mode STYLED TIER GLYPHS WIDTH — explicit mode (tests, callers
# that render for another stream). Rebuilds the theme.
ui_set_mode() {
  UI_STYLED="${1:-false}"
  UI_TIER="${2:-off}"
  UI_GLYPHS="${3:-ascii}"
  UI_WIDTH="${4:-80}"
  case "$UI_WIDTH" in ""|*[!0-9]*) UI_WIDTH=80 ;; esac
  [ "$UI_WIDTH" -lt 20 ] && UI_WIDTH=20
  _UI_DECIDED=true
  _ui_theme
}

########################################
# THEME
########################################

_UI_E=$'\033'

# _ui_256 R G B — btop's 24-bit → xterm-256 conversion, into _UI_T.
_ui_256() {
  local r="$1" g="$2" b="$3"
  local gr=$(( (2 * r + 11) / 22 )) gg=$(( (2 * g + 11) / 22 )) gb=$(( (2 * b + 11) / 22 ))
  if [ "$gr" -eq "$gg" ] && [ "$gg" -eq "$gb" ]; then
    _UI_T=$(( 232 + gr ))
    [ "$_UI_T" -gt 255 ] && _UI_T=255
  else
    _UI_T=$(( 16 + 36 * ((2 * r + 51) / 102) + 6 * ((2 * g + 51) / 102) + (2 * b + 51) / 102 ))
  fi
}

# _ui_rgb R G B — foreground escape for the active tier, into _UI_T.
_ui_rgb() {
  case "$UI_TIER" in
    rgb) _UI_T="${_UI_E}[38;2;$1;$2;$3m" ;;
    ansi256) _ui_256 "$1" "$2" "$3"; _UI_T="${_UI_E}[38;5;${_UI_T}m" ;;
    *) _UI_T="" ;;
  esac
}

# Gradient endpoints (btop cpu_start / cpu_mid / cpu_end).
_UI_LOW_RGB="119 202 155"
_UI_MID_RGB="203 192 108"
_UI_HIGH_RGB="220 76 76"

_ui_theme() {
  local e="$_UI_E" color=false
  if is_truthy "$UI_STYLED" && [ "$UI_TIER" != off ]; then
    color=true
  fi
  if is_truthy "$color"; then
    UI_C_RESET="${e}[0m"
    UI_C_BOLD="${e}[1m"
    UI_C_DIM="${e}[2m"
    UI_C_TITLE="${e}[1m"
    if [ "$UI_TIER" = ansi ]; then
      UI_C_ACCENT="${e}[91;1m"
      UI_C_LOW="${e}[92m"
      UI_C_MID="${e}[93m"
      UI_C_HIGH="${e}[91m"
    else
      _ui_rgb 181 64 64;  UI_C_ACCENT="${e}[1m${_UI_T}"
      # shellcheck disable=SC2086
      _ui_rgb $_UI_LOW_RGB;  UI_C_LOW="$_UI_T"
      # shellcheck disable=SC2086
      _ui_rgb $_UI_MID_RGB;  UI_C_MID="$_UI_T"
      # shellcheck disable=SC2086
      _ui_rgb $_UI_HIGH_RGB; UI_C_HIGH="$_UI_T"
    fi
  else
    UI_C_RESET="" UI_C_BOLD="" UI_C_DIM="" UI_C_TITLE="" UI_C_ACCENT=""
    UI_C_LOW="" UI_C_MID="" UI_C_HIGH=""
  fi
  ui_border "${_UI_BORDER_KIND:-check}"

  if is_truthy "$UI_STYLED" && [ "$UI_GLYPHS" = unicode ]; then
    UI_G_TL="╭" UI_G_TR="╮" UI_G_BL="╰" UI_G_BR="╯" UI_G_H="─" UI_G_V="│"
    UI_G_NL="┐" UI_G_NR="┌" UI_G_FL="┘" UI_G_FR="└" UI_G_ML="├" UI_G_MR="┤"
    UI_G_OK="✓" UI_G_WARN="!" UI_G_FAIL="✗" UI_G_INFO="·"
    UI_G_ON="■" UI_G_OFF="■" UI_G_SEP=" · " UI_G_ELL="…" UI_G_ARROW="→"
    UI_G_UP="▲" UI_G_DOWN="▼" UI_G_SAME="="
    is_truthy "$color" || UI_G_OFF="·"
  else
    UI_G_TL="+" UI_G_TR="+" UI_G_BL="+" UI_G_BR="+" UI_G_H="-" UI_G_V="|"
    UI_G_NL="[" UI_G_NR="]" UI_G_FL="[" UI_G_FR="]" UI_G_ML="+" UI_G_MR="+"
    UI_G_OK="+" UI_G_WARN="!" UI_G_FAIL="x" UI_G_INFO="-"
    UI_G_ON="#" UI_G_OFF="." UI_G_SEP="; " UI_G_ELL="..." UI_G_ARROW="->"
    UI_G_UP="^" UI_G_DOWN="v" UI_G_SAME="="
  fi
  # Published for callers (help, check view, history); referenced here so
  # the globals are not write-only in this file.
  : "${UI_C_BOLD}${UI_C_ACCENT}${UI_G_ARROW}${UI_G_UP}${UI_G_DOWN}${UI_G_SAME}"
}

# ui_border check|clean|fix|diagnose — pick the box color for a command
# family (btop cpu_box / mem_box / net_box / proc_box).
ui_border() {
  _UI_BORDER_KIND="${1:-check}"
  UI_C_BORDER=""
  if ! is_truthy "$UI_STYLED" || [ "$UI_TIER" = off ]; then
    return 0
  fi
  local c16 rgb
  case "$_UI_BORDER_KIND" in
    clean)    c16=33; rgb="108 108 75" ;;
    fix)      c16=35; rgb="92 88 141" ;;
    diagnose) c16=31; rgb="128 82 82" ;;
    *)        c16=32; rgb="85 109 89" ;;
  esac
  if [ "$UI_TIER" = ansi ]; then
    UI_C_BORDER="${_UI_E}[${c16}m"
  else
    # shellcheck disable=SC2086
    _ui_rgb $rgb
    UI_C_BORDER="$_UI_T"
  fi
}

# _ui_grad PCT — gradient color at PCT (0-100), into _UI_T.
_ui_grad() {
  local p="$1"
  [ "$p" -lt 0 ] && p=0
  [ "$p" -gt 100 ] && p=100
  if ! is_truthy "$UI_STYLED" || [ "$UI_TIER" = off ]; then
    _UI_T=""
    return 0
  fi
  if [ "$UI_TIER" = ansi ]; then
    if [ "$p" -le 33 ]; then _UI_T="$UI_C_LOW"
    elif [ "$p" -le 66 ]; then _UI_T="$UI_C_MID"
    else _UI_T="$UI_C_HIGH"; fi
    return 0
  fi
  local a b t
  if [ "$p" -le 50 ]; then
    a="$_UI_LOW_RGB" b="$_UI_MID_RGB" t=$(( p * 2 ))
  else
    a="$_UI_MID_RGB" b="$_UI_HIGH_RGB" t=$(( (p - 50) * 2 ))
  fi
  local ar ag ab br bg bb
  read -r ar ag ab <<< "$a"
  read -r br bg bb <<< "$b"
  _ui_rgb $(( ar + ((br - ar) * t * 2 + 100) / 200 )) \
          $(( ag + ((bg - ag) * t * 2 + 100) / 200 )) \
          $(( ab + ((bb - ab) * t * 2 + 100) / 200 ))
}

########################################
# TEXT PRIMITIVES
########################################

# ui_strip STR — STR without SGR sequences, into _UI_S.
ui_strip() {
  local s="$1" out=""
  while :; do
    case "$s" in
      *"${_UI_E}["*)
        out="${out}${s%%"${_UI_E}["*}"
        s="${s#*"${_UI_E}["}"
        s="${s#*m}"
        ;;
      *)
        out="${out}${s}"
        break
        ;;
    esac
  done
  _UI_S="$out"
}

# ui_len STR — visible cell count, into _UI_LEN.
ui_len() {
  case "$1" in
    *"$_UI_E"*) ui_strip "$1"; _UI_LEN=${#_UI_S} ;;
    *) _UI_LEN=${#1} ;;
  esac
}

# ui_rep CHAR N — CHAR repeated N times, into _UI_R.
ui_rep() {
  local n="$2"
  if [ "$n" -le 0 ]; then
    _UI_R=""
    return 0
  fi
  printf -v _UI_R '%*s' "$n" ''
  _UI_R="${_UI_R// /$1}"
}

# ui_pad STR WIDTH [l|r] — STR padded to WIDTH visible cells, into _UI_P.
ui_pad() {
  ui_len "$1"
  ui_rep " " $(( $2 - _UI_LEN ))
  if [ "${3:-l}" = r ]; then
    _UI_P="${_UI_R}$1"
  else
    _UI_P="$1${_UI_R}"
  fi
}

# ui_sanitize STR — control characters made visible (\t \n \r \xNN), into
# _UI_S. User-supplied text (paths, names, command output) goes through
# this before it is drawn, so it can never inject an escape sequence.
ui_sanitize() {
  local s="$1"
  case "$s" in
    *[[:cntrl:]]*) ;;
    *) _UI_S="$s"; return 0 ;;
  esac
  s="${s//$'\t'/\\t}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  case "$s" in
    *[[:cntrl:]]*) ;;
    *) _UI_S="$s"; return 0 ;;
  esac
  local out="" i c n len=${#s}
  for (( i = 0; i < len; i++ )); do
    c="${s:i:1}"
    case "$c" in
      [[:cntrl:]])
        printf -v n '%d' "'$c"
        printf -v c '\\x%02x' "$n"
        ;;
    esac
    out="${out}${c}"
  done
  _UI_S="$out"
}

# ui_sanitize_field STR — ui_sanitize plus backslash escaping, for plain
# tab-separated records (each record stays one line with fixed fields).
ui_sanitize_field() {
  ui_sanitize "${1//\\/\\\\}"
}

# ui_wrap WIDTH TEXT — word-wrap plain TEXT into _UI_WRAP. Leading spaces
# are kept on the first line and become the hanging indent; a word longer
# than the line breaks at the width.
ui_wrap() {
  local w="$1" text="$2"
  _UI_WRAP=()
  [ "$w" -lt 4 ] && w=4
  local lead="${text%%[! ]*}"
  local body="${text#"$lead"}"
  local avail=$(( w - ${#lead} ))
  if [ "$avail" -lt 4 ]; then
    lead=""
    avail="$w"
  fi
  local words=() word line="" cand
  read -r -a words <<< "$body"
  if [ "${#words[@]}" -eq 0 ]; then
    _UI_WRAP=("$lead")
    return 0
  fi
  for word in "${words[@]}"; do
    if [ -z "$line" ]; then
      cand="$word"
    else
      cand="$line $word"
    fi
    if [ "${#cand}" -le "$avail" ]; then
      line="$cand"
      continue
    fi
    if [ -n "$line" ]; then
      _UI_WRAP+=("${lead}${line}")
    fi
    line="$word"
    while [ "${#line}" -gt "$avail" ]; do
      _UI_WRAP+=("${lead}${line:0:$avail}")
      line="${line:$avail}"
    done
  done
  _UI_WRAP+=("${lead}${line}")
}

# ui_emit LINE — print one physical line. Routed through the spinner's
# status channel when one owns stdout (lib/common.sh), so a frame never
# lands mid-line.
ui_emit() {
  if declare -f _status_emit >/dev/null 2>&1; then
    _status_emit "$1"
  else
    printf '%s\n' "$1"
  fi
}

########################################
# COMPONENTS
########################################

# ui_glyph ok|warn|fail|info — status glyph in its level color, into _UI_G.
ui_glyph() {
  case "$1" in
    ok)   _UI_G="${UI_C_LOW}${UI_G_OK}${UI_C_RESET}" ;;
    warn) _UI_G="${UI_C_MID}${UI_G_WARN}${UI_C_RESET}" ;;
    fail) _UI_G="${UI_C_HIGH}${UI_G_FAIL}${UI_C_RESET}" ;;
    *)    _UI_G="${UI_C_DIM}${UI_G_INFO}${UI_C_RESET}" ;;
  esac
}

# ui_badge RISK — [SAFE]/[LOW]/[MED]/[HIGH] with the word in its level
# color, into _UI_B. The word is always printed: color never carries the
# risk alone.
ui_badge() {
  local r="${1#[}"
  r="${r%]}"
  local c=""
  case "$r" in
    SAFE|LOW) c="$UI_C_LOW" ;;
    MED)      c="$UI_C_MID" ;;
    HIGH)     c="$UI_C_HIGH" ;;
  esac
  if [ -n "$c" ]; then
    _UI_B="[${c}${r}${UI_C_RESET}]"
  else
    _UI_B="[${r}]"
  fi
}

# ui_meter VALUE CELLS [COLOR] — a CELLS-wide meter for VALUE (0-100), into
# _UI_M. Cell i is filled when VALUE >= round(i*100/CELLS) (btop); filled
# cells take the gradient color at their own position (usage meters: high
# is bad), or COLOR for every filled cell (scores, where high is good).
# Empty cells use the dim role.
ui_meter() {
  local v="${1:-0}" n="${2:-10}" fixed="${3-}" i th out="" pc
  case "$v" in ""|*[!0-9]*) v=0 ;; esac
  [ "$v" -gt 100 ] && v=100
  [ "$n" -lt 1 ] && n=1
  local last=""
  for (( i = 1; i <= n; i++ )); do
    th=$(( (200 * i + n) / (2 * n) ))
    if [ "$v" -ge "$th" ]; then
      if [ -n "$fixed" ]; then
        pc="$fixed"
      else
        _ui_grad "$th"
        pc="$_UI_T"
      fi
      if [ "$pc" != "$last" ]; then
        out="${out}${pc}"
        last="$pc"
      fi
      out="${out}${UI_G_ON}"
    else
      if [ "$last" != "dim" ]; then
        out="${out}${UI_C_RESET}${UI_C_DIM}"
        last="dim"
      fi
      out="${out}${UI_G_OFF}"
    fi
  done
  _UI_M="${out}${UI_C_RESET}"
}

# ui_spark V1 V2 ... — braille sparkline of the values (0-100 scale),
# into _UI_M. ASCII glyphs: empty (callers print the numbers anyway).
_UI_BRAILLE_0=" ⢀⢠⢰⢸"
_UI_BRAILLE_1="⡀⣀⣠⣰⣸"
_UI_BRAILLE_2="⡄⣄⣤⣴⣼"
_UI_BRAILLE_3="⡆⣆⣦⣶⣾"
_UI_BRAILLE_4="⡇⣇⣧⣷⣿"
ui_spark() {
  _UI_M=""
  [ "$UI_GLYPHS" = unicode ] && is_truthy "$UI_STYLED" || return 0
  local vals=("$@") n=$# i a b la lb row cell mx
  [ "$n" -gt 0 ] || return 0
  for (( i = 0; i < n; i += 2 )); do
    a="${vals[$i]}"
    b="${vals[$((i + 1))]:-$a}"
    la=$(( (a * 4 + 50) / 100 )); lb=$(( (b * 4 + 50) / 100 ))
    [ "$la" -gt 4 ] && la=4; [ "$lb" -gt 4 ] && lb=4
    [ "$la" -lt 0 ] && la=0; [ "$lb" -lt 0 ] && lb=0
    case "$la" in
      0) row="$_UI_BRAILLE_0" ;;
      1) row="$_UI_BRAILLE_1" ;;
      2) row="$_UI_BRAILLE_2" ;;
      3) row="$_UI_BRAILLE_3" ;;
      *) row="$_UI_BRAILLE_4" ;;
    esac
    cell="${row:$lb:1}"
    mx="$a"; [ "$b" -gt "$mx" ] && mx="$b"
    # Health scores read high-is-good: color by the shortfall.
    _ui_grad $(( 100 - mx ))
    _UI_M="${_UI_M}${_UI_T}${cell}"
  done
  _UI_M="${_UI_M}${UI_C_RESET}"
}

# ui_rule TITLE [RIGHT] — a section rule the full width:
#   ─┐title┌──────────────── right ─
# Under 30 columns: the title alone, then RIGHT, in the title role.
ui_rule() {
  local title="$1" right="${2:-}" w="$UI_WIDTH" b="$UI_C_BORDER" r="$UI_C_RESET"
  ui_sanitize "$title"; title="$_UI_S"
  if [ "$w" -lt 30 ]; then
    if [ -n "$right" ] && [ $(( ${#title} + 2 + ${#right} )) -le "$w" ]; then
      ui_emit "${UI_C_TITLE}${title}${r}  ${UI_C_DIM}${right}${r}"
    else
      _ui_fit "$title" "$w"
      ui_emit "${UI_C_TITLE}${_UI_S}${r}"
    fi
    return 0
  fi
  local tl=${#title} rl=0
  [ -n "$right" ] && rl=$(( ${#right} + 3 ))
  local fill=$(( w - 3 - tl - rl ))
  if [ "$fill" -lt 2 ] && [ "$rl" -gt 0 ]; then
    rl=0
    right=""
    fill=$(( w - 3 - tl ))
  fi
  if [ "$fill" -lt 2 ]; then
    title="${title:0:$(( w - 5 - ${#UI_G_ELL} ))}${UI_G_ELL}"
    tl=${#title}
    fill=$(( w - 3 - tl ))
  fi
  ui_rep "$UI_G_H" "$fill"
  local line="${b}${UI_G_H}${UI_G_NL}${r}${UI_C_TITLE}${title}${r}${b}${UI_G_NR}${_UI_R}"
  if [ -n "$right" ]; then
    line="${line}${r} ${UI_C_DIM}${right}${r} ${b}${UI_G_H}"
  fi
  ui_emit "${line}${r}"
}

# _ui_notched LEFT RIGHT FILLCHAR LABEL TAIL — one horizontal box edge with
# LABEL set into it between notches; TAIL (optional) right-aligned.
_ui_notched() {
  local cl="$1" cr="$2" nl="$3" nr="$4" label="$5" tail="${6:-}"
  local w="$UI_WIDTH" b="$UI_C_BORDER" r="$UI_C_RESET"
  if [ -z "$label" ]; then
    ui_rep "$UI_G_H" $(( w - 2 ))
    ui_emit "${b}${cl}${_UI_R}${cr}${r}"
    return 0
  fi
  ui_sanitize "$label"; label="$_UI_S"
  local ll=${#label} tlen=0
  [ -n "$tail" ] && tlen=$(( ${#tail} + 3 ))
  local fill=$(( w - 5 - ll - tlen ))
  if [ "$fill" -lt 1 ] && [ "$tlen" -gt 0 ]; then
    tail=""
    tlen=0
    fill=$(( w - 5 - ll ))
  fi
  if [ "$fill" -lt 1 ]; then
    label="${label:0:$(( w - 6 - ${#UI_G_ELL} ))}${UI_G_ELL}"
    ll=${#label}
    fill=$(( w - 5 - ll ))
  fi
  ui_rep "$UI_G_H" "$fill"
  line="${b}${cl}${UI_G_H}${nl}${r}${UI_C_TITLE}${label}${r}${b}${nr}${_UI_R}"
  if [ -n "$tail" ]; then
    line="${line}${r} ${UI_C_DIM}${tail}${r} ${b}${UI_G_H}"
  fi
  ui_emit "${line}${cr}${r}"
}

# _ui_fit STR WIDTH — STR shortened to WIDTH cells with an ellipsis, into
# _UI_S (titles, footers and rules only: table values wrap instead).
_ui_fit() {
  local s="$1" w="$2"
  if [ "${#s}" -le "$w" ]; then
    _UI_S="$s"
    return 0
  fi
  _UI_S="${s:0:$(( w - ${#UI_G_ELL} ))}${UI_G_ELL}"
}

# ui_box_top TITLE [RIGHT] — open a box: ╭─┐title┌──── right ─╮.
# Under 30 columns the box is dropped: the title prints on its own line.
ui_box_top() {
  if [ "$UI_WIDTH" -lt 30 ]; then
    _UI_FRAMELESS=true
    ui_sanitize "$1"
    _ui_fit "$_UI_S" "$UI_WIDTH"
    ui_emit "${UI_C_TITLE}${_UI_S}${UI_C_RESET}"
    return 0
  fi
  _UI_FRAMELESS=false
  _ui_notched "$UI_G_TL" "$UI_G_TR" "$UI_G_NL" "$UI_G_NR" "$1" "${2:-}"
}

# ui_box_bottom [FOOTER] — close a box: ╰─┘footer└────╯ (frameless: the
# footer alone in the dim role). Put the footer's key count first: it is
# the part that survives shortening.
ui_box_bottom() {
  if is_truthy "$_UI_FRAMELESS"; then
    if [ -n "${1:-}" ]; then
      ui_sanitize "$1"
      _ui_fit "$_UI_S" "$UI_WIDTH"
      ui_emit "${UI_C_DIM}${_UI_S}${UI_C_RESET}"
    fi
    return 0
  fi
  local saved="$UI_C_TITLE"
  UI_C_TITLE="$UI_C_DIM"
  _ui_notched "$UI_G_BL" "$UI_G_BR" "$UI_G_FL" "$UI_G_FR" "${1:-}"
  UI_C_TITLE="$saved"
}

# ui_box_div — divider inside a box (frameless: nothing).
ui_box_div() {
  is_truthy "$_UI_FRAMELESS" && return 0
  ui_rep "$UI_G_H" $(( UI_WIDTH - 2 ))
  ui_emit "${UI_C_BORDER}${UI_G_ML}${_UI_R}${UI_G_MR}${UI_C_RESET}"
}

# ui_box_inner — usable content width inside the current box.
ui_box_inner() {
  if [ "$UI_WIDTH" -lt 30 ]; then
    _UI_LEN="$UI_WIDTH"
  else
    _UI_LEN=$(( UI_WIDTH - 4 ))
  fi
}

# ui_box_line CONTENT — one content row, padded to the right border.
# CONTENT may carry SGR codes; its visible width must fit ui_box_inner.
ui_box_line() {
  if is_truthy "$_UI_FRAMELESS"; then
    ui_emit "$1"
    return 0
  fi
  ui_len "$1"
  ui_rep " " $(( UI_WIDTH - 4 - _UI_LEN ))
  ui_emit "${UI_C_BORDER}${UI_G_V}${UI_C_RESET} $1${_UI_R} ${UI_C_BORDER}${UI_G_V}${UI_C_RESET}"
}

# ui_box_text PREFIX HANG TEXT — wrap plain TEXT into box rows: the first
# row starts with PREFIX (may be styled), continuation rows are indented
# HANG cells. TEXT is sanitized here.
ui_box_text() {
  local prefix="$1" hang="$2" text="$3"
  ui_sanitize "$text"; text="$_UI_S"
  ui_box_inner
  local inner="$_UI_LEN"
  ui_len "$prefix"
  local plen="$_UI_LEN"
  [ "$hang" -lt "$plen" ] || hang="$plen"
  local avail=$(( inner - plen ))
  [ "$avail" -lt 8 ] && avail=8
  local lead="${text%%[! ]*}"
  ui_wrap "$avail" "$text"
  local i=0 n=${#_UI_WRAP[@]} pad lines=("${_UI_WRAP[@]}")
  ui_rep " " $(( hang + ${#lead} ))
  pad="$_UI_R"
  # Continuation rows of an indented line keep the extra indent.
  while [ "$i" -lt "$n" ]; do
    if [ "$i" -eq 0 ]; then
      ui_box_line "${prefix}${lines[0]}"
    else
      local cont="${lines[$i]#"$lead"}"
      ui_box_line "${pad}${cont}"
    fi
    i=$((i + 1))
  done
}

# ui_kv LABEL VALUE LABELW — one "label  value" box row (value wrapped,
# continuation aligned with its first character). VALUE may be styled when
# it is short (meters); plain values wrap.
ui_kv() {
  local label="$1" value="$2" lw="$3"
  ui_pad "$label" "$lw"
  local prefix="${UI_C_DIM}${_UI_P}${UI_C_RESET}  "
  case "$value" in
    *"$_UI_E"*) ui_box_line "${prefix}${value}" ;;
    *) ui_box_text "$prefix" $(( lw + 2 )) "$value" ;;
  esac
}

########################################
# TABLE
########################################
# Caller fills, then calls ui_table TITLE FOOTER:
#   _UI_TH=(header ...)   _UI_TP=(priority ...)  1 = never hidden
#   _UI_TA=(l|r ...)      _UI_TROWS=("c1<US>c2<US>..." ...)  US = $'\037'
#   _UI_THINT="--json"    how to see hidden columns
# Plain mode prints one tab-separated record per row, no header.

_UI_TH=() _UI_TP=() _UI_TA=() _UI_TROWS=()
_UI_THINT=""
UI_US=$'\037'

# Splits on US only: noglob is on for the split, so a styled cell such as
# "[SAFE]" is never matched against file names in the cwd.
_ui_row_cells() {
  local IFS="$UI_US" _noglob=false
  case $- in *f*) _noglob=true ;; esac
  set -f
  # shellcheck disable=SC2206
  _UI_CELLS=($1)
  is_truthy "$_noglob" || set +f
}

ui_table() {
  local title="$1" footer="${2:-}"
  local nc=${#_UI_TH[@]} nr=${#_UI_TROWS[@]} j k row
  if ! is_truthy "$UI_STYLED"; then
    for row in ${_UI_TROWS[@]+"${_UI_TROWS[@]}"}; do
      printf '%s\n' "${row//$UI_US/$'\t'}"
    done
    return 0
  fi
  # Column widths (visible cells). colw0 keeps the untruncated widths:
  # a column shrunk to wrap (wrapj) must be restored if the table ends
  # up stacked instead.
  local colw=() colw0=()
  for (( j = 0; j < nc; j++ )); do
    ui_len "${_UI_TH[$j]}"
    colw[$j]=$_UI_LEN
  done
  for (( k = 0; k < nr; k++ )); do
    _ui_row_cells "${_UI_TROWS[$k]}"
    for (( j = 0; j < nc; j++ )); do
      ui_len "${_UI_CELLS[$j]:-}"
      [ "$_UI_LEN" -gt "${colw[$j]}" ] && colw[$j]=$_UI_LEN
    done
  done
  for (( j = 0; j < nc; j++ )); do colw0[$j]=${colw[$j]}; done
  ui_box_inner
  local inner="$_UI_LEN"
  local show=() hidden=()
  for (( j = 0; j < nc; j++ )); do show[$j]=1; done
  _ui_table_total() {
    _UI_LEN=0
    local c=0 jj
    for (( jj = 0; jj < nc; jj++ )); do
      if [ "${show[$jj]}" -eq 1 ]; then
        _UI_LEN=$(( _UI_LEN + colw[jj] ))
        c=$((c + 1))
      fi
    done
    [ "$c" -gt 1 ] && _UI_LEN=$(( _UI_LEN + 2 * (c - 1) ))
    _UI_T="$c"
  }
  _ui_table_total
  local fits=false
  # wrapj — index of a column shrunk to wrap its cells instead of being
  # hidden (issue #292, cli-basics-7): at 80 columns the list tables keep
  # the description column, wrapped onto continuation lines, instead of
  # dropping it and leaving an empty-looking box.
  local wrapj=-1
  if [ "$UI_WIDTH" -ge 30 ] && [ "$_UI_LEN" -le "$inner" ]; then
    fits=true
  elif [ "$UI_WIDTH" -ge 60 ]; then
    if [ "$_UI_LEN" -gt "$inner" ]; then
      local j=$(( nc - 1 )) others=0 c=0 jj
      if [ "${show[$j]}" -eq 1 ]; then
        for (( jj = 0; jj < nc; jj++ )); do
          if [ "$jj" -ne "$j" ] && [ "${show[$jj]}" -eq 1 ]; then
            others=$(( others + colw[jj] ))
            c=$((c + 1))
          fi
        done
        [ "$c" -gt 0 ] && others=$(( others + 2 * c ))
        local avail=$(( inner - others ))
        if [ "$avail" -ge 20 ] && [ "$avail" -lt "${colw[$j]}" ]; then
          colw[$j]=$avail
          wrapj=$j
          fits=true
        fi
      fi
    fi
    local maxp=1 p
    for p in "${_UI_TP[@]}"; do [ "$p" -gt "$maxp" ] && maxp="$p"; done
    while [ "$maxp" -gt 1 ] && ! is_truthy "$fits"; do
      for (( j = nc - 1; j >= 0; j-- )); do
        if [ "${_UI_TP[$j]}" = "$maxp" ] && [ "${show[$j]}" -eq 1 ]; then
          show[$j]=0
          hidden+=("${_UI_TH[$j]}")
          _ui_table_total
          if [ "$_UI_LEN" -le "$inner" ]; then
            fits=true
            break
          fi
        fi
      done
      maxp=$((maxp - 1))
    done
    if ! is_truthy "$fits"; then
      for (( j = 0; j < nc; j++ )); do show[$j]=1; colw[$j]=${colw0[$j]}; done
      hidden=()
      wrapj=-1
    fi
  fi
  ui_box_top "$title"
  if is_truthy "$fits"; then
    _ui_table_total
    local ncols="$_UI_T" gap=2
    if [ "$ncols" -gt 1 ]; then
      gap=$(( 2 + (inner - _UI_LEN) / (ncols - 1) ))
      [ "$gap" -gt 6 ] && gap=6
    fi
    local sep
    ui_rep " " "$gap"; sep="$_UI_R"
    # Header is logical row -1: one physical line per wrapped cell of
    # the wrapj column, other cells on the first physical line only.
    local hdr="" j
    for (( j = 0; j < nc; j++ )); do hdr="${hdr}${UI_US}${_UI_TH[$j]}"; done
    hdr="${hdr#"$UI_US"}"
    local line="" first=true l wn wlines=()
    for (( k = -1; k < nr; k++ )); do
      if [ "$k" -lt 0 ]; then
        _ui_row_cells "$hdr"
      else
        _ui_row_cells "${_UI_TROWS[$k]}"
      fi
      wn=1
      if [ "$wrapj" -ge 0 ]; then
        ui_wrap "${colw[$wrapj]}" "${_UI_CELLS[$wrapj]:-}"
        wlines=("${_UI_WRAP[@]}")
        wn=${#_UI_WRAP[@]}
      fi
      for (( l = 0; l < wn; l++ )); do
        line="" first=true
        for (( j = 0; j < nc; j++ )); do
          [ "${show[$j]}" -eq 1 ] || continue
          local cell=""
          if [ "$j" -eq "$wrapj" ]; then
            cell="${wlines[$l]:-}"
          elif [ "$l" -eq 0 ]; then
            cell="${_UI_CELLS[$j]:-}"
          fi
          ui_pad "$cell" "${colw[$j]}" "${_UI_TA[$j]:-l}"
          if is_truthy "$first"; then line="$_UI_P"; first=false; else line="${line}${sep}${_UI_P}"; fi
        done
        if [ "$k" -lt 0 ]; then
          ui_box_line "${UI_C_TITLE}${line}${UI_C_RESET}"
        else
          ui_box_line "$line"
        fi
      done
    done
    ui_box_bottom "$footer"
    if [ "${#hidden[@]}" -gt 0 ]; then
      local note="hidden: " h firsth=true
      for h in "${hidden[@]}"; do
        if is_truthy "$firsth"; then note="${note}${h}"; firsth=false; else note="${note}, ${h}"; fi
      done
      note="${note}${UI_G_SEP}all fields: ${_UI_THINT:-pipe the output}"
      ui_wrap "$UI_WIDTH" "$note"
      local nl
      for nl in "${_UI_WRAP[@]}"; do
        ui_emit "${UI_C_DIM}${nl}${UI_C_RESET}"
      done
    fi
    return 0
  fi
  # Stacked: one block per record.
  local p1sum=0 np1=0 lw=0
  for (( j = 0; j < nc; j++ )); do
    if [ "${_UI_TP[$j]}" -eq 1 ]; then
      p1sum=$(( p1sum + colw[j] ))
      np1=$((np1 + 1))
    else
      [ "${#_UI_TH[$j]}" -gt "$lw" ] && lw=${#_UI_TH[$j]}
    fi
  done
  [ "$np1" -gt 1 ] && p1sum=$(( p1sum + 2 * (np1 - 1) ))
  local aligned=false
  [ "$p1sum" -le "$inner" ] && aligned=true
  for (( k = 0; k < nr; k++ )); do
    [ "$k" -gt 0 ] && ui_box_div
    _ui_row_cells "${_UI_TROWS[$k]}"
    local head="" firstp=true v
    for (( j = 0; j < nc; j++ )); do
      [ "${_UI_TP[$j]}" -eq 1 ] || continue
      v="${_UI_CELLS[$j]:-}"
      if is_truthy "$aligned"; then
        ui_pad "$v" "${colw[$j]}"
        v="$_UI_P"
      fi
      if is_truthy "$firstp"; then head="$v"; firstp=false; else head="${head}  ${v}"; fi
    done
    ui_len "$head"
    if [ "$_UI_LEN" -le "$inner" ]; then
      # Trailing pad spaces are dropped so frameless lines never exceed.
      ui_strip "$head"
      local trimmed="${_UI_S%"${_UI_S##*[! ]}"}"
      if [ "$trimmed" != "$_UI_S" ]; then
        head="${head%"${head##*[! ]}"}"
      fi
      ui_box_line "$head"
    else
      firstp=true
      for (( j = 0; j < nc; j++ )); do
        [ "${_UI_TP[$j]}" -eq 1 ] || continue
        if is_truthy "$firstp"; then
          ui_box_text "" 0 "${_UI_CELLS[$j]:-}"
          firstp=false
        else
          ui_box_text "  " 2 "${_UI_CELLS[$j]:-}"
        fi
      done
    fi
    local pp
    for pp in 2 3 4 5 6 7 8 9; do
      for (( j = 0; j < nc; j++ )); do
        [ "${_UI_TP[$j]}" = "$pp" ] || continue
        ui_pad "${_UI_TH[$j]}" "$lw"
        local pre="  ${UI_C_DIM}${_UI_P}${UI_C_RESET}  "
        v="${_UI_CELLS[$j]:-}"
        case "$v" in
          *"$_UI_E"*) ui_box_line "${pre}${v}" ;;
          *) ui_box_text "$pre" $(( lw + 4 )) "$v" ;;
        esac
      done
    done
  done
  ui_box_bottom "$footer"
}

########################################
# ERRORS (stderr)
########################################

# ui_error MESSAGE [HINT] — "✗ error: message" + "hint: fix" on stderr,
# styled only when stderr is. Plain form keeps the historical "Error:".
ui_error() {
  ui_init
  local msg="$1" hint="${2:-}"
  ui_sanitize "$msg"; msg="$_UI_S"
  if is_truthy "$UI_ERR_STYLED"; then
    local hi="" b="" r="" d="" g="x"
    if [ "$UI_ERR_TIER" != off ]; then
      hi="${_UI_E}[91m" b="${_UI_E}[1m" r="${_UI_E}[0m" d="${_UI_E}[2m"
    fi
    _ui_utf8 && g="✗"
    printf '%s\n' "${b}${hi}${g} error:${r} ${msg}" >&2
    [ -n "$hint" ] && printf '%s\n' "${d}hint: ${hint}${r}" >&2
  else
    printf '%s\n' "Error: ${msg}" >&2
    [ -n "$hint" ] && printf '%s\n' "hint: ${hint}" >&2
  fi
  return 0
}
