#!/usr/bin/env bats
# Platform gating: OS-specific code branches on lib/platform.sh predicates
# (is_macos / is_linux / is_debian / is_arch), never on raw `uname` output.
# lib/platform.sh owns the one uname probe; install.sh is exempt because it
# runs standalone, before any lib/ file can be sourced. Reading uname for
# display (uname -m, uname -r, an OS-name fallback) is not branching.

load 'helpers/bats_timeout'

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

@test "no shell file branches on uname output outside lib/platform.sh and install.sh" {
  # BusyBox-grep compatible (Bash 3.2 CI image): -E only, no --include.
  hits=$(cd "$REPO_ROOT" && find . -type f \( -name '*.sh' -o -name mdoctor \) \
    -not -path './.git/*' -not -path './openspec/*' -not -path './tests/*' \
    -not -path './lib/platform.sh' -not -path './install.sh' \
    | xargs grep -nE 'uname( -s)?\)"?[[:space:]]*(==?|!=)[[:space:]]|case[[:space:]]+"?\$\(uname' || true)
  if [ -n "$hits" ]; then
    echo "Branch on is_macos/is_linux/is_debian/is_arch (lib/platform.sh), not uname:" >&2
    echo "$hits" >&2
    return 1
  fi
}
