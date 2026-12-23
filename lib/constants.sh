#!/usr/bin/env bash
#
# lib/constants.sh
# Named size, threshold and timeout values (Task 8.7). This is the single
# definition site for every bare literal the codebase compares against:
# the KB-per-GB literal occurs exactly once in all shell sources, here.
#
#
# Diagnose thresholds are overridable by documented environment variables so
# the diagnose module is tunable without editing code; everything else is a
# fixed named value. No dependencies — source this file before every other
# lib file. Several lib files also source it themselves (guarded) so unit
# tests that source one lib in isolation still see the values.
#

########################################
# TRUTHY PREDICATE (Task 9.5)
########################################

# is_truthy VALUE — the single truthy predicate (issue #86). Every
# string-boolean comparison routes through here; never compare a flag to a
# literal again. One accepted truthy set: true/1/yes/y in any letter case,
# surrounding whitespace ignored.
#
# Return codes:
#   0 — truthy (true/1/yes/y, any case, whitespace-trimmed)
#   1 — explicitly falsy: false/0/no/n, empty/unset
#   2 — value UNRECOGNIZED: warns on stderr and fails closed (rc 2, i.e.
#       non-zero — a plain `if is_truthy` treats it as "not enabled", the
#       conservative direction for enable-flags)
#
# (Bash 3.2-safe: no extglob, no [[ =~ ]].)
is_truthy() {
  # Fast path: exact canonical values skip the whitespace trim below, which
  # costs tens of us a call on Bash 3.2 — and every status line asks this
  # 2-3 times (UI_STYLED, JSON_ENABLED, MDOCTOR_SPINNER_FORCE). Same result
  # the full path gives for these values.
  case "${1-}" in
    true|1|yes|y) return 0 ;;
    ""|false|0|no|n) return 1 ;;
  esac
  local raw="${1-}"
  local norm="$raw"

  # Trim leading/trailing whitespace (same idiom as is_dry_run).
  norm="${norm#"${norm%%[![:space:]]*}"}"
  norm="${norm%"${norm##*[![:space:]]}"}"

  case "$norm" in
    [tT][rR][uU][eE]|1|[yY][eE][sS]|[yY])
      return 0
      ;;
    ""|[fF][aA][lL][sS][eE]|0|[nN][oO]|[nN])
      return 1
      ;;
    *)
      echo "warning: ignoring unrecognized boolean value '${raw}' — failing closed (treated as false)" >&2
      return 2
      ;;
  esac
}

# is_uint VALUE — the single unsigned-integer gate (issue #111). Every
# numeric reading taken from an external command passes here before any
# arithmetic: an empty or non-numeric value must never reach (( )), where
# it silently coerces to 0 and a failed probe reports a healthy zero.
# rc 0 iff VALUE is non-empty and all digits (^[0-9]+$). For signed
# readings validate "${v#-}" instead (one leading minus stripped).
is_uint() {
  case "${1-}" in
    ""|*[!0-9]*) return 1 ;;
  esac
  return 0
}

########################################
# TERMINAL CAPABILITIES (issue #102)
########################################

# mdoctor_term_init — fill RED GREEN YELLOW BLUE CYAN BOLD DIM RESET and
# _MDOCTOR_EL from the output-mode decision in lib/ui.sh (ui_init): raw
# SGR codes when stdout is styled with color, empty otherwise. ui_init is
# memoized, so repeat calls cost nothing, and it never execs tput for
# color — only `tput cols`, once, when a terminal gives no COLUMNS.
# The legacy names stay as aliases so existing call sites keep working;
# new code names theme roles (UI_C_*) instead.
_MDOCTOR_EL="${_MDOCTOR_EL:-}"
_MDOCTOR_CONST_DIR="${BASH_SOURCE[0]%/*}"
if [ "$_MDOCTOR_CONST_DIR" = "${BASH_SOURCE[0]}" ]; then
  _MDOCTOR_CONST_DIR="."
fi

mdoctor_term_init() {
  if ! declare -f ui_init >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "${_MDOCTOR_CONST_DIR}/ui.sh"
  fi
  ui_init
  if is_truthy "$UI_STYLED" && [ "$UI_TIER" != off ]; then
    RED=$'\033[31m' GREEN=$'\033[32m' YELLOW=$'\033[33m' BLUE=$'\033[34m'
    CYAN=$'\033[36m' BOLD=$'\033[1m' DIM=$'\033[2m' RESET=$'\033[0m'
    # FORCE_COLOR can style a TERM=dumb stream (issue #295): colors are
    # what the user forced, but a dumb terminal has no erase-to-eol, so
    # the spinner keeps its plain-mode wipe (spaces) there.
    _MDOCTOR_EL=""
    [ "${TERM:-}" = dumb ] || _MDOCTOR_EL=$'\033[K'
  else
    RED="" GREEN="" YELLOW="" BLUE="" CYAN="" BOLD="" DIM="" RESET=""
    _MDOCTOR_EL=""
  fi
  # Referenced here so the published globals are not write-only in this file.
  : "${RED}${GREEN}${YELLOW}${BLUE}${CYAN}${BOLD}${DIM}${RESET}"
  return 0
}

# Guard against double-sourcing.
if is_truthy "${_MDOCTOR_CONSTANTS_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_CONSTANTS_LOADED=true

########################################
# SIZE UNITS (KB-based)
########################################

export MDOCTOR_BYTES_PER_KB=1024
export MDOCTOR_KB_PER_MB=1024
export MDOCTOR_KB_PER_GB=1048576
export MDOCTOR_KB_10GB=$(( MDOCTOR_KB_PER_GB * 10 ))
export MDOCTOR_KB_5GB=$(( MDOCTOR_KB_PER_GB * 5 ))

########################################
# REPORT THRESHOLDS (storage-style scans)
########################################

# Below MIN_KB an entry is skipped silently; at/above WARN_KB it warns.
export MDOCTOR_REPORT_MIN_KB=102400
export MDOCTOR_REPORT_WARN_KB="$MDOCTOR_KB_PER_GB"

# Storage actions (issue #265): one action per finding, largest first,
# for findings of at least ACTION_MIN_KB, at most MAX_ACTIONS of them.
export MDOCTOR_STORAGE_ACTION_MIN_KB="$MDOCTOR_KB_PER_GB"
export MDOCTOR_STORAGE_MAX_ACTIONS=8

########################################
# TIMEOUTS (seconds)
########################################
# Every blocking external call runs behind mdoctor_timeout (lib/timeout.sh):
# GNU timeout where available, else gtimeout, else a pure-Bash watchdog that
# still kills the probe and still reports 124 — so these caps hold on stock
# macOS too. The *_TIMEOUT_S values are env-overridable (same convention as
# the MDOCTOR_DIAG_* thresholds) so tests can shrink them without stubs
# racing real timeouts.

export MDOCTOR_DU_TIMEOUT_S=30
export MDOCTOR_FIND_TIMEOUT_S=30
export MDOCTOR_DEV_FIND_TIMEOUT_S=60

# Space scan (lib/space_scan.sh): build trees reach hundreds of thousands
# of files, so its find and du calls get a longer cap than the probes above.
# BUDGET is the total time the storage check spends sizing build output.
export MDOCTOR_SPACE_FIND_TIMEOUT_S="${MDOCTOR_SPACE_FIND_TIMEOUT_S:-120}"
export MDOCTOR_SPACE_DU_TIMEOUT_S="${MDOCTOR_SPACE_DU_TIMEOUT_S:-180}"
export MDOCTOR_SPACE_BUDGET_S="${MDOCTOR_SPACE_BUDGET_S:-60}"
export MDOCTOR_BUILD_SCAN_DEPTH="${MDOCTOR_BUILD_SCAN_DEPTH:-6}"
# Smaller directories are counted but left alone: not worth a rebuild, and
# it keeps SDK checkouts (a few KB of .dart_tool each) out of the list.
export MDOCTOR_SPACE_MIN_KB="${MDOCTOR_SPACE_MIN_KB:-10240}"
# large_items lists an item from this size up (512 MB).
export MDOCTOR_LARGE_ITEM_MIN_KB="${MDOCTOR_LARGE_ITEM_MIN_KB:-524288}"

# Issue #101 — time-capped network/daemon probes. Any call that can block
# on a network round trip, a package registry, or a daemon socket gets one
# of these caps; the default bucket is MDOCTOR_CMD_TIMEOUT_S.
#
#   MDOCTOR_REGISTRY_TIMEOUT_S .. timeout for package-registry probes that
#                                 can stall on the network (timeout-capped
#                                 at every call site): 'npm' 'doctor',
#                                 'npm' 'outdated' '-g', 'pip3' 'check',
#                                 'pip3' 'list' '--outdated', 'brew'
#                                 'doctor', 'brew' 'outdated'
#   MDOCTOR_UPDATE_TIMEOUT_S .... timeout for OS update listings (each
#                                 timeout-capped): 'softwareupdate' '-l',
#                                 'apt' 'list' '--upgradable',
#                                 'apt-get' '-s' 'upgrade'
#   MDOCTOR_DOCKER_TIMEOUT_S .... timeout for the 'docker' 'info' probe +
#                                 the docker CLI calls in check_containers
#                                 (per the issue: the daemon liveness
#                                 probe is `timeout 5`)
#   MDOCTOR_DNS_TIMEOUT_S ....... timeout for the nslookup DNS probes
#                                 (check + benchmark)
#   MDOCTOR_NET_TIMEOUT_S ....... timeout for network enumerators:
#                                 netstat/ss/lsof, scutil, mdfind
#   MDOCTOR_CMD_TIMEOUT_S ....... default cap for other daemon/IPC calls:
#                                 systemctl, osascript, mdutil, ufw, the
#                                 macOS security IPC tools, ioreg/pmset
#   MDOCTOR_SYSINFO_TIMEOUT_S ... system_profiler (documented ~30s slow)
export MDOCTOR_REGISTRY_TIMEOUT_S="${MDOCTOR_REGISTRY_TIMEOUT_S:-30}"
export MDOCTOR_UPDATE_TIMEOUT_S="${MDOCTOR_UPDATE_TIMEOUT_S:-60}"
export MDOCTOR_DOCKER_TIMEOUT_S="${MDOCTOR_DOCKER_TIMEOUT_S:-5}"
# 'docker system df' sizes every image, volume and build cache, so its
# timeout is longer than the daemon liveness probe's (issue #259).
export MDOCTOR_DOCKER_DF_TIMEOUT_S="${MDOCTOR_DOCKER_DF_TIMEOUT_S:-20}"
export MDOCTOR_DNS_TIMEOUT_S="${MDOCTOR_DNS_TIMEOUT_S:-5}"
export MDOCTOR_NET_TIMEOUT_S="${MDOCTOR_NET_TIMEOUT_S:-15}"
export MDOCTOR_CMD_TIMEOUT_S="${MDOCTOR_CMD_TIMEOUT_S:-10}"
# 'apt-get -s autoremove' resolves the whole dependency graph (issue #288).
export MDOCTOR_APT_SIM_TIMEOUT_S="${MDOCTOR_APT_SIM_TIMEOUT_S:-30}"
export MDOCTOR_SYSINFO_TIMEOUT_S="${MDOCTOR_SYSINFO_TIMEOUT_S:-45}"

# mdoctor_timeout backend override (issue #101): unset/empty = auto
# (timeout → gtimeout → builtin watchdog); "watchdog" forces the builtin
# path (tests exercise it on hosts that do ship GNU timeout).
export MDOCTOR_TIMEOUT_IMPL="${MDOCTOR_TIMEOUT_IMPL:-}"

# Parallel probe prefetch (issue #101): doctor.sh launches the independent
# slow registry/daemon captures in background jobs before the module loop
# and each consumer joins lazily, so module registration and output order
# are unchanged. MDOCTOR_PREFETCH=false runs every probe inline (still
# time-capped) — the kill switch exists so the PR can record both numbers.
export MDOCTOR_PREFETCH="${MDOCTOR_PREFETCH:-true}"

# Max paths handed to one sizing find invocation in preflight_find_kb
# (Task 11.1) — bounds exec argv so a huge match set can never hit
# ARG_MAX (tightest on macOS, ~256 KB).
export MDOCTOR_FIND_ARGV_CHUNK=2000

########################################
# SIZE-PROBE ERROR CODES (Task 9.4)
########################################
#
# Every size/lookup helper (du_size_kb, preflight_path_kb, preflight_find_kb,
# disk_used_*) returns 0 ONLY for a genuine measurement and one of these
# distinct codes otherwise; it prints its value only on success, so a caller
# can never mistake a failure for an empty result.

# Path missing/empty/not measurable target ("not a directory").
export MDOCTOR_SIZE_ERR_NO_TARGET=2
# Permission denied (top-level target unreadable/untraversable).
export MDOCTOR_SIZE_ERR_DENIED=3
# Probe timed out (timeout(1) exit code, mirrored here).
export MDOCTOR_SIZE_ERR_TIMEOUT=124
# Any other measurement failure (could not determine).
export MDOCTOR_SIZE_ERR_FAILED=1

# is_truthy unrecognized-value code (issue #86): warns and fails closed.
export MDOCTOR_TRUTHY_RC_UNSET=2

# confirm_destructive_execution: the user answered the y/N prompt with
# anything but yes (issue #288). Distinct from 1 (refused: no answer on a
# non-tty / EOF) and from the safety error codes (21-26), so callers can
# report a deliberate cancel as success.
export MDOCTOR_RC_CANCELLED=10

########################################
# DIAGNOSE THRESHOLDS (env-overridable)
########################################
#
# Each threshold honours an MDOCTOR_DIAG_* override, e.g.
#   MDOCTOR_DIAG_CPU_HIGH=90 ./mdoctor diagnose
# warns on per-process CPU only above 90%.

# Load average: warn when load exceeds CORES * 100 by this multiple.
export MDOCTOR_DIAG_LOAD_OVER_MULT="${MDOCTOR_DIAG_LOAD_OVER_MULT:-2}"

# Per-process CPU %.
export MDOCTOR_DIAG_CPU_HIGH="${MDOCTOR_DIAG_CPU_HIGH:-80}"
export MDOCTOR_DIAG_CPU_MED="${MDOCTOR_DIAG_CPU_MED:-50}"

# Memory pressure %.
export MDOCTOR_DIAG_MEM_CRIT="${MDOCTOR_DIAG_MEM_CRIT:-95}"
export MDOCTOR_DIAG_MEM_WARN="${MDOCTOR_DIAG_MEM_WARN:-85}"

# Free-memory %.
export MDOCTOR_DIAG_MEM_FREE_CRIT="${MDOCTOR_DIAG_MEM_FREE_CRIT:-5}"
export MDOCTOR_DIAG_MEM_FREE_WARN="${MDOCTOR_DIAG_MEM_FREE_WARN:-15}"

# Swap usage %.
export MDOCTOR_DIAG_SWAP_HIGH="${MDOCTOR_DIAG_SWAP_HIGH:-80}"
export MDOCTOR_DIAG_SWAP_MED="${MDOCTOR_DIAG_SWAP_MED:-50}"

# I/O wait %.
export MDOCTOR_DIAG_IOWAIT_HIGH="${MDOCTOR_DIAG_IOWAIT_HIGH:-30}"
export MDOCTOR_DIAG_IOWAIT_MED="${MDOCTOR_DIAG_IOWAIT_MED:-15}"

# Disk usage %.
export MDOCTOR_DIAG_DISK_CRIT="${MDOCTOR_DIAG_DISK_CRIT:-95}"
export MDOCTOR_DIAG_DISK_WARN="${MDOCTOR_DIAG_DISK_WARN:-85}"

# Single-directory size (KB) worth flagging in diagnostics.
export MDOCTOR_DIAG_DIR_WARN_KB="${MDOCTOR_DIAG_DIR_WARN_KB:-$MDOCTOR_KB_PER_GB}"

# Open-file-descriptor usage %.
export MDOCTOR_DIAG_FD_HIGH="${MDOCTOR_DIAG_FD_HIGH:-80}"
export MDOCTOR_DIAG_FD_MED="${MDOCTOR_DIAG_FD_MED:-50}"

# Connection counts.
export MDOCTOR_DIAG_CONN_HIGH="${MDOCTOR_DIAG_CONN_HIGH:-5000}"
export MDOCTOR_DIAG_CONN_MED="${MDOCTOR_DIAG_CONN_MED:-1000}"

# Swap-pressure diagnosis bands (%).
export MDOCTOR_DIAG_PRESSURE_SWAP="${MDOCTOR_DIAG_PRESSURE_SWAP:-20}"
export MDOCTOR_DIAG_THRASH_SWAP="${MDOCTOR_DIAG_THRASH_SWAP:-50}"
export MDOCTOR_DIAG_THRASH_IO="${MDOCTOR_DIAG_THRASH_IO:-10}"
export MDOCTOR_DIAG_HEAVY_SWAP="${MDOCTOR_DIAG_HEAVY_SWAP:-30}"
export MDOCTOR_DIAG_HEAVY_IO="${MDOCTOR_DIAG_HEAVY_IO:-20}"

# Load/I-O correlation bands (%).
export MDOCTOR_DIAG_LOAD_IO="${MDOCTOR_DIAG_LOAD_IO:-15}"

# System CPU share %.
export MDOCTOR_DIAG_SYS_HIGH="${MDOCTOR_DIAG_SYS_HIGH:-40}"

# sysctl hw.pagesize fallback when the probe fails.
export MDOCTOR_PAGE_SIZE_FALLBACK=4096

########################################
# BENCHMARK SIZES
########################################

# Disk benchmark payload in MiB (bs=1M, count derived below).
export MDOCTOR_BENCH_DISK_MB=256

# External host the network benchmark resolves (DNS probe) and fetches
# over HTTPS (issue #103). Env-overridable; default example.com — the
# IANA documentation domain: stable, operated for exactly this kind of
# probe, and reachable over HTTPS on every supported platform.
export MDOCTOR_BENCH_HOST="${MDOCTOR_BENCH_HOST:-example.com}"

# Directory the disk benchmark stages its test file in (issue #103).
# Empty/unset = the per-user cache dir (platform_cache_dir()/mdoctor);
# an override must be an existing writable directory that passes the
# lib/safety.sh validators (absolute, non-traversal, non-protected).
# The filesystem type is checked at run time either way — a RAM-backed
# target (tmpfs/ramfs) is refused, never reported as disk I/O.
export MDOCTOR_BENCH_DIR="${MDOCTOR_BENCH_DIR:-}"

########################################
# PERSISTENT STATE BOUNDS (issue #113)
########################################
#
# mdoctor's own state files are append/create-only by design; these two
# named caps bound them. Both are env-overridable (same convention as the
# MDOCTOR_DIAG_* thresholds) so tests can shrink the caps.

# Maximum entries kept in ${HOME}/.mdoctor/history — history_save prunes
# the oldest files (name sort = chronological) back to this cap after
# every write.
export MDOCTOR_HISTORY_KEEP="${MDOCTOR_HISTORY_KEEP:-100}"

# Maximum size of the operations log in bytes (default 1 MiB, derived —
# the byte literal occurs exactly once in this file, at KB_PER_GB) —
# oplog_ensure_file rotates ${OPLOGFILE} to ${OPLOGFILE}.1 (one
# generation kept) once it exceeds this cap.
export MDOCTOR_OPLOG_MAX_BYTES="${MDOCTOR_OPLOG_MAX_BYTES:-$(( MDOCTOR_KB_PER_MB * MDOCTOR_BYTES_PER_KB ))}"

# sysfs power-supply root the Linux battery probe reads (issue #109).
# Overridable so tests can stage a fixture tree instead of touching real
# /sys/class/power_supply.
export MDOCTOR_POWER_SUPPLY_ROOT="${MDOCTOR_POWER_SUPPLY_ROOT:-/sys/class/power_supply}"

# sysfs thermal root the Linux temperature probe reads (issue #111).
# Overridable so tests can stage a fixture tree instead of touching real
# /sys/class/thermal.
export MDOCTOR_THERMAL_ROOT="${MDOCTOR_THERMAL_ROOT:-/sys/class/thermal}"

# os-release file sourced during Linux platform detection (issue #111).
# Overridable so tests can stage a fixture file instead of reading the
# host's real /etc/os-release.
export MDOCTOR_OS_RELEASE="${MDOCTOR_OS_RELEASE:-/etc/os-release}"
