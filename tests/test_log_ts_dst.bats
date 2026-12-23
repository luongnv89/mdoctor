#!/usr/bin/env bats
#
# Regression tests for issue #256: the fork-free log timestamp re-reads
# the UTC offset when the epoch enters a new 15-minute UTC slot, so a run
# that spans a DST transition logs the new local time without a restart.
# `date` is stubbed: FAKE_EPOCH/FAKE_Z play the system clock and zone,
# SECONDS plays elapsed time, and each stub call is counted in a file.
# SECONDS is unset first: that strips its timer behavior for good, so it
# holds what a test assigns however long the test takes (issue #319).
# The stub answers only the seed's '+%s %z' form: bats-core calls `date`
# for its own timing on Bash 3.2 (no EPOCHREALTIME), which must stay real.

load 'helpers/assert'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/logging.sh"
unset SECONDS

# 2026-03-29 01:00:00 UTC (EU spring forward) and
# 2026-10-25 01:00:00 UTC (EU fall back) — both on a 900 s boundary.
SPRING=1774746000
FALL=1792890000

setup() {
  # log() appends to ${LOGFILE:-/tmp/cleanup.log}; keep it in the test dir.
  export LOGFILE="$BATS_TEST_TMPDIR/mdoctor.log"
  DATE_CALLS="$BATS_TEST_TMPDIR/date_calls"
  : > "$DATE_CALLS"
  _MDOCTOR_TS_SEED_EPOCH=""
  _MDOCTOR_TS_SEED_SECONDS=""
  _MDOCTOR_TS_SEED_SLOT=""
  _MDOCTOR_TS_OFFSET=""
  _MDOCTOR_TS_EPOCH=""
  _MDOCTOR_TS_FMT=""
  _MDOCTOR_TS_FMT_EPOCH=""
}

date() {
  if [ "$#" -ne 1 ] || [ "$1" != '+%s %z' ]; then
    command date "$@"
    return
  fi
  printf 'x\n' >> "$DATE_CALLS"
  printf '%s %s\n' "${FAKE_EPOCH-}" "${FAKE_Z-}"
}

date_calls() {
  wc -l < "$DATE_CALLS" | tr -d ' '
}

expect_ts_prefix() {
  local ts
  _mdoctor_ts ts
  case "$ts" in
    "$1"*) ;;
    *) fail "expected timestamp starting '$1', got '$ts'" ;;
  esac
}

@test "SECONDS is a plain variable here, not the live shell timer" {
  # The live timer coerces an assigned word to a number.
  SECONDS="stopped"
  [ "$SECONDS" = "stopped" ]
}

@test "spring forward: the first line after the transition uses the new offset" {
  FAKE_EPOCH=$((SPRING - 30)); FAKE_Z="+0100"; SECONDS=0
  expect_ts_prefix "2026-03-29 01:59:"
  [ "$(date_calls)" -eq 1 ]

  FAKE_EPOCH=$((SPRING + 20)); FAKE_Z="+0200"; SECONDS=50
  expect_ts_prefix "2026-03-29 03:00:"
  [ "$(date_calls)" -eq 2 ]
}

@test "fall back: the first line after the transition uses the new offset" {
  FAKE_EPOCH=$((FALL - 30)); FAKE_Z="+0200"; SECONDS=0
  expect_ts_prefix "2026-10-25 02:59:"

  FAKE_EPOCH=$((FALL + 20)); FAKE_Z="+0100"; SECONDS=50
  expect_ts_prefix "2026-10-25 02:00:"
  [ "$(date_calls)" -eq 2 ]
}

@test "calls inside one 15-minute slot do not re-exec date" {
  FAKE_EPOCH=$((SPRING + 5)); FAKE_Z="+0200"; SECONDS=0
  expect_ts_prefix "2026-03-29 03:00:"
  SECONDS=300
  expect_ts_prefix "2026-03-29 03:05:"
  SECONDS=600
  expect_ts_prefix "2026-03-29 03:10:"
  log "inside the slot" > /dev/null
  [ "$(date_calls)" -eq 1 ]
}

@test "a derived clock ahead of the real one re-seeds once, not on every call" {
  FAKE_EPOCH=$((SPRING - 30)); FAKE_Z="+0100"; SECONDS=0
  expect_ts_prefix "2026-03-29 01:59:"

  # Derived epoch is SPRING+10 but the real clock still reads SPRING-10.
  FAKE_EPOCH=$((SPRING - 10)); SECONDS=40
  expect_ts_prefix "2026-03-29 01:59:"
  [ "$(date_calls)" -eq 2 ]
  expect_ts_prefix "2026-03-29 01:59:"
  [ "$(date_calls)" -eq 2 ]

  # The real clock crosses: one more seed picks up the new offset.
  FAKE_EPOCH=$((SPRING + 20)); FAKE_Z="+0200"; SECONDS=70
  expect_ts_prefix "2026-03-29 03:00:"
  [ "$(date_calls)" -eq 3 ]
}

@test "a failed re-seed at the boundary keeps the old seed and retries next call" {
  FAKE_EPOCH=$((SPRING - 30)); FAKE_Z="+0100"; SECONDS=0
  expect_ts_prefix "2026-03-29 01:59:"

  # The boundary re-seed fails (unparsable date output).
  FAKE_EPOCH="garbage"; SECONDS=50
  _mdoctor_ts_epoch_now && fail "expected the failed seed to return 1"
  [ "$_MDOCTOR_TS_SEED_EPOCH" -eq $((SPRING - 30)) ]
  [ "$_MDOCTOR_TS_SEED_SECONDS" -eq 0 ]

  # Next call still sees a new slot, retries, and gets the new offset.
  FAKE_EPOCH=$((SPRING + 25)); FAKE_Z="+0200"; SECONDS=55
  expect_ts_prefix "2026-03-29 03:00:"
}
