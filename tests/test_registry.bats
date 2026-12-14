#!/usr/bin/env bats
# Task 8.1 (#75): module registry is the single source of truth.
# - cleanup/check lists declared once (lib/registry.sh), not 13 places
# - apt appears in help + `mdoctor list` (derived); unknown-module errors
#   point at `mdoctor list` instead of printing a list (issue #295)
# - doctor.sh carries no register_module duplicate; count derived
# - throwaway registry entry propagates to list/help/errors/dispatch lookup

load 'helpers/bats_timeout'

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
  source "${REPO_ROOT}/lib/platform.sh"
  source "${REPO_ROOT}/lib/metadata.sh"
  source "${REPO_ROOT}/lib/registry.sh"
  register_all_modules
}

@test "registry declared once: only lib/registry.sh defines register_all_modules" {
  # BusyBox-grep compatible (Bash 3.2 CI image has no grep --include).
  count=$(find "$REPO_ROOT" -type f \( -name '*.sh' -o -name mdoctor -o -name doctor.sh \) | grep -v 'tests/' | xargs grep -l '^register_all_modules()' | wc -l | tr -d ' ')
  [ "$count" -eq 1 ]
  grep -q "lib/registry.sh" "${REPO_ROOT}/mdoctor"
}

@test "doctor.sh carries no register_module duplicate" {
  count=$(grep -v '^#' "${REPO_ROOT}/doctor.sh" | grep -c 'register_module' || true)
  [ "$count" -eq 0 ]
}

@test "modules never self-register: no register_module call under checks/ cleanups/ fixes/" {
  # register_all_modules() in lib/registry.sh holds every registration.
  hits=$(cd "$REPO_ROOT" && find checks cleanups fixes -type f -name '*.sh' | xargs grep -nE '^[[:space:]]*register_module[[:space:]]' || true)
  if [ -n "$hits" ]; then
    echo "Register in lib/registry.sh register_all_modules(), not in the module:" >&2
    echo "$hits" >&2
    return 1
  fi
}

@test "dead metadata/platform helpers are gone (issue #91)" {
  # F-DEAD-003 / F-DEAD-006: unreferenced helpers were deleted, not kept.
  grep -n 'list_modules()' "${REPO_ROOT}/lib/metadata.sh" && return 1 || true
  grep -n 'is_supported_platform()' "${REPO_ROOT}/lib/platform.sh" && return 1 || true
  # Issue #295: the error-path list renders went with the lists.
  grep -n 'list_modules_by_category()' "${REPO_ROOT}/lib/metadata.sh" && return 1 || true
  grep -n 'registry_available_text()' "${REPO_ROOT}/lib/registry.sh" && return 1 || true
}

@test "check dispatch reads the registry function column (issue #91)" {
  # F-DEAD-001: the single-module check dispatcher routes through
  # get_module_func instead of a hand-maintained case mapping.
  grep -q 'get_module_func "$module" check' "${REPO_ROOT}/mdoctor"
}

@test "help and list are registry-derived (platform-filtered); errors point at list" {
  run "$REPO_ROOT/mdoctor" help
  if is_macos; then
    [[ "$output" == *"xcode [MED]"* ]]
    [[ "$output" != *"apt [MED]"* ]]
    [[ "$output" != *"pacman [MED]"* ]]
  elif is_debian; then
    [[ "$output" == *"apt [MED]"* ]]
    [[ "$output" != *"pacman [MED]"* ]]
  elif is_arch; then
    [[ "$output" == *"pacman [MED]"* ]]
    [[ "$output" != *"apt [MED]"* ]]
  fi
  run "$REPO_ROOT/mdoctor" list
  local n
  for n in $(registry_names cleanup); do
    [[ "$output" == *"cleanup	${n}	"* ]]
  done
  run "$REPO_ROOT/mdoctor" clean -m bogus_nope_xyz
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown cleanup module: bogus_nope_xyz"* ]]
  [[ "$output" == *"Run 'mdoctor list' to see available modules."* ]]
  [[ "$output" != *"Available modules"* ]]
}

@test "throwaway registry entry propagates to names, help, errors and func lookup" {
  register_module cleanup throwaway_probe_xyz System LOW clean_trash "Throwaway probe"
  run registry_names cleanup
  [[ "$output" == *"throwaway_probe_xyz"* ]]
  run registry_help_group cleanup
  [[ "$output" == *"throwaway_probe_xyz"* ]]
  [ "$(get_module_func throwaway_probe_xyz cleanup)" = "clean_trash" ]
  [ -n "$(get_module_desc throwaway_probe_xyz cleanup)" ]
}
