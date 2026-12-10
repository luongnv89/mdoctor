#!/usr/bin/env bats
# Entry-point posture and config surface.
# - Every executable entry script runs under `set -uo pipefail` at minimum;
#   the cleanup engine adds -e. Sourced lib/ and module files stay
#   posture-agnostic, so they are not checked here.
# - No .env surface: none is tracked and no shell file loads one. All
#   knobs are environment variables listed by `mdoctor --help`.

load 'helpers/bats_timeout'

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

_posture() { grep -m1 -E '^set -e?uo pipefail' "$REPO_ROOT/$1" || true; }

@test "every entry script sets -uo pipefail at minimum" {
  missing=""
  for f in mdoctor doctor.sh cleanup.sh install.sh uninstall.sh tests/run.sh scripts/*.sh; do
    case "$f" in scripts/\*.sh) continue ;; esac
    [ -n "$(cd "$REPO_ROOT" && _posture "$f")" ] || missing="$missing $f"
  done
  [ -z "$missing" ] || { echo "missing 'set -uo pipefail' (or -euo):$missing" >&2; return 1; }
}

@test "the cleanup engine adds -e (set -euo pipefail)" {
  [ "$(_posture cleanup.sh)" = "set -euo pipefail" ] \
    || { echo "cleanup.sh must run under set -euo pipefail" >&2; return 1; }
}

@test "no .env file is tracked" {
  hits=$(cd "$REPO_ROOT" && git ls-files 2>/dev/null | grep -E '(^|/)\.env(\.|$)' || true)
  [ -z "$hits" ] || { echo "tracked .env file(s): $hits" >&2; return 1; }
}

@test "no shell file loads a .env file" {
  # BusyBox-grep compatible: -E only, no --include.
  hits=$(cd "$REPO_ROOT" && find . -type f \( -name '*.sh' -o -name mdoctor \) \
    -not -path './.git/*' -not -path './openspec/*' -not -path './tests/*' \
    | xargs grep -nE '^[^#]*(source|\.)[[:space:]]+[^[:space:]]*\.env([^A-Za-z0-9_]|$)|^[^#]*<[[:space:]]*[^[:space:]]*\.env([^A-Za-z0-9_]|$)' || true)
  [ -z "$hits" ] || { echo "shell file loads a .env (use env vars):" >&2; echo "$hits" >&2; return 1; }
}
