#!/usr/bin/env bats
#
# test_cli_commands.bats
# Task 7.3 (issue #68, F-TEST-005 part 3 of 4): the two untested CLI cmds.
#
# `mdoctor benchmark` and `mdoctor update` had neither exit-status nor
# output coverage. This lane pins both with exit status + content:
# benchmark runs against instant nslookup/curl stubs (disk + gzip real,
# <2s) and must exit 0 printing the summary units; update --help,
# bad-channel and URL-remote rejections assert status + message with
# zero network (all fail before any fetch).
# Bash 3.2 compatible.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  export PATH="$ROOT_DIR/tests/helpers/bin:$PATH"
  export TMPHOME
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-clicmds.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPHOME"
  mkdir -p "$TMPHOME/stubbin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMPHOME/stubbin/nslookup"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMPHOME/stubbin/curl"
  chmod +x "$TMPHOME/stubbin/nslookup" "$TMPHOME/stubbin/curl"
}

teardown_file() {
  rm -rf "$TMPHOME"
}

@test "benchmark exits 0 and prints the results summary with units" {
  local rc=0
  PATH="$TMPHOME/stubbin:$PATH" ./mdoctor benchmark >"$TMPHOME/bench.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "expected mdoctor benchmark exit 0, got $rc"
  assert_contains "$TMPHOME/bench.out" "System Benchmark"
  assert_contains "$TMPHOME/bench.out" "MB/s"
}

@test "update --help exits 0 with usage" {
  local rc=0
  ./mdoctor update --help >"$TMPHOME/update-help.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "expected update --help exit 0, got $rc"
  assert_contains "$TMPHOME/update-help.out" "Usage: mdoctor update"
}

@test "update rejects bad channel and URL remote before any fetch" {
  local rc=0
  ./mdoctor update --channel bogus >"$TMPHOME/update-bad.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected non-zero exit for bad channel"
  assert_contains "$TMPHOME/update-bad.out" "Unsupported update channel"
  rc=0
  MDOCTOR_UPDATE_REMOTE="https://example.com/x.git" ./mdoctor update --check >"$TMPHOME/update-url.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected non-zero exit for URL remote"
  assert_contains "$TMPHOME/update-url.out" "not a URL"
}

@test "update rejects a non-name remote whatever .git is: file, directory or absent (#314)" {
  local root="$TMPHOME/checkout" kind remote rc
  mkdir -p "$root"
  cp mdoctor "$root/"
  cp -R lib "$root/"
  for kind in file dir absent; do
    rm -rf "$root/.git"
    case "$kind" in
      file) echo "gitdir: $TMPHOME/elsewhere" >"$root/.git" ;;
      dir) mkdir "$root/.git" ;;
    esac
    for remote in "https://example.com/x.git" "git@example.com:x.git" "../x"; do
      rc=0
      MDOCTOR_UPDATE_REMOTE="$remote" "$root/mdoctor" update --check >"$TMPHOME/kind.out" 2>&1 || rc=$?
      [ "$rc" -ne 0 ] || fail "expected non-zero exit for '$remote' (.git: $kind)"
      assert_contains "$TMPHOME/kind.out" "not a URL"
    done
  done
  # A valid remote name still needs a real checkout (.git is absent here).
  rc=0
  MDOCTOR_UPDATE_REMOTE=origin "$root/mdoctor" update --check >"$TMPHOME/kind.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected non-zero exit without a git checkout"
  assert_contains "$TMPHOME/kind.out" "requires a git checkout"
}

@test "plain benchmark summary: all value-row borders align (#292 diagnose-bench-12)" {
  local rc=0
  PATH="$TMPHOME/stubbin:$PATH" ./mdoctor benchmark >"$TMPHOME/bench292.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "benchmark exited $rc"
  local block widths n
  block="$(sed -n '/Results Summary/,/^$/p' "$TMPHOME/bench292.out" | sed 's/\x1b\[[0-9;]*m//g')"
  # Every data row carries exactly two │ borders, so equal byte length
  # == equal display width; the unit suffix must sit inside the cell.
  widths="$(printf '%s\n' "$block" | awk '/│/ { print length($0) }' | sort -u)"
  n="$(printf '%s\n' "$widths" | wc -l | tr -d ' ')"
  [ "$n" -eq 1 ] || fail "summary rows differ in width ($widths): $block"
  [ "$(printf '%s\n' "$block" | grep -c '│')" -ge 6 ] || fail "too few summary rows: $block"
  # Where the disk probe produced a number, the unit must sit inside the
  # padded cell (pre-fix the " MB/s" suffix pushed the right border out, so
  # the width check above already fails there). When the probe degrades to
  # N/A (e.g. the Bash 3.2 compat container) no MB/s row exists and the
  # alignment check above still covers the N/A rows.
  if printf '%s\n' "$block" | grep -qE '^  │ Disk (Write|Read) \([0-9]+MB\) +│ [0-9]'; then
    printf '%s\n' "$block" | grep -q "MB/s" || fail "numeric disk row lost its MB/s unit: $block"
  fi
}

@test "benchmark header risk wording agrees with the [LOW] modifies badge (#292 diagnose-bench-14)" {
  local rc=0
  PATH="$TMPHOME/stubbin:$PATH" FORCE_COLOR=1 COLUMNS=80 TERM=xterm-256color \
    ./mdoctor benchmark >"$TMPHOME/bench292s.out" 2>/dev/null || rc=$?
  [ "$rc" -eq 0 ] || fail "benchmark exited $rc"
  local out
  out="$(sed 's/\x1b\[[0-9;]*m//g' "$TMPHOME/bench292s.out")"
  printf '%s\n' "$out" | grep -q "modifies: writes a 256 MB scratch file, removed after" \
    || fail "styled header does not carry the modifies wording: $out"
  if printf '%s\n' "$out" | grep -q "read-only (a scratch file"; then
    fail "header still claims read-only: $out"
  fi
  ./mdoctor help 2>/dev/null | grep -qE "^  benchmark +\[LOW\] +modifies" \
    || fail "help row for benchmark is not [LOW] modifies"
}
