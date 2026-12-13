#!/usr/bin/env bats
#
# test_cleanup_docker_sim_tiers.bats — issue #260.
#
# dev_caches gains a safe Docker tier (docker builder prune -af +
# docker image prune -af, never volumes) kept apart from the opt-in
# `docker system prune -af --volumes`, plus the uv, pre-commit and
# Puppeteer caches. xcode lists simulators on older runtimes and removes
# them only with MDOCTOR_ALLOW_SIMULATOR_PRUNE=true. Dry-run and the
# force pre-flight show each new target with its estimated size.
#
# Hermetic: HOME sandbox + per-test docker/xcrun stubs that log argv and
# never reach a daemon. Bash 3.2 compatible.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

SIM_FIXTURE='== Devices ==
-- iOS 17.5 --
    iPhone 15 (11111111-AAAA-BBBB-CCCC-000000000001) (Shutdown)
    iPad Pro 13-inch (M4) (11111111-AAAA-BBBB-CCCC-000000000002) (Shutdown)
    iPhone 15 Pro (11111111-AAAA-BBBB-CCCC-000000000003) (Booted)
-- iOS 9.3 --
    iPhone 6s (11111111-AAAA-BBBB-CCCC-000000000004) (Shutdown)
-- iOS 26.5 --
    iPhone 17 Pro (11111111-AAAA-BBBB-CCCC-000000000005) (Shutdown)
-- watchOS 11.0 --
    Apple Watch (46mm) (11111111-AAAA-BBBB-CCCC-000000000006) (Shutdown)
-- Unavailable: com.apple.CoreSimulator.SimRuntime.iOS-16-0 --
    iPhone 14 (11111111-AAAA-BBBB-CCCC-000000000007) (Shutdown) (unavailable, runtime profile not found)'
export SIM_FIXTURE

setup() {
  cd "$ROOT_DIR" || return 1
  FIXTURE_ROOT="$(fixture_root)"
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-tiers.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TMPHOME"
  mkdir -p "$TMPHOME/.config/mdoctor" "$TMPHOME/stubs"
  printf '# empty whitelist for test\n' > "$TMPHOME/.config/mdoctor/cleanup_whitelist"
  STUB_LOG="$TMPHOME/stub.log"
  : > "$STUB_LOG"
  export TMPHOME STUB_LOG
  # Hermetic sudo/apt-get stubs first, then the per-test docker/xcrun.
  export PATH="$TMPHOME/stubs:$ROOT_DIR/tests/helpers/bin:$PATH"
}

teardown() {
  [ -n "${TMPHOME:-}" ] && rm -rf "$TMPHOME"
  return 0
}

# _docker_stub INFO_RC — docker that logs argv, answers `docker system df`
# with fixed reclaimable sizes and exits INFO_RC for `docker info`.
_docker_stub() {
  cat > "$TMPHOME/stubs/docker" <<EOF
#!/usr/bin/env bash
printf 'docker %s\n' "\$*" >> "$STUB_LOG"
case "\$1" in
  info) exit $1 ;;
  system)
    if [ "\$2" = df ]; then
      printf 'Images|10GB|8GB (80%%)\nContainers|1MB|0B (0%%)\nLocal Volumes|3GB|3GB (100%%)\nBuild Cache|5GB|4.5GB\n'
    fi ;;
esac
exit 0
EOF
  chmod +x "$TMPHOME/stubs/docker"
  # brew: a forced dev_caches would otherwise run the real one.
  cp "$ROOT_DIR/tests/helpers/bin-macos/brew" "$TMPHOME/stubs/brew"
}

# _xcrun_stub — xcrun that logs argv and prints SIM_FIXTURE for
# `simctl list devices`.
_xcrun_stub() {
  cat > "$TMPHOME/stubs/xcrun" <<EOF
#!/usr/bin/env bash
printf 'xcrun %s\n' "\$*" >> "$STUB_LOG"
if [ "\$1 \$2" = "simctl list" ]; then printf '%s\n' "\$SIM_FIXTURE"; fi
exit 0
EOF
  chmod +x "$TMPHOME/stubs/xcrun"
}

# _load_xcode_module — source the libs and cleanups/xcode.sh in-process.
_load_xcode_module() {
  source "$ROOT_DIR/lib/context.sh"
  mdoctor_context_init
  source "$ROOT_DIR/lib/constants.sh"
  source "$ROOT_DIR/lib/platform.sh"
  source "$ROOT_DIR/lib/common.sh"
  source "$ROOT_DIR/lib/logging.sh"
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  source "$ROOT_DIR/lib/safety.sh"
  source "$ROOT_DIR/cleanups/xcode.sh"
}

@test "#260 AC1: forced dev_caches runs builder + image prune, never volumes" {
  _docker_stub 0
  MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches > "$TMPHOME/out" 2>&1
  assert_contains "$STUB_LOG" "docker builder prune -af"
  assert_contains "$STUB_LOG" "docker image prune -af"
  assert_not_contains "$STUB_LOG" "--volumes"
  assert_not_contains "$STUB_LOG" "system prune"
}

@test "#260 AC1: MDOCTOR_DOCKER_SAFE_PRUNE=false skips the safe tier" {
  _docker_stub 0
  MDOCTOR_DOCKER_SAFE_PRUNE=false MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches > "$TMPHOME/out" 2>&1
  assert_not_contains "$STUB_LOG" "builder prune"
  assert_not_contains "$STUB_LOG" "image prune"
  assert_contains "$TMPHOME/out" "MDOCTOR_DOCKER_SAFE_PRUNE=false"
}

@test "#260 AC1: a down daemon (docker info fails) skips every prune" {
  _docker_stub 1
  MDOCTOR_ALLOW_DOCKER_PRUNE=true MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches > "$TMPHOME/out" 2>&1
  assert_not_contains "$STUB_LOG" "prune"
  assert_contains "$TMPHOME/out" "Docker daemon not reachable"
}

@test "#260 AC2: the volume prune stays opt-in and separate from the safe tier" {
  _docker_stub 0
  MDOCTOR_ALLOW_DOCKER_PRUNE=true MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches > "$TMPHOME/out" 2>&1
  assert_contains "$STUB_LOG" "docker builder prune -af"
  assert_contains "$STUB_LOG" "docker system prune -af --volumes"
  # The safe-tier argv never carries --volumes.
  if grep -E 'docker (builder|image) prune.*--volumes' "$STUB_LOG"; then
    fail "safe tier passed --volumes"
  fi
  # Safe tier off + volume tier on: only the volume prune runs.
  : > "$STUB_LOG"
  MDOCTOR_DOCKER_SAFE_PRUNE=false MDOCTOR_ALLOW_DOCKER_PRUNE=true MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches > "$TMPHOME/out2" 2>&1
  assert_contains "$STUB_LOG" "docker system prune -af --volumes"
  assert_not_contains "$STUB_LOG" "builder prune"
}

@test "#260 AC3: uv, pre-commit and Puppeteer caches survive dry-run and are emptied by --force" {
  _docker_stub 0
  local d
  for d in uv pre-commit puppeteer; do
    mkdir -p "$TMPHOME/.cache/$d/sub"
    dd if=/dev/zero of="$TMPHOME/.cache/$d/sub/blob" bs=1024 count=64 2>/dev/null
  done
  HOME="$TMPHOME" ./mdoctor clean -m dev_caches > "$TMPHOME/dry.out" 2>&1
  assert_contains "$TMPHOME/dry.out" "uv cache:"
  assert_contains "$TMPHOME/dry.out" "pre-commit cache:"
  assert_contains "$TMPHOME/dry.out" "Puppeteer browsers:"
  for d in uv pre-commit puppeteer; do
    assert_file_exists "$TMPHOME/.cache/$d/sub/blob"
  done
  MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches > "$TMPHOME/force.out" 2>&1
  for d in uv pre-commit puppeteer; do
    assert_file_not_exists "$TMPHOME/.cache/$d/sub/blob"
    assert_dir_exists "$TMPHOME/.cache/$d"
  done
}

@test "#260 AC5: dry-run lists the Docker tier with its estimate and runs nothing" {
  _docker_stub 0
  HOME="$TMPHOME" ./mdoctor clean -m dev_caches > "$TMPHOME/dry.out" 2>&1
  assert_contains "$TMPHOME/dry.out" "Docker build cache: ~4.19 GB reclaimable"
  assert_contains "$TMPHOME/dry.out" "Docker unused images: ~7.45 GB reclaimable"
  assert_contains "$TMPHOME/dry.out" "\[DRY RUN\] docker builder prune -af"
  assert_contains "$TMPHOME/dry.out" "\[DRY RUN\] docker image prune -af"
  assert_not_contains "$STUB_LOG" "prune"
}

@test "#260 AC5: the dev_caches force pre-flight shows every new target with a size" {
  _docker_stub 0
  mkdir -p "$TMPHOME/.cache/uv" && echo x > "$TMPHOME/.cache/uv/f"
  # Refuse at the confirmation gate: the pre-flight prints, nothing runs.
  HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches < /dev/null > "$TMPHOME/pf.out" 2>&1 || true
  assert_contains "$TMPHOME/pf.out" "Pre-flight Safety Summary"
  assert_contains "$TMPHOME/pf.out" "$TMPHOME/.cache/uv (~"
  assert_contains "$TMPHOME/pf.out" "docker builder prune -af (build cache) (~4.19 GB)"
  assert_contains "$TMPHOME/pf.out" "docker image prune -af (unused images) (~7.45 GB)"
  assert_contains "$TMPHOME/pf.out" "docker system prune -af --volumes (size estimate: n/a)"
  assert_not_contains "$STUB_LOG" "prune"
}

@test "#260 AC5: the full clean --force pre-flight lists the new targets" {
  _docker_stub 0
  _xcrun_stub
  # Issue #288: absent targets are counted, not listed — create them.
  local d
  for d in uv pre-commit puppeteer; do
    mkdir -p "$TMPHOME/.cache/$d" && echo x >"$TMPHOME/.cache/$d/f"
  done
  MDOCTOR_PREFLIGHT_ONLY=true MDOCTOR_ASSUME_YES=true HOME="$TMPHOME" ./cleanup.sh --force > "$TMPHOME/full.out" 2>&1 || true
  assert_contains "$TMPHOME/full.out" "/.cache/uv"
  assert_contains "$TMPHOME/full.out" "/.cache/pre-commit"
  assert_contains "$TMPHOME/full.out" "/.cache/puppeteer"
  assert_contains "$TMPHOME/full.out" "docker builder prune -af (build cache) (~4.19 GB)"
  assert_not_contains "$STUB_LOG" "prune"
}

@test "#260 AC4: the parser picks Shutdown devices on older runtimes only" {
  _load_xcode_module
  out="$(printf '%s\n' "$SIM_FIXTURE" | xcode_parse_old_runtime_simulators)"
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" -eq 3 ] || fail "want 3 devices, got: $out"
  printf '%s\n' "$out" | grep -q '^11111111-AAAA-BBBB-CCCC-000000000001	iOS 17.5	iPhone 15$' || fail "iPhone 15 missing: $out"
  # A name with its own parentheses keeps them; the UDID is the hex group.
  printf '%s\n' "$out" | grep -q '000000000002	iOS 17.5	iPad Pro 13-inch (M4)$' || fail "iPad name mangled: $out"
  # 9.3 < 26.5 numerically (not as strings).
  printf '%s\n' "$out" | grep -q '000000000004	iOS 9.3	iPhone 6s$' || fail "iOS 9.3 device missing: $out"
  # Booted, newest-runtime, single-runtime platform and unavailable: kept.
  for u in 000000000003 000000000005 000000000006 000000000007; do
    if printf '%s\n' "$out" | grep -q "$u"; then fail "$u should not be selected"; fi
  done
}

@test "#260 AC4: an empty newer runtime section never makes the runtime in use look old" {
  _load_xcode_module
  out="$(printf '%s\n' '== Devices ==' '-- iOS 17.5 --' '    iPhone 15 (11111111-AAAA-BBBB-CCCC-000000000001) (Shutdown)' '-- iOS 18.0 --' '-- watchOS 10.0 --' '    Apple Watch (11111111-AAAA-BBBB-CCCC-000000000009) (Shutdown)' '-- watchOS 11.0 --' '    Apple Watch Ultra (11111111-AAAA-BBBB-CCCC-00000000000A) (Booted)' | xcode_parse_old_runtime_simulators)"
  # iOS 18.0 has no devices: iOS 17.5 is the newest runtime in use.
  if printf '%s\n' "$out" | grep -q 000000000001; then fail "iOS 17.5 device selected: $out"; fi
  # A Booted device still marks watchOS 11.0 as in use: 10.0 is older.
  printf '%s\n' "$out" | grep -q '000000000009	watchOS 10.0	Apple Watch$' || fail "watchOS 10.0 device missing: $out"
}

@test "#260 AC4: preview lists older-runtime simulators with sizes; total only with the opt-in" {
  _load_xcode_module
  _xcrun_stub
  is_macos() { return 0; }
  export HOME="$TMPHOME"
  mkdir -p "$HOME/Library/Developer/CoreSimulator/Devices/11111111-AAAA-BBBB-CCCC-000000000001"
  dd if=/dev/zero of="$HOME/Library/Developer/CoreSimulator/Devices/11111111-AAAA-BBBB-CCCC-000000000001/data" bs=1024 count=64 2>/dev/null
  xcode_preview_old_simulators > "$TMPHOME/prev.out"
  assert_contains "$TMPHOME/prev.out" "Simulator on older runtime iOS 17.5: iPhone 15 (~"
  assert_contains "$TMPHOME/prev.out" "kept — set MDOCTOR_ALLOW_SIMULATOR_PRUNE=true"
  [ "$XCODE_PREVIEW_KB" -eq 0 ] || fail "kept devices must not count toward the estimate"
  MDOCTOR_ALLOW_SIMULATOR_PRUNE=true
  xcode_preview_old_simulators > "$TMPHOME/prev2.out"
  assert_contains "$TMPHOME/prev2.out" "removed (MDOCTOR_ALLOW_SIMULATOR_PRUNE=true)"
  [ "$XCODE_PREVIEW_KB" -gt 0 ] || fail "opted-in devices should count toward the estimate"
}

@test "#260 AC4: a failed simctl listing reads as unknown, never as none found" {
  _load_xcode_module
  is_macos() { return 0; }
  printf '#!/usr/bin/env bash\nexit 3\n' > "$TMPHOME/stubs/xcrun"
  chmod +x "$TMPHOME/stubs/xcrun"
  export HOME="$TMPHOME"
  xcode_preview_old_simulators > "$TMPHOME/fail.out"
  assert_contains "$TMPHOME/fail.out" "could not list (xcrun simctl list failed (exit 3))"
  assert_not_contains "$TMPHOME/fail.out" "none found"
}

@test "#260 AC5: a down daemon reads as skipped in the pre-flight, with no df probe" {
  _docker_stub 1
  HOME="$TMPHOME" ./mdoctor clean --force -m dev_caches < /dev/null > "$TMPHOME/pf.out" 2>&1 || true
  assert_contains "$TMPHOME/pf.out" "docker prune skipped (daemon not reachable"
  assert_not_contains "$STUB_LOG" "system df"
  assert_not_contains "$STUB_LOG" "prune"
}

@test "#260 AC4: clean_xcode deletes older-runtime UDIDs only with the opt-in" {
  _load_xcode_module
  _xcrun_stub
  is_macos() { return 0; }
  export HOME="$TMPHOME"
  LOGFILE="$TMPHOME/clean.log"
  export DRY_RUN=false
  clean_xcode > "$TMPHOME/off.out" 2>&1 || true
  assert_not_contains "$STUB_LOG" "simctl delete 1111"
  assert_contains "$TMPHOME/off.out" "Simulator on older runtime iOS 9.3: iPhone 6s"
  : > "$STUB_LOG"
  MDOCTOR_ALLOW_SIMULATOR_PRUNE=true clean_xcode > "$TMPHOME/on.out" 2>&1 || true
  assert_contains "$STUB_LOG" "xcrun simctl delete 11111111-AAAA-BBBB-CCCC-000000000001"
  assert_contains "$STUB_LOG" "xcrun simctl delete 11111111-AAAA-BBBB-CCCC-000000000004"
  assert_not_contains "$STUB_LOG" "simctl delete 11111111-AAAA-BBBB-CCCC-000000000003"
  assert_not_contains "$STUB_LOG" "simctl delete 11111111-AAAA-BBBB-CCCC-000000000005"
  # Dry-run with the opt-in: listed, never executed.
  : > "$STUB_LOG"
  DRY_RUN=true MDOCTOR_ALLOW_SIMULATOR_PRUNE=true clean_xcode > "$TMPHOME/dry.out" 2>&1 || true
  assert_not_contains "$STUB_LOG" "simctl delete 1111"
  assert_contains "$TMPHOME/dry.out" "\[DRY RUN\] xcrun simctl delete 11111111-AAAA-BBBB-CCCC-000000000001"
}
