#!/usr/bin/env bats
# Issue #62 (Task 6.3, part 1 of the fixes/ test lane): the stub-PATH
# harness plus exact-command-sequence coverage for the five macOS-only fix
# modules — audio, disk, spotlight, timemachine, wifi.
#
# Every privileged command resolves to the recording sudo stub (records
# argv, refuses to run) and every macOS binary to tests/helpers/bin-macos,
# so the recorded sequences prove both what each module issues and that
# nothing real ever executed. Platform branches are forced per test
# (fix_lane_as_macos / fix_lane_as_linux), keeping the lane green on the
# macOS, Linux and Bash 3.2 CI lanes alike.
#
# Issue #63 (Task 6.4, part 2 of 2) extends the lane to the remaining five
# targets — apt, bluetooth, dns, permissions and homebrew — and adds the
# dry-run honour guard: every fixes/ module must execute zero
# state-changing commands while DRY_RUN=true, so an eleventh module with
# no dry-run support fails the suite.

load 'helpers/assert'
load 'helpers/fixture'
load 'helpers/fixes_lane'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR
source "$ROOT_DIR/lib/context.sh"
mdoctor_context_init

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

# Library environment + stub PATH load at file scope: bats runs setup_file
# in a separate process, so only exported variables survive into tests —
# function definitions do not. File-scope code re-runs in every test's
# own process, which is exactly what the lib functions need.
fix_lane_load_env
fix_lane_stub_path

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TEST_TMP
  # Home-scoped fixture root (issue #73), not $TMPDIR: on macOS TMPDIR is
  # /var/folders/... (canonicalized to /private/var/folders/...), which
  # is_protected_deletion_path blanket-protects — so a TMPDIR sandbox
  # could never be cleaned by safe_remove there and the force-mode
  # canaries would always survive. The shared fixture root lives under
  # $HOME, outside every protected prefix, so it stays cleanable.
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-fixes-lane.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"

  # --- Tool-less farm (issue #220): every host binary EXCEPT the fix
  # tools (brew, apt-get, resolvectl, systemd-resolve), so `command -v`
  # misses them deterministically on any host — the same pattern as the
  # resolver-free farm in test_numeric_validation.bats. ---
  mkdir -p "$TEST_TMP/farm-notool"
  local _d _f _b _need _p
  for _d in /usr/bin /bin /usr/sbin /sbin; do
    [ -d "$_d" ] || continue
    for _f in "$_d"/*; do
      [ -f "$_f" ] || continue
      _b="$(basename "$_f")"
      case "$_b" in
        brew|apt-get|resolvectl|systemd-resolve) continue ;;
      esac
      [ -e "$TEST_TMP/farm-notool/$_b" ] || ln -s "$_f" "$TEST_TMP/farm-notool/$_b"
    done
  done
  # Keep the farm executable on minimal images (bash/env/sh must exist).
  for _need in bash env sh; do
    if [ ! -e "$TEST_TMP/farm-notool/$_need" ]; then
      _p="$(command -v "$_need" 2>/dev/null || true)"
      [ -n "$_p" ] && ln -s "$_p" "$TEST_TMP/farm-notool/$_need"
    fi
  done
  export TOOLLESS_FARM="$TEST_TMP/farm-notool"

  # --- macOS stub dir WITHOUT brew (issue #220): the same recording
  # stubs as tests/helpers/bin-macos minus brew, plus the hermetic sudo
  # stub (never helpers/bin wholesale — it carries an apt-get stub that
  # must stay missing from these PATH layers). ---
  mkdir -p "$TEST_TMP/binmac-nobrew"
  for _f in "$ROOT_DIR"/tests/helpers/bin-macos/*; do
    _b="$(basename "$_f")"
    [ "$_b" = "brew" ] && continue
    ln -sf "$_f" "$TEST_TMP/binmac-nobrew/$_b"
  done
  ln -sf "$ROOT_DIR/tests/helpers/bin/sudo" "$TEST_TMP/binmac-nobrew/sudo"
  export BINMAC_NOBREW="$TEST_TMP/binmac-nobrew"
}

teardown_file() {
  rm -rf "$TEST_TMP"
}

setup() {
  export TEST_TMP
  local base="$TEST_TMP/$BATS_TEST_NUMBER"
  mkdir -p "$base"
  fix_lane_sandbox_home "$base"
  STUB_LOG="$base/stubs.log"
  export STUB_LOG
}

teardown() {
  unset MDOCTOR_STUB_LOG DRY_RUN
  unset MDOCTOR_STUB_TMUTIL_DESTOUT MDOCTOR_STUB_NETWORKSETUP_PORTS
  unset MDOCTOR_STUB_BREW_PREFIX
}

@test "fixes lane: harness resolves sudo and macOS binaries to recording stubs" {
  local resolved
  resolved="$(command -v sudo)"
  [ "$resolved" = "$ROOT_DIR/tests/helpers/bin/sudo" ] || fail "sudo resolves to $resolved, not the recording stub"
  resolved="$(command -v networksetup)"
  [ "$resolved" = "$ROOT_DIR/tests/helpers/bin-macos/networksetup" ] || fail "networksetup resolves to $resolved"
  resolved="$(command -v tmutil)"
  [ "$resolved" = "$ROOT_DIR/tests/helpers/bin-macos/tmutil" ] || fail "tmutil resolves to $resolved"
}

@test "fixes lane: sandbox-home guard refuses empty, all-slash and root bases" {
  local rc=0 out
  out="$(fix_lane_sandbox_home "" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "empty base accepted (rc=$rc)"
  echo "$out" | grep -q "non-empty BASE_DIR required" || fail "wrong refusal for empty base: $out"
  rc=0
  out="$(fix_lane_sandbox_home "/" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "root base accepted (rc=$rc)"
  rc=0
  out="$(fix_lane_sandbox_home "//" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "'//' base accepted (rc=$rc)"
  # The refusal paths above must never touch the caller's HOME.
  [ "$HOME" = "$SANDBOX_HOME" ] || fail "guard path clobbered HOME"
}

# ---------------------------------------------------------------------
# Issue #257 — the sandbox-home guard must refuse every base that could
# aim its rm -rf outside the fixture root. Each refusal below runs inside
# "$( )" against decoys under this test's own directory, with a canary
# under the would-be "$base/home": a guard that stops refusing deletes
# the canary instead of anything real.
# ---------------------------------------------------------------------

@test "fixes lane: sandbox-home guard refuses a symlinked base and leaves its target alone (issue #257)" {
  # The target sits INSIDE the fixture root, so only the symlink refusal
  # (not containment) can save the canary.
  local t="$TEST_TMP/$BATS_TEST_NUMBER/symlink" form rc out
  mkdir -p "$t/target/home"
  printf 'keep\n' >"$t/target/home/canary.txt"
  ln -s "$t/target" "$t/link"
  for form in "$t/link" "$t/link/" "$t/link///"; do
    rc=0
    out="$(fix_lane_sandbox_home "$form" 2>&1)" || rc=$?
    [ "$rc" -eq 1 ] || fail "symlinked base '$form' accepted (rc=$rc)"
    echo "$out" | grep -q "is a symlink" || fail "wrong refusal for '$form': $out"
    [ -e "$t/target/home/canary.txt" ] || fail "canary under the symlink target removed for '$form'"
  done
  [ "$HOME" = "$SANDBOX_HOME" ] || fail "guard path clobbered HOME"
}

@test "fixes lane: sandbox-home guard refuses a base resolving outside the fixture root (issue #257)" {
  # The root is narrowed to $t/root so "outside" stays inside this test's
  # directory. None of these bases is itself a symlink: a symlinked
  # ancestor, a ".." escape, a prefix sibling and the root itself.
  local t="$TEST_TMP/$BATS_TEST_NUMBER/contain" base rc out
  mkdir -p "$t/root/home" "$t/outside/sub/home" "$t/root-x/home"
  printf 'keep\n' >"$t/root/home/canary.txt"
  printf 'keep\n' >"$t/outside/sub/home/canary.txt"
  printf 'keep\n' >"$t/root-x/home/canary.txt"
  ln -s "$t/outside" "$t/root/link"
  for base in "$t/root/link/sub" "$t/root/../outside/sub" "$t/root-x" "$t/root"; do
    rc=0
    out="$(MDOCTOR_FIXTURE_ROOT="$t/root"; fix_lane_sandbox_home "$base" 2>&1)" || rc=$?
    [ "$rc" -eq 1 ] || fail "out-of-root base '$base' accepted (rc=$rc)"
    echo "$out" | grep -q "outside the fixture root" || fail "wrong refusal for '$base': $out"
  done
  [ -e "$t/outside/sub/home/canary.txt" ] || fail "canary outside the fixture root removed"
  [ -e "$t/root-x/home/canary.txt" ] || fail "canary under the prefix sibling removed"
  [ -e "$t/root/home/canary.txt" ] || fail "canary under the fixture root itself removed"
  [ "$HOME" = "$SANDBOX_HOME" ] || fail "guard path clobbered HOME"
}

@test "fixes lane: sandbox-home guard refuses when no fixture root is set (issue #257)" {
  local t="$TEST_TMP/$BATS_TEST_NUMBER/noroot" rc=0 out
  mkdir -p "$t/base/home"
  printf 'keep\n' >"$t/base/home/canary.txt"
  out="$(unset MDOCTOR_FIXTURE_ROOT FIXTURE_ROOT; fix_lane_sandbox_home "$t/base" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "base accepted with no fixture root (rc=$rc)"
  echo "$out" | grep -q "no fixture root set" || fail "wrong refusal with no fixture root: $out"
  [ -e "$t/base/home/canary.txt" ] || fail "canary removed with no fixture root"
}

@test "fixes lane: sandbox-home guard refuses an unresolvable fixture root (issue #257)" {
  # FIXTURE_ROOT stays valid and contains the base: a set-but-broken
  # MDOCTOR_FIXTURE_ROOT must refuse, never fall back to it.
  local t="$TEST_TMP/$BATS_TEST_NUMBER/badroot" rc=0 out
  mkdir -p "$t/base/home"
  printf 'keep\n' >"$t/base/home/canary.txt"
  out="$(MDOCTOR_FIXTURE_ROOT="$t/missing-root"; fix_lane_sandbox_home "$t/base" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "base accepted under an unresolvable fixture root (rc=$rc)"
  echo "$out" | grep -q "cannot resolve fixture root '$t/missing-root'" || fail "wrong refusal for an unresolvable root: $out"
  [ -e "$t/base/home/canary.txt" ] || fail "canary removed under an unresolvable fixture root"
}

@test "fixes lane: sandbox-home guard accepts a base under a fixture root reached through a symlink (issue #257)" {
  # Portable stand-in for macOS /var -> /private/var: the root is named
  # through a symlinked ancestor, so the base only matches when both
  # sides are canonicalised.
  local t="$TEST_TMP/$BATS_TEST_NUMBER/alias" rc=0 out expected
  mkdir -p "$t/real/root"
  ln -s "$t/real" "$t/alias"
  expected="$(cd "$t/real/root" && pwd -P)/base/home"
  out="$(MDOCTOR_FIXTURE_ROOT="$t/alias/root"; fix_lane_sandbox_home "$t/alias/root/base" 2>&1 && printf '%s\n' "$HOME")" || rc=$?
  [ "$rc" -eq 0 ] || fail "base under an aliased fixture root refused (rc=$rc): $out"
  [ "$out" = "$expected" ] || fail "sandbox HOME is '$out', expected '$expected'"
  [ -d "$expected/Library/Caches" ] || fail "sandbox layout missing under $expected"
}

@test "fixes lane: sandbox-home guard names the given base when it cannot be created (issue #257)" {
  local t="$TEST_TMP/$BATS_TEST_NUMBER/nocreate" rc=0 out
  mkdir -p "$t"
  printf 'not a directory\n' >"$t/afile"
  out="$(fix_lane_sandbox_home "$t/afile/x" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "base under a regular file accepted (rc=$rc)"
  echo "$out" | grep -q "cannot create BASE_DIR '$t/afile/x'" || fail "refusal does not name the given base: $out"
}

@test "fixes lane: fix audio issues exactly the Core Audio restart sequence" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/audio.sh"
  local rc=0
  fix_audio >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix audio exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Core Audio daemon restarted. Audio should resume shortly."
  printf '%s\n' "sudo killall coreaudiod" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix spotlight issues exactly the index rebuild sequence" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/spotlight.sh"
  local rc=0
  fix_spotlight >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix spotlight exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Spotlight index rebuild initiated. This may take a while in the background."
  printf '%s\n' \
    "sudo mdutil -a -i off" \
    "sudo mdutil -E /" \
    "sudo mdutil -a -i on" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix timemachine issues exactly the verify sequence with a destination" {
  fix_lane_as_macos
  export MDOCTOR_STUB_TMUTIL_DESTOUT="Name: TestBackup
Mount point: /Volumes/Backup"
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/timemachine.sh"
  local rc=0
  fix_timemachine >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix timemachine exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Time Machine repair check complete."
  printf '%s\n' \
    "tmutil destinationinfo" \
    "tmutil latestbackup" \
    "sudo tmutil verifychecksums /" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix timemachine aborts with no destination after the read-only probe" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/timemachine.sh"
  local rc=0
  fix_timemachine >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for fix timemachine without a destination"
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "No Time Machine destination configured."
  printf '%s\n' "tmutil destinationinfo" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix wifi issues exactly the 3-step sequence (en0 fallback)" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/wifi.sh"
  local rc=0
  fix_wifi >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix wifi exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Wi-Fi fix complete. Connection should re-establish in a few seconds."
  printf '%s\n' \
    "networksetup -listallhardwareports" \
    "sudo ipconfig set en0 DHCP" \
    "sudo dscacheutil -flushcache" \
    "sudo killall -HUP mDNSResponder" \
    "networksetup -setairportpower en0 off" \
    "networksetup -setairportpower en0 on" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix wifi targets the interface detected via networksetup" {
  fix_lane_as_macos
  export MDOCTOR_STUB_NETWORKSETUP_PORTS="Hardware Port: Ethernet
Device: en1
Ethernet Address: 00:11:22:33:44:55

Hardware Port: Wi-Fi
Device: en7
Ethernet Address: aa:bb:cc:dd:ee:ff"
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/wifi.sh"
  local rc=0
  fix_wifi >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix wifi exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Detected Wi-Fi interface: en7"
  printf '%s\n' \
    "networksetup -listallhardwareports" \
    "sudo ipconfig set en7 DHCP" \
    "sudo dscacheutil -flushcache" \
    "sudo killall -HUP mDNSResponder" \
    "networksetup -setairportpower en7 off" \
    "networksetup -setairportpower en7 on" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix disk runs the sandboxed cleanup + purge sequence in force mode" {
  fix_lane_as_macos
  printf 'junk\n' >"$SANDBOX_HOME/.Trash/canary-trash.txt"
  printf 'junk\n' >"$SANDBOX_HOME/Library/Caches/canary-cache.txt"
  # Guard the guard: HOME must be the sandbox before force mode runs, so
  # the unprivileged cleanup steps below can never see the real home.
  [ "$HOME" = "$SANDBOX_HOME" ] || fail "HOME is $HOME, not the sandbox $SANDBOX_HOME"
  [ -e "$SANDBOX_HOME/.Trash/canary-trash.txt" ] || fail "canary missing before fix disk (vacuous assertion)"
  [ -e "$SANDBOX_HOME/Library/Caches/canary-cache.txt" ] || fail "cache canary missing before fix disk"
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/disk.sh"
  local rc=0
  fix_disk >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix disk exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Disk cleanup complete. Freed approximately"
  printf '%s\n' "sudo purge" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  [ ! -e "$SANDBOX_HOME/.Trash/canary-trash.txt" ] || fail "Trash canary survived force-mode fix disk"
  [ ! -e "$SANDBOX_HOME/Library/Caches/canary-cache.txt" ] || fail "Cache canary survived force-mode fix disk"
}

@test "fixes lane: fix bluetooth issues exactly the daemon HUP sequence" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/bluetooth.sh"
  local rc=0
  fix_bluetooth >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix bluetooth exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Bluetooth module reset. The daemon will auto-restart via launchd."
  printf '%s\n' "sudo pkill -HUP bluetoothd" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix dns flushes exactly the macOS resolver sequence" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/dns.sh"
  local rc=0
  fix_dns >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix dns exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "DNS cache flushed."
  printf '%s\n' \
    "sudo dscacheutil -flushcache" \
    "sudo killall -HUP mDNSResponder" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix dns flushes exactly the systemd-resolved sequence on Linux" {
  fix_lane_as_linux
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/dns.sh"
  local rc=0
  fix_dns >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix dns exited $rc"; }
  printf '%s\n' "sudo resolvectl flush-caches" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix apt runs exactly the package-repair sequence on Linux" {
  fix_lane_as_linux
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/apt.sh"
  local rc=0
  fix_apt >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix apt exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "APT package manager fix complete."
  # The sudo stub whitelists apt-get and execs it, so each sudo'd
  # apt-get call also lands in the apt-get stub's own record below it.
  printf '%s\n' \
    "sudo apt-get update" \
    "apt-get update" \
    "sudo dpkg --configure -a" \
    "sudo apt-get --fix-broken install -y" \
    "apt-get --fix-broken install -y" \
    "sudo apt-get upgrade -y" \
    "apt-get upgrade -y" \
    "sudo apt-get autoremove -y" \
    "apt-get autoremove -y" \
    "sudo apt-get clean" \
    "apt-get clean" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix pacman runs exactly the keyring-refresh + full-upgrade sequence on Linux" {
  fix_lane_as_linux
  # Pin the distro so the keyring map emits the default archlinux-keyring
  # on every dev host (a Manjaro-class host would otherwise emit
  # manjaro-keyring and fail the exact-sequence assertion).
  export MDOCTOR_DISTRO=arch
  # Test-local pacman stub (records argv, succeeds): helpers/bin carries
  # no pacman stub, and the hermetic sudo stub refuses non-whitelisted
  # commands with rc 0 after recording — so the sequence below proves
  # what fix_pacman issues without ever touching the package system.
  local stubdir="$TEST_TMP/$BATS_TEST_NUMBER/stubbin"
  mkdir -p "$stubdir"
  cat > "$stubdir/pacman" <<'EOF'
#!/usr/bin/env bash
if [ -n "${MDOCTOR_STUB_LOG:-}" ]; then
  printf 'pacman %s\n' "$*" >>"$MDOCTOR_STUB_LOG"
fi
exit 0
EOF
  chmod +x "$stubdir/pacman"
  PATH="$stubdir:$PATH"
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/pacman.sh"
  local rc=0
  fix_pacman >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix pacman exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Pacman package manager fix complete."
  printf '%s\n' \
    "sudo pacman -Sy --needed --noconfirm archlinux-keyring" \
    "sudo pacman -Syu --noconfirm" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix permissions chowns exactly the Homebrew + /usr/local sequence" {
  fix_lane_as_macos
  export MDOCTOR_STUB_BREW_PREFIX="/opt/homebrew"
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/permissions.sh"
  local rc=0
  fix_permissions >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix permissions exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew permissions reset."
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Permissions reset complete."
  printf '%s\n' \
    "brew --prefix" \
    "sudo chown -R $(whoami) /opt/homebrew/share /opt/homebrew/lib /opt/homebrew/Cellar" \
    "sudo chown -R $(whoami) /usr/local" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: fix homebrew runs exactly the update-upgrade-cleanup-doctor sequence" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/homebrew.sh"
  local rc=0
  fix_homebrew >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix homebrew exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew fixes complete."
  printf '%s\n' \
    "brew update" \
    "brew upgrade" \
    "brew cleanup -s" \
    "brew autoremove" \
    "brew doctor" >"$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
  fix_lane_assert_sequence "$STUB_LOG" "$TEST_TMP/$BATS_TEST_NUMBER/expected.log"
}

@test "fixes lane: dry-run honour guard — every fixes/ module executes zero state-changing commands" {
  # Parameterised guard (issue #63): with dry-run active, the only argv a
  # module may put through the recording stub PATH is read-only probing
  # (tmutil destinationinfo/latestbackup, networksetup -listallhardwareports,
  # brew --prefix). Anything else — any sudo'd command, any mutating
  # command, any module forcing DRY_RUN=false locally — lands in the stub
  # log and fails, so an eleventh module with no dry-run support cannot
  # merge. Run_cmd_args short-circuits before exec under DRY_RUN=true
  # (Task 1.6 fail-closed), so a compliant module records nothing here.
  local _f _m _log _extra
  for _f in "$ROOT_DIR"/fixes/*.sh; do
    _m="$(basename "$_f" .sh)"
    fix_lane_as_macos
    case "$_m" in
      apt|pacman) fix_lane_as_linux ;;
    esac
    _log="$TEST_TMP/$BATS_TEST_NUMBER/guard-$_m.log"
    : >"$_log"
    export MDOCTOR_STUB_LOG="$_log"
    export DRY_RUN=true
    # shellcheck source=/dev/null
    source "$_f"
    "fix_$_m" >/dev/null 2>&1 || true
    _extra="$(grep -Ev '^(tmutil (destinationinfo|latestbackup)|networksetup -listallhardwareports|brew --prefix)$' "$_log" || true)"
    [ -z "$_extra" ] || fail "dry-run guard violated by fix $_m — executed under DRY_RUN=true: $_extra"
  done
}

@test "fixes lane: ./mdoctor fix permissions on Linux issues no chown even in force mode" {
  # Closing the loop on Task 1.2: run the real CLI (not the module function)
  # with force mode on, and assert the dispatch guard refuses before any
  # chown reaches the recording sudo stub. platform.sh re-detects the OS in
  # the fresh ./mdoctor process and reads $OSTYPE first (issue #102), so
  # forcing a lane needs the env var — bash keeps an inherited OSTYPE — and
  # the uname shim now covers only the fallback arm (a non-darwin/non-linux
  # OSTYPE). Both stay so the test forces Linux on every CI lane (macOS,
  # Linux, Bash 3.2) identically.
  local shim_dir="$TEST_TMP/$BATS_TEST_NUMBER/shim"
  mkdir -p "$shim_dir"
  printf '#!/usr/bin/env bash\necho Linux\n' >"$shim_dir/uname"
  chmod +x "$shim_dir/uname"
  fix_lane_begin "$STUB_LOG"
  local rc=0
  DRY_RUN=false HOME="$SANDBOX_HOME" MDOCTOR_STUB_LOG="$STUB_LOG" \
    OSTYPE="linux-gnu" \
    PATH="$shim_dir:$ROOT_DIR/tests/helpers/bin:$PATH" \
    "$ROOT_DIR/mdoctor" fix permissions >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected ./mdoctor fix permissions to refuse on Linux"
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "macOS-only"
  if grep -q chown "$STUB_LOG"; then
    fail "chown reached the stub PATH on Linux: $(cat "$STUB_LOG")"
  fi
}

@test "fixes lane: every macOS-only module refuses off-macOS with zero stubbed execs" {
  fix_lane_as_linux
  local _m _rc _out _log
  for _m in audio disk spotlight timemachine wifi bluetooth permissions; do
    # shellcheck source=/dev/null
    source "$ROOT_DIR/fixes/${_m}.sh"
    _log="$TEST_TMP/$BATS_TEST_NUMBER/refuse-${_m}.log"
    fix_lane_begin "$_log"
    _rc=0
    _out="$(fix_${_m} 2>&1)" || _rc=$?
    [ "$_rc" -ne 0 ] || fail "Expected non-zero exit for fix $_m off-macOS"
    echo "$_out" | grep -q "macOS-only" || fail "Expected macOS-only refusal message for fix $_m"
    [ ! -s "$_log" ] || fail "macOS-only binary executed by fix $_m off-macOS: $(cat "$_log")"
  done
}

# ---------------------------------------------------------------------
# Issue #220 — dry-run rc-1 pollution on tool-less hosts. Missing-tool
# branches (brew in homebrew/permissions, apt-get in apt) must return
# non-zero only in force mode; a dry run performs no work, so it may not
# poison `fix all`'s aggregate rc — the same contract #111 restored for
# fix_dns. The tool-less farm PATH makes `command -v` miss the tool
# deterministically on every CI lane.
# ---------------------------------------------------------------------

@test "fixes lane: dry-run fix homebrew stays green without brew (issue #220)" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  export DRY_RUN=true
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/homebrew.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" fix_homebrew >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix_homebrew dry-run rc=$rc without brew — poisons fix all"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew is not installed."
  assert_not_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew fixes complete."
}

@test "fixes lane: fix homebrew without brew fails honestly in force mode (issue #220)" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"   # DRY_RUN=false — force mode
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/homebrew.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" fix_homebrew >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || fail "expected honest rc 1 for fix_homebrew force-mode without brew, got $rc"
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew is not installed."
}

@test "fixes lane: fix homebrew without brew fails closed to dry on invalid DRY_RUN (issue #220)" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/homebrew.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" DRY_RUN=banana fix_homebrew >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "invalid DRY_RUN must fail closed to dry — fix_homebrew rc=$rc"
}

@test "fixes lane: dry-run fix permissions stays green without brew (issue #220)" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"
  export DRY_RUN=true
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/permissions.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" fix_permissions >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix_permissions dry-run rc=$rc without brew — poisons fix all"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew not installed, skipping."
  assert_not_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Permissions reset complete."
}

@test "fixes lane: fix permissions without brew fails honestly in force mode (issue #220)" {
  fix_lane_as_macos
  fix_lane_begin "$STUB_LOG"   # DRY_RUN=false — force mode
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/permissions.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" fix_permissions >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || fail "expected honest rc 1 for fix_permissions force-mode without brew, got $rc"
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "Homebrew not installed, skipping."
}

@test "fixes lane: dry-run fix apt ends with preview wording, not 'fix complete'" {
  fix_lane_as_linux
  fix_lane_begin "$STUB_LOG"
  export DRY_RUN=true
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/apt.sh"
  local rc=0
  fix_apt >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix_apt dry-run exited $rc"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "APT fix preview complete (nothing was changed)."
  assert_not_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "APT package manager fix complete."
}

@test "fixes lane: dry-run fix apt stays green without apt-get (issue #220)" {
  fix_lane_as_linux
  fix_lane_begin "$STUB_LOG"
  export DRY_RUN=true
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/apt.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" fix_apt >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { cat "$TEST_TMP/$BATS_TEST_NUMBER/out.txt"; fail "fix_apt dry-run rc=$rc without apt-get — poisons fix all"; }
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "APT not available on this system."
  assert_not_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "APT package manager fix complete."
}

@test "fixes lane: fix apt without apt-get fails honestly in force mode (issue #220)" {
  fix_lane_as_linux
  fix_lane_begin "$STUB_LOG"   # DRY_RUN=false — force mode
  # shellcheck source=/dev/null
  source "$ROOT_DIR/fixes/apt.sh"
  local rc=0
  PATH="$TOOLLESS_FARM" fix_apt >"$TEST_TMP/$BATS_TEST_NUMBER/out.txt" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || fail "expected honest rc 1 for fix_apt force-mode without apt-get, got $rc"
  assert_contains "$TEST_TMP/$BATS_TEST_NUMBER/out.txt" "APT not available on this system."
}

@test "fixes lane: dry-run success wording says nothing was changed for every fix module" {
  export MDOCTOR_STUB_TMUTIL_DESTOUT="Name: TestBackup
Mount point: /Volumes/Backup"
  local stubdir="$TEST_TMP/$BATS_TEST_NUMBER/dry-stubbin"
  mkdir -p "$stubdir"
  cat > "$stubdir/pacman" <<'EOF'
#!/usr/bin/env bash
if [ -n "${MDOCTOR_STUB_LOG:-}" ]; then
  printf 'pacman %s\n' "$*" >>"$MDOCTOR_STUB_LOG"
fi
exit 0
EOF
  chmod +x "$stubdir/pacman"
  PATH="$stubdir:$PATH"

  local _f _m _log _out _force _preview rc
  for _f in "$ROOT_DIR"/fixes/*.sh; do
    _m="$(basename "$_f" .sh)"
    fix_lane_as_macos
    case "$_m" in
      apt)
        fix_lane_as_linux
        _force="APT package manager fix complete."
        _preview="APT fix preview complete (nothing was changed)."
        ;;
      audio)
        _force="Core Audio daemon restarted."
        _preview="Core Audio restart preview complete (nothing was changed)."
        ;;
      bluetooth)
        _force="Bluetooth module reset."
        _preview="Bluetooth reset preview complete (nothing was changed)."
        ;;
      disk)
        _force="Disk cleanup complete."
        _preview="Disk cleanup preview complete (nothing was changed)."
        ;;
      dns)
        _force="DNS cache flushed."
        _preview="DNS flush preview complete (nothing was changed)."
        ;;
      homebrew)
        _force="Homebrew fixes complete."
        _preview="Homebrew fix preview complete (nothing was changed)."
        ;;
      pacman)
        fix_lane_as_linux
        _force="Pacman package manager fix complete."
        _preview="Pacman fix preview complete (nothing was changed)."
        ;;
      permissions)
        _force="Permissions reset complete."
        _preview="Permissions reset preview complete (nothing was changed)."
        ;;
      spotlight)
        _force="Spotlight index rebuild initiated."
        _preview="Spotlight rebuild preview complete (nothing was changed)."
        ;;
      timemachine)
        _force="Time Machine repair check complete."
        _preview="Time Machine verification preview complete (nothing was changed)."
        ;;
      wifi)
        _force="Wi-Fi fix complete."
        _preview="Wi-Fi fix preview complete (nothing was changed)."
        ;;
      *)
        fail "no dry-run success wording expectation for fix $_m"
        ;;
    esac

    _log="$TEST_TMP/$BATS_TEST_NUMBER/dry-$_m.log"
    _out="$TEST_TMP/$BATS_TEST_NUMBER/dry-$_m.out"
    fix_lane_begin "$_log"
    export DRY_RUN=true
    # shellcheck source=/dev/null
    source "$_f"
    rc=0
    "fix_$_m" >"$_out" 2>&1 || rc=$?
    [ "$rc" -eq 0 ] || { cat "$_out"; fail "fix $_m dry-run exited $rc"; }
    assert_contains "$_out" "$_preview"
    assert_not_contains "$_out" "$_force"
    if [ "$_m" = permissions ]; then
      assert_contains "$_out" "Homebrew permissions preview complete (nothing was changed)."
      assert_not_contains "$_out" "Homebrew permissions reset."
    fi
  done
}

@test "fixes lane: dry-run fix all exits 0 on a brew-less macOS host (issue #220)" {
  # The reported repro: `mdoctor fix all` dry-run on macOS without
  # Homebrew. OSTYPE forces the macOS lane in the mdoctor subprocess on
  # any CI host (platform.sh reads OSTYPE first, issue #102); the farm +
  # binmac-nobrew PATH keeps every macOS probe stubbed while `command -v
  # brew` misses.
  local t="$TEST_TMP/$BATS_TEST_NUMBER/fixall-macos"
  mkdir -p "$t/home/.Trash" "$t/home/Library/Caches" "$t/home/Library/Logs"
  local rc=0
  OSTYPE="darwin24.0" \
    PATH="$BINMAC_NOBREW:$TOOLLESS_FARM" \
    HOME="$t/home" MDOCTOR_STUB_LOG="$STUB_LOG" \
    DRY_RUN=true bash "$ROOT_DIR/mdoctor" fix all \
    >"$t/out.txt" 2>"$t/err.txt" || rc=$?
  [ "$rc" -eq 0 ] || { tail -n 20 "$t/out.txt" >&2; fail "dry-run fix all rc=$rc on brew-less macOS"; }
  assert_contains "$t/out.txt" "Homebrew is not installed."
  assert_contains "$t/out.txt" "Homebrew not installed, skipping."
}

@test "fixes lane: dry-run fix all exits 0 on an apt-less Linux host (issue #220)" {
  # Same class on the Linux lane: helpers/bin normally stubs apt-get, so
  # a PATH without it exercises fix_apt's no-tool branch for real. On
  # Arch-family hosts fix all runs pacman instead of apt — pacman is a
  # host binary, so the TOOLLESS_FARM symlinks it and the dry-run
  # sequence runs (run_cmd_args short-circuits before exec).
  is_linux || skip "apt is a Linux fix target"
  local t="$TEST_TMP/$BATS_TEST_NUMBER/fixall-linux"
  mkdir -p "$t/home"
  local rc=0
  PATH="$BINMAC_NOBREW:$TOOLLESS_FARM" \
    HOME="$t/home" MDOCTOR_STUB_LOG="$STUB_LOG" \
    DRY_RUN=true bash "$ROOT_DIR/mdoctor" fix all \
    >"$t/out.txt" 2>"$t/err.txt" || rc=$?
  [ "$rc" -eq 0 ] || { tail -n 20 "$t/out.txt" >&2; fail "dry-run fix all rc=$rc on apt-less Linux"; }
  if is_arch; then
    assert_contains "$t/out.txt" "Pacman fix preview complete (nothing was changed)."
  elif is_debian; then
    assert_contains "$t/out.txt" "APT not available on this system."
  else
    # Third lane (e.g. the Alpine bash:3.2 image): neither apt nor pacman
    # is registered, so fix all runs dns only. BINMAC_NOBREW carries the
    # resolvectl stub, so fix_dns takes its resolver branch in dry-run.
    assert_contains "$t/out.txt" "Flushing Linux DNS cache"
    assert_contains "$t/out.txt" "DNS flush preview complete (nothing was changed)."
  fi
}
