#!/usr/bin/env bats
#
# test_swap_thrashing.bats
# Issue #255: macOS has no Linux-style CPU iowait, so check_swap_thrashing
# decides its macOS verdict from the measured memory-pressure level and
# swap use — no synthetic iowait figure is assigned or printed — while the
# Linux arm keeps its sampled-iowait verdict unchanged.
#
# Conventions: direct-source pattern of test_timeout_prefetch.bats. The
# platform is forced through MDOCTOR_PLATFORM (the variable is_macos /
# is_linux read, as in helpers/fixes_lane.bash) and both probes are
# stubbed after sourcing, so a cached host record can never leak in and
# every arm runs on any host (macOS, Linux CI, the bash:3.2 lane).

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TEST_TMP
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-swap-thrash.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"
}

teardown_file() {
  [ -n "${TEST_TMP:-}" ] && rm -rf "$TEST_TMP"
  return 0
}

# _load_stack — source the same lib stack doctor.sh loads, in order.
_load_stack() {
  source "$ROOT_DIR/lib/context.sh"
  mdoctor_context_init
  source "$ROOT_DIR/lib/platform.sh"
  source "$ROOT_DIR/lib/common.sh"
  source "$ROOT_DIR/lib/logging.sh"   # step()/status_* call md_append
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/perf_probes.sh"
}

# _run_thrash PLATFORM PRESSURE_RECORD SWAP_PCT — run check_swap_thrashing
# on the forced platform with a stubbed pressure record and pinned swap
# percent; output lands in $OUT, action arrays stay in this shell.
_run_thrash() {
  _load_stack
  source "$ROOT_DIR/checks/diagnose_performance.sh"
  ACTIONS=() ACTIONS_CRITICAL=() ACTIONS_WARNING=()
  export MDOCTOR_PLATFORM="$1"
  _STUB_PRESSURE_REC="$2"
  perf_probe_mem_pressure() { echo "$_STUB_PRESSURE_REC"; }
  if [ "$1" = "macos" ]; then
    perf_probe_swap() { echo "macos "; }
  else
    perf_probe_swap() { echo "linux 0 0"; }
  fi
  OUT="$TEST_TMP/${BATS_TEST_NUMBER}.out"
  DIAG_SWAP_PCT="$3" check_swap_thrashing >"$OUT" 2>&1
}

# --- macOS arm: verdict from pressure level + swap, no iowait --------

@test "macOS: critical pressure + heavy swap fails with the pressure level, no iowait" {
  _run_thrash macos "macos 4" 90
  assert_contains "$OUT" "SWAP THRASHING DETECTED: swap=90% memory pressure=critical"
  assert_not_contains "$OUT" "iowait"
  [ "${#ACTIONS_CRITICAL[@]}" -eq 1 ]
  [ "${#ACTIONS_WARNING[@]}" -eq 0 ]
}

@test "macOS: critical pressure at the thrash-swap boundary warns, does not fail" {
  _run_thrash macos "macos 4" 50
  assert_contains "$OUT" "Potential swap pressure: swap=50% memory pressure=critical"
  assert_not_contains "$OUT" "SWAP THRASHING"
  assert_not_contains "$OUT" "iowait"
  [ "${#ACTIONS_CRITICAL[@]}" -eq 0 ]
  [ "${#ACTIONS_WARNING[@]}" -eq 1 ]
}

@test "macOS: critical pressure + swap above the pressure band warns" {
  _run_thrash macos "macos 4" 25
  assert_contains "$OUT" "Potential swap pressure: swap=25% memory pressure=critical"
  assert_not_contains "$OUT" "iowait"
  [ "${#ACTIONS_WARNING[@]}" -eq 1 ]
}

@test "macOS: critical pressure at the pressure-swap boundary stays quiet" {
  _run_thrash macos "macos 4" 20
  assert_not_contains "$OUT" "SWAP THRASHING"
  assert_not_contains "$OUT" "Potential swap pressure"
  [ "${#ACTIONS[@]}" -eq 0 ]
}

@test "macOS: normal pressure + heavy swap warns with the normal level" {
  _run_thrash macos "macos 1" 40
  assert_contains "$OUT" "Potential swap pressure: swap=40% memory pressure=normal"
  assert_not_contains "$OUT" "iowait"
}

@test "macOS: normal pressure never fails, even at very high swap" {
  _run_thrash macos "macos 1" 95
  assert_contains "$OUT" "Potential swap pressure: swap=95% memory pressure=normal"
  assert_not_contains "$OUT" "SWAP THRASHING"
}

@test "macOS: elevated pressure + heavy swap warns with the elevated level" {
  _run_thrash macos "macos 2" 31
  assert_contains "$OUT" "Potential swap pressure: swap=31% memory pressure=elevated"
}

@test "macOS: normal pressure + light swap stays quiet" {
  _run_thrash macos "macos 1" 10
  assert_not_contains "$OUT" "SWAP THRASHING"
  assert_not_contains "$OUT" "Potential swap pressure"
  [ "${#ACTIONS[@]}" -eq 0 ]
}

@test "macOS: unreadable pressure is reported unknown and never counts as critical" {
  _run_thrash macos "macos " 90
  assert_contains "$OUT" "Potential swap pressure: swap=90% memory pressure=unknown"
  assert_not_contains "$OUT" "SWAP THRASHING"
  assert_not_contains "$OUT" "iowait"
}

# --- Linux arm: sampled-iowait verdict unchanged (AC3) -----------------

@test "Linux: heavy swap with zero iowait warns with the sampled iowait figure" {
  DIAG_LINUX_IOWAIT_PCT=0 _run_thrash linux "linux 50" 40
  assert_contains "$OUT" "Potential swap pressure: swap=40% iowait=0%"
  assert_not_contains "$OUT" "memory pressure"
}

@test "Linux: a critical macOS-shaped pressure record does not raise the verdict" {
  DIAG_LINUX_IOWAIT_PCT=0 _run_thrash linux "macos 4" 25
  assert_not_contains "$OUT" "SWAP THRASHING"
  assert_not_contains "$OUT" "Potential swap pressure"
  [ "${#ACTIONS[@]}" -eq 0 ]
}

@test "Linux: heavy swap + sampled iowait fails with the iowait figure" {
  DIAG_LINUX_IOWAIT_PCT=50 _run_thrash linux "linux 50" 90
  assert_contains "$OUT" "SWAP THRASHING DETECTED: swap=90% iowait=50%"
  [ "${#ACTIONS_CRITICAL[@]}" -eq 1 ]
}

# --- Linux arm: iowait alone is not swap pressure (#294) ---------------
# DIAG_LINUX_IOWAIT_PCT stands in for /proc/stat, so these run on any host.

@test "Linux: high iowait with low swap gives no swap verdict (#294)" {
  local io
  for io in 21 50 99; do
    DIAG_LINUX_IOWAIT_PCT="$io" _run_thrash linux "linux 50" 13
    assert_not_contains "$OUT" "SWAP THRASHING"
    assert_not_contains "$OUT" "Potential swap pressure"
    [ "${#ACTIONS[@]}" -eq 0 ]
  done
}

@test "Linux: swap above the pressure band + high iowait warns (#294)" {
  DIAG_LINUX_IOWAIT_PCT=21 _run_thrash linux "linux 50" 25
  assert_contains "$OUT" "Potential swap pressure: swap=25% iowait=21%"
  [ "${#ACTIONS_WARNING[@]}" -eq 1 ]
}

@test "Linux: swap at the pressure-swap boundary + high iowait stays quiet (#294)" {
  DIAG_LINUX_IOWAIT_PCT=21 _run_thrash linux "linux 50" 20
  assert_not_contains "$OUT" "Potential swap pressure"
  [ "${#ACTIONS[@]}" -eq 0 ]
}

@test "Linux: swap above the pressure band + iowait at the heavy-I/O boundary stays quiet (#294)" {
  DIAG_LINUX_IOWAIT_PCT=20 _run_thrash linux "linux 50" 25
  assert_not_contains "$OUT" "Potential swap pressure"
  [ "${#ACTIONS[@]}" -eq 0 ]
}

# _run_iowait_trio LOAD_REC — run the three iowait consumers
# (check_disk_iowait, check_swap_thrashing, check_cpu_io_contention) on
# forced Linux with a stubbed load record; actions accumulate across them.
_run_iowait_trio() {
  _load_stack
  source "$ROOT_DIR/checks/diagnose_performance.sh"
  ACTIONS=() ACTIONS_CRITICAL=() ACTIONS_WARNING=()
  export MDOCTOR_PLATFORM=linux
  _STUB_LOAD_REC="$1"
  perf_probe_load() { echo "$_STUB_LOAD_REC"; }
  perf_probe_swap() { echo "linux 0 0"; }
  OUT="$TEST_TMP/${BATS_TEST_NUMBER}.out"
  {
    check_disk_iowait
    check_swap_thrashing
    check_cpu_io_contention
  } >"$OUT" 2>&1
}

@test "Linux: elevated iowait alone yields one iowait finding and one action (#294)" {
  local io
  for io in 21 25; do
    DIAG_SWAP_PCT=13 DIAG_LINUX_IOWAIT_PCT="$io" _run_iowait_trio "0.10 8"
    assert_contains "$OUT" "Disk I/O wait: ${io}% — elevated"
    assert_not_contains "$OUT" "Potential swap pressure"
    assert_not_contains "$OUT" "I/O contention detected"
    [ "${#ACTIONS[@]}" -eq 1 ]
    [ "${#ACTIONS_WARNING[@]}" -eq 1 ]
  done
}

@test "Linux: high load + high iowait is still CPU+I/O contention (#294)" {
  DIAG_SWAP_PCT=13 DIAG_LINUX_IOWAIT_PCT=21 _run_iowait_trio "99.0 2"
  assert_contains "$OUT" "CPU+I/O contention: load=99.0 (2 cores), iowait=21%"
  assert_not_contains "$OUT" "Potential swap pressure"
}
