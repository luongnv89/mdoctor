#!/usr/bin/env bash
#
# tests/helpers/bats_timeout.bash
# Workaround for bats-core #1206 under BATS_TEST_TIMEOUT (issue #258).
#
# bats_perform_test stores the countdown pid with `declare -r
# BATS_killer_pid=$!` inside a function, so the variable is local. When a
# test fails through errexit, bats_exit_trap runs after that function has
# unwound, `kill ""` misses, and the countdown subshell keeps the
# formatter pipe open: every ordinary failure then waits out the whole
# timeout. This shim keeps a global copy of the pid and kills it from the
# abort hook.
# https://github.com/bats-core/bats-core/issues/1206 (fix PR #1226)
#
# ponytail: remove once bats ships #1226 and tests/run.sh's BATS_SHA moves
# past it.
#
# Loaded through tests/helpers/assert.bash (or `load 'helpers/bats_timeout'`).
# A no-op outside a bats test process, and safe to load more than once.

if declare -F bats_start_timeout_countdown >/dev/null 2>&1 \
  && ! declare -F _mdoctor_bats_start_timeout_countdown_orig >/dev/null 2>&1; then
  # Keep bats' own body under a new name, then wrap it.
  eval "_mdoctor_bats_start_timeout_countdown_orig() $(declare -f bats_start_timeout_countdown | sed 1d)"
  bats_start_timeout_countdown() {
    _mdoctor_bats_start_timeout_countdown_orig "$@"
    _MDOCTOR_BATS_KILLER_PID=$!
  }
  bats_abort_timeout_countdown() {
    kill "${BATS_killer_pid:-${_MDOCTOR_BATS_KILLER_PID:-}}" >/dev/null 2>&1 || true
  }
fi
