#!/usr/bin/env bats
#
# test_clean_all_modules.bats
# A full `mdoctor clean` runs every registered cleanup module, removes the
# git worktrees that are safe to delete under --force, and ends with a
# summary: the modules cleaned, then every failed operation with a
# suggested manual fix.
#
# Hermetic: HOME sandbox, real git on throwaway repos, PATH stubs for
# docker/apt-get/sudo/brew/xcrun/pacman. Bash 3.2 compatible.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

C_OLD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
I_OLD=sha256:1111111111111111111111111111111111111111111111111111111111111111

setup() {
  cd "$ROOT_DIR" || return 1
  command -v git >/dev/null 2>&1 || skip "git not installed"
  FIXTURE_ROOT="$(fixture_root)"
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-cleanall.$(fixture_run_id).XXXXXX")"
  TMPHOME="$(cd "$TMPHOME" && pwd -P)"
  fixture_trap_cleanup "$TMPHOME"
  mkdir -p "$TMPHOME/.config/mdoctor" "$TMPHOME/stubs" "$TMPHOME/Projects"
  # macOS hosts have /Library/Logs/DiagnosticReports, which is out of scope.
  # Without the per-user directory crash_reports is fully blocked (exit 22).
  mkdir -p "$TMPHOME/Library/Logs/DiagnosticReports"
  printf '# empty whitelist for test\n' >"$TMPHOME/.config/mdoctor/cleanup_whitelist"
  STUB_LOG="$TMPHOME/stub.log"
  : >"$STUB_LOG"
  export TMPHOME STUB_LOG
  local tool
  for tool in brew xcrun pacman paccache yay paru; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$TMPHOME/stubs/$tool"
    chmod +x "$TMPHOME/stubs/$tool"
  done
  # One exited container and the image it uses.
  cat >"$TMPHOME/stubs/docker" <<STUB
#!/usr/bin/env bash
printf 'docker %s\n' "\$*" >>"$STUB_LOG"
case "\$1 \$2" in
  "ps "*) echo "$C_OLD|exited|old-web|180MB (virtual 639MB)" ;;
  "container inspect") echo "$C_OLD|$I_OLD" ;;
  "container rm") [ ! -f "$TMPHOME/fail-container" ] || exit 1 ;;
  "image ls") echo "$I_OLD|old-web-img|1.0|600MB" ;;
esac
exit 0
STUB
  chmod +x "$TMPHOME/stubs/docker"
  export PATH="$TMPHOME/stubs:$ROOT_DIR/tests/helpers/bin:$PATH"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_NOSYSTEM=1
  REPO="$TMPHOME/Projects/repo"
  git init -q "$REPO"
  git -C "$REPO" checkout -q -b main
  echo a >"$REPO/a"
  git -C "$REPO" add .
  git -C "$REPO" commit -qm init
  git -C "$REPO" worktree add -q "$TMPHOME/Projects/wt-old" -b old
  git -C "$REPO" worktree add -q "$TMPHOME/Projects/wt-dirty" -b dirty
  echo change >"$TMPHOME/Projects/wt-dirty/new-file"
  local stamp
  stamp="$(date -r "$(( $(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M 2>/dev/null ||
    date -d "@$(( $(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M)"
  find "$TMPHOME/Projects" -exec touch -t "$stamp" {} +
  git -C "$REPO" worktree add -q "$TMPHOME/Projects/wt-recent" -b recent
}

teardown() {
  [ -n "${TMPHOME:-}" ] && rm -rf "$TMPHOME"
  return 0
}

run_clean() {
  HOME="$TMPHOME" ./mdoctor clean "$@" >"$TMPHOME/out" 2>&1
}

# _force_shell SCRIPT — run SCRIPT in force mode with the safety libs.
_force_shell() {
  HOME="$TMPHOME" LOGFILE="$TMPHOME/run.log" bash -c '
    set -uo pipefail
    source lib/constants.sh; source lib/context.sh; source lib/platform.sh
    source lib/common.sh; source lib/logging.sh; source lib/safety.sh
    DRY_RUN=false
    safety_ledger_reset
    '"$1"
}

# _sets_for LANE — CLEANUP_STEPS, then the registry's cleanup names, each
# sorted on one line, with the platform predicates stubbed to LANE.
_sets_for() {
  LANE="$1" bash -c '
    source lib/platform.sh
    is_macos() { [ "$LANE" = macos ]; }
    is_linux() { [ "$LANE" != macos ]; }
    is_debian() { [ "$LANE" = debian ]; }
    is_arch() { [ "$LANE" = arch ]; }
    source lib/metadata.sh; source lib/registry.sh
    register_all_modules
    eval "$(sed -n "/^CLEANUP_STEPS=(/,/^export STEP_TOTAL=/p" cleanup.sh | grep -v "^export ")"
    printf "%s\n" "${CLEANUP_STEPS[@]}" | sort | tr "\n" " "; echo
    registry_names cleanup | tr " " "\n" | sort | tr "\n" " "; echo'
}

@test "the full run covers every registered cleanup module on every platform" {
  local lane out steps registered
  for lane in macos debian arch other; do
    out="$(_sets_for "$lane")"
    steps="$(printf '%s\n' "$out" | sed -n 1p)"
    registered="$(printf '%s\n' "$out" | sed -n 2p)"
    [ -n "$registered" ] || fail "$lane: no registered modules"
    [ "$steps" = "$registered" ] || fail "$lane: steps '$steps' vs registry '$registered'"
  done
  # Every listed step has its call in main().
  local m
  for m in trash caches logs downloads crash_reports ios_backups xcode browser worktrees reclaim dev_caches build_artifacts agent_scratch large_items apt pacman; do
    grep -q "^ *_cleanup_run_module $m clean_" cleanup.sh || fail "main() never runs $m"
  done
}

@test "full dry-run previews worktrees and containers, removes nothing" {
  run_clean
  assert_contains "$TMPHOME/out" "Safe to remove: ~/Projects/wt-old"
  assert_contains "$TMPHOME/out" "docker container rm $C_OLD"
  assert_not_contains "$STUB_LOG" " rm "
  assert_not_contains "$STUB_LOG" "prune"
  assert_dir_exists "$TMPHOME/Projects/wt-old"
  assert_contains "$TMPHOME/out" "Modules previewed ("
  assert_contains "$TMPHOME/out" "  - worktrees: 1 change(s) would apply"
  assert_not_contains "$TMPHOME/out" "Failed targets"
}

@test "clean -f removes the safe worktree only, and lists the modules cleaned" {
  run_clean -f --yes
  [ ! -d "$TMPHOME/Projects/wt-old" ] || fail "safe worktree kept: $(cat "$TMPHOME/out")"
  assert_dir_exists "$TMPHOME/Projects/wt-dirty"
  assert_dir_exists "$TMPHOME/Projects/wt-recent"
  git -C "$REPO" rev-parse --verify -q refs/heads/old >/dev/null || fail "branch deleted"
  # The pre-flight named it before the confirmation.
  grep -q "Worktree \[old\].*wt-old" "$TMPHOME/out" || fail "worktree missing from the pre-flight"
  assert_contains "$STUB_LOG" "docker container rm $C_OLD"
  assert_contains "$STUB_LOG" "docker image rm $I_OLD"
  assert_contains "$TMPHOME/out" "Modules cleaned ("
  assert_contains "$TMPHOME/out" "  - worktrees: 1 change(s)"
  assert_contains "$TMPHOME/out" "  - reclaim: 2 change(s)"
  assert_contains "$TMPHOME/out" "  - downloads: report only, never deletes"
  assert_not_contains "$TMPHOME/out" "Modules with failures"
  assert_not_contains "$TMPHOME/out" "No longer a candidate"
}

@test "clean -f without a confirmation removes no worktree" {
  printf 'n\n' | HOME="$TMPHOME" ./mdoctor clean -f >"$TMPHOME/out" 2>&1 || true
  assert_dir_exists "$TMPHOME/Projects/wt-old"
  assert_not_contains "$STUB_LOG" " rm "
}

@test "MDOCTOR_DOCKER_SAFE_PRUNE=false keeps containers and images in a full run" {
  MDOCTOR_DOCKER_SAFE_PRUNE=false run_clean -f --yes
  assert_not_contains "$STUB_LOG" " rm "
  assert_not_contains "$STUB_LOG" "prune"
  [ ! -d "$TMPHOME/Projects/wt-old" ] || fail "the Docker opt-out must not stop worktrees"
}

@test "a failed command is listed once with its suggested fix; other modules still run" {
  : >"$TMPHOME/fail-container"
  run run_clean -f --yes
  [ "$status" -ne 0 ] || fail "a failed operation must make the run exit nonzero"
  assert_contains "$TMPHOME/out" "Modules with failures (1 of "
  assert_contains "$TMPHOME/out" "  - reclaim: nothing changed, 1 failed, 1 skipped"
  assert_contains "$TMPHOME/out" "Failed targets (1):"
  assert_contains "$TMPHOME/out" "docker container rm $C_OLD — COMMAND_FAILED: exit 1"
  grep -q "    Fix: .*docker ps -a --filter id=$C_OLD.*docker container rm $C_OLD" "$TMPHOME/out" \
    || fail "no suggested fix: $(cat "$TMPHOME/out")"
  assert_contains "$STUB_LOG" "docker builder prune -af"
}

@test "styled clean -f shows the module table and the fix under the failure" {
  : >"$TMPHOME/fail-container"
  FORCE_COLOR=1 COLUMNS=120 HOME="$TMPHOME" ./mdoctor clean -f --yes 2>&1 |
    sed $'s/\033\\[[0-9;?]*[A-Za-z]//g' >"$TMPHOME/out" || true
  grep -q "reclaim .*failed" "$TMPHOME/out" || fail "reclaim row not failed: $(cat "$TMPHOME/out")"
  grep -q "downloads .*report only" "$TMPHOME/out" || fail "downloads row: $(cat "$TMPHOME/out")"
  assert_contains "$TMPHOME/out" "fix: see its state (docker ps -a"
}

@test "clean -i names the modules cleaned" {
  local n
  n="$(HOME="$TMPHOME" ./mdoctor clean -i </dev/null 2>&1 | sed -n 's/^ *\[\([0-9][0-9]*\)\] *worktrees .*/\1/p')"
  [ -n "$n" ] || fail "worktrees not in the picker"
  printf '%s\n' "$n" | HOME="$TMPHOME" ./mdoctor clean -i -f --yes >"$TMPHOME/out" 2>&1
  assert_contains "$TMPHOME/out" "Modules cleaned (1 of 1): worktrees"
}

@test "every failure kind gets a manual fix, with the path quoted" {
  local code out
  for code in 21 22 23 24 25 26 99; do
    out="$(_force_shell "safety_record_failure $code '$TMPHOME/a b' boom; safety_print_run_summary")"
    printf '%s\n' "$out" | grep -q "    Fix: .*a\\\\ b" || fail "code $code: $out"
  done
  # Another user's files outside HOME are never offered a recursive chown.
  out="$(_force_shell "safety_record_failure 24 /var/crash boom; safety_print_run_summary")"
  case "$out" in *chown*) fail "chown suggested outside HOME: $out" ;; esac
  # A missing binary is named, not the sudo in front of it.
  out="$(_force_shell "safety_command_fix 127 sudo paccache -r")"
  case "$out" in *"install paccache"*) ;; *) fail "missing binary: $out" ;; esac
}

@test "an out-of-scope crash directory is a skip, not a failed target" {
  # The macOS layout on any host: a per-user directory plus a system one
  # outside the deletion roots.
  local out
  out="$(_force_shell '
    platform_crash_dirs() { printf "%s\n" "$HOME/Library/Logs/DiagnosticReports" /usr/share; }
    _MDOCTOR_CONTEXT_READY=true; DAYS_OLD=30
    source cleanups/crash_reports.sh
    clean_crash_reports; echo "rc=$?"
    echo "failures=$(safety_ledger_failure_count)"
    safety_print_run_summary')"
  printf '%s\n' "$out" | grep -qx "rc=0" || fail "$out"
  printf '%s\n' "$out" | grep -qx "failures=0" || fail "$out"
  case "$out" in *"Failed targets"*) fail "skip listed as a failure: $out" ;; esac
  printf '%s\n' "$out" | grep -q "/usr/share.*outside the allowed deletion roots" || fail "$out"
}

@test "crash directories that are all out of scope are each a failed target" {
  local out dir
  mkdir -p "$TMPHOME/Documents" "$TMPHOME/Desktop"
  # The engine's own fallback runs too: it must have nothing to add.
  out="$(_force_shell '
    platform_crash_dirs() { printf "%s\n" "$HOME/Documents" "$HOME/Desktop"; }
    _MDOCTOR_CONTEXT_READY=true; DAYS_OLD=30
    source cleanups/crash_reports.sh
    rc=0; clean_crash_reports || rc=$?; echo "rc=$rc"
    safety_record_module_failure crash_reports "$rc" 0
    safety_print_run_summary')"
  printf '%s\n' "$out" | grep -qx "rc=22" || fail "$out"
  printf '%s\n' "$out" | grep -q "Failed targets (2):" || fail "$out"
  for dir in Documents Desktop; do
    printf '%s\n' "$out" | grep -q "  - $TMPHOME/$dir — PROTECTED_TARGET: " || fail "$dir not named: $out"
  done
  case "$out" in *"Skipped targets"*|*"then retry"*) fail "$out" ;; esac
}

# _crash_tree — copy the CLI to $TMPHOME/tree with the macOS crash layout on
# any host: a per-user directory in scope, plus one the run cannot delete
# from. Each holds an old report.
_crash_tree() {
  local dir stamp=202001010000
  CRASH_IN="$TMPHOME/Library/Logs/DiagnosticReports"
  CRASH_OUT="$TMPHOME/Documents/SystemReports"
  mkdir -p "$TMPHOME/tree" "$CRASH_OUT"
  cp -R mdoctor cleanup.sh lib cleanups checks fixes "$TMPHOME/tree/"
  cat >>"$TMPHOME/tree/lib/platform.sh" <<'STUB'
platform_crash_dirs() { printf '%s\n' "$HOME/Library/Logs/DiagnosticReports" "$HOME/Documents/SystemReports"; }
STUB
  for dir in "$CRASH_IN" "$CRASH_OUT"; do
    dd if=/dev/zero of="$dir/old.crash" bs=1024 count=4096 2>/dev/null
    touch -t "$stamp" "$dir/old.crash"
  done
}

# _crash_preflight full|module — the forced pre-flight alone, into
# $TMPHOME/out: the full run stops after it, and the module run is refused
# at the confirmation (no terminal, no --yes).
_crash_preflight() {
  if [ "$1" = full ]; then
    HOME="$TMPHOME" MDOCTOR_PREFLIGHT_ONLY=true "$TMPHOME/tree/cleanup.sh" --force \
      </dev/null >"$TMPHOME/out" 2>&1
  else
    HOME="$TMPHOME" MDOCTOR_ASSUME_YES=false "$TMPHOME/tree/mdoctor" clean -m crash_reports --force \
      </dev/null >"$TMPHOME/out" 2>&1 || true
  fi
  assert_contains "$TMPHOME/out" "Estimated reclaim size:"
  assert_file_exists "$CRASH_IN/old.crash"
}

@test "the full pre-flight lists only crash directories in scope (issue #308)" {
  _crash_tree
  _crash_preflight full
  assert_contains "$TMPHOME/out" "  - $CRASH_IN .*(~4.00 MB)"
  assert_not_contains "$TMPHOME/out" "$CRASH_OUT"
}

@test "the crash_reports pre-flight lists only crash directories in scope (issue #308)" {
  _crash_tree
  _crash_preflight module
  assert_contains "$TMPHOME/out" "  - Crash reports .*$CRASH_IN (~4.00 MB)"
  assert_not_contains "$TMPHOME/out" "$CRASH_OUT"
}

@test "the reclaim estimate leaves out crash files the run cannot delete (issue #308)" {
  local mode with without
  _crash_tree
  for mode in full module; do
    _crash_preflight "$mode"
    with="$(grep "Estimated reclaim size:" "$TMPHOME/out")"
    mv "$CRASH_OUT/old.crash" "$TMPHOME/parked.crash"
    _crash_preflight "$mode"
    without="$(grep "Estimated reclaim size:" "$TMPHOME/out")"
    mv "$TMPHOME/parked.crash" "$CRASH_OUT/old.crash"
    [ "$with" = "$without" ] || fail "$mode: out-of-scope bytes counted: $with, not $without"
  done
}

@test "the pre-flight scope check records no error (issue #308)" {
  _crash_tree
  _crash_preflight full
  _crash_preflight module
  # Nothing was tried there, so the operations log must not name it.
  if grep -r "SystemReports" "$TMPHOME/.config/mdoctor"; then
    fail "the scope check was logged as a blocked deletion"
  fi
}

@test "a module that fails without naming a target is itself listed with a fix" {
  local out
  out="$(_force_shell "safety_record_module_failure downloads 1 0; safety_record_module_failure logs 24 1
    safety_ledger_failure_count; safety_print_run_summary")"
  printf '%s\n' "$out" | grep -q "module downloads — UNKNOWN: exit 1" || fail "$out"
  printf '%s\n' "$out" | grep -q "    Fix: .*mdoctor clean -m downloads --debug" || fail "$out"
}
