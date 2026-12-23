#!/usr/bin/env bash
#
# lib/registry.sh
# Single source of truth for the check/cleanup/fix/diagnose module registry
# (Task 8.1 — closes M3's module-list duplication clause: 1 declaration, not 13).
#
# Sourcing contract: lib/platform.sh and lib/metadata.sh must be sourced first.
# This file defines register_all_modules() plus derivation helpers so help text,
# error messages, validation and dispatch are all read from the registry instead
# of hand-maintained copies.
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

# Guard against double-sourcing (re-sourcing would double-register).
if is_truthy "${_MDOCTOR_REGISTRY_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_REGISTRY_LOADED=true

# register_all_modules — declare every module once, platform-filtered.
# Idempotent: several commands may run per process.
register_all_modules() {
  if is_truthy "${_MDOCTOR_MODULES_REGISTERED:-false}"; then
    return 0
  fi
  # Check modules — Hardware
  # battery is registered on every platform since issue #109 — the module
  # self-gates: macOS uses system_profiler/ioreg/pmset, Linux reads
  # /sys/class/power_supply.
  register_module check battery    Hardware SAFE check_battery     "Battery health, cycle count, capacity"
  register_module check hardware   Hardware SAFE check_hardware    "CPU, RAM, model, thermals"
  if is_macos; then
    register_module check bluetooth  Hardware SAFE check_bluetooth   "Bluetooth power state & devices"
    register_module check usb        Hardware SAFE check_usb         "Connected USB devices"
  fi
  # Check modules — System
  register_module check system      System SAFE check_system        "OS version, memory, load average"
  register_module check disk        System SAFE check_disk          "Disk usage & health"
  register_module check updates     System SAFE check_updates_basic "System updates"
  register_module check security    System SAFE check_security      "Firewall, encryption, security settings"
  register_module check startup     System SAFE check_startup       "Startup services & agents"
  register_module check network     System SAFE check_network       "Connectivity, DNS, Wi-Fi signal"
  register_module check performance System SAFE check_performance   "Memory pressure, CPU, processes"
  register_module check storage     System SAFE check_storage       "Large files & app storage analysis"
  # Diagnose modules — read-only like check (issue #107): the diagnosis
  # function only reads and appends advice strings; it never runs the
  # remedies it prints, so [HIGH] was a mis-badge that trained users to
  # discount the badge column.
  register_module diagnose diagnose System SAFE check_diagnose_performance "Active performance diagnosis with bottleneck detection"
  # Check modules — Software
  if is_macos; then
    register_module check homebrew   Software SAFE check_homebrew    "Homebrew installation & packages"   # module probes are timeout-capped (#101)
  fi
  register_module check node       Software SAFE check_node_npm    "Node.js & npm"   # module probes are timeout-capped (#101)
  register_module check python     Software SAFE check_python      "Python & pip"
  register_module check devtools   Software SAFE check_dev_tools   "Developer tools, Git, Docker"
  register_module check shell      Software SAFE check_shell_configs "Shell config syntax"
  register_module check apps       Software SAFE check_apps        "Crash reports, application health"
  register_module check git_config Software SAFE check_git_config  "Git & SSH configuration"
  register_module check containers Software SAFE check_containers  "Docker & container health"
  if is_debian; then
    register_module check apt      Software SAFE check_apt         "APT package manager health"
  fi
  if is_arch; then
    register_module check pacman   Software SAFE check_pacman      "Pacman package manager health"
  fi

  # Cleanup modules
  register_module cleanup trash         System   MED clean_trash               "Empty Trash"
  register_module cleanup caches        System   LOW clean_user_caches         "User cache directories"
  register_module cleanup logs          System   MED clean_logs                "Old log files"
  # downloads is report-only (issue #112): it lists large files and never
  # deletes — ~/Downloads is outside the allowed deletion roots — so it
  # carries the SAFE badge and gets no destructive pre-flight estimate.
  register_module cleanup downloads     System   SAFE clean_downloads_large_files "List large files in Downloads (report-only, never deletes)"
  register_module cleanup crash_reports System   MED clean_crash_reports       "Old crash/diagnostic reports"
  if is_macos; then
    register_module cleanup ios_backups   System   HIGH clean_ios_backups         "Old iOS device backups"
  fi
  register_module cleanup browser       Software LOW clean_browser_caches      "Browser cache cleanup"
  if is_macos; then
    register_module cleanup xcode         Software MED clean_xcode              "Xcode DerivedData, archives, simulators"
  fi
  register_module cleanup dev_caches    Software MED clean_dev_caches         "Developer dependency & package caches"
  # Removal goes through `git worktree remove` without --force, so git
  # refuses anything dirty.
  register_module cleanup worktrees     Software MED clean_git_worktrees      "Git worktrees safe to delete (clean, inactive; branches kept)"
  # reclaim (issue #280): one scan of worktrees, stopped Docker containers
  # and unused images, then removal of only the listed items. In a full run
  # it covers Docker only (the worktrees step has the rest).
  register_module cleanup reclaim       Software MED clean_reclaim            "Reclaim space: safe worktrees, stopped Docker containers, unused images"
  # Build output is removed only when git ignores it and it has been idle.
  register_module cleanup build_artifacts Software MED clean_build_artifacts  "Idle project build output (Rust, Swift, Flutter, Gradle, Maven, Next.js)"
  register_module cleanup agent_scratch Software MED clean_agent_scratch      "Idle Claude Code scratch directories in /tmp"
  # HIGH: models, simulators and volumes cannot all be had back. It deletes
  # only items named with --items; a full run lists them.
  register_module cleanup large_items   Software HIGH clean_large_items       "Large AI models, simulators, emulators, volumes (lists; deletes only what you name)"
  if is_debian; then
    register_module cleanup apt          System   MED clean_apt_cache          "APT package cache cleanup + autoremove of unused packages"
  fi
  if is_arch; then
    register_module cleanup pacman       System   MED clean_pacman_cache       "Pacman package cache cleanup"
  fi

  # Fix modules
  register_module fix dns         System   LOW  fix_dns         "Flush DNS cache"
  if is_macos; then
    register_module fix disk        System   LOW  fix_disk        "Free disk space"
    register_module fix homebrew    Software LOW  fix_homebrew    "Update, upgrade, cleanup Homebrew"   # sibling check module's probes are timeout-capped (#101)
    register_module fix permissions System   MED  fix_permissions "Reset file permissions"
    register_module fix spotlight   System   MED  fix_spotlight   "Rebuild Spotlight index"
    register_module fix bluetooth   Hardware LOW  fix_bluetooth   "Reset Bluetooth module"
    register_module fix audio       System   LOW  fix_audio       "Restart Core Audio daemon"
    register_module fix wifi        System   LOW  fix_wifi        "Renew DHCP, flush DNS, cycle Wi-Fi"
    register_module fix timemachine System   MED  fix_timemachine "Verify Time Machine backups"
  fi
  if is_debian; then
    register_module fix apt        System   LOW  fix_apt         "Fix APT packages (update, upgrade, autoremove)"
  fi
  if is_arch; then
    register_module fix pacman     System   LOW  fix_pacman      "Fix pacman packages (keyring refresh, full upgrade)"
  fi
  _MDOCTOR_MODULES_REGISTERED=true
  registry_counts

  # Command-class rows (issue #107) — registered here, after
  # registry_counts, so the per-type totals interpolate into the
  # descriptions. The badge reuses the module risk vocabulary from
  # lib/metadata.sh (SAFE/LOW/MED/HIGH); command_class maps it onto the
  # read-only / modifies / deletes classes the help output names.
  register_command check     SAFE "Run system health audit (read-only, ${_REG_COUNT_CHECK} checks)"
  register_command clean     HIGH "Run system cleanup (dry-run by default, ${_REG_COUNT_CLEANUP} modules)"
  # fix is [SAFE]: dry-run only, its commands are printed, never run (#295).
  register_command fix       SAFE "Preview common fixes (dry-run only, ${_REG_COUNT_FIX} targets)"
  register_command diagnose  SAFE "Run active performance diagnosis with bottleneck detection"
  register_command info      SAFE "Show system information summary"
  register_command list      SAFE "List all modules with category & risk level"
  register_command history   SAFE "View health score trends over time"
  register_command benchmark LOW  "Run disk, network, CPU benchmarks"
  register_command update    MED  "Update mdoctor to latest stable release"
  register_command version   SAFE "Show mdoctor version"
  register_command help      SAFE "Show this help message"
}

# Cached per-type totals (issue #102): register_all_modules refreshes them
# once, then help/list text inlines ${_REG_COUNT_*} instead of forking a
# $(registry_count …) subshell per line. Zeroed here so the variables are
# never unset under `set -u` before registration runs.
_REG_COUNT_CHECK=0
_REG_COUNT_CLEANUP=0
_REG_COUNT_FIX=0
_REG_COUNT_DIAGNOSE=0

# registry_counts — one pass over the registry, refreshing the four
# _REG_COUNT_* totals. Called at the end of register_all_modules; safe to
# call again after any manual register_module.
registry_counts() {
  _REG_COUNT_CHECK=0
  _REG_COUNT_CLEANUP=0
  _REG_COUNT_FIX=0
  _REG_COUNT_DIAGNOSE=0
  local i=0
  while (( i < _MOD_COUNT )); do
    case "${_MOD_TYPES[$i]}" in
      check)    _REG_COUNT_CHECK=$((_REG_COUNT_CHECK + 1)) ;;
      cleanup)  _REG_COUNT_CLEANUP=$((_REG_COUNT_CLEANUP + 1)) ;;
      fix)      _REG_COUNT_FIX=$((_REG_COUNT_FIX + 1)) ;;
      diagnose) _REG_COUNT_DIAGNOSE=$((_REG_COUNT_DIAGNOSE + 1)) ;;
    esac
    i=$((i + 1))
  done
}

# registry_names TYPE — space-separated module names of one type, in order.
registry_names() {
  local type="$1"
  local i=0
  local out=""
  while (( i < _MOD_COUNT )); do
    if [ "${_MOD_TYPES[$i]}" = "$type" ]; then
      out="${out}${out:+ }${_MOD_NAMES[$i]}"
    fi
    i=$((i + 1))
  done
  printf '%s\n' "$out"
}

# registry_help_group TYPE — "  Category:  name [RISK], ..." lines grouped
# Hardware / System / Software, derived from the registry.
registry_help_group() {
  local type="$1"
  local cat
  local i
  for cat in Hardware System Software; do
    local line=""
    i=0
    while (( i < _MOD_COUNT )); do
      if [ "${_MOD_TYPES[$i]}" = "$type" ] && [ "${_MOD_CATS[$i]}" = "$cat" ]; then
        if [ -z "$line" ]; then
          line="${_MOD_NAMES[$i]} [${_MOD_RISKS[$i]}]"
        else
          line="$line, ${_MOD_NAMES[$i]} [${_MOD_RISKS[$i]}]"
        fi
      fi
      i=$((i + 1))
    done
    if [ -n "$line" ]; then
      printf '  %-9s %s\n' "$cat:" "$line"
    fi
  done
}

# registry_check_names_plain TYPE — comma-separated names without risk badges,
# for the Check Modules help block (matches historic format).
registry_check_names_plain() {
  local type="$1"
  local cat
  local i
  for cat in Hardware System Software; do
    local line=""
    i=0
    while (( i < _MOD_COUNT )); do
      if [ "${_MOD_TYPES[$i]}" = "$type" ] && [ "${_MOD_CATS[$i]}" = "$cat" ]; then
        if [ -z "$line" ]; then
          line="${_MOD_NAMES[$i]}"
        else
          line="$line, ${_MOD_NAMES[$i]}"
        fi
      fi
      i=$((i + 1))
    done
    if [ -n "$line" ]; then
      printf '  %-9s %s\n' "$cat:" "$line"
    fi
  done
}

# registry_count TYPE — number of registered modules of one type on the
# running platform. Every user-facing count derives from this (Task 8.4).
# Hot render paths should inline the _REG_COUNT_* cache (refreshed by
# registry_counts at the end of register_all_modules) rather than forking
# a $(registry_count …) subshell per line (issue #102); this stays the
# printing interface for arbitrary/repeat queries.
registry_count() {
  local type="$1"
  local i=0
  local n=0
  while (( i < _MOD_COUNT )); do
    if [ "${_MOD_TYPES[$i]}" = "$type" ]; then
      n=$((n + 1))
    fi
    i=$((i + 1))
  done
  echo "$n"
}

# registry_target_lines TYPE — "  name [RISK]  description" per module.
registry_target_lines() {
  local type="$1"
  local i=0
  while (( i < _MOD_COUNT )); do
    if [ "${_MOD_TYPES[$i]}" = "$type" ]; then
      printf '  %-14s [%s]  %s\n' \
        "${_MOD_NAMES[$i]}" "${_MOD_RISKS[$i]}" "${_MOD_DESCS[$i]}"
    fi
    i=$((i + 1))
  done
}

########################################
# COMMAND REGISTRY (issue #107)
########################################

# One row per top-level command, classed with the same risk vocabulary as
# modules (lib/metadata.sh): the badge in `mdoctor help` and the bare
# `mdoctor` orientation block is rendered from this table, never
# hand-maintained at the call site, so the marking can never drift from
# the data. The three issue classes map onto the vocabulary:
#   read-only → SAFE    modifies → LOW or MED    deletes → HIGH
_CMD_NAMES=()
_CMD_RISKS=()    # SAFE, LOW, MED, HIGH — same domain as _MOD_RISKS
_CMD_DESCS=()
_CMD_COUNT=0

# register_command NAME RISK DESCRIPTION
register_command() {
  _CMD_NAMES[_CMD_COUNT]="$1"
  _CMD_RISKS[_CMD_COUNT]="$2"
  _CMD_DESCS[_CMD_COUNT]="$3"
  _CMD_COUNT=$((_CMD_COUNT + 1))
}

# command_risk NAME → prints the command's risk badge level, or returns 1.
command_risk() {
  local name="$1"
  local i=0
  while (( i < _CMD_COUNT )); do
    if [ "${_CMD_NAMES[$i]}" = "$name" ]; then
      echo "${_CMD_RISKS[$i]}"
      return 0
    fi
    i=$((i + 1))
  done
  return 1
}

# command_class RISK → prints the class word (read-only / modifies /
# deletes) for a registry risk level and leaves it in _CMD_CLASS, so
# renderers can pick it up without a per-row command substitution. Single
# home of the badge→class mapping: tests pin the help legend against it.
command_class() {
  case "$1" in
    SAFE)     _CMD_CLASS="read-only" ;;
    LOW|MED)  _CMD_CLASS="modifies" ;;
    HIGH)     _CMD_CLASS="deletes" ;;
    *)        _CMD_CLASS="" ; return 1 ;;
  esac
  printf '%s\n' "$_CMD_CLASS"
}

# registry_command_lines — "  name  [RISK]  class  description" per
# command, in registration order. Badge and class word are literal text:
# every entry is marked read-only / modifies / deletes, and the three
# classes stay distinguishable in a `cat -v` capture, never by color
# alone.
#
# Plain (piped) output keeps the historical fixed-width row. Styled
# output (issue #292, cli-basics-6) instead emits one line per command
# as "  <name [RISK] class><pad><description>": the label column is sized
# from the longest label, so every description starts in the same
# column and help_render wraps it inside that column at UI_WIDTH —
# at 80 columns no row wraps mid-description any more.
registry_command_lines() {
  local i=0
  if is_truthy "${UI_STYLED:-false}" && declare -f ui_len >/dev/null 2>&1; then
    local w=0 label
    local -a labels=()
    while (( i < _CMD_COUNT )); do
      command_class "${_CMD_RISKS[$i]}" >/dev/null || _CMD_CLASS="unknown"
      label="${_CMD_NAMES[$i]} [${_CMD_RISKS[$i]}] $_CMD_CLASS"
      labels[$i]="$label"
      ui_len "$label"
      [ "$_UI_LEN" -gt "$w" ] && w=$_UI_LEN
      i=$((i + 1))
    done
    i=0
    while (( i < _CMD_COUNT )); do
      ui_rep " " $(( w + 2 - ${#labels[$i]} ))
      printf '  %s%s%s\n' "${labels[$i]}" "$_UI_R" "${_CMD_DESCS[$i]}"
      i=$((i + 1))
    done
    return 0
  fi
  i=0
  while (( i < _CMD_COUNT )); do
    command_class "${_CMD_RISKS[$i]}" >/dev/null || _CMD_CLASS="unknown"
    printf '  %s%-12s%s %-7s %-9s %s\n' \
      "${GREEN:-}" "${_CMD_NAMES[$i]}" "${RESET:-}" \
      "[${_CMD_RISKS[$i]}]" "$_CMD_CLASS" "${_CMD_DESCS[$i]}"
    i=$((i + 1))
  done
}
