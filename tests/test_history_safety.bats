#!/usr/bin/env bats
# Task 3.4: history fields are validated before arithmetic; state files
# are created private (0700 dirs, 0600 files).

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/platform.sh"

# Portable file-mode query: GNU stat -c first (Linux, and macOS when
# coreutils is installed), BSD stat -f fallback. GNU stat -f means
# --filesystem, so -f must never be tried first.
file_mode() {
  stat -c "%a" "$1" 2>/dev/null || stat -f "%Lp" "$1" 2>/dev/null || echo ""
}

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TMPHOME CANARY
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-history.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPHOME"
  CANARY="$TMPHOME/mdoctor_canary_$$"
  rm -f "$CANARY"
}

teardown_file() {
  rm -rf "$TMPHOME"
}

@test "poisoned history score is rejected without arithmetic evaluation" {
  mkdir -p "$TMPHOME/.mdoctor/history"
  cat >"$TMPHOME/.mdoctor/history/20000101_000000.json" <<EOF
{"timestamp":"2000-01-01T00:00:00Z","score":a[\$(touch $CANARY)],"rating":"good","warnings":0,"failures":0}
EOF
  HOME="$TMPHOME" ./mdoctor history >"$TMPHOME/history.out" 2>"$TMPHOME/history.err" || true
  assert_file_not_exists "$CANARY"
  assert_contains "$TMPHOME/history.err" "invalid score"
}

@test "fresh state run creates private dirs and files" {
  rm -rf "$TMPHOME/.config" "$TMPHOME/.mdoctor"
  HOME="$TMPHOME" ./mdoctor clean -m trash >/dev/null 2>&1
  [ "$(file_mode "$TMPHOME/.config/mdoctor")" = "700" ] || fail "Expected 0700 on config dir, got: [$(file_mode "$TMPHOME/.config/mdoctor")] platform=${MDOCTOR_PLATFORM:-unset}"
  [ "$(file_mode "$TMPHOME/.config/mdoctor/operations.log")" = "600" ] || fail "Expected 0600 on operations log"
  [ "$(file_mode "$TMPHOME/.config/mdoctor/cleanup_scope.conf")" = "600" ] || fail "Expected 0600 on scope file"
  [ "$(file_mode "$TMPHOME/.config/mdoctor/cleanup_whitelist")" = "600" ] || fail "Expected 0600 on whitelist file"
}

@test "unreadable history entry is skipped, never retried forever" {
  # Task 4.7: before the fix, `|| continue` skipped the index increment
  # and the same entry was retried indefinitely.
  mkdir -p "$TMPHOME/.mdoctor/history"
  echo '{"timestamp":"2026-09-01T00:00:00Z","score":80,"rating":"Good","warnings":1,"failures":0}' >"$TMPHOME/.mdoctor/history/20260901_000000.json"
  echo '{"timestamp":"2026-09-02T00:00:00Z","score":85,"rating":"Good","warnings":0,"failures":0}' >"$TMPHOME/.mdoctor/history/20260902_000000.json"
  chmod 000 "$TMPHOME/.mdoctor/history/20260901_000000.json"
  local rc=0
  if command -v timeout >/dev/null 2>&1; then
    HOME="$TMPHOME" timeout 10 ./mdoctor history >"$TMPHOME/history2.out" 2>"$TMPHOME/history2.err" || rc=$?
  else
    HOME="$TMPHOME" ./mdoctor history >"$TMPHOME/history2.out" 2>"$TMPHOME/history2.err" || rc=$?
  fi
  [ "$rc" -eq 0 ] || fail "history hung or failed on an unreadable entry (rc=$rc)"
  chmod 644 "$TMPHOME/.mdoctor/history/20260901_000000.json"
}

@test "styled history footer counts only readable runs, skipped reported separately (#292 history-7)" {
  # Own HOME: TMPHOME is shared with the earlier tests in this file.
  local H292="$TMPHOME/h292home"
  mkdir -p "$H292/.mdoctor/history"
  local i
  for i in 1 2 3 4 5 6; do
    printf '{"timestamp":"2026-09-15T10:0%s:00Z","score":%s,"rating":"Good","warnings":1,"failures":0}\n' \
      "$i" "$((90 - i))" >"$H292/.mdoctor/history/20260915_10000${i}-1-${i}.json"
  done
  for i in 1 2 3; do
    echo 'not json {{{' >"$H292/.mdoctor/history/2026091${i}_99999${i}-9-9.json"
  done
  local loc rc=0 out
  loc="$(locale -a 2>/dev/null | grep -iE 'utf-?8' | head -n 1)"
  [ -n "$loc" ] || loc=C
  HOME="$H292" LC_ALL="$loc" TERM=xterm-256color FORCE_COLOR=1 COLUMNS=80 \
    ./mdoctor history >"$TMPHOME/h292.out" 2>"$TMPHOME/h292.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "history exited $rc: $(cat "$TMPHOME/h292.err")"
  out="$(sed 's/\x1b\[[0-9;]*m//g' "$TMPHOME/h292.out")"
  printf '%s\n' "$out" | grep -qF "6 of 6 runs (3 skipped)" || fail "footer not counting readable runs only: $out"
  if printf '%s\n' "$out" | grep -q "6 of 9"; then
    fail "footer still counts corrupt entries in the total: $out"
  fi
  [ "$(grep -c 'skipping history entry' "$TMPHOME/h292.err")" -eq 3 ] \
    || fail "expected 3 skip warnings on stderr: $(cat "$TMPHOME/h292.err")"
  # Plain (piped) output is unchanged: six tab-separated records.
  HOME="$H292" ./mdoctor history 2>/dev/null >"$TMPHOME/h292plain.out"
  [ "$(grep -c '^2026-09-15T' "$TMPHOME/h292plain.out")" -eq 6 ] \
    || fail "plain records changed: $(cat "$TMPHOME/h292plain.out")"
}

@test "history footer pluralises on the readable total and counts skipped outside the window (#292)" {
  # Issue #292 (history-8 regression): with a count limit the footer
  # pluralised on `shown` ("1 of 5 run") and tallied `skipped` only inside
  # the displayed window ("1 of 4 run" with 2 corrupt entries outside
  # it). It must pluralise on total - skipped and count skipped over ALL
  # files: "1 of 5 runs" and "1 of 2 runs (2 skipped)".
  local loc rc=0 out footer
  loc="$(locale -a 2>/dev/null | grep -iE 'utf-?8' | head -n 1)"
  [ -n "$loc" ] || loc=C

  # Five clean entries, count limit 1: "1 of 5 runs", not "1 of 5 run".
  local Hclean="$TMPHOME/h292clean"
  mkdir -p "$Hclean/.mdoctor/history"
  local i
  for i in 1 2 3 4 5; do
    printf '{"timestamp":"2026-09-16T10:0%s:00Z","score":%s,"rating":"Good","warnings":0,"failures":0}\n' \
      "$i" "$((80 + i))" >"$Hclean/.mdoctor/history/20260916_10000${i}-1-${i}.json"
  done
  HOME="$Hclean" LC_ALL="$loc" TERM=xterm-256color FORCE_COLOR=1 COLUMNS=80 \
    ./mdoctor history 1 >"$TMPHOME/h292c.out" 2>"$TMPHOME/h292c.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "history 1 exited $rc: $(cat "$TMPHOME/h292c.err")"
  out="$(sed 's/\x1b\[[0-9;]*m//g' "$TMPHOME/h292c.out")"
  footer="$(printf '%s\n' "$out" | grep -oE '[0-9]+ of [0-9]+ runs?( \([0-9]+ skipped\))?' | head -n 1)"
  [ "$footer" = "1 of 5 runs" ] || fail "expected footer '1 of 5 runs', got '$footer' in: $out"

  # Four entries, the two oldest corrupt (outside the shown window),
  # count limit 1: "1 of 2 runs (2 skipped)", not "1 of 4 run".
  local Hcorrupt="$TMPHOME/h292corrupt"
  mkdir -p "$Hcorrupt/.mdoctor/history"
  echo 'not json {{{' >"$Hcorrupt/.mdoctor/history/20260917_000001-9-9.json"
  printf '{"timestamp":"2026-09-17T00:00:02Z","score":"oops","rating":"Good","warnings":0,"failures":0}\n' \
    >"$Hcorrupt/.mdoctor/history/20260917_000002-9-9.json"
  printf '{"timestamp":"2026-09-17T00:00:03Z","score":83,"rating":"Good","warnings":0,"failures":0}\n' \
    >"$Hcorrupt/.mdoctor/history/20260917_000003-1-1.json"
  printf '{"timestamp":"2026-09-17T00:00:04Z","score":84,"rating":"Good","warnings":0,"failures":0}\n' \
    >"$Hcorrupt/.mdoctor/history/20260917_000004-1-1.json"
  HOME="$Hcorrupt" LC_ALL="$loc" TERM=xterm-256color FORCE_COLOR=1 COLUMNS=80 \
    ./mdoctor history 1 >"$TMPHOME/h292w.out" 2>"$TMPHOME/h292w.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "history 1 (corrupt) exited $rc: $(cat "$TMPHOME/h292w.err")"
  out="$(sed 's/\x1b\[[0-9;]*m//g' "$TMPHOME/h292w.out")"
  footer="$(printf '%s\n' "$out" | grep -oE '[0-9]+ of [0-9]+ runs?( \([0-9]+ skipped\))?' | head -n 1)"
  [ "$footer" = "1 of 2 runs (2 skipped)" ] \
    || fail "expected footer '1 of 2 runs (2 skipped)', got '$footer' in: $out"
  # The full view of the same history is unchanged.
  HOME="$Hcorrupt" LC_ALL="$loc" TERM=xterm-256color FORCE_COLOR=1 COLUMNS=80 \
    ./mdoctor history >"$TMPHOME/h292wf.out" 2>"$TMPHOME/h292wf.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "history (corrupt) exited $rc: $(cat "$TMPHOME/h292wf.err")"
  out="$(sed 's/\x1b\[[0-9;]*m//g' "$TMPHOME/h292wf.out")"
  footer="$(printf '%s\n' "$out" | grep -oE '[0-9]+ of [0-9]+ runs?( \([0-9]+ skipped\))?' | head -n 1)"
  [ "$footer" = "2 of 2 runs (2 skipped)" ] \
    || fail "full-view footer changed: expected '2 of 2 runs (2 skipped)', got '$footer' in: $out"
  # Plain (piped) windowed output still shows only the in-window record.
  HOME="$Hcorrupt" ./mdoctor history 1 2>/dev/null >"$TMPHOME/h292wp.out"
  [ "$(grep -c '^2026-09-17T' "$TMPHOME/h292wp.out")" -eq 1 ] \
    || fail "plain windowed records changed: $(cat "$TMPHOME/h292wp.out")"
}
