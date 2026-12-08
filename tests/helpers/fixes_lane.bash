#!/usr/bin/env bash
#
# tests/helpers/fixes_lane.bash
# Shared stub-PATH harness for the fixes/ test lane (issue #62).
#
# Loads the library environment a fix module expects (platform, common,
# logging, safety, colors), forces the platform branch under test via the
# exported MDOCTOR_PLATFORM predicate variable, prepends the argv-recording
# stub dirs to PATH and provides the exact-sequence assertion.
#
# Hermetic by construction: tests/run.sh prepends tests/helpers/bin
# (sudo/docker/apt-get shadowed); this loader re-prepends it together with
# tests/helpers/bin-macos so a bare `bats tests/test_fixes_lane.bats` run
# stays equally stubbed. The sudo stub records argv and refuses every
# command, so no lane test can reach a real privileged invocation.

FIX_LANE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# fix_lane_load_env — source the library stack a fix module needs, exactly
# as the mdoctor engine would before dispatching to a module function.
fix_lane_load_env() {
  # shellcheck source=/dev/null
  source "${FIX_LANE_ROOT}/lib/platform.sh"
  # shellcheck source=/dev/null
  source "${FIX_LANE_ROOT}/lib/common.sh"
  # shellcheck source=/dev/null
  source "${FIX_LANE_ROOT}/lib/logging.sh"
  # shellcheck source=/dev/null
  source "${FIX_LANE_ROOT}/lib/safety.sh"
  init_colors
  MDOCTOR_DIR="${FIX_LANE_ROOT}"
  export MDOCTOR_DIR
  # The fixes lane asserts command sequences via MDOCTOR_STUB_LOG; the
  # operations-log honour guard is issue #63 scope, so keep it off here.
  export OPLOG_ENABLED=false
}

# Platform forcing: predicates in lib/platform.sh read the exported
# MDOCTOR_PLATFORM variable, so each test pins the branch it exercises and
# the lane runs identically on macOS, Linux and Bash 3.2 CI lanes.
fix_lane_as_macos() { export MDOCTOR_PLATFORM="macos"; }
fix_lane_as_linux() { export MDOCTOR_PLATFORM="linux"; }

# fix_lane_stub_path — macOS-binary stubs first, hermetic bin/ right after.
fix_lane_stub_path() {
  export PATH="${FIX_LANE_ROOT}/tests/helpers/bin-macos:${FIX_LANE_ROOT}/tests/helpers/bin:${PATH}"
}

# fix_lane_sandbox_home BASE_DIR — sandboxed HOME under BASE_DIR/home with
# the macOS layout pre-created, so even the unprivileged cleanup steps a
# fix module triggers can only touch the sandbox. Sets HOME, LOGFILE and
# SANDBOX_HOME in the calling shell — callers must invoke it directly
# (never inside "$( ... )", which would subshell away the HOME export).
fix_lane_sandbox_home() {
  # Trust boundary: this function rm -rf's under "$1", so every base is
  # refused unless it provably sits inside the test fixture root (#257).
  # A base that is itself a symlink is refused before mkdir: its target is
  # somebody else's directory even when that target lies inside the root.
  # The canonical base (pwd -P resolves ".", ".." and symlinked ancestors
  # such as macOS /var -> /private/var) must then sit strictly under the
  # canonical fixture root; both sides are canonicalised so a root reached
  # through a symlink still matches. The root comes from the environment
  # only — fixture_root() falls back to $HOME, which is already the
  # sandbox when a test re-calls this function — and an unset or
  # unresolvable root refuses rather than skipping the check.
  # Residual: a base reached through a symlinked ancestor (or "link/.")
  # whose target is still inside the fixture root is accepted, and mkdir -p
  # runs before the containment check, so a refused out-of-root base can
  # leave empty directories behind (nothing is ever removed there).
  local given="${1:-}" base root
  case "${given//\//}" in
    "")
      echo "fix_lane_sandbox_home: non-empty BASE_DIR required, got '${1:-}'" >&2
      return 1
      ;;
  esac
  # [ -L "link/" ] follows the link, so test the name without its slashes.
  if [ -L "${given%"${given##*[!/]}"}" ]; then
    echo "fix_lane_sandbox_home: BASE_DIR '$given' is a symlink" >&2
    return 1
  fi
  base="$(mkdir -p "$given" && cd "$given" && pwd -P)" || {
    echo "fix_lane_sandbox_home: cannot create BASE_DIR '$given'" >&2
    return 1
  }
  if [ "$base" = "/" ]; then
    echo "fix_lane_sandbox_home: degenerate BASE_DIR resolves to /" >&2
    return 1
  fi
  root="${MDOCTOR_FIXTURE_ROOT:-${FIXTURE_ROOT:-}}"
  if [ -z "$root" ]; then
    echo "fix_lane_sandbox_home: no fixture root set (MDOCTOR_FIXTURE_ROOT or FIXTURE_ROOT)" >&2
    return 1
  fi
  root="$(cd "$root" 2>/dev/null && pwd -P)" || {
    echo "fix_lane_sandbox_home: cannot resolve fixture root '${MDOCTOR_FIXTURE_ROOT:-${FIXTURE_ROOT:-}}'" >&2
    return 1
  }
  case "$base" in
    "$root"/*) ;;
    *)
      echo "fix_lane_sandbox_home: BASE_DIR '$given' resolves to '$base', outside the fixture root '$root'" >&2
      return 1
      ;;
  esac
  local home="$base/home"
  rm -rf "$home"
  mkdir -p "$home/.Trash" "$home/Library/Caches" "$home/Library/Logs"
  # HOME must already be canonical: the safety validators compare every
  # canonical deletion target against roots resolved from HOME, so a
  # non-canonical HOME (macOS mktemp hands out /var/folders/... paths)
  # makes safe_remove_children refuse each sandboxed cleanup and the
  # force-mode canaries survive (macOS CI failure, 2026-09-08).
  export HOME="$home"
  export LOGFILE="$home/mdoctor.log"
  export SANDBOX_HOME="$home"
}

# fix_lane_begin LOGFILE — start one test: empty argv recorder, force mode
# so run_cmd_args really execs the stubs and the recorder sees every argv.
fix_lane_begin() {
  : >"$1"
  export MDOCTOR_STUB_LOG="$1"
  export DRY_RUN=false
}

# fix_lane_assert_sequence LOG EXPECTED_FILE — recorded argv must equal the
# expected sequence exactly, in order.
fix_lane_assert_sequence() {
  local log="$1" expected="$2" out
  out="$(mktemp "${TMPDIR:-/tmp}/mdoctor-fix-lane-diff.XXXXXX")"
  if ! diff -u "$expected" "$log" >"$out" 2>&1; then
    fail "Stub argv sequence mismatch:
$(cat "$out")"
  fi
  rm -f "$out"
}
