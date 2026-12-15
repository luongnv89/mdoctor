#!/usr/bin/env bats
# Issue #70: installer/uninstaller round trip, ported from the CI
# release-sanity inline block into a real test file so it runs locally
# (`./tests/run.sh tests/test_installer.bats`) and on every OS lane.
# Uses the same environment overrides as the old CI block
# (MDOCTOR_REPO_URL, MDOCTOR_INSTALL_DIR, MDOCTOR_BIN_DIR,
# MDOCTOR_BINARY_NAME, MDOCTOR_ASSUME_YES) with two harness-only
# additions: MDOCTOR_CHANNEL=main (hermetic — needs no release tags;
# the stable channel is covered by test_release_tags.bats) and
# MDOCTOR_SKIP_PLATFORM_CHECK=true (the documented CI/dev-only bypass
# for non-Debian-family hosts).

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TEST_TMP
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-inst.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"
  mkdir -p "$TEST_TMP/home"
  # The harness is non-tty: opt in like CI does (Task 4.2).
  export MDOCTOR_ASSUME_YES=true
  export MDOCTOR_SKIP_PLATFORM_CHECK=true
  export MDOCTOR_CHANNEL=main
}

teardown_file() {
  rm -rf "$TEST_TMP"
}

@test "fresh install creates the install dir and a working symlink" {
  _install_roundtrip "fresh"
  assert_dir_exists "$TEST_TMP/fresh/install"
  [ -L "$TEST_TMP/fresh/bin/mdoctor" ] || fail "expected a symlink at fresh/bin/mdoctor"
  [ "$(readlink "$TEST_TMP/fresh/bin/mdoctor")" = "$TEST_TMP/fresh/install/mdoctor" ] \
    || fail "symlink points elsewhere: $(readlink "$TEST_TMP/fresh/bin/mdoctor")"
  "$TEST_TMP/fresh/bin/mdoctor" version >"$TEST_TMP/fresh-version.out" 2>&1 \
    || fail "installed mdoctor version failed"
  "$TEST_TMP/fresh/bin/mdoctor" help >"$TEST_TMP/fresh-help.out" 2>&1 \
    || fail "installed mdoctor help failed"
}

@test "re-install over an existing install succeeds and keeps the symlink" {
  _install_roundtrip "reinst"
  mkdir -p "$TEST_TMP/reinst/bin"
  MDOCTOR_REPO_URL="$ROOT_DIR" \
  MDOCTOR_INSTALL_DIR="$TEST_TMP/reinst/install" \
  MDOCTOR_BIN_DIR="$TEST_TMP/reinst/bin" \
  MDOCTOR_BINARY_NAME="mdoctor" \
  HOME="$TEST_TMP/home" \
    ./install.sh >"$TEST_TMP/reinst-second.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/reinst-second.out"; fail "re-install over an existing install failed"; }
  [ "$(readlink "$TEST_TMP/reinst/bin/mdoctor")" = "$TEST_TMP/reinst/install/mdoctor" ] \
    || fail "re-install changed the symlink target"
  "$TEST_TMP/reinst/bin/mdoctor" version >"$TEST_TMP/reinst-version.out" 2>&1 \
    || fail "re-installed mdoctor version failed"
}

@test "re-install with channel main moves a tag-pinned checkout to branch main" {
  # Regression: the update path chose tag mode via describe --exact-match
  # and ignored the channel, so a main install sitting on a tag stayed
  # detached. A fixture upstream guarantees refs/heads/main exists.
  local up="$TEST_TMP/chmain/upstream" inst="$TEST_TMP/chmain/install" bin="$TEST_TMP/chmain/bin"
  mkdir -p "$bin"
  git clone -q "$ROOT_DIR" "$up" && git -C "$up" checkout -q -B main \
    || fail "fixture upstream setup failed"
  MDOCTOR_REPO_URL="$up" MDOCTOR_INSTALL_DIR="$inst" MDOCTOR_BIN_DIR="$bin" \
    HOME="$TEST_TMP/home" ./install.sh >"$TEST_TMP/chmain-first.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/chmain-first.out"; fail "first install failed"; }
  git -C "$inst" tag ut-pin && git -C "$inst" checkout -q --detach \
    || fail "could not pin the fixture install to a tag"
  MDOCTOR_REPO_URL="$up" MDOCTOR_INSTALL_DIR="$inst" MDOCTOR_BIN_DIR="$bin" \
    HOME="$TEST_TMP/home" ./install.sh --channel main >"$TEST_TMP/chmain-second.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/chmain-second.out"; fail "channel main re-install failed"; }
  assert_contains "$TEST_TMP/chmain-second.out" "Channel main"
  [ "$(git -C "$inst" symbolic-ref -q --short HEAD)" = "main" ] \
    || fail "re-install with channel main left HEAD off branch main"
}

@test "uninstall removes the install dir and the symlink" {
  _install_roundtrip "uninst"
  MDOCTOR_INSTALL_DIR="$TEST_TMP/uninst/install" \
  MDOCTOR_BIN_LINK="$TEST_TMP/uninst/bin/mdoctor" \
  HOME="$TEST_TMP/home" \
    ./uninstall.sh >"$TEST_TMP/uninst-uninstall.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/uninst-uninstall.out"; fail "uninstall.sh failed"; }
  assert_contains "$TEST_TMP/uninst-uninstall.out" "has been uninstalled"
  [ ! -e "$TEST_TMP/uninst/bin/mdoctor" ] || fail "expected the symlink to be removed"
  [ ! -e "$TEST_TMP/uninst/install" ] || fail "expected the install dir to be removed"
}

@test "uninstall of a broken symlink removes the link and the install dir" {
  mkdir -p "$TEST_TMP/broken/install/.git" "$TEST_TMP/broken/bin"
  cp "$ROOT_DIR/mdoctor" "$TEST_TMP/broken/install/mdoctor"
  ln -s "$TEST_TMP/broken/install/does-not-exist" "$TEST_TMP/broken/bin/mdoctor"
  [ -L "$TEST_TMP/broken/bin/mdoctor" ] || fail "fixture setup: expected a (broken) symlink"
  [ ! -e "$TEST_TMP/broken/bin/mdoctor" ] || fail "fixture setup: expected the symlink target to be missing"
  MDOCTOR_INSTALL_DIR="$TEST_TMP/broken/install" \
  MDOCTOR_BIN_LINK="$TEST_TMP/broken/bin/mdoctor" \
  HOME="$TEST_TMP/home" \
    ./uninstall.sh >"$TEST_TMP/broken-uninstall.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/broken-uninstall.out"; fail "uninstall of a broken symlink failed"; }
  [ ! -L "$TEST_TMP/broken/bin/mdoctor" ] || fail "expected the broken symlink to be removed"
  [ ! -e "$TEST_TMP/broken/install" ] || fail "expected the install dir to be removed"
}

@test "first screen presents read-only starters and marks 'fix all' with its risk" {
  local bin_dir="$TEST_TMP/firstscreen/bin"
  mkdir -p "$bin_dir"
  # PATH override puts the fresh symlink on PATH so the installer's
  # `command -v mdoctor` gate passes and the Get-started block prints —
  # hermetic: $bin_dir lives inside $TEST_TMP.
  MDOCTOR_REPO_URL="$ROOT_DIR" \
  MDOCTOR_INSTALL_DIR="$TEST_TMP/firstscreen/install" \
  MDOCTOR_BIN_DIR="$bin_dir" \
  MDOCTOR_BINARY_NAME="mdoctor" \
  HOME="$TEST_TMP/home" \
  PATH="${bin_dir}:${PATH}" \
    ./install.sh >"$TEST_TMP/firstscreen-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/firstscreen-install.out"; fail "install.sh failed (firstscreen)"; }
  assert_contains "$TEST_TMP/firstscreen-install.out" "Get started"
  # help, check and info are the read-only starting points.
  local cmd
  for cmd in help check info; do
    grep "mdoctor ${cmd}" "$TEST_TMP/firstscreen-install.out" | grep -q 'read-only' \
      || fail "'mdoctor ${cmd}' is not presented as read-only on the first screen"
  done
  # `fix all` may be omitted entirely; when listed it must carry its
  # risk marker: the fix command's own [SAFE] badge (dry-run only, #295).
  if grep -q 'fix all' "$TEST_TMP/firstscreen-install.out"; then
    grep 'fix all' "$TEST_TMP/firstscreen-install.out" | grep -q '\[SAFE\]' \
      || fail "'fix all' is listed without a risk marker on the first screen"
  fi
}

@test "installer never uses the old 'mac-doctor' product name" {
  [ "$(grep -c 'mac-doctor' "$ROOT_DIR/install.sh")" = "0" ] \
    || fail "install.sh still mentions 'mac-doctor'"
}

# _install_roundtrip STEM — fresh install per the old CI release-sanity
# recipe (same env overrides) into $TEST_TMP/<stem>/install with its
# symlink in $TEST_TMP/<stem>/bin. Fails the calling test on error.
_install_roundtrip() {
  local stem="$1"
  local install_dir="$TEST_TMP/${stem}/install"
  local bin_dir="$TEST_TMP/${stem}/bin"
  mkdir -p "$bin_dir"
  MDOCTOR_REPO_URL="$ROOT_DIR" \
  MDOCTOR_INSTALL_DIR="$install_dir" \
  MDOCTOR_BIN_DIR="$bin_dir" \
  MDOCTOR_BINARY_NAME="mdoctor" \
  HOME="$TEST_TMP/home" \
    ./install.sh >"$TEST_TMP/${stem}-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/${stem}-install.out"; fail "install.sh failed (${stem})"; }
}

# --- Issue #291 regression tests -------------------------------------------

@test "install.sh accepts the equals form --channel=<name>" {
  local rc=0
  MDOCTOR_SKIP_PLATFORM_CHECK=true bash ./install.sh --channel=bogus >"$TEST_TMP/eq.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected non-zero exit for a bogus channel"
  assert_contains "$TEST_TMP/eq.out" "Unknown channel 'bogus'"
  ! grep -q "Unknown option" "$TEST_TMP/eq.out" \
    || fail "--channel=<name> was not parsed as the channel option"
}

@test "install.sh accepts a valid channel in the equals form end-to-end" {
  # Positive counterpart of the bogus-channel test. MDOCTOR_CHANNEL=stable
  # deliberately contradicts the flag: the output can only say
  # "Channel main" when the equals-form value actually won over the env.
  local bin_dir="$TEST_TMP/eqpos/bin"
  mkdir -p "$bin_dir"
  MDOCTOR_CHANNEL=stable \
  MDOCTOR_REPO_URL="$ROOT_DIR" \
  MDOCTOR_INSTALL_DIR="$TEST_TMP/eqpos/install" \
  MDOCTOR_BIN_DIR="$bin_dir" \
  MDOCTOR_BINARY_NAME="mdoctor" \
  HOME="$TEST_TMP/home" \
    ./install.sh --channel=main >"$TEST_TMP/eqpos-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/eqpos-install.out"; fail "install.sh --channel=main failed"; }
  assert_contains "$TEST_TMP/eqpos-install.out" "Channel main"
  [ -d "$TEST_TMP/eqpos/install/.git" ] || fail "equals-form install did not produce a git checkout"
}

@test "post-install verify warns instead of printing success when the binary name is shadowed on PATH" {
  # A same-named executable earlier in PATH than the installer's bin dir:
  # the name resolves, but not to the just-installed symlink. Printing the
  # success/Get-started block here would teach commands that run the wrong
  # binary.
  local stem="shadow"
  local bin_dir="$TEST_TMP/${stem}/bin"
  local shadow_dir="$TEST_TMP/${stem}/shadowbin"
  mkdir -p "$bin_dir" "$shadow_dir"
  printf '#!/usr/bin/env bash\necho shadowed\n' >"$shadow_dir/ut-shadow"
  chmod +x "$shadow_dir/ut-shadow"
  MDOCTOR_REPO_URL="$ROOT_DIR" \
  MDOCTOR_INSTALL_DIR="$TEST_TMP/${stem}/install" \
  MDOCTOR_BIN_DIR="$bin_dir" \
  MDOCTOR_BINARY_NAME="ut-shadow" \
  HOME="$TEST_TMP/home" \
  PATH="${shadow_dir}:${bin_dir}:${PATH}" \
    ./install.sh >"$TEST_TMP/${stem}-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/${stem}-install.out"; fail "install.sh failed (shadow)"; }
  assert_contains "$TEST_TMP/${stem}-install.out" "shadows it on PATH"
  ! grep -q "installed successfully" "$TEST_TMP/${stem}-install.out" \
    || fail "success was printed although the binary name is shadowed"
  ! grep -q "Get started" "$TEST_TMP/${stem}-install.out" \
    || fail "Get-started instructions were printed for a shadowed binary name"
}

@test "install.sh --help documents MDOCTOR_ASSUME_YES and the MDOCTOR_BIN_DIR rules" {
  bash ./install.sh --help >"$TEST_TMP/help.out" 2>&1
  assert_contains "$TEST_TMP/help.out" "MDOCTOR_ASSUME_YES"
  grep -q "MDOCTOR_BIN_DIR" "$TEST_TMP/help.out" || fail "help omits MDOCTOR_BIN_DIR"
  grep -qi "existing directory ending in /bin" "$TEST_TMP/help.out" \
    || fail "help omits the existing-/bin rule for MDOCTOR_BIN_DIR"
}

@test "custom binary name is used in Get started and the post-install lookup" {
  local bin_dir="$TEST_TMP/custbin/bin"
  mkdir -p "$bin_dir"
  MDOCTOR_REPO_URL="$ROOT_DIR" \
  MDOCTOR_INSTALL_DIR="$TEST_TMP/custbin/install" \
  MDOCTOR_BIN_DIR="$bin_dir" \
  MDOCTOR_BINARY_NAME="ut-mdoc" \
  HOME="$TEST_TMP/home" \
  PATH="${bin_dir}:${PATH}" \
    ./install.sh >"$TEST_TMP/custbin-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/custbin-install.out"; fail "custom-name install failed"; }
  assert_contains "$TEST_TMP/custbin-install.out" "installed successfully"
  assert_contains "$TEST_TMP/custbin-install.out" "ut-mdoc help"
  ! grep -q "mdoctor help" "$TEST_TMP/custbin-install.out" \
    || fail "Get started still says 'mdoctor help' for a custom binary name"
  [ -L "$bin_dir/ut-mdoc" ] || fail "expected symlink ut-mdoc in the bin dir"
}

@test "re-install on a read-only bin dir prints the sudo notice at most once" {
  [ "$(id -u)" = 0 ] && skip "sudo path needs a non-root runner"
  local stem="sudonce"
  _install_roundtrip "$stem"
  local bin_dir="$TEST_TMP/${stem}/bin"
  # Hermetic fake sudo: a no-op that always succeeds, so the install reaches
  # both the replace and the create sudo paths without real privilege.
  local fakebin="$TEST_TMP/${stem}/fakebin"
  mkdir -p "$fakebin"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$fakebin/sudo"
  chmod +x "$fakebin/sudo"
  chmod 555 "$bin_dir"
  local rc=0
  MDOCTOR_REPO_URL="$ROOT_DIR" MDOCTOR_INSTALL_DIR="$TEST_TMP/${stem}/install" \
    MDOCTOR_BIN_DIR="$bin_dir" MDOCTOR_BINARY_NAME="mdoctor" \
    HOME="$TEST_TMP/home" PATH="$fakebin:$PATH" \
    ./install.sh >"$TEST_TMP/${stem}-second.out" 2>&1 || rc=$?
  chmod 755 "$bin_dir"
  [ "$rc" -eq 0 ] || { tail -n 20 "$TEST_TMP/${stem}-second.out"; fail "re-install failed"; }
  local n
  n="$(grep -c "Need sudo to write to" "$TEST_TMP/${stem}-second.out")"
  [ "$n" -eq 1 ] || fail "expected exactly one sudo notice on re-install, got $n"
}
