#!/usr/bin/env bats
#
# Regression test for issue #288:
#   clean-safety-10 — a configured INCLUDE_PATH root that does not exist is
#     named (with its scope file) instead of "No common project
#     directories found".
#   clean-safety-11 — the dev_caches node_modules summary says "would be
#     removed" in dry-run and pluralizes directory/directories.
#   clean-safety-8 — the report-only downloads module lists each large
#     file with its size, a total, an explicit empty state, and says when
#     --force has no effect.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT TMPROOT
  # Home-scoped fixture root: deletions are only allowed under real
  # cache/home roots, never under the system temp dir.
  TMPROOT="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-polish.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPROOT"
}

teardown_file() {
  rm -rf "$TMPROOT"
}

setup() {
  cd "$ROOT_DIR" || return 1
  H="$TMPROOT/home-$BATS_TEST_NUMBER"
  mkdir -p "$H/.config/mdoctor" "$H/stubs"
  # dev_caches calls brew when it exists; keep a forced run hermetic.
  cp "$ROOT_DIR/tests/helpers/bin-macos/brew" "$H/stubs/brew"
  chmod +x "$H/stubs/brew"
  export PATH="$H/stubs:$ROOT_DIR/tests/helpers/bin:$PATH"
  export MDOCTOR_CLEANUP_SCOPE_FILE="$H/.config/mdoctor/cleanup_scope.conf"
}

# _stale_node_modules DIR — an old node_modules with a little content.
_stale_node_modules() {
  mkdir -p "$1/node_modules/pkg"
  printf 'x%.0s' $(seq 1 2000) >"$1/node_modules/pkg/index.js"
  touch -t 202001010000 "$1/node_modules/pkg/index.js" "$1/node_modules/pkg" "$1/node_modules"
}

@test "dev_caches names a missing INCLUDE_PATH root and its scope file" {
  printf 'INCLUDE_PATH=~/does-not-exist\n' >"$MDOCTOR_CLEANUP_SCOPE_FILE"
  HOME="$H" ./mdoctor clean -m dev_caches </dev/null >"$H/scope.out" 2>&1
  assert_contains "$H/scope.out" "Scope INCLUDE_PATH ~/does-not-exist does not exist (from ~/.config/mdoctor/cleanup_scope.conf)"
  assert_not_contains "$H/scope.out" "No common project directories found"
}

@test "dev_caches does not report missing default candidates" {
  : >"$MDOCTOR_CLEANUP_SCOPE_FILE"
  HOME="$H" ./mdoctor clean -m dev_caches </dev/null >"$H/default.out" 2>&1
  assert_not_contains "$H/default.out" "Scope INCLUDE_PATH"
}

@test "dev_caches node_modules summary: would be removed in dry-run, singular for one" {
  printf 'INCLUDE_PATH=~/proj\n' >"$MDOCTOR_CLEANUP_SCOPE_FILE"
  _stale_node_modules "$H/proj/app"
  HOME="$H" ./mdoctor clean -m dev_caches </dev/null >"$H/nm_dry.out" 2>&1
  assert_contains "$H/nm_dry.out" "Stale node_modules that would be removed: 1 directory,"
  assert_not_contains "$H/nm_dry.out" "node_modules cleaned"
  [ -d "$H/proj/app/node_modules" ] || fail "dry-run removed node_modules"

  _stale_node_modules "$H/proj/web"
  HOME="$H" ./mdoctor clean -m dev_caches --force --yes </dev/null >"$H/nm_force.out" 2>&1
  assert_contains "$H/nm_force.out" "Stale node_modules removed: 2 directories,"
}

@test "dev_caches node_modules preview pluralizes dir/dirs in the force pre-flight" {
  printf 'INCLUDE_PATH=~/proj\n' >"$MDOCTOR_CLEANUP_SCOPE_FILE"
  mkdir -p "$H/proj"
  # Refuse at the confirmation gate: the pre-flight prints, nothing runs.
  # env -u keeps an inherited MDOCTOR_ASSUME_YES from bypassing the gate.
  env -u MDOCTOR_ASSUME_YES HOME="$H" ./mdoctor clean --force -m dev_caches </dev/null >"$H/nm_preview0.out" 2>&1 || true
  assert_contains "$H/nm_preview0.out" "Stale node_modules (>"
  assert_contains "$H/nm_preview0.out" ": 0 dirs (~"

  _stale_node_modules "$H/proj/app"
  env -u MDOCTOR_ASSUME_YES HOME="$H" ./mdoctor clean --force -m dev_caches </dev/null >"$H/nm_preview1.out" 2>&1 || true
  assert_contains "$H/nm_preview1.out" ": 1 dir (~"
  assert_not_contains "$H/nm_preview1.out" "1 dirs"
  [ -d "$H/proj/app/node_modules" ] || fail "refused pre-flight removed node_modules"

  _stale_node_modules "$H/proj/web"
  env -u MDOCTOR_ASSUME_YES HOME="$H" ./mdoctor clean --force -m dev_caches </dev/null >"$H/nm_preview2.out" 2>&1 || true
  assert_contains "$H/nm_preview2.out" ": 2 dirs (~"
}

@test "downloads lists sizes, a total and says --force has no effect" {
  mkdir -p "$H/Downloads"
  # Sparse 600 MiB file: find -size and the listed size use its apparent
  # size, so it costs no disk.
  dd if=/dev/null of="$H/Downloads/x.iso" bs=1 count=0 seek=629145600 2>/dev/null
  touch -t 202001010000 "$H/Downloads/x.iso"
  HOME="$H" ./mdoctor clean -m downloads --force --yes </dev/null >"$H/dl.out" 2>&1
  assert_contains "$H/dl.out" "Note: --force has no effect: downloads is report-only."
  assert_contains "$H/dl.out" "600.00 MB  ~/Downloads/x.iso"
  assert_contains "$H/dl.out" "Total: 1 large file(s), 600.00 MB"
  [ -f "$H/Downloads/x.iso" ] || fail "report-only module removed a file"

  rm -f "$H/Downloads/x.iso"
  HOME="$H" ./mdoctor clean -m downloads </dev/null >"$H/dl_empty.out" 2>&1
  assert_contains "$H/dl_empty.out" "No large files (>500MB, older than 7d) found in ~/Downloads."
  assert_not_contains "$H/dl_empty.out" "has no effect"
}
