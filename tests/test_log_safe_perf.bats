#!/usr/bin/env bats
#
# Regression tests for issue #99 (Task 11.5):
#   cheapen log() and the per-file cost of safe_remove.
# - log() must produce the same "[YYYY-MM-DD HH:MM:SS] msg" line on
#   stdout and in LOGFILE — without forking `date`/`tee` per call
#   (Bash 3.2 has no printf '%(...)T', so the fork-free timestamp is
#   seeded once and derived via SECONDS + civil-from-days arithmetic).
# - _normalize_path/_canonical_path OUTVAR forms match their echo forms.
# - oplog_ensure_file work (dirname/mkdir) runs once per OPLOGFILE, not
#   on op_record's per-action path.
# - safe_find_delete dry-run semantics unchanged: every candidate logged
#   and op_recorded, nothing deleted.
# - log() CPU cost stays within 2x of a log-shaped calibration loop
#   (issue #272: CPU time, not wall clock, so a loaded runner does not
#   fail it; the legacy echo|tee -a pipeline was ~70x).

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/logging.sh"
source "$ROOT_DIR/lib/safety.sh"

setup_file() {
  cd "$ROOT_DIR" || return 1
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT TMPHOME
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-logperf.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPHOME"
  mkdir -p "$TMPHOME/.config/mdoctor" "$TMPHOME/.cache/perf"
  export HOME="$TMPHOME"
  export LOGFILE="$TMPHOME/mdoctor.log"
  export OPLOGFILE="$TMPHOME/.config/mdoctor/operations.log"
  export MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/.config/mdoctor/cleanup_whitelist"
  local i=0
  while [ "$i" -lt 20 ]; do
    : > "$TMPHOME/.cache/perf/f$i"
    i=$((i + 1))
  done
}

teardown_file() {
  rm -rf "$TMPHOME"
}

@test "log() writes the bracketed timestamp line to stdout and LOGFILE" {
  local out
  out="$(log "hello world")"
  case "$out" in
    \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\ [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\]\ hello\ world) ;;
    *) fail "bad log line: $out" ;;
  esac
  assert_contains "$LOGFILE" "] hello world"
}

@test "timestamp() agrees with the system clock (same-second sandwich)" {
  local before after ts
  before="$(date '+%Y-%m-%d %H:%M:%S')"
  ts="$(timestamp)"
  after="$(date '+%Y-%m-%d %H:%M:%S')"
  { [ "$ts" = "$before" ] || [ "$ts" = "$after" ]; } \
    || fail "timestamp '$ts' outside [$before .. $after]"
}

@test "log() needs no date/tee fork per call once seeded" {
  timestamp >/dev/null # seed this process before stubbing
  # Stubs run in a subshell: bats' own EXIT-trap timing calls `date` on
  # Bash 3.2 (no EPOCHREALTIME), so a `date(){ return 99; }` left defined
  # in the test shell kills the test before its TAP line prints.
  (
    date() { return 99; }
    tee() { return 99; }
    log "fork free line" >/dev/null
  ) || fail "log failed with stubbed date/tee"
  assert_contains "$LOGFILE" "] fork free line"
}

@test "oplog ensure work runs once per OPLOGFILE, not per action" {
  op_session_start "perf-test"
  local count_file="$TMPHOME/dirname.count"
  # Subshell-scoped stubs — see the "fork free" test for why `date` must
  # not stay stubbed in the test shell under Bash 3.2.
  (
    dirname() { echo x >>"$count_file"; command dirname "$@"; }
    mkdir() { return 99; }
    date() { return 99; }
    op_record "A" "t1"
    op_record "B" "t2"
    op_error "E" "t3"
    op_session_end "ok"
  )
  [ ! -f "$count_file" ] || fail "dirname ran on the per-action oplog path"
  # Note: assert_contains needles are grep regexes — avoid '[' ']'.
  assert_contains "$OPLOGFILE" "ACTION"
  assert_contains "$OPLOGFILE" "ERROR"
  assert_contains "$OPLOGFILE" "session end"
}

@test "oplog recreate keeps 0600 when the file is deleted mid-session" {
  op_session_start "del-test"
  rm -f "$OPLOGFILE"
  op_record "X" "t"
  [ -f "$OPLOGFILE" ] || fail "oplog not recreated after mid-session delete"
  local mode
  mode="$(stat -c '%a' "$OPLOGFILE" 2>/dev/null || stat -f '%Lp' "$OPLOGFILE" 2>/dev/null || echo "")"
  [ "$mode" = "600" ] || fail "recreated oplog mode '$mode', want 600"
  # Same when the whole directory vanished: ensure re-makes dir + file.
  rm -rf "$(dirname "$OPLOGFILE")"
  op_record "Y" "t"
  [ -f "$OPLOGFILE" ] || fail "oplog not recreated after dir delete"
  mode="$(stat -c '%a' "$OPLOGFILE" 2>/dev/null || stat -f '%Lp' "$OPLOGFILE" 2>/dev/null || echo "")"
  [ "$mode" = "600" ] || fail "recreated oplog mode '$mode' after dir delete, want 600"
}

@test "_normalize_path OUTVAR form matches the echo form" {
  local c v e
  for c in "/a//b" "/a/./b/" "/a/b/." "/" "////" "/a//./b//." "/a/" "" "/var/crash//x/"; do
    _normalize_path "$c" v
    e="$(_normalize_path "$c")"
    [ "$v" = "$e" ] || fail "normalize mismatch for '$c': var='$v' echo='$e'"
  done
}

@test "_canonical_path resolves links identically to realpath" {
  ln -s "$TMPHOME/.cache/perf/f1" "$TMPHOME/.cache/perf/link1"
  local got="" plain="" want_link want_plain
  _canonical_path "$TMPHOME/.cache/perf/link1" got
  _canonical_path "$TMPHOME/.cache/perf/f1" plain
  want_link="$(realpath "$TMPHOME/.cache/perf/link1" 2>/dev/null || readlink -f "$TMPHOME/.cache/perf/link1")"
  want_plain="$(realpath "$TMPHOME/.cache/perf/f1" 2>/dev/null || readlink -f "$TMPHOME/.cache/perf/f1")"
  [ -n "$got" ] || fail "empty canonical path for symlink"
  [ "$got" = "$want_link" ] || fail "canonical mismatch: '$got' vs '$want_link'"
  [ "$plain" = "$want_plain" ] || fail "link-free canonical mismatch: '$plain' vs '$want_plain'"
}

@test "safe_find_delete dry-run logs and records every candidate, deletes nothing" {
  export DRY_RUN=true
  safe_find_delete "$TMPHOME/.cache/perf" -type f >/dev/null || fail "safe_find_delete rc=$?"
  local remaining
  remaining="$(find "$TMPHOME/.cache/perf" -type f | wc -l | tr -d ' ')"
  [ "$remaining" = "20" ] || fail "dry-run deleted files ($remaining left)"
  assert_contains "$LOGFILE" "DRY RUN"
  assert_contains "$OPLOGFILE" "DRY_RUN_REMOVE"
}

@test "safe_remove dry-run validates, logs and records with stubbed coreutils" {
  export DRY_RUN=true
  timestamp >/dev/null
  op_session_start "stubbed" # performs the one-time oplog ensure
  # Subshell-scoped stubs — see the "fork free" test for why `date` must
  # not stay stubbed in the test shell under Bash 3.2.
  (
    date() { return 99; }
    tee() { return 99; }
    dirname() { return 99; }
    mkdir() { return 99; }
    safe_remove "$TMPHOME/.cache/perf/f0" >/dev/null
  ) || fail "safe_remove rc=$? with stubbed date/tee/dirname/mkdir"
  [ -f "$TMPHOME/.cache/perf/f0" ] || fail "dry-run removed f0"
  assert_contains "$LOGFILE" "DRY RUN"
  assert_contains "$OPLOGFILE" "DRY_RUN_REMOVE"
}

@test "log() CPU cost stays within 2x of a log-shaped calibration loop" {
  # Measures CPU time (the `times` builtin: self + children, user + sys),
  # not wall-clock time: a loaded host or slow CI runner stretches the wall
  # clock but barely moves the CPU a fork-free loop burns (issue #272).
  # log() is compared with _cal_log, a stand-in with log()'s shape and
  # none of its code: a timestamp helper and a writer helper called from
  # a wrapper, seed-delta arithmetic and tests, the line build, two
  # printfs and one append; same process, best of five interleaved
  # rounds. A bare printf+append loop is not a stable baseline: shell
  # function calls cost far more relative to the append syscall on
  # Linux than on macOS, so its unchanged-code ratio read ~1.7x on
  # macOS but 3.0-4.05x on Linux and under kcov. Measured ratio
  # (unchanged / 3x costlier log()): macOS bash 3.2 1.03-1.09 /
  # 2.87-3.19; macOS bash 5.3 1.03-1.09 / 3.06-3.37; bash:3.2 image
  # 1.18-1.24 / 3.56-3.64; ubuntu:24.04 bash 5.2 1.17-1.22 / 3.47-3.56;
  # kcov 1.16-1.18 / 3.40-3.54. The 2x limit sits ~60% above the worst
  # unchanged reading and ~30% below the lightest 3x regression; the
  # legacy echo|tee -a pipeline reads far beyond it (its forks land in
  # children time).
  # Timed in a plain bash child: the bats DEBUG trap would bill its own
  # per-statement overhead onto the measurement. LC_ALL=C: Bash 4+
  # prints `times` with the locale's decimal point (0m0,451s).
  local result best_cal best_log
  result="$(
    LC_ALL=C LOGFILE="$LOGFILE" REPO="$ROOT_DIR" TIMES_FILE="$TMPHOME/times.out" bash <<'BENCH'
source "$REPO/lib/logging.sh"
# cpu_us VAR: CPU microseconds this shell and its children used so far.
# `times >file` keeps it in this process — $(times) would time a subshell.
cpu_us() {
  local a b c d f m s int frac tot=0
  times >"$TIMES_FILE"
  { read -r a b; read -r c d; } <"$TIMES_FILE"
  for f in "$a" "$b" "$c" "$d"; do
    m="${f%%m*}"
    s="${f#*m}"
    s="${s%s}"
    int="${s%%.*}"
    frac="${s#*.}000000"
    frac="${frac:0:6}"
    tot=$((tot + m * 60000000 + int * 1000000 + 10#$frac))
  done
  printf -v "$1" '%s' "$tot"
}
# _cal_log: the shape of log() without lib/logging.sh code, so a regression
# in log() or its helpers cannot cancel out of the ratio.
_cal_seed=1000000000
_cal_seed_s=$SECONDS
_cal_fmt_epoch=""
_cal_fmt="2000-01-01 00:00:00"
_cal_ts() {
  local now=$((_cal_seed + SECONDS - _cal_seed_s))
  [ "$now" -ge "$_cal_seed" ] || return 1
  [ "$now" = "$_cal_fmt_epoch" ] || _cal_fmt_epoch=$now
  return 0
}
_cal_write() {
  [ -n "${_cal_failed-}" ] && return 0
  printf '%s\n' "${1-}" >>"$LOGFILE" 2>/dev/null && return 0
  _cal_failed=true
}
_cal_log() {
  local _ts line
  if _cal_ts; then _ts="$_cal_fmt"; else _ts="?"; fi
  line="[${_ts}] $*"
  printf '%s\n' "$line"
  _cal_write "$line"
}
timestamp >/dev/null # seed once, outside the timed loops
n=1000
best_cal=""
best_log=""
r=0
while [ "$r" -lt 5 ]; do
  cpu_us t0
  i=0
  while [ "$i" -lt "$n" ]; do
    _cal_log "bench $i" >/dev/null
    i=$((i + 1))
  done
  cpu_us t1
  i=0
  while [ "$i" -lt "$n" ]; do
    log "bench $i" >/dev/null
    i=$((i + 1))
  done
  cpu_us t2
  cal=$((t1 - t0))
  lg=$((t2 - t1))
  if [ -z "$best_cal" ] || [ "$cal" -lt "$best_cal" ]; then best_cal=$cal; fi
  if [ -z "$best_log" ] || [ "$lg" -lt "$best_log" ]; then best_log=$lg; fi
  r=$((r + 1))
done
echo "$best_cal $best_log"
BENCH
  )" || fail "timed run failed"
  best_cal="${result% *}"
  best_log="${result#* }"
  case "$best_cal$best_log" in
    '' | *[!0-9]*) fail "unparsable CPU times: '$result'" ;;
  esac
  # `times` reports milliseconds; a calibration loop under 5 ms would
  # make the ratio mostly rounding noise.
  [ "$best_cal" -ge 5000 ] || skip "CPU clock too coarse (calibration ${best_cal}us)"
  [ "$best_log" -lt $((best_cal * 2)) ] \
    || fail "log() x1000 used ${best_log}us CPU vs calibration ${best_cal}us (limit 2x)"
}
