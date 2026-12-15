#!/usr/bin/env bats

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR
source "$ROOT_DIR/lib/context.sh"
mdoctor_context_init

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TEST_TMP
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-cmdparse.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"
}

teardown_file() {
  rm -rf "$TEST_TMP"
}

@test "help output lists global options for check, clean and fix" {
  ./mdoctor check --help >"$TEST_TMP/check_help.txt" 2>&1
  ./mdoctor clean --help >"$TEST_TMP/clean_help.txt" 2>&1
  ./mdoctor fix --help >"$TEST_TMP/fix_help.txt" 2>&1
  assert_contains "$TEST_TMP/check_help.txt" "--debug"
  assert_contains "$TEST_TMP/clean_help.txt" "--debug"
  assert_contains "$TEST_TMP/clean_help.txt" "--interactive"
  assert_contains "$TEST_TMP/clean_help.txt" "Whitelist file"
  assert_contains "$TEST_TMP/clean_help.txt" "Scope file"
  assert_contains "$TEST_TMP/fix_help.txt" "--debug"
}

@test "unknown clean option fails and names the option" {
  local rc=0
  ./mdoctor clean --not-a-real-option >"$TEST_TMP/clean_bad_option.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for invalid clean option"
  assert_contains "$TEST_TMP/clean_bad_option.txt" "Unknown option"
}

@test "unknown fix flag errors as an unknown option (not a target)" {
  # Task 1.2
  local rc=0
  ./mdoctor fix --nosuchflag >"$TEST_TMP/fix_bad_option.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for invalid fix option"
  assert_contains "$TEST_TMP/fix_bad_option.txt" "Unknown option"
}

@test "check --json with an unknown module leaves stdout empty" {
  local rc=0
  ./mdoctor check --json -m nosuchmodule >"$TEST_TMP/check_json_bad.out" 2>"$TEST_TMP/check_json_bad.err" || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for unknown module"
  [ ! -s "$TEST_TMP/check_json_bad.out" ] || fail "stdout not empty: $(cat "$TEST_TMP/check_json_bad.out")"
  assert_contains "$TEST_TMP/check_json_bad.err" "Unknown check module"
}

@test "macOS-only check and clean modules say macOS-only on Linux" {
  if [ "$(uname -s)" != "Linux" ]; then
    skip "Linux-only gate check"
  fi
  local rc=0
  ./mdoctor check -m homebrew >"$TEST_TMP/check_brew_linux.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for check -m homebrew on Linux"
  assert_contains "$TEST_TMP/check_brew_linux.txt" "macOS-only"
  rc=0
  ./mdoctor clean -m xcode >"$TEST_TMP/clean_xcode_linux.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for clean -m xcode on Linux"
  assert_contains "$TEST_TMP/clean_xcode_linux.txt" "macOS-only"
}

@test "macOS-only fix target refuses on Linux before any module code runs" {
  # Task 1.2: chown is never invoked (stub PATH records argv).
  if [ "$(uname -s)" != "Linux" ]; then
    skip "Linux-only gate check"
  fi
  export PATH="$ROOT_DIR/tests/helpers/bin:$PATH"
  : >"$TEST_TMP/fix-gate-stubs.log"
  export MDOCTOR_STUB_LOG="$TEST_TMP/fix-gate-stubs.log"
  local rc=0
  ./mdoctor fix permissions >"$TEST_TMP/fix_permissions_linux.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for fix permissions on Linux"
  assert_contains "$TEST_TMP/fix_permissions_linux.txt" "macOS-only"
  assert_not_contains "$TEST_TMP/fix-gate-stubs.log" "chown"
}

@test "each guarded fix module refuses on Linux and executes zero macOS-only binaries" {
  # Task 1.3: module-level proof — the dispatch gate above never reaches
  # module code.
  if [ "$(uname -s)" != "Linux" ]; then
    skip "Linux-only gate check"
  fi
  source "$ROOT_DIR/lib/platform.sh"
  source "$ROOT_DIR/lib/common.sh"
  init_colors
  MDOCTOR_DIR="$ROOT_DIR"
  export MDOCTOR_DIR
  export PATH="$ROOT_DIR/tests/helpers/bin-macos:$PATH"
  for _m in audio disk spotlight timemachine wifi bluetooth; do
    # shellcheck source=/dev/null
    source "$ROOT_DIR/fixes/${_m}.sh"
    : >"$TEST_TMP/fix-${_m}-stubs.log"
    export MDOCTOR_STUB_LOG="$TEST_TMP/fix-${_m}-stubs.log"
    local _rc=0
    _out="$(fix_${_m} 2>&1)" || _rc=$?
    [ "$_rc" -ne 0 ] || fail "Expected non-zero exit for fix ${_m} on Linux"
    echo "$_out" | grep -q "macOS-only" || fail "Expected macOS-only message for fix ${_m}"
    [ ! -s "$TEST_TMP/fix-${_m}-stubs.log" ] || fail "macOS-only binary executed by fix ${_m}: $(cat "$TEST_TMP/fix-${_m}-stubs.log")"
  done
}

@test "check-module allowlist rejects traversal without sourcing the payload" {
  # Task 3.3: the error text echoes the rejected name; the proof is the
  # missing canary: the payload file was never sourced.
  printf '#!/usr/bin/env bash\ntouch "%s/canary.txt"\n' "$TEST_TMP" >"$TEST_TMP/payload.sh"
  local rc=0
  ./mdoctor check -m ../../../../tmp/payload >"$TEST_TMP/check_traversal.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for traversal module name"
  assert_contains "$TEST_TMP/check_traversal.txt" "Unknown check module"
  [ ! -f "$TEST_TMP/canary.txt" ] || fail "Traversal module name sourced a file (canary exists)"
}

@test "module names with / or .. are rejected before path construction" {
  for _bad in "a/b" ".." "../apt" "-m"; do
    local rc=0
    ./mdoctor check -m "$_bad" >"$TEST_TMP/check_bad.txt" 2>&1 || rc=$?
    [ "${rc:-0}" -ne 0 ] || fail "Expected non-zero exit for module name '$_bad'"
  done
}

@test "existing-but-unregistered file is an unknown module, never a silent no-op" {
  local rc=0
  ./mdoctor check -m diagnose_performance >"$TEST_TMP/check_unreg.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for unregistered module file"
  assert_contains "$TEST_TMP/check_unreg.txt" "Unknown check module"
}

@test "-m/--module with no value errors cleanly for check and clean" {
  # Issue #105: under set -u a missing value crashed on
  # "$2: unbound variable"; the guard must name the flag and point at
  # 'mdoctor list' like the unknown-module error (issue #295).
  local rc=0
  ./mdoctor check -m >"$TEST_TMP/check_m_missing.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'check -m'"
  assert_contains "$TEST_TMP/check_m_missing.txt" "-m/--module requires a module name"
  assert_contains "$TEST_TMP/check_m_missing.txt" "Run 'mdoctor list' to see available modules."
  assert_not_contains "$TEST_TMP/check_m_missing.txt" "Available check modules"
  assert_not_contains "$TEST_TMP/check_m_missing.txt" "unbound variable"
  assert_not_contains "$TEST_TMP/check_m_missing.txt" "line "

  rc=0
  ./mdoctor check --module >"$TEST_TMP/check_module_missing.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'check --module'"
  assert_contains "$TEST_TMP/check_module_missing.txt" "-m/--module requires a module name"
  assert_not_contains "$TEST_TMP/check_module_missing.txt" "unbound variable"

  rc=0
  ./mdoctor clean -m >"$TEST_TMP/clean_m_missing.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'clean -m'"
  assert_contains "$TEST_TMP/clean_m_missing.txt" "-m/--module requires a module name"
  assert_contains "$TEST_TMP/clean_m_missing.txt" "Run 'mdoctor list' to see available modules."
  assert_not_contains "$TEST_TMP/clean_m_missing.txt" "Available modules"
  assert_not_contains "$TEST_TMP/clean_m_missing.txt" "unbound variable"
  assert_not_contains "$TEST_TMP/clean_m_missing.txt" "line "

  rc=0
  ./mdoctor clean --module >"$TEST_TMP/clean_module_missing.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'clean --module'"
  assert_contains "$TEST_TMP/clean_module_missing.txt" "-m/--module requires a module name"
  assert_not_contains "$TEST_TMP/clean_module_missing.txt" "unbound variable"
}

# _assert_name_error OUT ERR WANT_ERROR WANT_HINT — an unknown or missing
# module/target error: stdout empty, stderr exactly the error line and
# the 'mdoctor list' hint (issue #295).
_assert_name_error() {
  [ ! -s "$1" ] || fail "stdout not empty: $(cat "$1")"
  local want
  want="$(printf 'Error: %s\n%s' "$3" "$4")"
  [ "$(cat "$2")" = "$want" ] || fail "stderr: $(cat "$2") — want: $want"
}

@test "unknown or missing check/clean/fix names: one error line and a hint, all on stderr" {
  local mod_hint="Run 'mdoctor list' to see available modules."
  local tgt_hint="Run 'mdoctor list' to see available targets."
  local name rc
  for name in bogus_nope_xyz 'two words' '<b>"q"</b>' 'café'; do
    rc=0
    ./mdoctor check -m "$name" >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
    [ "$rc" -eq 1 ] || fail "check -m '$name' exited $rc, want 1"
    _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "Unknown check module: $name" "$mod_hint"

    rc=0
    ./mdoctor check --json -m "$name" >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
    [ "$rc" -eq 1 ] || fail "check --json -m '$name' exited $rc, want 1"
    _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "Unknown check module: $name" "$mod_hint"

    rc=0
    ./mdoctor clean -m "$name" >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
    [ "$rc" -eq 1 ] || fail "clean -m '$name' exited $rc, want 1"
    _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "Unknown cleanup module: $name" "$mod_hint"

    rc=0
    ./mdoctor fix "$name" >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
    [ "$rc" -eq 1 ] || fail "fix '$name' exited $rc, want 1"
    _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "Unknown fix target: $name" "$tgt_hint"
  done

  # A styled run (FORCE_COLOR) must not leak a version line or header box.
  rc=0
  FORCE_COLOR=1 ./mdoctor fix bogus_nope_xyz >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "styled fix bogus exited $rc, want 1"
  [ ! -s "$TEST_TMP/ne.out" ] || fail "styled fix: stdout not empty"
  FORCE_COLOR=1 ./mdoctor check -m bogus_nope_xyz >"$TEST_TMP/ne.out" 2>/dev/null || true
  [ ! -s "$TEST_TMP/ne.out" ] || fail "styled check: stdout not empty"
  FORCE_COLOR=1 ./mdoctor clean -m bogus_nope_xyz >"$TEST_TMP/ne.out" 2>/dev/null || true
  [ ! -s "$TEST_TMP/ne.out" ] || fail "styled clean: stdout not empty"

  # A missing name takes the same shape.
  for cmd in check clean; do
    rc=0
    ./mdoctor "$cmd" -m >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
    [ "$rc" -eq 1 ] || fail "$cmd -m exited $rc, want 1"
    _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "-m/--module requires a module name" "$mod_hint"
  done
  rc=0
  ./mdoctor fix >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "bare fix exited $rc, want 1"
  _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "fix requires a target" "$tgt_hint"

  # fix's unknown-option hint goes to stderr too.
  rc=0
  ./mdoctor fix --nosuchflag >"$TEST_TMP/ne.out" 2>"$TEST_TMP/ne.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "fix --nosuchflag exited $rc, want 1"
  _assert_name_error "$TEST_TMP/ne.out" "$TEST_TMP/ne.err" "Unknown option: --nosuchflag" "Run 'mdoctor fix --help' for available targets."
}

@test "fix rejects extra positional targets instead of overwriting the first" {
  local rc=0
  ./mdoctor fix dns apt >"$TEST_TMP/fix_extra.out" 2>"$TEST_TMP/fix_extra.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "fix dns apt exited $rc, want 1"
  _assert_name_error "$TEST_TMP/fix_extra.out" "$TEST_TMP/fix_extra.err" "Unknown argument: apt" "Usage: mdoctor fix [--debug] <target>"

  rc=0
  ./mdoctor fix bogus dns >"$TEST_TMP/fix_extra.out" 2>"$TEST_TMP/fix_extra.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "fix bogus dns exited $rc, want 1"
  _assert_name_error "$TEST_TMP/fix_extra.out" "$TEST_TMP/fix_extra.err" "Unknown argument: dns" "Usage: mdoctor fix [--debug] <target>"
}

@test "simulated Debian lane rejects pacman as Arch-only with empty stdout" {
  # pacman is Arch-family only (issue #295 registry filter, issue #292
  # fix-3 platform gate): on Debian the gate names the platform family
  # instead of the generic unknown-target error, exit 1, empty stdout.
  if [ "$(uname -s)" != "Linux" ]; then
    skip "Linux-only os-release lane simulation"
  fi
  local t="$TEST_TMP/fix-debian-rejects-pacman"
  mkdir -p "$t/home"
  printf 'ID=ubuntu\nID_LIKE=debian\nPRETTY_NAME="Ubuntu fixture"\n' >"$t/os-release"
  local rc=0
  HOME="$t/home" OPLOG_ENABLED=false MDOCTOR_OS_RELEASE="$t/os-release" \
    ./mdoctor fix pacman >"$t/out" 2>"$t/err" || rc=$?
  [ "$rc" -eq 1 ] || fail "Debian fix pacman exited $rc, want 1"
  [ ! -s "$t/out" ] || fail "stdout not empty: $(cat "$t/out")"
  [ "$(cat "$t/err")" = "Error: Fix target 'pacman' is Arch-only (running on Ubuntu fixture)." ] \
    || fail "stderr: $(cat "$t/err")"
}

@test "simulated Arch lane rejects apt as an unknown fix target with empty stdout" {
  # apt is Debian-family only; the same registry gate rejects it on Arch.
  if [ "$(uname -s)" != "Linux" ]; then
    skip "Linux-only os-release lane simulation"
  fi
  local t="$TEST_TMP/fix-arch-rejects-apt"
  mkdir -p "$t/home"
  printf 'ID=arch\nPRETTY_NAME="Arch fixture"\n' >"$t/os-release"
  local rc=0
  HOME="$t/home" OPLOG_ENABLED=false MDOCTOR_OS_RELEASE="$t/os-release" \
    ./mdoctor fix apt >"$t/out" 2>"$t/err" || rc=$?
  [ "$rc" -eq 1 ] || fail "Arch fix apt exited $rc, want 1"
  _assert_name_error "$t/out" "$t/err" "Unknown fix target: apt" "Run 'mdoctor list' to see available targets."
}

@test "simulated Debian derivative lane accepts apt and still rejects pacman" {
  # ID_LIKE=debian derivatives (MX Linux, Devuan re-spins, ...) are inside
  # the installer's supported Debian family, so the platform-filtered fix
  # registry must offer apt there too (review finding on issue #295).
  if [ "$(uname -s)" != "Linux" ]; then
    skip "Linux-only os-release lane simulation"
  fi
  local t="$TEST_TMP/fix-debian-derivative-apt"
  mkdir -p "$t/home"
  printf 'ID=mx\nID_LIKE=debian\nPRETTY_NAME="MX Linux fixture"\n' >"$t/os-release"

  local rc=0
  HOME="$t/home" OPLOG_ENABLED=false MDOCTOR_OS_RELEASE="$t/os-release" \
    ./mdoctor list >"$t/list.out" 2>"$t/list.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "derivative mdoctor list exited $rc, want 0: $(cat "$t/list.err")"
  grep -q "^fix	apt	" "$t/list.out" || fail "apt fix target missing from derivative 'mdoctor list'"
  if grep -q "^fix	pacman	" "$t/list.out"; then
    fail "pacman fix target present in derivative 'mdoctor list'"
  fi

  rc=0
  HOME="$t/home" OPLOG_ENABLED=false MDOCTOR_OS_RELEASE="$t/os-release" \
    ./mdoctor fix apt >"$t/out" 2>"$t/err" || rc=$?
  [ "$rc" -eq 0 ] || fail "derivative fix apt exited $rc, want 0: $(cat "$t/err")"
  grep -q "APT" "$t/out" || fail "derivative fix apt did not dispatch the APT module: $(cat "$t/out")"
  assert_not_contains "$t/err" "Unknown fix target: apt"

  rc=0
  HOME="$t/home" OPLOG_ENABLED=false MDOCTOR_OS_RELEASE="$t/os-release" \
    ./mdoctor fix pacman >"$t/pacman.out" 2>"$t/pacman.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "derivative fix pacman exited $rc, want 1"
  [ ! -s "$t/pacman.out" ] || fail "stdout not empty: $(cat "$t/pacman.out")"
  # Issue #292 fix-3: the gate names the platform family (MX Linux is
  # Debian-family, not Arch), replacing the old unknown-target wording.
  [ "$(cat "$t/pacman.err")" = "Error: Fix target 'pacman' is Arch-only (running on MX Linux fixture)." ] \
    || fail "stderr: $(cat "$t/pacman.err")"
}

@test "history rejects global and unknown flags without an unbound-variable crash" {
  # Issue #233: a raw flag reached history_show as COUNT and
  # `(( total > count ))` evaluated it as a variable under set -u —
  # `mdoctor history --debug` died with "debug: unbound variable".
  # -h/--help print the usage page since issue #295.
  for flag in --debug --not-a-real-option; do
    local rc=0
    ./mdoctor history "$flag" >"$TEST_TMP/history_flag.txt" 2>&1 || rc=$?
    [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'history $flag'"
    assert_contains "$TEST_TMP/history_flag.txt" "Unknown option"
    assert_not_contains "$TEST_TMP/history_flag.txt" "unbound variable"
  done
}

@test "history rejects a non-numeric count and extra positionals" {
  local rc=0
  ./mdoctor history bogus >"$TEST_TMP/history_bogus.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'history bogus'"
  assert_contains "$TEST_TMP/history_bogus.txt" "Invalid count"
  assert_not_contains "$TEST_TMP/history_bogus.txt" "unbound variable"

  for n in -1 0 00; do
    rc=0
    ./mdoctor history "$n" >"$TEST_TMP/history_bad_n.txt" 2>&1 || rc=$?
    [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'history $n'"
    assert_contains "$TEST_TMP/history_bad_n.txt" "Invalid count"
  done

  rc=0
  ./mdoctor history 5 3 >"$TEST_TMP/history_extra.txt" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "Expected non-zero exit for 'history 5 3'"
  assert_contains "$TEST_TMP/history_extra.txt" "Unknown argument"
}

@test "history still accepts no args and a bare count" {
  mkdir -p "$TEST_TMP/home"
  local rc=0
  HOME="$TEST_TMP/home" ./mdoctor history >"$TEST_TMP/history_ok.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "Expected exit 0 for bare 'history', got $rc"
  assert_contains "$TEST_TMP/history_ok.txt" "No history yet"

  rc=0
  HOME="$TEST_TMP/home" ./mdoctor history 5 >"$TEST_TMP/history_count.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "Expected exit 0 for 'history 5', got $rc"
  assert_contains "$TEST_TMP/history_count.txt" "No history yet"
}

@test "history treats leading-zero counts as decimal, not octal" {
  # Issue #241: `mdoctor history 08`/`09` passed the is_uint gate but
  # reached history_show's `(( total > count ))` as invalid octal,
  # leaking "value too great for base" to stderr while still exiting 0.
  # The arithmetic path only runs once history entries exist, so the
  # sandbox HOME below carries three fixture entries.
  mkdir -p "$TEST_TMP/home-octal/.mdoctor/history"
  local i
  for i in 1 2 3; do
    printf '{"timestamp":"2026-09-15T10:0%s:00Z","score":8%s,"rating":"good","warnings":%s,"failures":0}\n' \
      "$i" "$i" "$i" >"$TEST_TMP/home-octal/.mdoctor/history/20260915_10000${i}-1-${i}.json"
  done

  for n in 08 09; do
    local rc=0
    HOME="$TEST_TMP/home-octal" ./mdoctor history "$n" >"$TEST_TMP/history_octal_${n}.txt" 2>&1 || rc=$?
    [ "$rc" -eq 0 ] || fail "Expected exit 0 for 'history $n', got $rc"
    [ "$(grep -c '^2026-09-15T' "$TEST_TMP/history_octal_${n}.txt")" -eq 3 ] \
      || fail "Expected 3 history records for 'history $n'"
    assert_not_contains "$TEST_TMP/history_octal_${n}.txt" "value too great for base"
    assert_not_contains "$TEST_TMP/history_octal_${n}.txt" "unbound variable"
  done

  # Huge counts must show every row, not overflow (bad subscript / wrap).
  for n in 9223372036854775808 18446744073709551615; do
    local rc=0
    HOME="$TEST_TMP/home-octal" ./mdoctor history "$n" >"$TEST_TMP/history_huge.txt" 2>&1 || rc=$?
    [ "$rc" -eq 0 ] || fail "Expected exit 0 for 'history $n', got $rc"
    [ "$(grep -c '^2026-09-15T' "$TEST_TMP/history_huge.txt")" -eq 3 ] \
      || fail "Expected 3 history records for 'history $n'"
  done

  # Leading-zero counts must render exactly like their decimal forms.
  local rc=0
  HOME="$TEST_TMP/home-octal" ./mdoctor history 8 >"$TEST_TMP/history_8.txt" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "Expected exit 0 for 'history 8', got $rc"
  cmp -s "$TEST_TMP/history_8.txt" "$TEST_TMP/history_octal_08.txt" ||
    fail "Expected 'history 08' output to equal 'history 8'"
}

@test "info, list, benchmark, version and help reject unknown args cleanly" {
  # Issue #233: these commands bypass parse_common_args and used to
  # silently drop every argument (or crash on it). The Global Options
  # are documented only for the commands that parse them, so every
  # other command fails with a clean usage error instead.
  for cmd in info list benchmark version help; do
    local rc=0
    ./mdoctor "$cmd" --debug >"$TEST_TMP/${cmd}_debug.txt" 2>&1 || rc=$?
    [ "$rc" -ne 0 ] || fail "Expected non-zero exit for '$cmd --debug'"
    assert_contains "$TEST_TMP/${cmd}_debug.txt" "Unknown option"
    assert_not_contains "$TEST_TMP/${cmd}_debug.txt" "unbound variable"

    rc=0
    ./mdoctor "$cmd" bogus_positional >"$TEST_TMP/${cmd}_pos.txt" 2>&1 || rc=$?
    [ "$rc" -ne 0 ] || fail "Expected non-zero exit for '$cmd bogus_positional'"
    assert_contains "$TEST_TMP/${cmd}_pos.txt" "Unknown option"
    assert_not_contains "$TEST_TMP/${cmd}_pos.txt" "unbound variable"
  done
}

@test "info, list, history, benchmark, version and help accept -h/--help (issue #295)" {
  local cmd flag rc
  for cmd in info list history benchmark version; do
    for flag in -h --help; do
      rc=0
      ./mdoctor "$cmd" "$flag" >"$TEST_TMP/${cmd}_help.out" 2>"$TEST_TMP/${cmd}_help.err" || rc=$?
      [ "$rc" -eq 0 ] || fail "'$cmd $flag' exited $rc, want 0"
      grep -q "^Usage: mdoctor $cmd" "$TEST_TMP/${cmd}_help.out" || fail "'$cmd $flag' printed no usage line: $(cat "$TEST_TMP/${cmd}_help.out")"
      assert_contains "$TEST_TMP/${cmd}_help.out" "-h, --help"
      assert_contains "$TEST_TMP/${cmd}_help.out" "Example:"
      [ ! -s "$TEST_TMP/${cmd}_help.err" ] || fail "'$cmd $flag' wrote to stderr: $(cat "$TEST_TMP/${cmd}_help.err")"
    done
  done
  # benchmark --help must not run a single probe: its page is all it prints.
  ./mdoctor benchmark --help >"$TEST_TMP/bench_help.out" 2>&1
  assert_not_contains "$TEST_TMP/bench_help.out" "DNS resolution"
  # help -h / --help print the full help, like 'help help'.
  ./mdoctor help help >"$TEST_TMP/help_help_full.txt" 2>&1
  for flag in -h --help; do
    rc=0
    ./mdoctor help "$flag" >"$TEST_TMP/help_flag.txt" 2>&1 || rc=$?
    [ "$rc" -eq 0 ] || fail "'help $flag' exited $rc, want 0"
    cmp -s "$TEST_TMP/help_flag.txt" "$TEST_TMP/help_help_full.txt" || fail "'help $flag' differs from 'help help'"
  done
}

@test "help <command> shows that command's --help page" {
  for cmd in check clean fix diagnose update info benchmark history list version; do
    ./mdoctor "$cmd" --help >"$TEST_TMP/${cmd}_flag.txt" 2>&1
    ./mdoctor help "$cmd" >"$TEST_TMP/${cmd}_topic.txt" 2>&1 || fail "help $cmd exited non-zero"
    cmp -s "$TEST_TMP/${cmd}_flag.txt" "$TEST_TMP/${cmd}_topic.txt" || fail "help $cmd differs from $cmd --help"
  done
  ./mdoctor help help >"$TEST_TMP/help_help.txt" 2>&1 || fail "help help exited non-zero"
  assert_contains "$TEST_TMP/help_help.txt" "Usage"
}

@test "apt is accepted on Debian Linux and listed in help and list" {
  source "$ROOT_DIR/lib/platform.sh"
  is_debian || skip "Debian-family module"
  ./mdoctor check --help >"$TEST_TMP/check_help_apt.txt" 2>&1
  assert_contains "$TEST_TMP/check_help_apt.txt" "apt"
  ./mdoctor list >"$TEST_TMP/list_apt.txt" 2>&1
  grep -q "^check	apt	" "$TEST_TMP/list_apt.txt" || fail "apt check module not in 'mdoctor list'"
}

@test "pacman is accepted on Arch Linux and listed in help and list" {
  source "$ROOT_DIR/lib/platform.sh"
  is_arch || skip "Arch-family module"
  ./mdoctor check --help >"$TEST_TMP/check_help_pacman.txt" 2>&1
  assert_contains "$TEST_TMP/check_help_pacman.txt" "pacman"
  ./mdoctor list >"$TEST_TMP/list_pacman.txt" 2>&1
  grep -q "^check	pacman	" "$TEST_TMP/list_pacman.txt" || fail "pacman check module not in 'mdoctor list'"
}

# _u292 ARGS... — a usage error: exit 1, stdout empty, error + hint on
# stderr (issue #292, cli-basics-11).
_u292() {
  local rc=0
  ./mdoctor "$@" >"$TEST_TMP/u292.out" 2>"$TEST_TMP/u292.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "'mdoctor $*' exited $rc, want 1"
  [ ! -s "$TEST_TMP/u292.out" ] || fail "'mdoctor $*' printed to stdout: $(cat "$TEST_TMP/u292.out")"
  grep -q "^Error: " "$TEST_TMP/u292.err" || fail "'mdoctor $*' stderr lacks the error: $(cat "$TEST_TMP/u292.err")"
  grep -qE "^(Run 'mdoctor|Usage: mdoctor)" "$TEST_TMP/u292.err" \
    || fail "'mdoctor $*' stderr lacks the usage hint: $(cat "$TEST_TMP/u292.err")"
}

@test "usage errors: error and usage hint both on stderr, stdout empty (#292 cli-basics-11)" {
  _u292 bogus
  _u292 check --bogus
  _u292 clean --bogus
  _u292 diagnose --bogus
  _u292 update --bogus
  _u292 fix --bogus
  _u292 fix nosuch
  _u292 version extra
  _u292 list extra
  _u292 info extra
  _u292 benchmark extra
  _u292 help bogus
  _u292 history --bogus
  _u292 history 5 3
}

@test "global --debug before the subcommand is accepted like --no-color (#292 fix-7)" {
  mkdir -p "$TEST_TMP/home292"
  local rc=0
  HOME="$TEST_TMP/home292" OPLOG_ENABLED=false \
    ./mdoctor --debug fix dns >"$TEST_TMP/dbgfix.out" 2>"$TEST_TMP/dbgfix.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "'mdoctor --debug fix dns' exited $rc: $(cat "$TEST_TMP/dbgfix.err")"
  assert_not_contains "$TEST_TMP/dbgfix.err" "Unknown command"
  grep -q "\[DEBUG\]" "$TEST_TMP/dbgfix.err" \
    || fail "no [DEBUG] record for the global --debug run: $(cat "$TEST_TMP/dbgfix.err")"
  rc=0
  ./mdoctor --debug version >"$TEST_TMP/dbgver.out" 2>/dev/null || rc=$?
  [ "$rc" -eq 0 ] || fail "'mdoctor --debug version' exited $rc"
  grep -q "^mdoctor " "$TEST_TMP/dbgver.out" || fail "version output missing: $(cat "$TEST_TMP/dbgver.out")"
  # A --debug AFTER the subcommand stays command-scoped: history still
  # rejects it as an unknown option (issue #233, pinned above).
}
