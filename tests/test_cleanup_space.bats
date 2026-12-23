#!/usr/bin/env bats
#
# test_cleanup_space.bats
# The space modules: build_artifacts (idle, git-ignored build output),
# agent_scratch (idle Claude Code scratch directories) and large_items
# (listed; deleted only when named with --items).
#
# Hermetic: HOME sandbox, real git on throwaway repos, PATH stubs for
# docker/xcrun/ollama. Bash 3.2 compatible.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup() {
  cd "$ROOT_DIR" || return 1
  command -v git >/dev/null 2>&1 || skip "git not installed"
  FIXTURE_ROOT="$(fixture_root)"
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-space.$(fixture_run_id).XXXXXX")"
  TMPHOME="$(cd "$TMPHOME" && pwd -P)"
  fixture_trap_cleanup "$TMPHOME"
  mkdir -p "$TMPHOME/.config/mdoctor" "$TMPHOME/stubs" "$TMPHOME/.cache"
  printf '# empty whitelist for test\n' >"$TMPHOME/.config/mdoctor/cleanup_whitelist"
  STUB_LOG="$TMPHOME/stub.log"
  : >"$STUB_LOG"
  local tool
  for tool in brew ollama pacman paccache; do
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s $*" >>"%s"\n' "$tool" "$STUB_LOG" >"$TMPHOME/stubs/$tool"
  done
  cat >"$TMPHOME/stubs/docker" <<STUB
#!/usr/bin/env bash
printf 'docker %s\n' "\$*" >>"$STUB_LOG"
case "\$*" in
  "system df -v"*) printf '%s\n' 'idle-db|0|2GB' 'used-db|1|3GB' ;;
esac
exit 0
STUB
  cat >"$TMPHOME/stubs/xcrun" <<STUB
#!/usr/bin/env bash
printf 'xcrun %s\n' "\$*" >>"$STUB_LOG"
case "\$*" in
  "simctl list devices")
    echo '-- iOS 26.5 --'
    echo '    iPhone (Pro) (11111111-2222-3333-4444-555555555555) (Shutdown) '
    echo '    iPad (99999999-2222-3333-4444-555555555555) (Booted) ' ;;
esac
exit 0
STUB
  chmod +x "$TMPHOME"/stubs/*
  export PATH="$TMPHOME/stubs:$ROOT_DIR/tests/helpers/bin:$PATH"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_NOSYSTEM=1
  # KB-size fixtures, and a scratch root no real session uses.
  export MDOCTOR_SPACE_MIN_KB=1 MDOCTOR_LARGE_ITEM_MIN_KB=8
  export MDOCTOR_AGENT_SCRATCH_ROOT="$TMPHOME/.cache/claude-scratch"
}

teardown() {
  [ -n "${TMPHOME:-}" ] && rm -rf "$TMPHOME"
  return 0
}

_blob() {
  mkdir -p "$(dirname "$1")"
  dd if=/dev/zero of="$1" bs=1024 count="${2:-16}" 2>/dev/null
}

# _project DIR MARKER OUT — a repository with project file MARKER that
# ignores its build output directory OUT.
_project() {
  mkdir -p "$1"
  git init -q "$1"
  : >"$1/$2"
  echo "$3" >"$1/.gitignore"
  git -C "$1" add . && git -C "$1" commit -qm init
  _blob "$1/$3/out.bin"
}

# _age PATH... — push every mtime 30 days back.
_age() {
  local stamp
  stamp="$(date -r "$(( $(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M 2>/dev/null ||
    date -d "@$(( $(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M)"
  find "$@" -exec touch -t "$stamp" {} +
}

run_clean() {
  HOME="$TMPHOME" ./mdoctor clean "$@" >"$TMPHOME/out" 2>&1 </dev/null
}

@test "build_artifacts finds projects outside the default roots and removes idle output only" {
  # buildspace is not a default scope root: it is found by its repositories.
  local b="$TMPHOME/buildspace/me"
  _project "$b/rust" Cargo.toml target
  _project "$b/swift" Package.swift .build
  _project "$b/fresh" Cargo.toml target
  _age "$b/rust" "$b/swift"

  run_clean -m build_artifacts
  assert_contains "$TMPHOME/out" "Build output: ~/buildspace/me/rust/target"
  assert_contains "$TMPHOME/out" "Keeping: ~/buildspace/me/fresh/target .*active within the last 7 days"
  assert_dir_exists "$b/rust/target"

  run_clean -m build_artifacts --force --yes
  [ ! -d "$b/rust/target" ] || fail "idle output kept: $(cat "$TMPHOME/out")"
  [ ! -d "$b/swift/.build" ] || fail "idle output kept: $(cat "$TMPHOME/out")"
  assert_dir_exists "$b/fresh/target"
  [ -f "$b/rust/Cargo.toml" ] || fail "project file deleted"
}

@test "build_artifacts keeps a directory that only looks like build output" {
  local b="$TMPHOME/Projects"
  # No project file beside it.
  _project "$b/plain" README target
  # Not ignored by git.
  _project "$b/shown" Cargo.toml target
  : >"$b/shown/.gitignore"
  # Ignored, but a file in it is tracked.
  _project "$b/tracked" Cargo.toml target
  git -C "$b/tracked" add -f target/out.bin
  # No repository at all.
  mkdir -p "$b/loose"
  : >"$b/loose/Cargo.toml"
  _blob "$b/loose/target/out.bin"
  _age "$b"

  run_clean -m build_artifacts --force --yes
  local d
  for d in plain shown tracked loose; do assert_dir_exists "$b/$d/target"; done
  assert_contains "$TMPHOME/out" "shown/target .*not ignored by git"
  assert_contains "$TMPHOME/out" "Keeping: ~/Projects/tracked/target"
  assert_contains "$TMPHOME/out" "loose/target .*not in a git repository"
  assert_not_contains "$TMPHOME/out" "plain/target"
}

@test "build_artifacts honours the whitelist, the scope excludes and a running program" {
  local b="$TMPHOME/Projects" pid
  _project "$b/white" Cargo.toml target
  _project "$b/excluded" Cargo.toml target
  _project "$b/running" Cargo.toml target
  echo 'while :; do sleep 1; done' >"$b/running/target/app"
  _age "$b"
  echo "$b/white/target" >"$TMPHOME/.config/mdoctor/cleanup_whitelist"
  echo "EXCLUDE_GLOB=*/excluded/target" >"$TMPHOME/.config/mdoctor/cleanup_scope.conf"
  bash "$b/running/target/app" >/dev/null 2>&1 3>&- &
  pid=$!
  run_clean -m build_artifacts --force --yes
  kill "$pid" 2>/dev/null || true
  assert_dir_exists "$b/white/target"
  assert_dir_exists "$b/excluded/target"
  assert_dir_exists "$b/running/target"
  assert_contains "$TMPHOME/out" "white/target .*whitelisted"
  assert_contains "$TMPHOME/out" "excluded/target .*excluded by cleanup scope"
  assert_contains "$TMPHOME/out" "running/target .*in use by a running program"
}

@test "the deletion roots admit build output, never its parents, contents or look-alikes" {
  _project "$TMPHOME/Projects/r" Cargo.toml target
  mkdir -p "$TMPHOME/Projects/x/build" "$TMPHOME/target"
  : >"$TMPHOME/Cargo.toml"
  HOME="$TMPHOME" bash -c '
    source lib/constants.sh; source lib/platform.sh; source lib/common.sh; source lib/logging.sh; source lib/safety.sh
    is_deletable_path "$HOME/Projects/r/target" || exit 1
    for p in "$HOME/Projects/r" "$HOME/Projects/r/src" "$HOME/Projects/r/target/out.bin" "$HOME/Projects/x/build" "$HOME/target"; do
      ! is_deletable_path "$p" || { echo "admitted $p"; exit 1; }
    done'
}

@test "a forced build_artifacts without a recorded plan removes nothing" {
  _project "$TMPHOME/Projects/r" Cargo.toml target
  _age "$TMPHOME/Projects"
  run env HOME="$TMPHOME" LOGFILE="$TMPHOME/log" bash -c '
    set -uo pipefail
    source lib/constants.sh; source lib/context.sh; source lib/platform.sh; source lib/common.sh
    source lib/logging.sh; source lib/safety.sh; mdoctor_context_init
    source cleanups/build_artifacts.sh
    DRY_RUN=false; clean_build_artifacts'
  [ "$status" -eq 26 ] || fail "status $status: $output"
  assert_dir_exists "$TMPHOME/Projects/r/target"
}

@test "agent_scratch removes idle sessions and keeps active, dirty and unpushed ones" {
  local s="$MDOCTOR_AGENT_SCRATCH_ROOT/s"
  _blob "$s/100/scratchpad/f.bin"
  _blob "$MDOCTOR_AGENT_SCRATCH_ROOT/-Users-me-app/uuid/tasks/f.bin"
  _blob "$s/200/scratchpad/f.bin"
  _project "$s/300/scratchpad/wip" Cargo.toml target
  echo change >"$s/300/scratchpad/wip/new-file"
  git init -q --bare "$TMPHOME/origin.git"
  _project "$s/400/scratchpad/ahead" Cargo.toml target
  git -C "$s/400/scratchpad/ahead" remote add origin "$TMPHOME/origin.git"
  _project "$s/500/scratchpad/local" Cargo.toml target
  _age "$MDOCTOR_AGENT_SCRATCH_ROOT"
  touch "$s/200/scratchpad/f.bin"
  # No long-running claude process may raise the threshold in this test.
  printf '#!/usr/bin/env bash\nexit 0\n' >"$TMPHOME/stubs/ps"
  chmod +x "$TMPHOME/stubs/ps"

  run_clean -m agent_scratch --force --yes
  [ ! -d "$s/100" ] || fail "idle session kept: $(cat "$TMPHOME/out")"
  [ ! -d "$MDOCTOR_AGENT_SCRATCH_ROOT/-Users-me-app/uuid" ] || fail "idle project session kept"
  [ ! -d "$s/500" ] || fail "clean repository without a remote kept"
  assert_dir_exists "$s/200"
  assert_dir_exists "$s/300"
  assert_dir_exists "$s/400"
  assert_contains "$TMPHOME/out" "s/300 .*uncommitted files in wip"
  assert_contains "$TMPHOME/out" "s/400 .*unpushed commits in ahead"
}

@test "a sandboxed HOME never reaches the account's real scratch directory" {
  unset MDOCTOR_AGENT_SCRATCH_ROOT
  local out
  out="$(HOME="$TMPHOME" bash -c '
    source lib/constants.sh; source lib/platform.sh; source lib/common.sh; source lib/logging.sh
    source lib/space_scan.sh
    space_agent_scratch_root')"
  [ -z "$out" ] || fail "would scan $out"
}

@test "nothing is removed when the running programs cannot be listed" {
  _project "$TMPHOME/Projects/r" Cargo.toml target
  _blob "$MDOCTOR_AGENT_SCRATCH_ROOT/s/100/f.bin"
  _blob "$TMPHOME/.android/avd/pixel.avd/userdata.img" 48
  _age "$TMPHOME/Projects" "$MDOCTOR_AGENT_SCRATCH_ROOT"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$TMPHOME/stubs/ps"
  chmod +x "$TMPHOME/stubs/ps"
  run_clean -m build_artifacts --force --yes
  assert_dir_exists "$TMPHOME/Projects/r/target"
  assert_contains "$TMPHOME/out" "could not check for running programs"
  run_clean -m agent_scratch --force --yes
  assert_dir_exists "$MDOCTOR_AGENT_SCRATCH_ROOT/s/100"
  run_clean -m large_items --items avd:pixel --force --yes
  assert_dir_exists "$TMPHOME/.android/avd/pixel.avd"
}

@test "large_items keeps an Android emulator that is running" {
  _blob "$TMPHOME/.android/avd/pixel.avd/userdata.img" 48
  _blob "$TMPHOME/.android/avd/pixel_2.avd/userdata.img" 48
  printf '#!/usr/bin/env bash\necho "/sdk/emulator/qemu-system-aarch64 -avd pixel"\n' >"$TMPHOME/stubs/ps"
  chmod +x "$TMPHOME/stubs/ps"
  run_clean -m large_items --items avd:pixel,avd:pixel_2 --force --yes
  assert_dir_exists "$TMPHOME/.android/avd/pixel.avd"
  [ ! -e "$TMPHOME/.android/avd/pixel_2.avd" ] || fail "the idle emulator was kept: $(cat "$TMPHOME/out")"
}

@test "agent_scratch keeps everything newer than the oldest running claude session" {
  _blob "$MDOCTOR_AGENT_SCRATCH_ROOT/s/100/f.bin"
  _age "$MDOCTOR_AGENT_SCRATCH_ROOT"
  printf '#!/usr/bin/env bash\necho "40-01:02:03 /opt/bin/claude --resume x"\n' >"$TMPHOME/stubs/ps"
  chmod +x "$TMPHOME/stubs/ps"
  run_clean -m agent_scratch --force --yes
  assert_dir_exists "$MDOCTOR_AGENT_SCRATCH_ROOT/s/100"
  assert_contains "$TMPHOME/out" "active within the last 41 days"
}

# _large_fixture — one item of each kind that needs no tool to be found.
_large_fixture() {
  _blob "$TMPHOME/.cache/huggingface/hub/models--org--big/blobs/x" 64
  _blob "$TMPHOME/.cache/huggingface/hub/models--org--other/blobs/x" 32
  mkdir -p "$TMPHOME/.ollama/models/manifests/registry.ollama.ai/library/qwen"
  echo '{"layers":[{"size":2000000},{"size": 2000000}]}' \
    >"$TMPHOME/.ollama/models/manifests/registry.ollama.ai/library/qwen/14b"
  _blob "$TMPHOME/.android/avd/pixel.avd/userdata.img" 48
  echo path=x >"$TMPHOME/.android/avd/pixel.ini"
}

@test "large_items lists each item with a key and deletes nothing unasked" {
  _large_fixture
  run_clean -m large_items
  local key
  for key in hf:models--org--big hf:models--org--other ollama:qwen:14b avd:pixel volume:idle-db; do
    assert_contains "$TMPHOME/out" "key: $key"
  done
  # A volume a container uses is not offered.
  assert_not_contains "$TMPHOME/out" "used-db"
  run_clean -m large_items --force --yes
  assert_contains "$TMPHOME/out" "No items chosen: nothing was deleted"
  # A value in the environment is not a choice.
  MDOCTOR_LARGE_ITEMS=hf:models--org--big run_clean -m large_items --force --yes
  assert_dir_exists "$TMPHOME/.cache/huggingface/hub/models--org--big"
}

@test "large_items --items deletes exactly the named items" {
  _large_fixture
  run_clean -m large_items --items hf:models--org--big,avd:pixel
  assert_dir_exists "$TMPHOME/.cache/huggingface/hub/models--org--big"
  assert_contains "$TMPHOME/out" "DRY RUN.*models--org--big"

  run_clean -m large_items --items hf:models--org--big,avd:pixel --items ollama:qwen:14b,volume:idle-db --force --yes
  [ ! -e "$TMPHOME/.cache/huggingface/hub/models--org--big" ] || fail "$(cat "$TMPHOME/out")"
  [ ! -e "$TMPHOME/.android/avd/pixel.avd" ] || fail "avd kept"
  [ ! -e "$TMPHOME/.android/avd/pixel.ini" ] || fail "avd ini kept"
  assert_dir_exists "$TMPHOME/.cache/huggingface/hub/models--org--other"
  assert_contains "$STUB_LOG" "ollama rm qwen:14b"
  assert_contains "$STUB_LOG" "docker volume rm idle-db"
}

@test "large_items rejects an unknown key before deleting the known one" {
  _large_fixture
  run run_clean -m large_items --items hf:models--org--big,hf:nope --force --yes
  [ "$status" -ne 0 ] || fail "accepted an unknown key"
  assert_contains "$TMPHOME/out" "'hf:nope' is not a listed item"
  assert_dir_exists "$TMPHOME/.cache/huggingface/hub/models--org--big"
  run run_clean -m trash --items hf:models--org--big
  [ "$status" -ne 0 ] || fail "--items accepted for another module"
}

@test "large_items offers shut down simulators only" {
  source lib/platform.sh
  is_macos || skip "macOS only"
  _blob "$TMPHOME/Library/Developer/CoreSimulator/Devices/11111111-2222-3333-4444-555555555555/d" 64
  _blob "$TMPHOME/Library/Developer/CoreSimulator/Devices/99999999-2222-3333-4444-555555555555/d" 64
  run_clean -m large_items --items sim:11111111-2222-3333-4444-555555555555 --force --yes
  assert_contains "$STUB_LOG" "xcrun simctl delete 11111111-2222-3333-4444-555555555555"
  run run_clean -m large_items --items sim:99999999-2222-3333-4444-555555555555 --force --yes
  [ "$status" -ne 0 ] || fail "a booted simulator was accepted"
}

@test "a full forced clean removes idle build output and only lists large items" {
  _large_fixture
  _project "$TMPHOME/buildspace/r" Cargo.toml target
  _age "$TMPHOME/buildspace"
  run_clean --force --yes || true
  [ ! -d "$TMPHOME/buildspace/r/target" ] || fail "idle output kept: $(cat "$TMPHOME/out")"
  assert_dir_exists "$TMPHOME/.android/avd/pixel.avd"
  assert_contains "$TMPHOME/out" "key: avd:pixel"
  assert_contains "$TMPHOME/out" "  - large_items: report only, never deletes"
  assert_not_contains "$STUB_LOG" "ollama rm"
  assert_not_contains "$STUB_LOG" "volume rm"
}

@test "dev_caches cleans a cache that is too large to size in time" {
  _blob "$TMPHOME/.cache/uv/archive-v0/x"
  HOME="$TMPHOME" LOGFILE="$TMPHOME/log" bash -c '
    set -uo pipefail
    source lib/constants.sh; source lib/context.sh; source lib/platform.sh; source lib/common.sh
    source lib/logging.sh; source lib/safety.sh; source lib/cleanup_scope.sh; mdoctor_context_init
    source cleanups/dev_caches.sh
    size_cache_kb() { MDOCTOR_SIZE_KB=""; case "$1" in */.cache/uv) return 124 ;; esac; return 2; }
    dev_caches_docker_up() { return 127; }
    DRY_RUN=false; clean_dev_caches' >"$TMPHOME/out" 2>&1
  [ ! -d "$TMPHOME/.cache/uv/archive-v0" ] || fail "uv cache kept: $(cat "$TMPHOME/out")"
  assert_contains "$TMPHOME/out" "uv cache: size unknown"
}

@test "the storage check reports build output and scratch, and creates no config" {
  _project "$TMPHOME/buildspace/r" Cargo.toml target
  _blob "$MDOCTOR_AGENT_SCRATCH_ROOT/s/100/f.bin"
  rm -rf "$TMPHOME/.config"
  HOME="$TMPHOME" bash -c '
    set -uo pipefail
    source lib/constants.sh; source lib/context.sh; mdoctor_context_init
    source lib/platform.sh; source lib/common.sh; source lib/logging.sh; source lib/disk.sh; source lib/preflight.sh
    source checks/storage.sh
    init_colors
    MDOCTOR_REPORT_MIN_KB=0 MDOCTOR_STORAGE_ACTION_MIN_KB=0
    _storage_scan_build_artifacts; _storage_scan_agent_scratch; _storage_emit_actions
    printf "%s\n" "${ACTIONS[@]}"' >"$TMPHOME/out" 2>&1
  assert_contains "$TMPHOME/out" "Build output (1 found)"
  assert_contains "$TMPHOME/out" "run 'mdoctor clean -m build_artifacts'"
  assert_contains "$TMPHOME/out" "run 'mdoctor clean -m agent_scratch'"
  [ ! -e "$TMPHOME/.config" ] || fail "a read-only check created config"
}
