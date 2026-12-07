#!/usr/bin/env bats
#
# Regression test for issue #263:
#   dry-run printed "Estimated space that COULD be freed: 0 KB" while the
#   --force pre-flight estimated a real size for the same targets, and the
#   forced footer labelled its df before/after delta as an "estimate".
#   - A dry-run reports the pre-flight estimate (non-zero when it lists
#     targets), on the full run and on the single-module path.
#   - Dry-run and the --force pre-flight print the same figure for the
#     same targets.
#   - A forced run labels the df before/after delta as the actual space
#     freed, next to the pre-flight estimate.
# Each comparison runs the two modes in two identical copies of one
# fixture HOME, so the first run's own log files cannot skew the second.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/platform.sh"

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TMPROOT
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TMPROOT="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-freed.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPROOT"
}

teardown_file() {
  rm -rf "$TMPROOT"
}

# _make_home DIR — a sandbox HOME with ~2 MB in the trash and an empty
# whitelist; MB-scale so block rounding never decides the comparison.
_make_home() {
  local home="$1" trash
  trash="$home/$(basename "$(platform_trash_dir)")"
  if is_linux; then
    trash="$home/.local/share/Trash/files"
  fi
  mkdir -p "$trash" "$home/.config/mdoctor"
  printf '# empty\n' >"$home/.config/mdoctor/cleanup_whitelist"
  dd if=/dev/zero of="$trash/blob.bin" bs=1024 count=2048 2>/dev/null
}

# _twin_homes NAME — build one fixture, copy it, print "A B" paths.
_twin_homes() {
  local a="$TMPROOT/$1-a" b="$TMPROOT/$1-b"
  _make_home "$a"
  cp -R "$a" "$b"
  printf '%s %s\n' "$a" "$b"
}

# _value FILE LABEL — the "~<size>" figure following LABEL in FILE.
_value() {
  grep -o "$2 ~[0-9.]* [KMGT]*B" "$1" | head -1 | sed "s/^$2 //"
}

@test "full clean dry-run reports the same non-zero estimate as the force pre-flight" {
  local a b
  read -r a b <<EOF
$(_twin_homes full)
EOF
  HOME="$a" ./mdoctor clean >"$TMPROOT/full_dry.out" 2>&1
  MDOCTOR_PREFLIGHT_ONLY=true HOME="$b" ./mdoctor clean --force \
    >"$TMPROOT/full_pre.out" 2>&1 || true

  local dry pre
  dry="$(_value "$TMPROOT/full_dry.out" "COULD be freed:")"
  pre="$(_value "$TMPROOT/full_pre.out" "Estimated reclaim size:")"
  [ -n "$dry" ] || fail "dry-run printed no estimate: $(grep 'COULD be freed' "$TMPROOT/full_dry.out")"
  [ -n "$pre" ] || fail "pre-flight printed no estimate"
  case "$dry" in "~0 KB"|"~0 B") fail "dry-run estimate is zero ($dry)" ;; esac
  [ "$dry" = "$pre" ] || fail "dry-run '$dry' != pre-flight '$pre'"
}

@test "single-module dry-run reports the same non-zero estimate as the force pre-flight" {
  local a b
  read -r a b <<EOF
$(_twin_homes mod)
EOF
  HOME="$a" ./mdoctor clean -m trash >"$TMPROOT/mod_dry.out" 2>&1
  printf 'n\n' | HOME="$b" ./mdoctor clean -m trash --force \
    >"$TMPROOT/mod_pre.out" 2>&1 || true

  local dry pre
  dry="$(_value "$TMPROOT/mod_dry.out" "COULD be freed:")"
  pre="$(_value "$TMPROOT/mod_pre.out" "Estimated reclaim size:")"
  [ -n "$dry" ] || fail "single-module dry-run printed no estimate"
  [ -n "$pre" ] || fail "single-module pre-flight printed no estimate"
  case "$dry" in "~0 KB"|"~0 B") fail "dry-run estimate is zero ($dry)" ;; esac
  [ "$dry" = "$pre" ] || fail "dry-run '$dry' != pre-flight '$pre'"
  # The existing dry-run terminator stays (issue #106).
  assert_contains "$TMPROOT/mod_dry.out" "Nothing was deleted"
}

@test "forced runs label the df before/after delta as actual space freed" {
  local a b
  read -r a b <<EOF
$(_twin_homes force)
EOF
  MDOCTOR_ASSUME_YES=true HOME="$a" ./mdoctor clean --force -m trash \
    >"$TMPROOT/mod_force.out" 2>&1
  assert_contains "$TMPROOT/mod_force.out" "Actual space freed (df before/after):"
  assert_contains "$TMPROOT/mod_force.out" "pre-flight estimate: ~"
  assert_not_contains "$TMPROOT/mod_force.out" "Estimated space freed"

  # A real full run reaches dev_caches, xcode and pacman, which call host
  # package tools; tests/run.sh stubs only docker/apt-get/sudo, so stub
  # the rest here to keep the run hermetic (same set as test_clean_mode_ux).
  local stubs="$TMPROOT/force-stubs" tool
  mkdir -p "$stubs"
  cp "$ROOT_DIR/tests/helpers/bin-macos/brew" "$stubs/brew"
  for tool in xcrun pacman paccache yay paru; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$stubs/$tool"
  done
  chmod +x "$stubs"/*
  MDOCTOR_ASSUME_YES=true PATH="$stubs:$PATH" HOME="$b" ./mdoctor clean --force \
    >"$TMPROOT/full_force.out" 2>&1 || true
  assert_contains "$TMPROOT/full_force.out" "Actual space freed (df before/after):"
  assert_contains "$TMPROOT/full_force.out" "pre-flight estimate: ~"
  assert_not_contains "$TMPROOT/full_force.out" "Estimated space freed"
}
