#!/usr/bin/env bats
#
# test_clean_failure_summary.bats
# Issues #261 and #262: one undeletable file must not hide the rest of a
# cleanup run.
#
#  #261  A deletion failure in one target never stops later targets or
#        modules; the run ends with a summary of each failed target and
#        its reason; the exit code is nonzero (the first failure) after
#        every module ran; caches of running apps are skipped and listed.
#  #262  rm's one-line-per-file errors become one counted line per
#        target; the per-file list stays in the log file and --debug;
#        Homebrew's cache is left to `brew cleanup` (no SYMLINK_BLOCKED).
#
# Hermetic: HOME sandbox, helpers/bin stubs (pgrep never sees real
# processes), private brew/xcrun stubs. Bash 3.2 compatible.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/platform.sh"

setup_file() {
  cd "$ROOT_DIR" || return 1
  export PATH="$ROOT_DIR/tests/helpers/bin:$PATH"
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  STUBBIN="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-failsum-bin.$(fixture_run_id).XXXXXX")"
  export STUBBIN
  fixture_trap_cleanup "$STUBBIN"
  local tool
  for tool in brew xcrun; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$STUBBIN/$tool"
    chmod +x "$STUBBIN/$tool"
  done
}

teardown_file() {
  rm -rf "${STUBBIN:-}"
}

setup() {
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-failsum.$(fixture_run_id).XXXXXX")"
  export TMPHOME
  mkdir -p "$TMPHOME/.config/mdoctor"
  printf '# empty whitelist for test\n' >"$TMPHOME/.config/mdoctor/cleanup_whitelist"
}

teardown() {
  if [ -d "${TMPHOME:-}" ]; then
    chmod -R u+rwx "$TMPHOME" 2>/dev/null || true
    rm -rf "$TMPHOME"
  fi
}

_skip_if_root() {
  if [ "$(id -u)" -eq 0 ]; then
    skip "root bypasses mode checks — the permission poison cannot fail"
  fi
}

# _cache_dir — this platform's user cache dir inside the sandbox.
_cache_dir() {
  HOME="$TMPHOME" bash -c 'source lib/platform.sh; platform_cache_dir'
}

# _poison DIR N — DIR/locked/sub holds N files and cannot be emptied.
_poison() {
  local dir="$1" n="$2" i=1
  mkdir -p "$dir/locked/sub"
  while [ "$i" -le "$n" ]; do
    echo data >"$dir/locked/sub/f$i"
    i=$((i + 1))
  done
  chmod 555 "$dir/locked/sub"
}

# _trash_symlink — a dangling symlink in this platform's Trash
# (SYMLINK_BLOCKED).
_trash_symlink() {
  local trash
  trash="$(HOME="$TMPHOME" bash -c 'source lib/platform.sh; platform_trash_dir')"
  mkdir -p "$trash"
  # Dangling, so it resolves to itself and stays a symlink.
  ln -s "$trash/missing-target" "$trash/link"
}

# _safety_shell SCRIPT — run SCRIPT in force mode with the safety libs.
_safety_shell() {
  HOME="$TMPHOME" LOGFILE="$TMPHOME/run.log" bash -c '
    set -uo pipefail
    source lib/constants.sh; source lib/context.sh; source lib/platform.sh
    source lib/common.sh; source lib/logging.sh; source lib/safety.sh
    DRY_RUN=false
    '"$1"
}

@test "per-file rm errors print one counted line per target (#262)" {
  _skip_if_root
  local cache
  cache="$(_cache_dir)"
  _poison "$cache" 7
  mkdir -p "$cache/locked2"; echo x >"$cache/locked2/a"; chmod 555 "$cache/locked2"
  run _safety_shell "safety_ledger_reset; safe_remove_children '$cache'"
  [ "$status" -eq 24 ] || fail "expected rc 24 (PERMISSION_DENIED), got $status: $output"
  # One aggregated line for the whole target, with count, reason, entries.
  local n
  n="$(printf '%s\n' "$output" | grep -c 'ERROR:PERMISSION_DENIED')"
  [ "$n" -eq 1 ] || fail "expected 1 aggregated error line, got $n: $output"
  printf '%s\n' "$output" | grep -q "file(s) not removed in $cache: permission denied (2 entries" \
    || fail "missing aggregated line: $output"
  # The hint prints once, and no raw rm line reaches the console.
  n="$(printf '%s\n' "$output" | grep -c 'HINT:PERMISSION_DENIED')"
  [ "$n" -eq 1 ] || fail "expected the hint once, got $n"
  if printf '%s\n' "$output" | grep -q '^rm: '; then
    fail "raw rm output reached the console: $output"
  fi
}

@test "the per-file list stays in the log file and on --debug (#262)" {
  _skip_if_root
  local cache
  cache="$(_cache_dir)"
  _poison "$cache" 3
  run _safety_shell "safe_remove_children '$cache'"
  grep -q "rm: .*locked/sub/f1.*Permission denied" "$TMPHOME/run.log" \
    || fail "per-file rm lines missing from the log file"
  chmod -R u+rwx "$cache"; rm -rf "$cache"; _poison "$cache" 3
  run env MDOCTOR_DEBUG=true bash -c "$(declare -f _safety_shell); _safety_shell \"safe_remove_children '$cache'\""
  printf '%s\n' "$output" | grep -q "rm: .*locked/sub/f1.*Permission denied" \
    || fail "per-file rm lines missing from --debug output: $output"
}

@test "caches of running apps are skipped and listed as skipped (#261)" {
  local cache
  cache="$(_cache_dir)"
  mkdir -p "$cache/claude-cli-nodejs" "$cache/stale-tool"
  echo x >"$cache/claude-cli-nodejs/a"; echo y >"$cache/stale-tool/b"
  run env MDOCTOR_STUB_PGREP_RUNNING=claude bash -c "$(declare -f _safety_shell); _safety_shell '
    source lib/disk.sh; mdoctor_context_init; DRY_RUN=false
    source cleanups/caches.sh
    safety_ledger_reset; clean_user_caches; echo rc=\$?; safety_print_run_summary'"
  printf '%s\n' "$output" | grep -q "rc=0" || fail "caches module failed: $output"
  [ -f "$cache/claude-cli-nodejs/a" ] || fail "running app's cache was deleted"
  [ ! -e "$cache/stale-tool" ] || fail "idle cache was not deleted"
  printf '%s\n' "$output" | grep -q "Skipping $cache/claude-cli-nodejs: claude is running" \
    || fail "missing skip line: $output"
  printf '%s\n' "$output" | grep -q "Skipped targets (1):" || fail "missing skip summary: $output"
}

@test "full clean --force: later modules run, summary lists the target, exit nonzero (#261)" {
  _skip_if_root
  local cache out="$TMPHOME/clean.out" rc=0
  cache="$(_cache_dir)"
  _poison "$cache/claude-cli-nodejs" 5
  mkdir -p "$cache/other"; echo x >"$cache/other/a"
  # A second, earlier failure with another code: trash (the first module)
  # holds a symlink -> SYMLINK_BLOCKED (23); later modules fail with other
  # codes (caches 24; on a macOS host crash_reports may add 22).
  _trash_symlink
  PATH="$STUBBIN:$PATH" MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" \
    ./cleanup.sh --force >"$out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "a failed target must make the run exit nonzero"
  [ ! -e "$cache/other" ] || fail "the sibling cache was not removed"
  # Every later module still ran.
  assert_contains "$out" "Cleaning old logs"
  assert_contains "$out" "Developer caches cleanup"
  # The end-of-run summary names the target and the reason.
  assert_contains "$out" "Failed targets ("
  grep -q "  - $cache — PERMISSION_DENIED: .*file(s) not removed: permission denied (claude-cli-nodejs)" "$out" \
    || fail "summary does not list the failed target: $(cat "$out")"
  assert_contains "$out" "Cleanup finished with errors from one or more modules (trash, caches"
  assert_contains "$out" "first failure code 23: SYMLINK_BLOCKED"
  # The first failure (trash, 23) sets the exit code — not a later one.
  [ "$rc" -eq 23 ] || fail "expected exit 23 from the first failure, got $rc"
}

@test "clean -m caches --force prints the failure summary (#261)" {
  _skip_if_root
  local cache out="$TMPHOME/clean-m.out" rc=0
  cache="$(_cache_dir)"
  _poison "$cache" 2
  MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m caches >"$out" 2>&1 || rc=$?
  [ "$rc" -eq 24 ] || fail "expected exit 24, got $rc: $(cat "$out")"
  assert_contains "$out" "Failed targets (1):"
  assert_contains "$out" "Cleanup finished with errors: caches"
}

@test "dry run records no failures (#261)" {
  local cache out
  cache="$(_cache_dir)"
  mkdir -p "$cache/x"
  # stdout only: coverage tooling (kcov) writes noise to stderr.
  out="$(_safety_shell "DRY_RUN=true; safety_ledger_reset; safety_record_failure 24 '$cache/x' boom; safety_ledger_failure_count" 2>/dev/null)"
  [ "$out" = "0" ] || fail "dry run recorded a failure: $out"
}

@test "Homebrew cache is left to brew cleanup: no SYMLINK_BLOCKED (#262)" {
  local hb="$TMPHOME/Library/Caches/Homebrew"
  mkdir -p "$hb/downloads"
  echo pkg >"$hb/downloads/pkg.tar.gz"
  ln -s "$hb/downloads/pkg.tar.gz" "$hb/pkg--1.0.tar.gz"
  run env PATH="$STUBBIN:$PATH" bash -c "$(declare -f _safety_shell); _safety_shell '
    is_macos() { return 0; }
    source lib/disk.sh; mdoctor_context_init; DRY_RUN=false
    source cleanups/caches.sh; source cleanups/dev_caches.sh
    MDOCTOR_DOCKER_SAFE_PRUNE=false
    _caches_skip_entry \"$hb\" && echo caches-kept
    clean_dev_caches; echo rc=\$?'"
  printf '%s\n' "$output" | grep -q "caches-kept" || fail "caches module would delete Homebrew: $output"
  printf '%s\n' "$output" | grep -q "Homebrew cache: left to brew cleanup" || fail "missing brew-owned line: $output"
  if printf '%s\n' "$output" | grep -q "SYMLINK_BLOCKED"; then
    fail "Homebrew symlinks still reported: $output"
  fi
  [ -L "$hb/pkg--1.0.tar.gz" ] || fail "Homebrew symlink was touched"
}

@test "clean -i --force: one summary across modules, first failure's exit code (#261)" {
  _skip_if_root
  local cache out="$TMPHOME/clean-i.out" rc=0 idx_trash idx_caches
  cache="$(_cache_dir)"
  _poison "$cache" 2
  # trash runs second and fails with another code (SYMLINK_BLOCKED = 23).
  _trash_symlink
  # Module numbers differ per platform: read them off the picker.
  printf '\n' | HOME="$TMPHOME" ./mdoctor clean -i >"$TMPHOME/menu.out" 2>&1 || true
  idx_trash="$(sed -n 's/^ *\[\([0-9]*\)\] trash .*/\1/p' "$TMPHOME/menu.out")"
  idx_caches="$(sed -n 's/^ *\[\([0-9]*\)\] caches .*/\1/p' "$TMPHOME/menu.out")"
  [ -n "$idx_trash" ] && [ -n "$idx_caches" ] || fail "picker indices not found: $(cat "$TMPHOME/menu.out")"
  printf '%s,%s\n' "$idx_caches" "$idx_trash" | MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" \
    ./mdoctor clean -i --force >"$out" 2>&1 || rc=$?
  # caches failed first (24); trash's later 23 must not overwrite it.
  [ "$rc" -eq 24 ] || fail "expected exit 24, got $rc: $(cat "$out")"
  # The module after the failing one still ran, and one summary printed.
  assert_contains "$out" "Running cleanup module: trash"
  local n
  n="$(grep -c 'Failed targets (' "$out")"
  [ "$n" -eq 1 ] || fail "expected one summary, got $n: $(cat "$out")"
  assert_contains "$out" "Failed targets (2):"
  assert_contains "$out" "Interactive cleanup finished with errors"
}
