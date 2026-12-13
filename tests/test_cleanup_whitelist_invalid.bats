#!/usr/bin/env bats
#
# Regression test for issue #288 (clean-safety-2, clean-safety-7):
#   a cleanup whitelist that exists but cannot be read (unreadable file,
#   a directory) fails closed. --force refuses to run before the
#   pre-flight with one clear error line (--yes cannot bypass it), no raw
#   bash error leaks, and a dry-run still previews with ONE warning. The
#   dry-run header names the whitelist file in effect and its entry count.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/platform.sh"

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TMPHOME TRASH_DIR STUBS
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-wlinvalid.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPHOME"
  TRASH_DIR="$TMPHOME/$(basename "$(platform_trash_dir)")"
  if is_linux; then
    TRASH_DIR="$TMPHOME/.local/share/Trash/files"
  fi
  mkdir -p "$TRASH_DIR" "$TMPHOME/.config/mdoctor" "$TMPHOME/wl-dir"
  # A full run reaches modules that call host package tools; keep it
  # hermetic should the gate ever let it through.
  STUBS="$TMPHOME/stubs"
  mkdir -p "$STUBS"
  cp "$ROOT_DIR/tests/helpers/bin-macos/brew" "$STUBS/brew"
  local tool
  for tool in xcrun pacman paccache yay paru; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$STUBS/$tool"
  done
  chmod +x "$STUBS"/*
  export PATH="$STUBS:$ROOT_DIR/tests/helpers/bin:$PATH"
}

teardown_file() {
  chmod -R u+rwx "$TMPHOME" 2>/dev/null || true
  rm -rf "$TMPHOME"
}

# _victim NAME — a fresh file in the sandbox trash; prints its path.
_victim() {
  local f="$TRASH_DIR/$1"
  echo "sample" >"$f"
  printf '%s\n' "$f"
}

# _unreadable_whitelist — a whitelist protecting the trash dir, mode 000.
_unreadable_whitelist() {
  local wl="$TMPHOME/wl-unreadable.txt"
  rm -f "$wl"
  printf '%s\n' "$TRASH_DIR" >"$wl"
  chmod 000 "$wl"
  printf '%s\n' "$wl"
}

@test "clean -m --force --yes refuses a whitelist that is a directory" {
  local victim rc=0 out="$TMPHOME/dir_force.out"
  victim="$(_victim dir_force.txt)"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/wl-dir" HOME="$TMPHOME" \
    ./mdoctor clean -m trash --force --yes </dev/null >"$out" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || { cat "$out"; fail "expected exit 1, got $rc"; }
  assert_contains "$out" "error: cleanup whitelist '$TMPHOME/wl-dir' is a directory"
  assert_contains "$out" "refusing --force"
  assert_not_contains "$out" "Is a directory"
  assert_not_contains "$out" "cannot create cleanup whitelist"
  assert_not_contains "$out" "Pre-flight Safety Summary"
  [ "$(grep -c 'cleanup whitelist' "$out")" -eq 1 ] || { cat "$out"; fail "expected one whitelist line"; }
  assert_file_exists "$victim"
}

@test "clean -m --force --yes refuses an unreadable whitelist" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "root reads mode-000 files; the directory case covers root"
  fi
  local victim wl rc=0 out="$TMPHOME/unreadable_force.out"
  victim="$(_victim unreadable_force.txt)"
  wl="$(_unreadable_whitelist)"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$wl" HOME="$TMPHOME" \
    ./mdoctor clean -m trash --force --yes </dev/null >"$out" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || { cat "$out"; fail "expected exit 1, got $rc"; }
  assert_contains "$out" "error: cleanup whitelist '$wl' is unreadable"
  assert_not_contains "$out" "treating it as empty"
  assert_file_exists "$victim"
}

@test "full clean --force with MDOCTOR_ASSUME_YES refuses an invalid whitelist before the pre-flight" {
  local victim rc=0 out="$TMPHOME/full_force.out"
  victim="$(_victim full_force.txt)"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/wl-dir" MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" \
    ./cleanup.sh --force </dev/null >"$out" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || { cat "$out"; fail "expected exit 1, got $rc"; }
  assert_contains "$out" "is a directory — fix it or unset MDOCTOR_CLEANUP_WHITELIST_FILE; refusing --force."
  assert_not_contains "$out" "Pre-flight Safety Summary"
  assert_not_contains "$out" "Is a directory"
  assert_file_exists "$victim"
}

@test "dry-run with an invalid whitelist previews with exactly one warning and names it in the header" {
  local victim rc=0 out="$TMPHOME/dir_dry.out"
  victim="$(_victim dir_dry.txt)"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/wl-dir" HOME="$TMPHOME" \
    ./mdoctor clean -m trash </dev/null >"$out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$out"; fail "dry-run exited $rc"; }
  [ "$(grep -c '^warning: cleanup whitelist' "$out")" -eq 1 ] || { cat "$out"; fail "expected exactly one warning"; }
  assert_contains "$out" "Whitelist file: $TMPHOME/wl-dir (is a directory)"
  assert_not_contains "$out" "Is a directory"
  assert_not_contains "$out" "cannot create cleanup whitelist"
  assert_file_exists "$victim"

  # The full engine's dry-run behaves the same.
  rc=0
  MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/wl-dir" HOME="$TMPHOME" \
    ./cleanup.sh </dev/null >"$TMPHOME/dir_dry_full.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TMPHOME/dir_dry_full.out"; fail "full dry-run exited $rc"; }
  [ "$(grep -c '^warning: cleanup whitelist' "$TMPHOME/dir_dry_full.out")" -eq 1 ] ||
    { cat "$TMPHOME/dir_dry_full.out"; fail "expected exactly one warning (full)"; }
  assert_contains "$TMPHOME/dir_dry_full.out" "Whitelist file: $TMPHOME/wl-dir (is a directory)"
}

@test "dry-run header shows the whitelist file and its entry count" {
  local wl="$TMPHOME/wl-two.txt" out="$TMPHOME/count_dry.out"
  printf '# comment\n~/a\n\n~/b\n' >"$wl"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$wl" HOME="$TMPHOME" \
    ./mdoctor clean -m trash </dev/null >"$out" 2>&1
  assert_contains "$out" "Whitelist file: $wl (2 entries)"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$wl" HOME="$TMPHOME" \
    ./cleanup.sh </dev/null >"$TMPHOME/count_dry_full.out" 2>&1
  assert_contains "$TMPHOME/count_dry_full.out" "Whitelist file: $wl (2 entries)"
}

@test "lazy whitelist load outside dry-run treats every path as protected when invalid" {
  local out="$TMPHOME/lazy.out" rc=0
  # Backstop for a caller that skipped the force gate: the verdict is the
  # same one the gate uses, and a deletion run never reads it as empty.
  MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/wl-dir" HOME="$TMPHOME" DRY_RUN=false \
    bash -c 'source lib/constants.sh; source lib/platform.sh; source lib/common.sh;
      source lib/safety.sh
      cleanup_whitelist_state; echo "state_rc=$?"
      is_whitelisted_cleanup_path "$HOME/.cache/anything"; echo "wl_rc=$?"
      cleanup_whitelist_has_descendant "$HOME/.cache" && echo parent-protected' \
    >"$out" 2>&1 || rc=$?
  assert_contains "$out" "is a directory"
  assert_contains "$out" "state_rc=1"
  assert_contains "$out" "wl_rc=0"
  assert_contains "$out" "parent-protected"
  assert_contains "$out" "treating every path as protected"
}

@test "an invalid whitelist is not cached as empty: a later non-dry-run in the same process protects every path" {
  local out="$TMPHOME/dry_then_force.out"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$TMPHOME/wl-dir" HOME="$TMPHOME" DRY_RUN=true \
    bash -c 'source lib/constants.sh; source lib/platform.sh; source lib/common.sh;
      source lib/safety.sh
      is_whitelisted_cleanup_path "$HOME/.cache/a"; echo "dry_rc=$?"
      is_whitelisted_cleanup_path "$HOME/.cache/b"; echo "dry2_rc=$?"
      DRY_RUN=false
      is_whitelisted_cleanup_path "$HOME/.cache/c"; echo "force_rc=$?"
      is_whitelisted_cleanup_path "$HOME/.cache/d"; echo "force2_rc=$?"' \
    >"$out" 2>&1 || true
  assert_contains "$out" "dry_rc=1"
  assert_contains "$out" "force_rc=0"
  assert_contains "$out" "force2_rc=0"
  [ "$(grep -c 'this preview ignores it' "$out")" -eq 1 ] || { cat "$out"; fail "expected one preview warning"; }
  [ "$(grep -c 'treating every path as protected' "$out")" -eq 1 ] || { cat "$out"; fail "expected one protect warning"; }
}

@test "--force refuses a whitelist whose grandparent directory is not searchable" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "root searches mode-000 directories"
  fi
  local victim rc=0 cfg="$TMPHOME/cfg-locked" out="$TMPHOME/grandparent_force.out"
  victim="$(_victim grandparent_force.txt)"
  mkdir -p "$cfg/mdoctor"
  chmod 000 "$cfg"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$cfg/mdoctor/wl" HOME="$TMPHOME" \
    ./mdoctor clean -m trash --force --yes </dev/null >"$out" 2>&1 || rc=$?
  chmod 700 "$cfg"
  [ "$rc" -eq 1 ] || { cat "$out"; fail "expected exit 1, got $rc"; }
  assert_contains "$out" "error: cleanup whitelist '$cfg/mdoctor/wl' cannot be checked"
  assert_contains "$out" "refusing --force"
  assert_file_exists "$victim"
}

@test "an absent whitelist under read-only (0500) directories is still treated as empty" {
  local ro="$TMPHOME/cfg-ro" out="$TMPHOME/ro_state.out"
  mkdir -p "$ro/mdoctor"
  chmod 500 "$ro/mdoctor" "$ro"
  MDOCTOR_CLEANUP_WHITELIST_FILE="$ro/mdoctor/missing/wl" \
    bash -c 'source lib/constants.sh; source lib/platform.sh; source lib/common.sh;
      source lib/safety.sh
      cleanup_whitelist_state; echo "state_rc=$?"' >"$out" 2>&1 || true
  chmod 700 "$ro" "$ro/mdoctor"
  assert_contains "$out" "state_rc=0"
}
