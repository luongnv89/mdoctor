#!/usr/bin/env bats
#
# test_ui_render.bats
# lib/ui.sh — the btop-style render engine. Every renderer is driven with
# an explicit mode (ui_set_mode STYLED TIER GLYPHS WIDTH), so each output
# path is covered without a terminal; the mode decisions (ui_init) are
# exercised through fresh subshells with a scrubbed environment.
# Bash 3.2 compatible.
#

load 'helpers/assert'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

# A UTF-8 locale for the width counts (Bash counts characters only under
# UTF-8). C.UTF-8 on Linux, en_US.UTF-8 on macOS.
_utf8_locale() {
  local l
  for l in C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
    if locale -a 2>/dev/null | grep -qx "$l"; then
      echo "$l"
      return 0
    fi
  done
  echo "en_US.UTF-8"
}

setup() {
  UTF8="$(_utf8_locale)"
  export LC_ALL="$UTF8"
  unset FORCE_COLOR NO_COLOR MDOCTOR_NO_COLOR CLICOLOR_FORCE COLORTERM COLUMNS \
    MDOCTOR_UI_PLAIN JSON_ENABLED
  export TERM=xterm-256color
  source "$ROOT_DIR/lib/ui.sh"
}

# _strip — remove SGR sequences from stdin.
_strip() {
  local esc=$'\033'
  sed "s/${esc}\[[0-9;]*m//g"
}

# _max_width — widest line of stdin in characters (UTF-8 locale).
_max_width() {
  local line max=0
  while IFS= read -r line || [ -n "$line" ]; do
    [ "${#line}" -gt "$max" ] && max=${#line}
  done
  echo "$max"
}

_sample_table() {
  _UI_TH=(module status description group)
  _UI_TP=(1 1 2 3)
  _UI_TA=(l l l l)
  _UI_TROWS=(
    "battery${UI_US}[SAFE]${UI_US}Battery health, cycle count, capacity and charge state${UI_US}Hardware"
    "storage${UI_US}[SAFE]${UI_US}Large files and app storage analysis across the home folder${UI_US}System"
    "reclaim${UI_US}[MED]${UI_US}Reclaim space: safe worktrees, stopped Docker containers${UI_US}Software"
  )
  _UI_THINT="mdoctor list | cat"
}

@test "styled, 16 colors, Unicode: box carries SGR and the title notch" {
  ui_set_mode true ansi unicode 60
  out="$(ui_box_top "mdoctor check"; ui_box_line "x"; ui_box_bottom "1 module")"
  [[ "$out" == *$'\033['* ]] || fail "no SGR sequence in styled output: $out"
  [[ "$out" == *"╭─┐"* ]] || fail "no rounded corner + notch: $out"
  [[ "$out" == *"┐"*"mdoctor check"*"┌"* ]] || fail "title not set into the border: $out"
}

@test "ASCII glyph set: every byte is below 0x80" {
  ui_set_mode true off ascii 60
  out="$(ui_box_top "t"; ui_meter 50 10; ui_box_line "$_UI_M 50%"; ui_glyph fail; ui_box_line "$_UI_G down"; ui_box_bottom "f"; _sample_table; ui_table "list" "3 modules")"
  if printf '%s' "$out" | LC_ALL=C grep -q '[^ -~]'; then
    fail "non-ASCII byte in ASCII mode: $out"
  fi
  [[ "$out" == *"+-["* ]] || fail "ASCII notch missing: $out"
}

@test "meter: value 50, 10 cells, no color is 5 filled, 5 dots" {
  ui_set_mode true off unicode 60
  ui_meter 50 10
  [ "$_UI_M" = "■■■■■·····" ] || fail "meter was [$_UI_M]"
  ui_meter 0 4
  [ "$_UI_M" = "····" ] || fail "empty meter was [$_UI_M]"
  ui_meter 100 4
  [ "$_UI_M" = "■■■■" ] || fail "full meter was [$_UI_M]"
}

@test "meter: colored cells follow the gradient, empty cells are faint" {
  ui_set_mode true ansi unicode 60
  ui_meter 100 3
  [[ "$_UI_M" == *$'\033[92m'* ]] || fail "no low color: $_UI_M"
  [[ "$_UI_M" == *$'\033[91m'* ]] || fail "no high color: $_UI_M"
  ui_meter 0 3
  [[ "$_UI_M" == *$'\033[2m'* ]] || fail "empty cells not dim: $_UI_M"
}

@test "user text: ESC and tab never reach the terminal raw" {
  local evil="name"$'\033'"[31mred"$'\t'"tab"
  ui_set_mode false off ascii 80
  _UI_TH=(a b); _UI_TP=(1 1); _UI_TA=(l l)
  ui_sanitize_field "$evil"
  _UI_TROWS=("${_UI_S}${UI_US}second")
  plain="$(ui_table "t" "f")"
  case "$plain" in *$'\033'*) fail "plain record carries raw ESC: $plain" ;; esac
  fields="$(printf '%s\n' "$plain" | awk -F'\t' '{print NF}')"
  [ "$fields" -eq 2 ] || fail "plain record has $fields fields: $plain"
  ui_set_mode true off unicode 60
  styled="$(ui_box_top "t"; ui_box_text "" 0 "$evil"; ui_box_bottom)"
  case "$styled" in *$'\033'*) fail "styled tier-off output carries raw ESC: $styled" ;; esac
  [[ "$styled" == *'\x1b'* ]] || fail "ESC not made visible: $styled"
}

@test "responsive: no styled line is wider than 80, 60, 40 or 24 columns" {
  local w out max
  for w in 80 60 40 24; do
    ui_set_mode true ansi unicode "$w"
    out="$(_sample_table; ui_table "modules" "3 modules shown"; ui_rule "Battery Health" "1/20"; ui_box_top "next steps"; ui_box_text " 1  " 4 "Free disk space on / (currently 91% used): delete large files, clean caches, or move archives to external storage."; ui_box_bottom "1 action")"
    max="$(printf '%s\n' "$out" | _strip | _max_width)"
    [ "$max" -le "$w" ] || fail "width $w: widest line is $max: $out"
  done
}

@test "responsive: at 40 and 24 columns every field of every record appears" {
  local w out f
  for w in 40 24; do
    ui_set_mode true off unicode "$w"
    out="$(_sample_table; ui_table "modules" "3 modules")"
    for f in battery storage reclaim SAFE MED Hardware System Software "cycle" "Docker"; do
      [[ "$out" == *"$f"* ]] || fail "width $w lost field '$f': $out"
    done
  done
  ui_set_mode true off unicode 24
  out="$(_sample_table; ui_table "modules" "3 modules")"
  [[ "$out" != *"│"* ]] || fail "frame drawn under 30 columns: $out"
}

@test "responsive: at 60 columns hidden columns are named with a way to see them" {
  ui_set_mode true off unicode 60
  out="$(_sample_table; ui_table "modules" "3 modules")"
  [[ "$out" == *"hidden:"* ]] || fail "no hidden line at 60 columns: $out"
  [[ "$out" == *"description"* ]] || fail "hidden column not named: $out"
  [[ "$out" == *"mdoctor list | cat"* ]] || fail "no hint to see all fields: $out"
}

@test "plain table: one tab-separated record per row, no header, no frame" {
  ui_set_mode false off ascii 40
  out="$(_sample_table; ui_table "modules" "3 modules")"
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" -eq 3 ] || fail "expected 3 records: $out"
  [[ "$out" != *"module"$'\t'"status"* ]] || fail "header printed in plain mode"
  [[ "$out" == *"battery"$'\t'"[SAFE]"$'\t'* ]] || fail "record not tab-separated: $out"
}

_run_mode() {
  bash -c 'source "$ROOT_DIR/lib/ui.sh"; ui_init; echo "$UI_STYLED $UI_TIER $UI_WIDTH"' | cat
}

@test "ui_init: FORCE_COLOR styles a pipe; NO_COLOR wins; --json stays plain" {
  [ "$(_run_mode | cut -d' ' -f1)" = false ] || fail "pipe without FORCE_COLOR is styled"
  [ "$(FORCE_COLOR=1 _run_mode | cut -d' ' -f1-2)" = "true ansi256" ] || fail "FORCE_COLOR: $(FORCE_COLOR=1 _run_mode)"
  [ "$(FORCE_COLOR=1 COLORTERM=truecolor _run_mode | cut -d' ' -f1-2)" = "true rgb" ] || fail "truecolor tier"
  [ "$(FORCE_COLOR=1 TERM=xterm _run_mode | cut -d' ' -f1-2)" = "true ansi" ] || fail "16-color tier"
  [ "$(FORCE_COLOR=1 NO_COLOR=1 _run_mode | cut -d' ' -f1-2)" = "true off" ] || fail "NO_COLOR must win over FORCE_COLOR"
  [ "$(FORCE_COLOR=1 MDOCTOR_NO_COLOR=1 _run_mode | cut -d' ' -f1-2)" = "true off" ] || fail "MDOCTOR_NO_COLOR"
  [ "$(FORCE_COLOR=0 _run_mode | cut -d' ' -f1)" = false ] || fail "FORCE_COLOR=0 must not force"
  [ "$(FORCE_COLOR=1 MDOCTOR_UI_PLAIN=1 _run_mode | cut -d' ' -f1)" = false ] || fail "machine format must be plain"
  [ "$(FORCE_COLOR=1 JSON_ENABLED=true _run_mode | cut -d' ' -f1)" = false ] || fail "--json must be plain"
}

@test "ui_init: FORCE_COLOR wins over TERM=dumb or unset; NO_COLOR and --json still win (issue #295)" {
  [ "$(TERM=dumb _run_mode | cut -d' ' -f1)" = false ] || fail "TERM=dumb without FORCE_COLOR must stay plain"
  [ "$(FORCE_COLOR=1 TERM=dumb _run_mode | cut -d' ' -f1-2)" = "true ansi" ] \
    || fail "FORCE_COLOR must style TERM=dumb: $(FORCE_COLOR=1 TERM=dumb _run_mode)"
  [ "$(FORCE_COLOR=yes TERM=dumb _run_mode | cut -d' ' -f1)" = true ] || fail "FORCE_COLOR=yes must style TERM=dumb"
  [ "$(FORCE_COLOR=0 TERM=dumb _run_mode | cut -d' ' -f1)" = false ] || fail "FORCE_COLOR=0 must not force"
  [ "$( (unset TERM; FORCE_COLOR=1 _run_mode) | cut -d' ' -f1)" = true ] || fail "FORCE_COLOR must style an unset TERM"
  [ "$(FORCE_COLOR=1 NO_COLOR=1 TERM=dumb _run_mode | cut -d' ' -f1-2)" = "false off" ] \
    || fail "NO_COLOR+FORCE_COLOR+TERM=dumb must be plain: $(FORCE_COLOR=1 NO_COLOR=1 TERM=dumb _run_mode)"
  [ "$(FORCE_COLOR=1 MDOCTOR_NO_COLOR=1 TERM=dumb _run_mode | cut -d' ' -f1)" = false ] || fail "MDOCTOR_NO_COLOR+TERM=dumb must be plain"
  [ "$(FORCE_COLOR=1 MDOCTOR_UI_PLAIN=1 TERM=dumb _run_mode | cut -d' ' -f1)" = false ] || fail "machine format must be plain"
}

@test "mdoctor output under TERM=dumb: FORCE_COLOR colors it, NO_COLOR or --no-color drops every ESC (issue #295)" {
  local esc=$'\033' out
  out="$(FORCE_COLOR=1 TERM=dumb "$ROOT_DIR/mdoctor" version 2>&1; FORCE_COLOR=1 TERM=dumb "$ROOT_DIR/mdoctor" help 2>&1)"
  [[ "$out" == *"$esc["* ]] || fail "FORCE_COLOR=1 TERM=dumb help printed no escape code"
  out="$(FORCE_COLOR=1 NO_COLOR=1 TERM=dumb "$ROOT_DIR/mdoctor" help 2>&1)"
  [[ "$out" != *"$esc"* ]] || fail "NO_COLOR+FORCE_COLOR+TERM=dumb printed an escape code"
  out="$(FORCE_COLOR=1 TERM=dumb "$ROOT_DIR/mdoctor" --no-color help 2>&1)"
  [[ "$out" != *"$esc"* ]] || fail "--no-color+FORCE_COLOR+TERM=dumb printed an escape code"
  out="$(TERM=dumb "$ROOT_DIR/mdoctor" help 2>&1)"
  [[ "$out" != *"$esc"* ]] || fail "TERM=dumb without FORCE_COLOR printed an escape code"
}

@test "mdoctor_term_init: no erase-to-eol on TERM=dumb even when FORCE_COLOR styles it" {
  out="$(FORCE_COLOR=1 TERM=dumb bash -c 'source "$ROOT_DIR/lib/constants.sh"; mdoctor_term_init; printf "%s|%q" "$UI_STYLED" "$_MDOCTOR_EL"' | cat)"
  [ "$out" = "true|''" ] || fail "TERM=dumb erase-to-eol: $out"
  out="$(FORCE_COLOR=1 TERM=xterm bash -c 'source "$ROOT_DIR/lib/constants.sh"; mdoctor_term_init; printf "%s|%q" "$UI_STYLED" "$_MDOCTOR_EL"' | cat)"
  [ "$out" = "true|\$'\\E[K'" ] || [ "$out" = "true|\$'\\033[K'" ] || fail "xterm erase-to-eol: $out"
}

@test "ui_init: width comes from COLUMNS, floors at 20, defaults to 80" {
  [ "$(FORCE_COLOR=1 COLUMNS=40 _run_mode | cut -d' ' -f3)" = 40 ] || fail "COLUMNS=40"
  [ "$(FORCE_COLOR=1 COLUMNS=5 _run_mode | cut -d' ' -f3)" = 20 ] || fail "floor 20"
  [ "$(FORCE_COLOR=1 COLUMNS=abc _run_mode | cut -d' ' -f3)" = 80 ] || fail "non-numeric COLUMNS"
  [ "$(FORCE_COLOR=1 _run_mode | cut -d' ' -f3)" = 80 ] || fail "default 80"
}

@test "ui_error: plain stderr keeps 'Error:' and adds the hint line" {
  out="$( (ui_error "Unknown option: --frob" "run 'mdoctor help'") 2>&1 >/dev/null)"
  [[ "$out" == "Error: Unknown option: --frob"* ]] || fail "plain error: $out"
  [[ "$out" == *"hint: run 'mdoctor help'"* ]] || fail "hint: $out"
}

@test "table cells are never glob-expanded against files in the cwd" {
  local d out
  d="$(mktemp -d)"
  ( cd "$d" && touch 0 1 2 m S A F E L O W M D )
  ui_set_mode true ansi unicode 120
  out="$(cd "$d" && _sample_table && ui_table "modules" "3 modules")"
  rm -rf "$d"
  out="$(printf '%s\n' "$out" | _strip)"
  [[ "$out" == *"[SAFE]"* ]] || fail "risk badge replaced by a file name: $out"
  [[ "$out" == *"[MED]"* ]] || fail "risk badge replaced by a file name: $out"
  [[ "$out" == *"Battery health"* ]] || fail "description cell shifted: $out"
}

@test "_ui_row_cells restores the caller's noglob setting" {
  set +f
  _ui_row_cells "a${UI_US}[b]"
  case $- in *f*) set +f; fail "noglob left on" ;; esac
  set -f
  _ui_row_cells "a${UI_US}[b]"
  case $- in *f*) set +f ;; *) fail "caller's noglob turned off" ;; esac
  [ "${_UI_CELLS[1]}" = "[b]" ] || fail "cell changed: ${_UI_CELLS[1]}"
}

@test "mdoctor list (FORCE_COLOR) keeps its cells in a dir of one-letter files" {
  local d out
  d="$(mktemp -d)"
  ( cd "$d" && touch 0 1 2 m L O W S A F E )
  out="$(cd "$d" && FORCE_COLOR=1 COLUMNS=160 "$ROOT_DIR/mdoctor" list 2>&1 | _strip)"
  rm -rf "$d"
  [[ "$out" == *"SAFE"* ]] || fail "risk badge lost: $out"
  printf '%s\n' "$out" | grep -qE '(^|[^A-Za-z])0 +1 +2([^0-9]|$)' && fail "cells replaced by file names: $out"
  return 0
}

@test "styled fix --help: badged and unbadged target rows share one description column" {
  local out col_badged col_all
  out="$(FORCE_COLOR=1 COLUMNS=120 "$ROOT_DIR/mdoctor" fix --help 2>&1 | _strip)"
  col_badged="$(printf '%s\n' "$out" | grep -E '^  dns +\[LOW\]' | sed -E 's/(^  dns +\[LOW\] +).*/\1/' | awk '{ print length($0) }')"
  col_all="$(printf '%s\n' "$out" | grep -E '^  all +Run all' | sed -E 's/(^  all +).*/\1/' | awk '{ print length($0) }')"
  [ -n "$col_badged" ] && [ "$col_badged" = "$col_all" ] \
    || fail "dns description at col $col_badged, all at col $col_all: $out"
}
