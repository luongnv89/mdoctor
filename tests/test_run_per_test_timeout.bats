#!/usr/bin/env bats
#
# test_run_per_test_timeout.bats — issue #258
#
# tests/run.sh runs every test under bats' native BATS_TEST_TIMEOUT
# (MDOCTOR_TEST_TIMEOUT, default 420 s) and keeps `timeout` around each
# file (MDOCTOR_TEST_FILE_TIMEOUT) as the outer cap. These tests pin:
#
#   * a hanging test fails alone with "# timeout after Ns", naming it,
#     while the rest of its file still runs;
#   * an ordinary failing test does not wait out the timeout (the
#     bats-core #1206 shim in tests/helpers/bats_timeout.bash);
#   * the default, the override, and that run.sh's value beats an
#     inherited BATS_TEST_TIMEOUT; malformed values exit 2;
#   * the per-file cap still kills a hang in setup_file, which
#     BATS_TEST_TIMEOUT does not cover.
#
# Each case runs a copy of run.sh + helpers/ from a sandbox tree on
# generated fixture files, under env -i with its own fixture root and run
# id: the nested run's EXIT trap sweeps by run id, so inheriting the
# outer ids would delete this file's sandbox. Hangs are bounded
# (`sleep 30` per test, `sleep 15` in setup_file) and the timeouts that
# end them are 2 s.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-pertest-timeout.$(fixture_run_id).XXXXXX")"
  export TEST_TMP
  fixture_trap_cleanup "$TEST_TMP"

  SANDBOX="$TEST_TMP/repo"
  export SANDBOX
  mkdir -p "$SANDBOX/tests" "$TEST_TMP/home" "$TEST_TMP/fixtures"
  cp "$ROOT_DIR/tests/run.sh" "$SANDBOX/tests/run.sh"
  cp -R "$ROOT_DIR/tests/helpers" "$SANDBOX/tests/helpers"

  # The bats running this file, so the nested run never provisions.
  NESTED_BATS="$BATS_ROOT/bin/bats"
  [ -x "$NESTED_BATS" ] || NESTED_BATS="$(command -v bats)"
  export NESTED_BATS

  cat >"$SANDBOX/tests/fx_hang.bats" <<'EOF'
load 'helpers/assert'
@test "hangs past the timeout" {
  sleep 30
}
@test "passes after the hang" {
  true
}
EOF
  cat >"$SANDBOX/tests/fx_fail.bats" <<'EOF'
load 'helpers/assert'
@test "fails an ordinary assertion" {
  [ 1 -eq 2 ]
}
EOF
  cat >"$SANDBOX/tests/fx_probe.bats" <<'EOF'
@test "records BATS_TEST_TIMEOUT" {
  printf '%s\n' "$BATS_TEST_TIMEOUT" >"$PROBE_OUT"
}
EOF
  # The sleep's pid goes to HANG_PID_FILE so the test can kill it: BusyBox
  # timeout (the bash:3.2 image) signals only the bats pid, not its group,
  # so without the kill this sleep outlives the cap as an orphan.
  cat >"$SANDBOX/tests/fx_setup_file_hang.bats" <<'EOF'
setup_file() {
  sleep 15 &
  printf '%s\n' "$!" >"$HANG_PID_FILE"
  wait "$!"
}
@test "never reached" {
  true
}
EOF
}

teardown_file() {
  _kill_setup_file_hang
  rm -rf "$TEST_TMP"
}

# _kill_setup_file_hang — kill the fx_setup_file_hang sleep if it is still
# running. GNU timeout kills the whole process group, BusyBox timeout only
# the bats pid: the orphaned sleep (and the bats processes waiting on it)
# would otherwise keep this file's bats open until the sleep ends.
_kill_setup_file_hang() {
  local pid
  [ -s "$TEST_TMP/hang.pid" ] || return 0
  pid="$(cat "$TEST_TMP/hang.pid")"
  rm -f "$TEST_TMP/hang.pid"
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  kill "$pid" 2>/dev/null || true
}

# _nested [VAR=value ...] -- [run.sh args ...] — run the sandbox run.sh
# with only the given variables on top of a minimal environment. stdout
# lands in $TEST_TMP/out, stderr in $TEST_TMP/err, the exit code in
# $nested_rc. Files, not `run`, and fd 3 closed: an orphaned sleep
# holding a capture pipe (or bats' fd 3) would stall the test until it
# exits. That does not cover every fd the outer bats holds, so a fixture
# that can leave an orphan must also kill it (_kill_setup_file_hang).
_nested() {
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  [ $# -gt 0 ] && shift
  nested_rc=0
  env -i HOME="$TEST_TMP/home" PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" \
    MDOCTOR_FIXTURE_ROOT="$TEST_TMP/fixtures" \
    MDOCTOR_FIXTURE_RUN_ID="nested-$$" \
    MDOCTOR_BATS_BIN="$NESTED_BATS" \
    ${envs[@]+"${envs[@]}"} \
    bash "$SANDBOX/tests/run.sh" "$@" >"$TEST_TMP/out" 2>"$TEST_TMP/err" 3>&- \
    || nested_rc=$?
}

@test "a hanging test fails alone with '# timeout after Ns'" {
  local start=$SECONDS elapsed
  _nested MDOCTOR_TEST_TIMEOUT=2 -- "$SANDBOX/tests/fx_hang.bats"
  elapsed=$((SECONDS - start))

  [ "$nested_rc" -ne 0 ] || fail "run.sh exited 0 although a test hung"
  grep -Eq '^not ok 1 hangs past the timeout.*# timeout after 2 ?s' "$TEST_TMP/out" \
    || fail "hung test not reported as timed out: $(cat "$TEST_TMP/out")"
  grep -q '^ok 2 passes after the hang' "$TEST_TMP/out" \
    || fail "the test after the hang did not run: $(cat "$TEST_TMP/out")"
  [ "$elapsed" -lt 20 ] || fail "hang took ${elapsed}s, the 2s timeout did not end it"
}

@test "an ordinary failure does not wait out the timeout (bats-core #1206)" {
  local start=$SECONDS elapsed
  _nested MDOCTOR_TEST_TIMEOUT=8 -- "$SANDBOX/tests/fx_fail.bats"
  elapsed=$((SECONDS - start))

  [ "$nested_rc" -ne 0 ] || fail "run.sh exited 0 although a test failed"
  grep -q '^not ok 1 fails an ordinary assertion' "$TEST_TMP/out" \
    || fail "failing test not reported: $(cat "$TEST_TMP/out")"
  if grep -q 'timeout after' "$TEST_TMP/out"; then
    fail "an ordinary failure was reported as a timeout"
  fi
  [ "$elapsed" -lt 5 ] || fail "failing file took ${elapsed}s: it waited for the 8s countdown"
}

@test "run.sh exports 420 by default, over an inherited BATS_TEST_TIMEOUT" {
  _nested BATS_TEST_TIMEOUT=999 PROBE_OUT="$TEST_TMP/probe" -- "$SANDBOX/tests/fx_probe.bats"
  [ "$nested_rc" -eq 0 ] || fail "probe run failed: $(cat "$TEST_TMP/out" "$TEST_TMP/err")"
  [ "$(cat "$TEST_TMP/probe")" = "420" ] || fail "default BATS_TEST_TIMEOUT is '$(cat "$TEST_TMP/probe")', want 420"

  # An empty override falls back to the default, like MDOCTOR_TEST_FILE_TIMEOUT.
  _nested MDOCTOR_TEST_TIMEOUT= PROBE_OUT="$TEST_TMP/probe" -- "$SANDBOX/tests/fx_probe.bats"
  [ "$nested_rc" -eq 0 ] || fail "probe run failed: $(cat "$TEST_TMP/out" "$TEST_TMP/err")"
  [ "$(cat "$TEST_TMP/probe")" = "420" ] || fail "empty override gave '$(cat "$TEST_TMP/probe")', want 420"
}

@test "MDOCTOR_TEST_TIMEOUT overrides the per-test timeout" {
  _nested MDOCTOR_TEST_TIMEOUT=7 BATS_TEST_TIMEOUT=999 PROBE_OUT="$TEST_TMP/probe" -- "$SANDBOX/tests/fx_probe.bats"
  [ "$nested_rc" -eq 0 ] || fail "probe run failed: $(cat "$TEST_TMP/out" "$TEST_TMP/err")"
  [ "$(cat "$TEST_TMP/probe")" = "7" ] || fail "override gave '$(cat "$TEST_TMP/probe")', want 7"
}

@test "malformed MDOCTOR_TEST_TIMEOUT exits 2 with the expected-value message" {
  local value
  for value in abc 0 -5 1.5 10s 08 " 5"; do
    _nested MDOCTOR_TEST_TIMEOUT="$value" -- --list "$SANDBOX/tests/fx_probe.bats"
    [ "$nested_rc" -eq 2 ] || fail "MDOCTOR_TEST_TIMEOUT='$value' exited $nested_rc, want 2"
    grep -qF "Invalid MDOCTOR_TEST_TIMEOUT '$value' (expected a positive integer of seconds)" "$TEST_TMP/err" \
      || fail "no error message for '$value': $(cat "$TEST_TMP/err")"
    [ ! -s "$TEST_TMP/out" ] || fail "'$value' wrote to stdout: $(cat "$TEST_TMP/out")"
  done

  _nested MDOCTOR_TEST_TIMEOUT=1 -- --list "$SANDBOX/tests/fx_probe.bats"
  [ "$nested_rc" -eq 0 ] || fail "MDOCTOR_TEST_TIMEOUT=1 was rejected: $(cat "$TEST_TMP/err")"
}

@test "a per-test timeout at or above the file cap warns on stderr" {
  _nested MDOCTOR_TEST_TIMEOUT=600 MDOCTOR_TEST_FILE_TIMEOUT=600 -- --list "$SANDBOX/tests/fx_probe.bats"
  [ "$nested_rc" -eq 0 ] || fail "warning case exited $nested_rc"
  grep -q 'WARNING: MDOCTOR_TEST_TIMEOUT (600 s) >= MDOCTOR_TEST_FILE_TIMEOUT (600 s)' "$TEST_TMP/err" \
    || fail "no warning when the file cap fires first: $(cat "$TEST_TMP/err")"

  _nested MDOCTOR_TEST_TIMEOUT=599 MDOCTOR_TEST_FILE_TIMEOUT=600 -- --list "$SANDBOX/tests/fx_probe.bats"
  [ ! -s "$TEST_TMP/err" ] || fail "warned below the file cap: $(cat "$TEST_TMP/err")"

  # A duration suffix is valid for timeout(1) and is not compared.
  _nested MDOCTOR_TEST_FILE_TIMEOUT=10m -- --list "$SANDBOX/tests/fx_probe.bats"
  [ "$nested_rc" -eq 0 ] || fail "10m file timeout exited $nested_rc"
  [ ! -s "$TEST_TMP/err" ] || fail "10m file timeout printed: $(cat "$TEST_TMP/err")"
}

@test "the per-file cap still ends a hang in setup_file" {
  command -v timeout >/dev/null 2>&1 || skip "timeout(1) not installed: run.sh runs files uncapped"
  local start=$SECONDS elapsed
  _nested MDOCTOR_TEST_FILE_TIMEOUT=2 MDOCTOR_TEST_TIMEOUT=60 HANG_PID_FILE="$TEST_TMP/hang.pid" \
    -- "$SANDBOX/tests/fx_setup_file_hang.bats"
  elapsed=$((SECONDS - start))
  _kill_setup_file_hang

  [ "$nested_rc" -ne 0 ] || fail "run.sh exited 0 although setup_file hung"
  grep -q '(file failed with rc=' "$TEST_TMP/out" || fail "file not reported failed: $(cat "$TEST_TMP/out")"
  grep -q '1 file(s) failed' "$TEST_TMP/out" || fail "summary does not count the file: $(cat "$TEST_TMP/out")"
  [ "$elapsed" -lt 12 ] || fail "setup_file hang took ${elapsed}s, the 2s file cap did not end it"
}

@test "run.sh documents both timeouts and drops the stale no-per-test note" {
  assert_not_contains "$ROOT_DIR/tests/run.sh" "no native per-test timeout"
  assert_contains "$ROOT_DIR/tests/run.sh" 'export BATS_TEST_TIMEOUT='

  run "$ROOT_DIR/tests/run.sh" -h
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" >"$TEST_TMP/help.txt"
  assert_contains "$TEST_TMP/help.txt" "MDOCTOR_TEST_TIMEOUT "
  assert_contains "$TEST_TMP/help.txt" "MDOCTOR_TEST_FILE_TIMEOUT"
  assert_contains "$TEST_TMP/help.txt" "default 420"
}
