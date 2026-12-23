#!/usr/bin/env bats
#
# Regression tests for issues #259 and #265:
#   #259 — the storage check reports ~/.cache with its largest subfolders,
#   ~/.ollama and other home dot-directories, Docker usage per type with
#   its reclaimable size, and the subfolder behind ~/Library/Developer.
#   #265 — every storage action names its finding, carries an "up to"
#   reclaimable estimate, comes out largest first, and a finding no
#   mdoctor module cleans gets a manual suggestion.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR
source "$ROOT_DIR/lib/context.sh"
mdoctor_context_init

setup() {
  cd "$ROOT_DIR" || return 1
  export MDOCTOR_DEBUG=false
  BOLD=""; RESET=""
  export BOLD RESET
  STEP_CURRENT=0; STEP_TOTAL=1
  export STEP_CURRENT STEP_TOTAL
  ACTIONS=()
  WARN_COUNT=0; FAIL_COUNT=0
  export WARN_COUNT FAIL_COUNT
  source "$ROOT_DIR/lib/constants.sh"
  source "$ROOT_DIR/lib/platform.sh"
  source "$ROOT_DIR/lib/common.sh"
  source "$ROOT_DIR/lib/logging.sh"
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  source "$ROOT_DIR/lib/metadata.sh"
  source "$ROOT_DIR/lib/registry.sh"
  source "$ROOT_DIR/checks/storage.sh"
  init_colors >/dev/null 2>&1 || true

  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  # KB-size fixtures: lower the floors so a few KB count as a finding.
  MDOCTOR_REPORT_MIN_KB=0
  MDOCTOR_STORAGE_ACTION_MIN_KB=0
  STORAGE_TOTAL_KB=0
  STORAGE_FOUND_ANY=false
  STORAGE_FINDINGS=()
}

# _blob PATH KB — a real (non-sparse) file of KB kilobytes.
_blob() {
  mkdir -p "$(dirname "$1")"
  dd if=/dev/zero of="$1" bs=1024 count="$2" 2>/dev/null
}

_as_macos() { is_macos() { return 0; }; is_linux() { return 1; }; }
_as_linux() { is_macos() { return 1; }; is_linux() { return 0; }; }

# _findings — the recorded findings, one per line.
_findings() { printf '%s\n' ${STORAGE_FINDINGS[@]+"${STORAGE_FINDINGS[@]}"}; }

# _docker_stub DIR EXIT — a docker that prints canned 'system df' rows
# in the --format layout the scan asks for, then exits EXIT.
_docker_stub() {
  mkdir -p "$1"
  cat > "$1/docker" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *" system df "*)
    printf '%s\n' 'Images|80.5GB|57.3GB (71%)' 'Containers|2.1GB|1.5GB (70%)' \
      'Local Volumes|10GB|0B (0%)' 'Build Cache|12.4GB|12.4GB'
    ;;
esac
exit $2
EOF
  chmod +x "$1/docker"
}

@test "#259 AC1: ~/.cache is reported with its largest subdirectories" {
  _as_macos
  _blob "$HOME/.cache/huggingface/hub/m.bin" 96
  _blob "$HOME/.cache/uv/w.bin" 64
  _blob "$HOME/.cache/pre-commit/r.bin" 32

  out=$(_storage_scan_home 2>&1)
  printf '%s\n' "$out" >&3

  [[ "$out" == *"~/.cache:"* ]] || fail "~/.cache not reported"
  [[ "$out" == *"└─ huggingface:"* ]] || fail "huggingface subfolder not named"
  [[ "$out" == *"└─ uv:"* ]] || fail "uv subfolder not named"
  hf_line=$(printf '%s\n' "$out" | grep -n "└─ huggingface" | cut -d: -f1)
  uv_line=$(printf '%s\n' "$out" | grep -n "└─ uv" | cut -d: -f1)
  [ "$hf_line" -lt "$uv_line" ]
}

@test "#259 AC1: ~/.cache below the report floor is not reported" {
  _blob "$HOME/.cache/tiny/f.bin" 8
  MDOCTOR_REPORT_MIN_KB=102400

  out=$(_storage_scan_home 2>&1)
  [[ "$out" != *"~/.cache:"* ]]
}

@test "#259 AC2: ~/.ollama and other dot-dirs are reported; covered and symlinked ones are not" {
  _blob "$HOME/.ollama/models/blob.bin" 64
  _blob "$HOME/.bigtool/data.bin" 48
  _blob "$HOME/.docker/d.bin" 48
  _blob "$HOME/.cargo/registry/c.bin" 48
  _blob "$BATS_TEST_TMPDIR/elsewhere/e.bin" 48
  ln -s "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.linked"

  out=$(_storage_scan_home 2>&1)
  printf '%s\n' "$out" >&3

  [[ "$out" == *"~/.ollama:"* ]] || fail "~/.ollama not reported"
  [[ "$out" == *"~/.bigtool:"* ]] || fail "unknown large dot-dir not reported"
  [[ "$out" != *"~/.docker:"* ]] || fail "~/.docker double-counted (devtools owns it)"
  [[ "$out" != *"~/.cargo:"* ]] || fail "~/.cargo double-counted (static caches own it)"
  [[ "$out" != *"~/.linked:"* ]] || fail "symlinked dot-dir counted as home usage"
}

@test "#259 AC3: Docker usage is shown per type with reclaimable size, outside the total" {
  _docker_stub "$BATS_TEST_TMPDIR/dbin" 0

  PATH="$BATS_TEST_TMPDIR/dbin:$PATH" _storage_scan_docker > "$BATS_TEST_TMPDIR/out" 2>&1
  out=$(cat "$BATS_TEST_TMPDIR/out")
  printf '%s\n' "$out" >&3

  [[ "$out" == *"Docker images: 80.5GB (reclaimable 57.3GB (71%))"* ]]
  [[ "$out" == *"Docker containers: 2.1GB (reclaimable 1.5GB (70%))"* ]]
  [[ "$out" == *"Docker volumes: 10GB (reclaimable 0B (0%))"* ]]
  [[ "$out" == *"Docker build cache: 12.4GB (reclaimable 12.4GB)"* ]]
  [ "$STORAGE_TOTAL_KB" -eq 0 ]
  # Reclaimable sizes become findings; a 0B volume reclaim does not.
  _findings | grep -q '|Docker images$'
  _findings | grep -q '|Docker build cache$'
  run bash -c "printf '%s\n' \"\$1\" | grep -q '|Docker volumes$'" _ "$(_findings)"
  [ "$status" -ne 0 ]
}

@test "#259 AC3: a docker that fails (daemon down) prints nothing" {
  _docker_stub "$BATS_TEST_TMPDIR/dbin" 1

  out=$(PATH="$BATS_TEST_TMPDIR/dbin:$PATH" _storage_scan_docker 2>&1)
  [ -z "$out" ]
  [ -z "$(_findings)" ]
}

@test "#259 AC3: docker size strings convert to KB" {
  [ "$(docker_size_to_kb 57.3GB)" -eq 55957031 ]
  [ "$(docker_size_to_kb 2048kB)" -eq 2000 ]
  [ "$(docker_size_to_kb 0B)" -eq 0 ]
  run docker_size_to_kb 12XB
  [ "$status" -ne 0 ]
}

@test "#259 AC4: ~/Library/Developer names its largest subfolder down to CoreSimulator/Devices" {
  _as_macos
  _blob "$HOME/Library/Developer/CoreSimulator/Devices/A/d.bin" 96
  _blob "$HOME/Library/Developer/CoreSimulator/Caches/c.bin" 8
  _blob "$HOME/Library/Developer/Xcode/DerivedData/x.bin" 32

  _storage_scan_devtools > "$BATS_TEST_TMPDIR/out" 2>&1
  out=$(cat "$BATS_TEST_TMPDIR/out")
  printf '%s\n' "$out" >&3

  [[ "$out" == *"~/Library/Developer:"* ]]
  [[ "$out" == *"└─ CoreSimulator:"*"(largest: CoreSimulator/Devices,"* ]] \
    || fail "CoreSimulator/Devices not named"
  [[ "$out" == *"└─ Xcode:"* ]]
  # Children become the findings, so each gets its own action.
  _findings | grep -q '|~/Library/Developer/CoreSimulator$'
  _findings | grep -q '|~/Library/Developer/Xcode$'
}

@test "#265 AC1-AC3: actions name the finding, carry a size, and come out largest first" {
  _storage_report "node_modules (3 found)" 300 >/dev/null
  _storage_report "~/Library/Application Support" 900 >/dev/null
  _storage_report "Gradle caches (~/.gradle/caches)" 500 >/dev/null

  _storage_emit_actions

  [ "${#ACTIONS[@]}" -eq 3 ]
  [[ "${ACTIONS[0]}" == "~/Library/Application Support ($(kb_to_human 900)):"* ]]
  [[ "${ACTIONS[1]}" == "Gradle caches (~/.gradle/caches) ($(kb_to_human 500)):"* ]]
  [[ "${ACTIONS[2]}" == "node_modules (3 found) ($(kb_to_human 300)):"* ]]
  for a in "${ACTIONS[@]}"; do
    [[ "$a" == *"reclaimable"* ]] || fail "no reclaimable estimate: $a"
  done
  [[ "${ACTIONS[2]}" == *"run 'mdoctor clean -m dev_caches' — up to $(kb_to_human 300) reclaimable"* ]]
}

@test "#265 AC4: findings no module cleans get a manual suggestion, never a bare 'mdoctor clean'" {
  _as_macos
  _storage_report "~/Library/CloudStorage" 700 >/dev/null
  _storage_report "~/.ollama" 600 >/dev/null
  _storage_record_finding 400 "/Applications/Big.app"
  _storage_record_finding 350 "Docker build cache"
  _storage_report "~/Library/Caches" 200 >/dev/null

  _storage_emit_actions

  [ "${#ACTIONS[@]}" -eq 5 ]
  [[ "${ACTIONS[0]}" == *"no mdoctor module cleans this — make synced files online-only"* ]]
  [[ "${ACTIONS[1]}" == *"run 'mdoctor clean -m large_items' to see each item and choose"* ]]
  [[ "${ACTIONS[2]}" == *"uninstall Big.app if you no longer use it"* ]]
  [[ "${ACTIONS[3]}" == *"docker builder prune"* ]]
  [[ "${ACTIONS[4]}" == *"run 'mdoctor clean -m caches'"* ]]
  for a in "${ACTIONS[@]}"; do
    [[ "$a" != *"'mdoctor clean'"* ]] || fail "generic clean action: $a"
  done
}

@test "#265: a manual-only parent hands its record to its children; a module-cleaned one keeps it" {
  _as_macos
  _blob "$HOME/.cache/huggingface/m.bin" 96
  _blob "$HOME/.cache/uv/w.bin" 64
  _storage_scan_home >/dev/null 2>&1
  _storage_emit_actions
  [ "${#ACTIONS[@]}" -eq 2 ]
  [[ "${ACTIONS[0]}" == "~/.cache/huggingface"*"run 'mdoctor clean -m large_items' to see each item"* ]]
  [[ "${ACTIONS[1]}" == "~/.cache/uv"*"run 'mdoctor clean -m dev_caches'"* ]]

  # Linux: 'clean -m caches' empties ~/.cache, so the parent is the one action.
  ACTIONS=(); STORAGE_FINDINGS=()
  _as_linux
  _storage_scan_home >/dev/null 2>&1
  _storage_emit_actions
  [ "${#ACTIONS[@]}" -eq 1 ]
  [[ "${ACTIONS[0]}" == "~/.cache ("*"run 'mdoctor clean -m caches'"* ]]
}

@test "#265: module hints are platform-gated (xcode is macOS-only)" {
  _as_macos
  [ "$(_storage_action_hint '~/Library/Developer/Xcode')" = "module:mdoctor clean -m xcode" ]
  _as_linux
  [[ "$(_storage_action_hint '~/Library/Developer/Xcode')" == manual:* ]]
}

@test "#265: actions are capped and skip findings below the action floor" {
  local i
  for i in 1 2 3 4 5; do
    _storage_record_finding "$((i * 100))" "~/.dir$i"
  done
  MDOCTOR_STORAGE_MAX_ACTIONS=2
  _storage_emit_actions
  [ "${#ACTIONS[@]}" -eq 2 ]
  [[ "${ACTIONS[0]}" == "~/.dir5 "* ]]

  ACTIONS=()
  MDOCTOR_STORAGE_MAX_ACTIONS=8
  MDOCTOR_STORAGE_ACTION_MIN_KB=250
  _storage_emit_actions
  [ "${#ACTIONS[@]}" -eq 3 ]
}

@test "#265: check_storage replaces the generic clean action with per-finding actions" {
  _storage_scan_appdata() { _storage_report "~/Library/Application Support" 9000000 >/dev/null; }
  _storage_scan_applications() { :; }
  _storage_scan_devtools() { :; }
  _storage_scan_docker() { :; }
  _storage_scan_cloud() { :; }
  _storage_scan_home() { _storage_report "~/.ollama" 3000000 >/dev/null; }
  MDOCTOR_STORAGE_ACTION_MIN_KB=$MDOCTOR_KB_PER_GB

  check_storage >/dev/null 2>&1

  [ "${#ACTIONS[@]}" -eq 2 ]
  [[ "${ACTIONS[0]}" == "~/Library/Application Support ("* ]]
  [[ "${ACTIONS[1]}" == "~/.ollama ("* ]]
  for a in "${ACTIONS[@]}"; do
    [[ "$a" != *"Large storage usage detected"* ]] || fail "generic action still emitted"
  done
}

@test "#265: Docker reclaimable findings replace the Docker Desktop disk image record" {
  _docker_stub "$BATS_TEST_TMPDIR/dbin" 0
  _storage_record_finding 900000 "~/Library/Containers/com.docker.docker"
  _storage_record_finding 800000 "~/Library/Containers/com.other"

  PATH="$BATS_TEST_TMPDIR/dbin:$PATH" _storage_scan_docker >/dev/null 2>&1

  ! _findings | grep -q 'com.docker.docker$'
  _findings | grep -q '|~/Library/Containers/com.other$'
  _findings | grep -q '|Docker images$'
}

@test "#265: Docker actions are emitted even when the scanned total is small" {
  _docker_stub "$BATS_TEST_TMPDIR/dbin" 0
  _storage_scan_appdata() { :; }
  _storage_scan_applications() { :; }
  _storage_scan_devtools() { :; }
  _storage_scan_cloud() { :; }
  _storage_scan_home() { :; }
  MDOCTOR_STORAGE_ACTION_MIN_KB=$MDOCTOR_KB_PER_GB

  PATH="$BATS_TEST_TMPDIR/dbin:$PATH" check_storage >/dev/null 2>&1

  [ "${#ACTIONS[@]}" -ge 2 ]
  [[ "${ACTIONS[0]}" == "Docker images ("*"docker image prune -a"* ]]
  [[ "${ACTIONS[1]}" == "Docker build cache ("*"docker builder prune"* ]]
}

@test "#259: a home dot-dir warns only at 10 GB; below that it is listed as info" {
  _blob "$HOME/.mid/f.bin" 64
  MDOCTOR_KB_10GB=128
  MDOCTOR_REPORT_WARN_KB=1

  out=$(_storage_scan_home 2>&1)
  [[ "$out" == *"[info] ~/.mid:"* ]] || fail "dot-dir below the 10 GB warn line should be info: $out"
}

@test "#265: with nothing prunable, the Docker Desktop disk image keeps its record" {
  mkdir -p "$BATS_TEST_TMPDIR/dbin"
  printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' 'Images|1GB|0B (0%)'" > "$BATS_TEST_TMPDIR/dbin/docker"
  chmod +x "$BATS_TEST_TMPDIR/dbin/docker"
  _storage_record_finding 900000 "~/Library/Containers/com.docker.docker"

  PATH="$BATS_TEST_TMPDIR/dbin:$PATH" _storage_scan_docker >/dev/null 2>&1

  _findings | grep -q '|~/Library/Containers/com.docker.docker$'
}

@test "#265: the ~/.Trash module hint is macOS-only" {
  _as_macos
  [ "$(_storage_action_hint '~/.Trash')" = "module:mdoctor clean -m trash" ]
  _as_linux
  [[ "$(_storage_action_hint '~/.Trash')" == manual:* ]]
}
