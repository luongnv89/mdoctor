#!/usr/bin/env bats
#
# test_progress_note.bats
# Issue #293 (check-7): `check -m updates` / `-m apt` ran multi-second
# probes with no sign of life when stdout was not a terminal (no
# spinner). Each slow probe is now preceded by a "... <what>" note on
# stderr — only when the spinner is off, never under --json, and never
# on stdout, so status-line parsers and JSON consumers are unaffected.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/platform.sh"

setup_file() {
  cd "$ROOT_DIR" || return 1
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-pnote.$(fixture_run_id).XXXXXX")"
  export TEST_TMP
  fixture_trap_cleanup "$TEST_TMP"

  # Test-local probe stubs: the real softwareupdate contacts Apple's
  # servers (~5 s) and the suite ships no `apt` stub. apt-get and the
  # macOS mdutil come from the shared stub dirs.
  STUB_DIR="$TEST_TMP/stub-bin"
  export STUB_DIR
  mkdir -p "$STUB_DIR"
  cat > "$STUB_DIR/softwareupdate" <<'STUBEOF'
#!/usr/bin/env bash
echo "No new software available."
STUBEOF
  cat > "$STUB_DIR/apt" <<'STUBEOF'
#!/usr/bin/env bash
echo "Listing..."
STUBEOF
  chmod +x "$STUB_DIR/softwareupdate" "$STUB_DIR/apt"
  STUB_PATH="$STUB_DIR:$ROOT_DIR/tests/helpers/bin-macos:$ROOT_DIR/tests/helpers/bin:$PATH"
  export STUB_PATH
}

teardown_file() {
  rm -rf "$TEST_TMP"
}

setup() {
  export TEST_BASE="$TEST_TMP/$BATS_TEST_NUMBER"
  mkdir -p "$TEST_BASE/home"
}

# The note naming the update listing this platform's module probes.
_updates_note() {
  if is_macos; then
    printf '%s\n' '... checking for macOS updates (softwareupdate -l'
  else
    printf '%s\n' '... listing upgradable packages (apt list --upgradable)'
  fi
}

@test "check -m updates piped: progress note on stderr, stdout untouched" {
  HOME="$TEST_BASE/home" PATH="$STUB_PATH" \
    ./mdoctor check -m updates > "$TEST_BASE/out" 2> "$TEST_BASE/err"
  grep -qF -- "$(_updates_note)" "$TEST_BASE/err" \
    || fail "no progress note on stderr: $(cat "$TEST_BASE/err")"
  if ! is_macos; then
    grep -qF -- '... simulating an upgrade to find security updates (apt-get -s upgrade)' "$TEST_BASE/err" \
      || fail "no note before the upgrade simulation: $(cat "$TEST_BASE/err")"
  fi
  if grep -q '^\.\.\. ' "$TEST_BASE/out"; then
    fail "progress note leaked to stdout: $(cat "$TEST_BASE/out")"
  fi
  assert_contains "$TEST_BASE/out" "Done."
}

# Called directly: once a spinner worker spawns, the run's stderr no
# longer reaches the caller, so a CLI run cannot show this gate.
@test "progress_note: silent when the spinner is wanted, one stderr line when not" {
  local script='source lib/platform.sh; source lib/common.sh; progress_note "probing (x -y)"'
  MDOCTOR_SPINNER_FORCE=1 bash -c "$script" > "$TEST_BASE/on.out" 2> "$TEST_BASE/on.err"
  [ ! -s "$TEST_BASE/on.err" ] || fail "note printed with the spinner wanted: $(cat "$TEST_BASE/on.err")"
  [ ! -s "$TEST_BASE/on.out" ] || fail "note printed on stdout: $(cat "$TEST_BASE/on.out")"
  MDOCTOR_SPINNER_FORCE= bash -c "$script" > "$TEST_BASE/off.out" 2> "$TEST_BASE/off.err"
  [ "$(cat "$TEST_BASE/off.err")" = "... probing (x -y)" ] \
    || fail "expected one note line on stderr, got: $(cat "$TEST_BASE/off.err")"
  [ ! -s "$TEST_BASE/off.out" ] || fail "note printed on stdout: $(cat "$TEST_BASE/off.out")"
}

@test "check -m updates --json prints no progress note and stays parseable" {
  HOME="$TEST_BASE/home" PATH="$STUB_PATH" \
    ./mdoctor check -m updates --json > "$TEST_BASE/out" 2> "$TEST_BASE/err"
  if grep -q '^\.\.\. ' "$TEST_BASE/err" "$TEST_BASE/out"; then
    fail "progress note under --json: $(cat "$TEST_BASE/err")"
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$TEST_BASE/out" \
      || fail "--json output does not parse: $(cat "$TEST_BASE/out")"
  elif command -v jq >/dev/null 2>&1; then
    jq empty "$TEST_BASE/out" || fail "--json output does not parse: $(cat "$TEST_BASE/out")"
  else
    skip "no JSON parser (python3 or jq) on this host"
  fi
}

@test "check -m apt piped: a progress note before each slow apt probe" {
  is_debian || skip "Debian-family module"
  HOME="$TEST_BASE/home" PATH="$STUB_PATH" \
    ./mdoctor check -m apt > "$TEST_BASE/out" 2> "$TEST_BASE/err"
  local note
  for note in '... listing held packages (apt-mark showhold)' \
    '... auditing installed packages (dpkg --audit)' \
    '... measuring the APT cache (/var/cache/apt/archives)' \
    '... simulating autoremove (apt-get -s autoremove)'; do
    grep -qF -- "$note" "$TEST_BASE/err" || fail "missing note '$note': $(cat "$TEST_BASE/err")"
  done
  if grep -q '^\.\.\. ' "$TEST_BASE/out"; then
    fail "progress note leaked to stdout: $(cat "$TEST_BASE/out")"
  fi
}
