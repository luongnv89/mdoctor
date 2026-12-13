#!/usr/bin/env bats
#
# Regression test for issue #288 (clean-3, clean-5): the apt cleanup
# names the packages `apt-get autoremove -y` would uninstall (dry-run and
# pre-flight), runs autoremove only when the simulation lists packages and
# never blind when it fails, and runs `apt-get clean`/`autoclean` only
# when the archives dir holds .deb files — an empty cache is 0 changes.
#
# Function-level: platform.sh fixes MDOCTOR_PLATFORM at source time, so a
# black-box ./mdoctor run cannot fake Debian on a macOS host. apt-get is a
# test-local stub (ahead of the hermetic tests/helpers/bin sudo stub, which
# execs it); MDOCTOR_APT_ARCHIVES_DIR points at a fixture.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup() {
  cd "$ROOT_DIR" || return 1
  T="$BATS_TEST_TMPDIR"
  export HOME="$T/home" MDOCTOR_DIR="$ROOT_DIR" MDOCTOR_DEBUG=false
  mkdir -p "$HOME" "$T/stubs" "$T/archives/partial"
  : >"$T/archives/lock"
  export MDOCTOR_APT_ARCHIVES_DIR="$T/archives"
  export STUB_LOG="$T/stub.log"
  : >"$STUB_LOG"
  export MDOCTOR_STUB_LOG="$STUB_LOG"
  _apt_stub 0 "Remv ut-dummy [1.0]"
  export PATH="$T/stubs:$ROOT_DIR/tests/helpers/bin:$PATH"
}

# _apt_stub RC [LINES...] — apt-get stub: logs argv; for `-s autoremove`
# prints LINES and exits RC, anything else exits 0.
_apt_stub() {
  local rc="$1"
  shift
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "apt-get %%s\\n" "$*" >>"$MDOCTOR_STUB_LOG"\n'
    printf 'if [ "$1" = "-s" ] && [ "$2" = "autoremove" ]; then\n'
    printf '  echo "Reading package lists..."\n'
    local l
    for l in "$@"; do
      printf '  echo %q\n' "$l"
    done
    printf '  exit %s\n' "$rc"
    printf 'fi\n'
    printf 'exit 0\n'
  } >"$T/stubs/apt-get"
  chmod +x "$T/stubs/apt-get"
}

# _run_apt DRY_RUN — source the libs and the module, run clean_apt_cache
# (and the pre-flight line first, as the engines do); output to $T/out.
_run_apt() {
  local dry="$1"
  DRY_RUN="$dry" bash -c '
    source lib/context.sh; mdoctor_context_init
    DRY_RUN="'"$dry"'"
    source lib/constants.sh; source lib/platform.sh; source lib/common.sh
    source lib/logging.sh; source lib/disk.sh; source lib/preflight.sh
    source lib/safety.sh
    LOGFILE="$HOME/clean.log"
    source cleanups/apt.sh
    op_session_start test
    apt_preflight_autoremove_line "  - %s"
    # clean -m apt sources the module again after the pre-flight.
    source cleanups/apt.sh
    clean_apt_cache; echo "rc=$?"
    echo "changes=$OP_ACTION_COUNT"
  ' >"$T/out" 2>&1
}

@test "dry-run names the packages autoremove would remove; empty cache is not cleaned" {
  _run_apt true
  assert_contains "$T/out" "apt autoremove: 1 package(s): ut-dummy"
  assert_contains "$T/out" "would remove package: ut-dummy"
  assert_contains "$T/out" "\\[DRY RUN\\] sudo apt-get autoremove -y"
  assert_contains "$T/out" "APT cache: nothing to clean"
  assert_not_contains "$T/out" "apt-get clean"
  assert_not_contains "$T/out" "apt-get autoclean"
  assert_contains "$T/out" "rc=0"
  assert_contains "$T/out" "changes=1"
  # The simulation ran once (pre-flight and module share the memo) and
  # nothing real was executed.
  [ "$(grep -c -- 'apt-get -s autoremove' "$STUB_LOG")" -eq 1 ] || { cat "$STUB_LOG"; fail "simulation not memoized"; }
  assert_not_contains "$STUB_LOG" "apt-get autoremove -y"
}

@test "an empty cache with no unused packages is zero changes" {
  _apt_stub 0
  _run_apt true
  assert_contains "$T/out" "apt autoremove: none"
  assert_contains "$T/out" "No unused packages to autoremove."
  assert_contains "$T/out" "APT cache: nothing to clean"
  assert_not_contains "$T/out" "autoremove -y"
  assert_contains "$T/out" "changes=0"
}

@test "a .deb in the archives dir runs clean and autoclean" {
  echo deb >"$T/archives/pkg_1.0_all.deb"
  _apt_stub 0
  _run_apt true
  assert_contains "$T/out" "\\[DRY RUN\\] sudo apt-get clean"
  assert_contains "$T/out" "\\[DRY RUN\\] sudo apt-get autoclean"
  assert_contains "$T/out" "changes=2"
}

@test "force mode removes the listed packages" {
  _run_apt false
  assert_contains "$T/out" "Removing unused auto-installed packages: ut-dummy"
  assert_contains "$STUB_LOG" "apt-get autoremove -y"
  assert_not_contains "$STUB_LOG" "apt-get clean"
}

@test "a failed simulation is 'could not determine' and never runs autoremove blind" {
  _apt_stub 100
  _run_apt false
  assert_contains "$T/out" "apt autoremove: could not determine"
  assert_contains "$T/out" "Unused packages: could not determine"
  assert_not_contains "$STUB_LOG" "apt-get autoremove -y"
}

@test "the apt registry description names autoremove" {
  grep -q 'register_module cleanup apt .*autoremove' "$ROOT_DIR/lib/registry.sh" ||
    fail "apt cleanup description does not mention autoremove"
}
