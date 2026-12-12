#!/usr/bin/env bats
#
# test_check_layout.bats
# The styled check view and the global output flags, end to end:
#   * piped output is plain — no escape codes, no frames, ASCII status words;
#   * FORCE_COLOR=1 styles a pipe (boxes + SGR); NO_COLOR / --no-color keep
#     the layout but drop every escape code; --json stays a clean document;
#   * COLUMNS bounds every styled line, and never changes plain output;
#   * the step counter counts check modules, not every registry type.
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
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-checklayout.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"
  mkdir -p "$TEST_TMP/home"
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
    MDOCTOR_UI_PLAIN JSON_ENABLED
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

@test "piped check: plain words, no escape codes, no frames" {
  out="$("$ROOT_DIR/mdoctor" check -m shell 2>/dev/null)" || true
  [ -n "$out" ] || fail "no output"
  _has_esc "$out" && fail "piped output carries ESC: $out"
  [[ "$out" != *"╭"* ]] || fail "frame in piped output: $out"
  [[ "$out" == *"➤ [1/1] "* ]] || fail "plain module heading missing: $out"
  [[ "$out" == *"Health score: "* ]] || fail "plain summary missing: $out"
  case "$out" in *"✅"*|*"ℹ️"*|*"⚠️"*|*"❌"*) fail "emoji marker in plain output: $out" ;; esac
}

@test "FORCE_COLOR=1 styles a pipe: header box, module rule, health box" {
  out="$(FORCE_COLOR=1 "$ROOT_DIR/mdoctor" check -m shell 2>/dev/null)" || true
  _has_esc "$out" || fail "FORCE_COLOR=1 produced no escape code: $out"
  plain="$(printf '%s\n' "$out" | _strip)"
  [[ "$plain" == *"╭─┐mdoctor check -m shell┌"* ]] || fail "header box missing: $plain"
  [[ "$plain" == *"─┐"*"┌"*"1/1 ─"* ]] || fail "module rule missing: $plain"
  [[ "$plain" == *"╭─┐health┌"* ]] || fail "health box missing: $plain"
  [[ "$plain" == *"/100"* ]] || fail "score missing: $plain"
}

@test "NO_COLOR and --no-color keep the layout but drop every escape code" {
  out="$(FORCE_COLOR=1 NO_COLOR=1 "$ROOT_DIR/mdoctor" check -m shell 2>/dev/null)" || true
  _has_esc "$out" && fail "NO_COLOR=1 still emitted ESC"
  [[ "$out" == *"╭─┐health┌"* ]] || fail "layout lost under NO_COLOR: $out"
  out="$(FORCE_COLOR=1 "$ROOT_DIR/mdoctor" --no-color check -m shell 2>/dev/null)" || true
  _has_esc "$out" && fail "--no-color before the command still emitted ESC"
  out="$(FORCE_COLOR=1 "$ROOT_DIR/mdoctor" check -m shell --no-color 2>/dev/null)" || true
  _has_esc "$out" && fail "--no-color after the command still emitted ESC"
  [[ "$out" == *"╭─┐health┌"* ]] || fail "--no-color broke the check run: $out"
}

@test "--no-color is accepted by option-less commands (list, info, version)" {
  run "$ROOT_DIR/mdoctor" list --no-color
  [ "$status" -eq 0 ] || fail "list --no-color exited $status: $output"
  run "$ROOT_DIR/mdoctor" --no-color version
  [ "$status" -eq 0 ] || fail "--no-color version exited $status: $output"
  [[ "$output" == "mdoctor "* ]] || fail "version output changed: $output"
}

@test "--json with FORCE_COLOR=1 is a clean document" {
  out="$(FORCE_COLOR=1 "$ROOT_DIR/mdoctor" check -m shell --json 2>/dev/null)" || true
  _has_esc "$out" && fail "--json carries ESC under FORCE_COLOR"
  [[ "$out" == "{"* ]] || fail "--json does not start with '{': $out"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$out" | python3 -m json.tool >/dev/null || fail "--json does not parse: $out"
  fi
}

@test "COLUMNS bounds styled lines at 80, 60, 40 and 24" {
  local w out max
  for w in 80 60 40 24; do
    out="$(FORCE_COLOR=1 COLUMNS=$w "$ROOT_DIR/mdoctor" check -m shell 2>/dev/null | _strip)" || true
    max="$(printf '%s\n' "$out" | _max_width)"
    [ "$max" -le "$w" ] || fail "COLUMNS=$w: widest line is $max: $out"
  done
}

@test "width never changes plain output" {
  a="$(COLUMNS=40 "$ROOT_DIR/mdoctor" check -m shell 2>/dev/null)" || true
  b="$(COLUMNS=200 "$ROOT_DIR/mdoctor" check -m shell 2>/dev/null)" || true
  [ "$a" = "$b" ] || fail "plain output differs between COLUMNS=40 and 200"
}

@test "full audit step counter uses the check-module count" {
  source "$ROOT_DIR/lib/platform.sh"
  source "$ROOT_DIR/lib/metadata.sh"
  source "$ROOT_DIR/lib/registry.sh"
  register_all_modules
  grep -q 'export STEP_TOTAL="$_REG_COUNT_CHECK"' "$ROOT_DIR/doctor.sh" \
    || fail "doctor.sh STEP_TOTAL is not the check-module count"
  [ "$_REG_COUNT_CHECK" -lt "$_MOD_COUNT" ] || fail "registry counts look wrong"
}

@test "styled help fits 40 and 24 columns; piped help stays plain" {
  local w c out max
  for w in 40 24; do
    for c in help "clean --help" "check --help" "fix --help"; do
      # shellcheck disable=SC2086
      out="$(FORCE_COLOR=1 COLUMNS=$w "$ROOT_DIR/mdoctor" $c 2>&1 | _strip)"
      max="$(printf '%s\n' "$out" | _max_width)"
      [ "$max" -le "$w" ] || fail "'$c' at COLUMNS=$w: widest line is $max: $out"
    done
  done
  out="$("$ROOT_DIR/mdoctor" help 2>&1)"
  _has_esc "$out" && fail "piped help carries ESC"
  [[ "$out" == *"--no-color"* ]] || fail "help does not document --no-color"
  [[ "$out" == *"FORCE_COLOR"* ]] || fail "help does not document FORCE_COLOR"
}
