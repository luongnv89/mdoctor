#!/usr/bin/env bash
#
# lib/platform.sh
# Platform detection — sourced first by every entry-point script.
# Sets globals used by all modules to gate platform-specific logic.
#


# TRUTHY_BOOTSTRAP (Task 9.5): is_truthy lives in constants.sh, the
# zero-dependency base lib. Source it before the guard so standalone
# sourcing of this file still sees the predicate.
# Zero-fork (issue #102): the lib dir is the literal directory part of
# ${BASH_SOURCE[0]} — parameter expansion replaces the old
# $(cd "$(dirname …)" && pwd) probe, and the declare -f guard skips the
# source entirely once the base lib is loaded.
_mdoctor_lib_dir="${BASH_SOURCE[0]%/*}"
if [ "$_mdoctor_lib_dir" = "${BASH_SOURCE[0]}" ]; then
  _mdoctor_lib_dir="."
fi
if ! declare -f is_truthy >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_mdoctor_lib_dir}/constants.sh"
fi
unset _mdoctor_lib_dir


if is_truthy "${_MDOCTOR_PLATFORM_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_PLATFORM_LOADED=true

# Detect at source time. Zero-fork (issue #102): the OSTYPE builtin covers
# the two supported families (darwin*, linux*) without execing uname; the
# uname probe remains as the fallback for unrecognized OSTYPE values.
case "${OSTYPE:-}" in
  darwin*)  _MDOCTOR_UNAME="Darwin" ;;
  linux*)   _MDOCTOR_UNAME="Linux" ;;
  *)        _MDOCTOR_UNAME="$(uname -s 2>/dev/null || echo "unknown")" ;;
esac

case "$_MDOCTOR_UNAME" in
  Darwin)
    MDOCTOR_PLATFORM="macos"
    MDOCTOR_DISTRO=""
    MDOCTOR_DISTRO_LIKE=""
    MDOCTOR_DISTRO_VER=""
    _product_name="$(sw_vers -productName 2>/dev/null || echo "macOS")"
    _product_ver="$(sw_vers -productVersion 2>/dev/null || echo "")"
    MDOCTOR_OS_NAME="${_product_name}${_product_ver:+ ${_product_ver}}"
    unset _product_name _product_ver
    ;;
  Linux)
    MDOCTOR_PLATFORM="linux"
    _os_release="${MDOCTOR_OS_RELEASE:-/etc/os-release}"
    if [ -r "$_os_release" ]; then
      # shellcheck source=/dev/null
      . "$_os_release"
      MDOCTOR_DISTRO="${ID:-unknown}"
      # ID_LIKE is optional in the os-release spec (Arch-family hosts
      # like Omarchy report ID=omarchy ID_LIKE=arch) — default it like
      # VERSION_ID below so `set -u` never aborts on distros that omit
      # it, and keep it exported for the is_arch/is_omarchy predicates.
      MDOCTOR_DISTRO_LIKE="${ID_LIKE:-}"
      # VERSION_ID is optional in the os-release spec — default it before
      # the suffix strip or `set -u` aborts the whole CLI on distros that
      # omit it (issue #111).
      MDOCTOR_DISTRO_VER="${VERSION_ID:-}"
      MDOCTOR_DISTRO_VER="${MDOCTOR_DISTRO_VER%%.*}"
      MDOCTOR_OS_NAME="${PRETTY_NAME:-Linux}"
    else
      MDOCTOR_DISTRO="unknown"
      MDOCTOR_DISTRO_LIKE=""
      MDOCTOR_DISTRO_VER=""
      MDOCTOR_OS_NAME="Linux (unknown distro)"
    fi
    ;;
  *)
    MDOCTOR_PLATFORM="unknown"
    MDOCTOR_DISTRO=""
    MDOCTOR_DISTRO_LIKE=""
    MDOCTOR_DISTRO_VER=""
    MDOCTOR_OS_NAME="Unknown OS ($_MDOCTOR_UNAME)"
    ;;
esac
unset _MDOCTOR_UNAME _os_release

export MDOCTOR_PLATFORM MDOCTOR_DISTRO MDOCTOR_DISTRO_LIKE MDOCTOR_DISTRO_VER MDOCTOR_OS_NAME

# ---------------------------------------------------------------------------
# Predicates (return 0 = true, 1 = false)
# ---------------------------------------------------------------------------

is_macos() {
  [ "$MDOCTOR_PLATFORM" = "macos" ]
}

is_linux() {
  [ "$MDOCTOR_PLATFORM" = "linux" ]
}

# Returns true for Debian-family: debian, ubuntu, linuxmint, pop, raspbian,
# etc. Matches ID directly, plus a space-separated debian token in ID_LIKE
# (MX Linux reports ID=mx ID_LIKE=debian), mirroring the installer's distro
# family gate.
is_debian() {
  is_linux || return 1
  case "$MDOCTOR_DISTRO" in
    debian|ubuntu|linuxmint|pop|raspbian|elementary|zorin|kali) return 0 ;;
  esac
  case " ${MDOCTOR_DISTRO_LIKE:-} ${ID_LIKE:-} " in
    *" debian "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Returns true for Arch-family: arch, omarchy, endeavouros, manjaro,
# cachyos, garuda, etc. Matches ID directly, plus ID_LIKE (Omarchy
# reports ID=omarchy ID_LIKE=arch), so derivatives are covered without
# enumerating every one.
is_arch() {
  is_linux || return 1
  case "$MDOCTOR_DISTRO" in
    arch|omarchy|endeavouros|manjaro|cachyos|garuda|artix|arcolinux) return 0 ;;
  esac
  case " ${MDOCTOR_DISTRO_LIKE:-} ${ID_LIKE:-} " in
    *" arch "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Returns true on Omarchy specifically (ID=omarchy, or ID_LIKE=omarchy
# for future re-spins that keep an Arch ID).
is_omarchy() {
  is_linux || return 1
  case "$MDOCTOR_DISTRO" in
    omarchy) return 0 ;;
  esac
  case " ${MDOCTOR_DISTRO_LIKE:-} ${ID_LIKE:-} " in
    *" omarchy "*) return 0 ;;
    *) return 1 ;;
  esac
}

platform_name() {
  printf '%s\n' "$MDOCTOR_OS_NAME"
}

# Platform-aware log directory
platform_log_dir() {
  if is_macos; then
    echo "${HOME}/Library/Logs"
  else
    echo "${HOME}/.local/share/mdoctor"
  fi
}

# Platform-aware user cache directory
platform_cache_dir() {
  if is_macos; then
    echo "${HOME}/Library/Caches"
  else
    echo "${HOME}/.cache"
  fi
}

# Platform-aware user log directory
platform_user_log_dir() {
  if is_macos; then
    echo "${HOME}/Library/Logs"
  else
    # Scoped to mdoctor's own data dir (Task 0.2): the wider
    # ${HOME}/.local/share tree holds other apps' data (keyrings, pki,
    # editor state) and must never be a deletion root.
    echo "${XDG_DATA_HOME:-$HOME/.local/share}/mdoctor"
  fi
}

# Platform-aware trash directory
platform_trash_dir() {
  if is_macos; then
    echo "${HOME}/.Trash"
  else
    echo "${HOME}/.local/share/Trash/files"
  fi
}

# Platform-aware trash *metadata* directory (issue #109). The
# freedesktop.org Trash spec pairs every files/<name> with
# info/<name>.trashinfo — emptying only files/ leaves phantom entries in
# the desktop trash UI. macOS ~/.Trash has no metadata dir (prints
# nothing).
platform_trash_info_dir() {
  if is_linux; then
    echo "${HOME}/.local/share/Trash/info"
  fi
}

# Platform-aware crash reports directories (prints one per line).
# Linux covers both collectors (issue #109): apport drops *.crash files
# in /var/crash (and the user mirror under ~/.local/share/apport);
# systemd-coredump writes core.* files under /var/lib/systemd/coredump.
platform_crash_dirs() {
  if is_macos; then
    echo "${HOME}/Library/Logs/DiagnosticReports"
    echo "/Library/Logs/DiagnosticReports"
  else
    echo "/var/crash"
    echo "${HOME}/.local/share/apport"
    echo "/var/lib/systemd/coredump"
  fi
}

# platform_crash_name_patterns DIR — the `find -name` patterns (one per
# line) matching crash artifacts in DIR for the running platform
# (issue #109). macOS keeps the historical .crash/.diag/.ips set; on
# Linux the systemd-coredump dir holds core.<exe>.<uid>.… files while
# apport paths hold *.crash.
platform_crash_name_patterns() {
  local dir="${1-}"
  if is_macos; then
    printf '%s\n' "*.crash" "*.diag" "*.ips"
    return 0
  fi
  case "$dir" in
    */systemd/coredump|*/systemd/coredump/)
      printf '%s\n' "core.*"
      ;;
    *)
      printf '%s\n' "*.crash" "core.*" "*.core"
      ;;
  esac
}


# platform_cpu_name [CPUINFO] — Linux CPU description for display. ARM
# kernels have no "model name" line in /proc/cpuinfo, so fall back to
# lscpu's Vendor ID / Model name (lscpu prints "-" for an unknown model),
# with the architecture appended: "Apple (aarch64)", "Unknown (aarch64)".
platform_cpu_name() {
  local cpuinfo="${1:-/proc/cpuinfo}" name="" vendor="" model="" line key val
  if [ -r "$cpuinfo" ]; then
    name=$(awk -F': *' '/^model name/ {print $2; exit}' "$cpuinfo" 2>/dev/null)
  fi
  if [ -n "$name" ]; then
    printf '%s\n' "$name"
    return 0
  fi
  if command -v lscpu >/dev/null 2>&1; then
    while IFS= read -r line; do
      key="${line%%:*}"
      val="${line#*:}"
      val="${val#"${val%%[![:space:]]*}"}"
      case "$key" in
        "Vendor ID")  [ -n "$vendor" ] || vendor="$val" ;;
        "Model name") [ -n "$model" ] || [ "$val" = "-" ] || model="$val" ;;
      esac
    done <<< "$(LC_ALL=C lscpu 2>/dev/null)"
  fi
  name="${vendor}${vendor:+${model:+ }}${model}"
  printf '%s (%s)\n' "${name:-Unknown}" "$(uname -m 2>/dev/null || echo unknown)"
}

# platform_cpu_cores [CPUINFO] — the logical CPU count, or nothing when no
# source answers. macOS: sysctl hw.logicalcpu (then hw.ncpu). Linux: nproc,
# then getconf _NPROCESSORS_ONLN, then the "processor" lines of CPUINFO
# (default /proc/cpuinfo).
platform_cpu_cores() {
  local cpuinfo="${1:-/proc/cpuinfo}" n=""
  if is_macos; then
    n=$(sysctl -n hw.logicalcpu 2>/dev/null) || n=""
    case "$n" in ""|*[!0-9]*|0) n=$(sysctl -n hw.ncpu 2>/dev/null) || n="" ;; esac
  else
    if command -v nproc >/dev/null 2>&1; then
      n=$(nproc 2>/dev/null) || n=""
    fi
    case "$n" in
      ""|*[!0-9]*|0)
        n=""
        if command -v getconf >/dev/null 2>&1; then
          n=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || n=""
        fi
        ;;
    esac
    case "$n" in
      ""|*[!0-9]*|0)
        n=""
        if [ -r "$cpuinfo" ]; then
          n=$(grep -c '^processor[[:space:]]*:' "$cpuinfo" 2>/dev/null) || n=""
        fi
        ;;
    esac
  fi
  case "$n" in ""|*[!0-9]*|0) return 0 ;; esac
  printf '%s\n' "$n"
}

# platform_cpu_label BRAND [CORES] — the info CPU row: "BRAND, N cores"
# ("1 core" singular; an empty BRAND reads "Unknown"), or BRAND alone
# when CORES is empty or not a positive count.
platform_cpu_label() {
  local brand="${1:-Unknown}" n="${2:-}"
  case "$n" in
    ""|*[!0-9]*|0) printf '%s\n' "$brand" ;;
    1) printf '%s, 1 core\n' "$brand" ;;
    *) printf '%s, %s cores\n' "$brand" "$n" ;;
  esac
}

# format_uptime_secs SECONDS — "2 days, 18 hours, 7 minutes". uptime(1)
# prints "up 18:07", which reads as a clock time.
format_uptime_secs() {
  local s="${1:-0}" d h m out=""
  d=$(( s / 86400 )); h=$(( s % 86400 / 3600 )); m=$(( s % 3600 / 60 ))
  [ "$d" -eq 0 ] || out="${d} day$([ "$d" -eq 1 ] || echo s)"
  [ "$h" -eq 0 ] || out="${out:+${out}, }${h} hour$([ "$h" -eq 1 ] || echo s)"
  if [ "$m" -ne 0 ] || [ -z "$out" ]; then
    out="${out:+${out}, }${m} minute$([ "$m" -eq 1 ] || echo s)"
  fi
  printf '%s\n' "$out"
}

# platform_uptime — time since boot as words (/proc/uptime on Linux,
# kern.boottime on macOS); falls back to uptime(1)'s own text.
platform_uptime() {
  local secs="" raw boot now
  if is_linux && [ -r /proc/uptime ]; then
    read -r raw _ < /proc/uptime || true
    secs="${raw%%.*}"
  elif is_macos; then
    boot=$(sysctl -n kern.boottime 2>/dev/null || true)
    boot="${boot#*sec = }"
    boot="${boot%%,*}"
    now=$(date +%s)
    if is_uint "$boot" && is_uint "$now" && [ "$now" -ge "$boot" ]; then
      secs=$(( now - boot ))
    fi
  fi
  if is_uint "$secs"; then
    format_uptime_secs "$secs"
  else
    uptime | sed 's/.*up *//; s/, *[0-9]* user.*//'
  fi
}
