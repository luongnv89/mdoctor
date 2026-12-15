#!/usr/bin/env bats
#
# test_command_layout.bats
# The styled views of clean, fix, info, list, history and errors, end to
# end, next to their plain (piped) forms:
#   * clean: mode box, condensed log lines ("→ would run:"), per-module
#     table, summary box; --verbose keeps the timestamped lines; LOGFILE
#     always keeps the full lines; piped output is the historical report;
#   * fix: "→ would run:" lines under DRY_RUN=true;
#   * info: usage meters, and a failing version probe (the macOS java
#     stub) shows a short note, never the tool's raw error;
#   * list / history: tables when styled, tab-separated records piped;
#   * errors: "Error: msg" plain, "error:" styled on stderr;
#   * COLUMNS bounds every styled line at 80, 40 and 24.
# Hermetic: HOME is sandboxed under the shared fixture root. Bash 3.2.
#

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TEST_TMP
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-cmdlayout.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"
  mkdir -p "$TEST_TMP/home/.Trash" "$TEST_TMP/bin"
  : > "$TEST_TMP/home/.Trash/old.txt"
  # History fixture: four runs, the last one a regression.
  mkdir -p "$TEST_TMP/home/.mdoctor/history"
  local i
  for i in 1 2 3 4; do
    printf '{"timestamp":"2026-09-15T10:0%s:00Z","score":%s,"rating":"Good","warnings":%s,"failures":0}\n' \
      "$i" "$((90 - i * i))" "$i" >"$TEST_TMP/home/.mdoctor/history/20260915_10000${i}-1-${i}.json"
  done
  # A java that fails its version probe the way the macOS stub does.
  cat >"$TEST_TMP/bin/java" <<'EOF'
#!/bin/sh
echo "The operation couldn't be completed. Unable to locate a Java Runtime." >&2
exit 1
EOF
  chmod +x "$TEST_TMP/bin/java"
}

teardown_file() {
  [ -n "${TEST_TMP:-}" ] && rm -rf "$TEST_TMP"
  return 0
}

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
  export HOME="$TEST_TMP/home"
  unset FORCE_COLOR NO_COLOR MDOCTOR_NO_COLOR CLICOLOR_FORCE COLORTERM COLUMNS \
    MDOCTOR_UI_PLAIN JSON_ENABLED MDOCTOR_VERBOSE DRY_RUN
  export TERM=xterm-256color
  export LC_ALL
  LC_ALL="$(_utf8_locale)"
}

_strip() {
  local esc=$'\033'
  sed "s/${esc}\[[0-9;]*m//g"
}

_max_width() {
  local line max=0
  while IFS= read -r line || [ -n "$line" ]; do
    [ "${#line}" -gt "$max" ] && max=${#line}
  done
  echo "$max"
}

_has_esc() {
  case "$1" in *$'\033'*) return 0 ;; esac
  return 1
}

# _fits W CMD... — every styled line of CMD fits W columns.
_fits() {
  local w="$1" out max
  shift
  out="$(FORCE_COLOR=1 COLUMNS=$w "$@" 2>/dev/null | _strip)" || true
  max="$(printf '%s\n' "$out" | _max_width)"
  [ "$max" -le "$w" ] || fail "'$*' at COLUMNS=$w: widest line is $max: $out"
}

@test "piped clean -m trash keeps the plain report" {
  out="$("$ROOT_DIR/mdoctor" clean -m trash 2>/dev/null)" || true
  _has_esc "$out" && fail "piped clean carries ESC: $out"
  [[ "$out" != *"╭"* ]] || fail "frame in piped clean: $out"
  [[ "$out" == *"== Cleanup module: trash — dry-run mode =="* ]] || fail "plain banner missing: $out"
  [[ "$out" == *"] ========== Emptying Trash"* ]] || fail "timestamped header missing: $out"
  [[ "$out" == *"Cleanup finished: trash (dry-run mode)"* ]] || fail "plain footer missing: $out"
}

@test "styled clean -m trash: mode box, condensed lines, summary box" {
  out="$(FORCE_COLOR=1 COLUMNS=80 "$ROOT_DIR/mdoctor" clean -m trash 2>/dev/null | _strip)" || true
  [[ "$out" == *"╭─┐mdoctor clean -m trash┌"* ]] || fail "mode box missing: $out"
  [[ "$out" == *"DRY-RUN"*"nothing is deleted"* ]] || fail "mode not named: $out"
  [[ "$out" == *"╭─┐summary┌"* ]] || fail "summary box missing: $out"
  [[ "$out" == *"re-run with --force to apply"* ]] || fail "apply hint missing: $out"
  [[ "$out" != *"[20"*"] "* ]] || fail "timestamp on a condensed line: $out"
  [[ "$out" != *"=========="* ]] || fail "raw header in the condensed view: $out"
}

@test "styled clean --verbose keeps the timestamped lines" {
  out="$(FORCE_COLOR=1 COLUMNS=120 "$ROOT_DIR/mdoctor" clean -m trash --verbose 2>/dev/null | _strip)" || true
  [[ "$out" == *"] ========== Emptying Trash"* ]] || fail "--verbose dropped the full lines: $out"
}

@test "styled full clean: per-module table and the log file keeps full lines" {
  local logf
  out="$(FORCE_COLOR=1 COLUMNS=100 "$ROOT_DIR/mdoctor" clean 2>/dev/null | _strip)" || true
  [[ "$out" == *"╭─┐mdoctor clean┌"* ]] || fail "mode box missing: $out"
  [[ "$out" == *"╭─┐modules┌"* ]] || fail "per-module table missing: $out"
  [[ "$out" == *"would apply"* ]] || fail "change count column missing: $out"
  [[ "$out" == *"trash"*"caches"*"logs"* ]] || fail "module rows missing: $out"
  [[ "$out" == *"╭─┐summary┌"* ]] || fail "summary box missing: $out"
  logf="$(HOME="$TEST_TMP/home" bash -c 'source lib/platform.sh; platform_log_dir')/mdoctor_cleanup.log"
  [ -f "$logf" ] || fail "no cleanup log at $logf"
  grep -q '========== Starting cleanup (dry-run mode' "$logf" || fail "log lost the start line"
  grep -q '\] ========== Emptying Trash' "$logf" || fail "log lost the module header"
}

@test "log view condenses tags into status lines" {
  out="$(
    source "$ROOT_DIR/lib/constants.sh"
    source "$ROOT_DIR/lib/ui.sh"
    source "$ROOT_DIR/lib/common.sh"
    source "$ROOT_DIR/lib/logging.sh"
    ui_set_mode true off ascii 80
    init_colors() { :; }
    CHECK="+" WARN="!" CROSS="x" INFO="-"
    UI_STYLED=true
    export LOGFILE="$TEST_TMP/view.log" DRY_RUN=true
    log_view_begin
    log "[DRY RUN] brew cleanup -s"
    log "[DRY RUN][SAFE_REMOVE] /tmp/x y"
    log "[SAFE][REMOVED] /tmp/z"
    log "[SAFE][ERROR:PROTECTED_TARGET][code=22] blocked target"
    log "[SAFE][HINT:PROTECTED_TARGET] choose a narrower path"
    log "plain note"
    echo "actions=$LOG_VIEW_ACTIONS"
  )"
  [[ "$out" == *"  -> would run: brew cleanup -s"* ]] || fail "dry-run command: $out"
  [[ "$out" == *"  -> would remove: /tmp/x y"* ]] || fail "dry-run remove: $out"
  [[ "$out" == *"  + removed: /tmp/z"* ]] || fail "removed: $out"
  [[ "$out" == *"  ! blocked target"* ]] || fail "dry-run block is a warning: $out"
  [[ "$out" == *"hint: choose a narrower path"* ]] || fail "hint: $out"
  [[ "$out" == *"  - plain note"* ]] || fail "plain line: $out"
  [[ "$out" == *"actions=3"* ]] || fail "action count: $out"
  grep -q '\] \[DRY RUN\] brew cleanup -s' "$TEST_TMP/view.log" || fail "LOGFILE lost the full line"
}

@test "fix under DRY_RUN=true: plain keeps [DRY RUN], styled shows → would run:" {
  is_macos_host=false
  [ "$(uname -s)" = Darwin ] && is_macos_host=true
  "$is_macos_host" || skip "dns fix runs commands only where a resolver tool exists"
  local stub="$ROOT_DIR/tests/helpers/bin-macos:$ROOT_DIR/tests/helpers/bin"
  out="$(PATH="$stub:$PATH" DRY_RUN=true "$ROOT_DIR/mdoctor" fix dns 2>/dev/null)" || true
  [[ "$out" == *"[DRY RUN] sudo dscacheutil -flushcache"* ]] || fail "plain fix: $out"
  out="$(PATH="$stub:$PATH" DRY_RUN=true FORCE_COLOR=1 COLUMNS=80 "$ROOT_DIR/mdoctor" fix dns 2>/dev/null | _strip)" || true
  [[ "$out" == *"→ would run: sudo dscacheutil -flushcache"* ]] || fail "styled fix: $out"
  [[ "$out" == *"╭─┐mdoctor fix dns┌"* ]] || fail "fix mode box missing: $out"
  [[ "$out" == *"commands shown, never run"* ]] || fail "fix preview note missing: $out"
}

@test "info hides a failing version probe's raw error" {
  out="$(PATH="$TEST_TMP/bin:$PATH" "$ROOT_DIR/mdoctor" info 2>&1)" || true
  [[ "$out" == *"java"*"stub only (no Java runtime installed)"* ]] || fail "java note missing: $out"
  [[ "$out" != *"Unable to locate"* ]] || fail "raw java error leaked: $out"
  [[ "$out" == *"== System Information =="* ]] || fail "plain info heading changed: $out"
}

@test "styled info: system box with usage meters and a tools table" {
  out="$(FORCE_COLOR=1 COLUMNS=100 "$ROOT_DIR/mdoctor" info 2>/dev/null | _strip)" || true
  [[ "$out" == *"╭─┐system┌"* ]] || fail "system box missing: $out"
  [[ "$out" == *"disk    ■"* ]] || fail "disk meter missing: $out"
  [[ "$out" == *"╭─┐tools┌"* ]] || fail "tools table missing: $out"
}

@test "piped list: one five-field tab-separated record per module, no header" {
  out="$("$ROOT_DIR/mdoctor" list 2>/dev/null)"
  _has_esc "$out" && fail "piped list carries ESC"
  bad="$(printf '%s\n' "$out" | awk -F'\t' 'NF != 5' | head -3)"
  [ -z "$bad" ] || fail "record without five fields: $bad"
  printf '%s\n' "$out" | awk -F'\t' '$1 == "cleanup" && $2 == "trash" && $3 == "MED"' | grep -q . \
    || fail "trash record missing: $out"
  a="$(COLUMNS=40 "$ROOT_DIR/mdoctor" list 2>/dev/null)"
  b="$(COLUMNS=200 "$ROOT_DIR/mdoctor" list 2>/dev/null)"
  [ "$a" = "$b" ] || fail "width changed piped list output"
}

@test "styled list: one table per module type" {
  out="$(FORCE_COLOR=1 COLUMNS=100 "$ROOT_DIR/mdoctor" list 2>/dev/null | _strip)"
  local t
  for t in "check modules" "cleanup modules" "diagnose modules" "fix targets"; do
    [[ "$out" == *"╭─┐${t}┌"* ]] || fail "'$t' table missing: $out"
  done
  [[ "$out" == *"[SAFE]"* ]] || fail "risk badge missing: $out"
}

@test "history: tab-separated records piped, a table styled, notes on stderr" {
  out="$("$ROOT_DIR/mdoctor" history 2>"$TEST_TMP/hist.err")"
  [ "$(printf '%s\n' "$out" | awk -F'\t' 'NF == 6' | wc -l | tr -d ' ')" -eq 4 ] \
    || fail "expected four six-field records: $out"
  [[ "$out" == *$'\t'"down"$'\t'* ]] || fail "trend field missing: $out"
  grep -q "Score dropped from 81 to 74" "$TEST_TMP/hist.err" || fail "regression note not on stderr"
  out="$(FORCE_COLOR=1 COLUMNS=80 "$ROOT_DIR/mdoctor" history 2>/dev/null | _strip)"
  [[ "$out" == *"╭─┐health history┌"* ]] || fail "history table missing: $out"
  [[ "$out" == *"4 of 4 runs"* ]] || fail "history footer missing: $out"
  [[ "$out" == *"Score dropped from 81 to 74"* ]] || fail "styled regression note missing: $out"
}

@test "errors: plain 'Error:' piped, styled 'error:' with FORCE_COLOR" {
  run "$ROOT_DIR/mdoctor" frob
  [ "$status" -eq 1 ]
  [[ "$output" == *"Error: Unknown command: frob"* ]] || fail "plain error: $output"
  err="$(FORCE_COLOR=1 "$ROOT_DIR/mdoctor" frob 2>&1 >/dev/null | _strip)" || true
  [[ "$err" == *"error: Unknown command: frob"* ]] || fail "styled error: $err"
  [[ "$err" != *"Error:"* ]] || fail "styled error kept the plain form: $err"
}

@test "COLUMNS bounds styled clean, info, list and history at 80, 40 and 24" {
  local w
  for w in 80 40 24; do
    _fits "$w" "$ROOT_DIR/mdoctor" clean -m trash
    _fits "$w" "$ROOT_DIR/mdoctor" info
    _fits "$w" "$ROOT_DIR/mdoctor" list
    _fits "$w" "$ROOT_DIR/mdoctor" history
  done
}

@test "NO_COLOR keeps the styled layout without an escape code" {
  out="$(FORCE_COLOR=1 NO_COLOR=1 "$ROOT_DIR/mdoctor" clean -m trash 2>/dev/null)" || true
  _has_esc "$out" && fail "NO_COLOR clean emitted ESC"
  [[ "$out" == *"╭─┐summary┌"* ]] || fail "layout lost under NO_COLOR: $out"
}

@test "styled command table at 80 columns: one aligned description column (#292 cli-basics-6)" {
  local out max stats
  out="$(FORCE_COLOR=1 COLUMNS=80 "$ROOT_DIR/mdoctor" 2>/dev/null | _strip)"
  max="$(printf '%s\n' "$out" | _max_width)"
  [ "$max" -le 80 ] || fail "widest line is $max: $out"
  # 11 command rows; every description starts at the same cell, and every
  # wrapped continuation line hangs at exactly that column (pre-fix the
  # clean/diagnose rows wrapped with the continuation under the badge).
  stats="$(printf '%s\n' "$out" | awk '
    /^Commands/ { sec=1; next }
    /^Badges:/ { sec=0 }
    sec && match($0, /^  [a-z]+ +\[[A-Z]+\] +(read-only|modifies|deletes) +/) {
      if (off == "") off = RLENGTH; else if (RLENGTH != off) bad = 1
      n++
      next
    }
    sec && /^ +[^ ]/ && off != "" && substr($0, 1, off) !~ /^ *$/ { bad = 1 }
    END { print n+0, off, bad+0 }')"
  [ "$stats" = "11 29 0" ] || fail "command table not aligned/wrapped inside the column (rows off bad = $stats): $out"
  # The clean row is one line at 80 columns (its description fits the
  # column), instead of wrapping mid-description.
  printf '%s\n' "$out" | grep -E '^  clean +\[HIGH\] +deletes +Run system cleanup' | grep -q "modules)" \
    || fail "clean row wrapped mid-description: $out"
}

@test "styled list at 80 columns keeps category and description columns (#292 cli-basics-7)" {
  local out max
  out="$(FORCE_COLOR=1 COLUMNS=80 "$ROOT_DIR/mdoctor" list 2>/dev/null | _strip)"
  printf '%s\n' "$out" | grep -qE '^│ trash +\[MED\] +System +Empty Trash' \
    || fail "cleanup row lost category/description at 80 columns: $out"
  if printf '%s\n' "$out" | grep -q "hidden:"; then
    fail "hidden-columns note still printed at 80 columns: $out"
  fi
  out="$(FORCE_COLOR=1 COLUMNS=60 "$ROOT_DIR/mdoctor" list 2>/dev/null | _strip)"
  max="$(printf '%s\n' "$out" | _max_width)"
  [ "$max" -le 60 ] || fail "COLUMNS=60: widest line is $max: $out"
}

@test "styled list footers pluralise and each table carries its own run hint (#292 cli-basics-8)" {
  local out last
  out="$(FORCE_COLOR=1 COLUMNS=80 "$ROOT_DIR/mdoctor" list 2>/dev/null | _strip)"
  printf '%s\n' "$out" | grep -qF "1 module · all read-only" \
    || fail "diagnose footer not pluralised to '1 module': $out"
  # Boundary-safe: a bare "1 modules" substring also matches "11 modules"
  # (macOS has 11 cleanup modules), so anchor the digit to a non-digit.
  if printf '%s\n' "$out" | grep -qE '(^|[^0-9])1 modules'; then
    fail "footer still says '1 modules': $out"
  fi
  printf '%s\n' "$out" | grep -qF "run one: mdoctor check -m <name>" || fail "check hint missing: $out"
  printf '%s\n' "$out" | grep -qF "run one: mdoctor clean -m <name>" || fail "clean hint missing: $out"
  printf '%s\n' "$out" | grep -qF "run it: mdoctor diagnose" || fail "diagnose hint missing: $out"
  printf '%s\n' "$out" | grep -qF "run one: mdoctor fix <target>" || fail "fix hint missing: $out"
  last="$(printf '%s\n' "$out" | tail -n 1)"
  case "$last" in
    *"check -m"*) fail "trailing line still hints check -m after every table: $last" ;;
  esac
}
