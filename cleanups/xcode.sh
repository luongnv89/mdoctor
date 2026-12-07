#!/usr/bin/env bash
#
# cleanups/xcode.sh
# Xcode-specific cleanup (DerivedData, Archives, Simulators)
# Risk: LOW
#


# Module context contract (Task 9.1): the 11 globals this module reads are
# declared by mdoctor_context_init in lib/context.sh. Fail loudly when a
# caller sources this file without the initializer instead of running on
# uncontrolled defaults.
# Required cleanups inputs: DRY_RUN, DAYS_OLD, LOGFILE, STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi

# Size-cache bootstrap (Task 11.2): both entry points source
# lib/preflight.sh before any module; a standalone `source` (unit tests)
# may not have — pull it in when its entry point is missing so the
# per-process size cache the modules read is always available.
if ! declare -f size_cache_kb >/dev/null 2>&1; then
  _MDOCTOR_MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null || pwd)"
  # shellcheck source=/dev/null
  source "${_MDOCTOR_MODULE_DIR}/../lib/disk.sh"
  # shellcheck source=/dev/null
  source "${_MDOCTOR_MODULE_DIR}/../lib/preflight.sh"
  unset _MDOCTOR_MODULE_DIR
fi

# ── Simulators on older runtimes (issue #260) ──
# "Unused runtime" = a runtime older than the newest runtime of the same
# platform (iOS, watchOS, tvOS, visionOS) that `simctl list devices`
# shows — a newer runtime with no devices does not count (errs on keep).
# Devices on it are listed with their size on every run; they hold app data, so removal
# (`xcrun simctl delete <UDID>`) is opt-in: MDOCTOR_ALLOW_SIMULATOR_PRUNE=true.

# xcode_parse_old_runtime_simulators — reads `xcrun simctl list devices`
# text on stdin and prints one "UDID<TAB>PLATFORM VERSION<TAB>NAME" line
# per Shutdown device whose runtime is older than the newest runtime of
# its platform that has at least one device. Booted devices and "-- Unavailable: … --" sections (the
# job of `simctl delete unavailable`) are skipped. Versions compare
# numerically per component (9.0 < 26.5). Pure awk (Bash 3.2 floor).
xcode_parse_old_runtime_simulators() {
  awk '
    function vercmp(a, b,    x, y, i, n, m, p, q) {
      n = split(a, x, "."); m = split(b, y, ".")
      for (i = 1; i <= (n > m ? n : m); i++) {
        p = (i <= n) ? x[i] + 0 : 0; q = (i <= m) ? y[i] + 0 : 0
        if (p > q) return 1
        if (p < q) return -1
      }
      return 0
    }
    /^-- .* --[[:space:]]*$/ {
      sec = $0; sub(/^-- /, "", sec); sub(/ --[[:space:]]*$/, "", sec)
      plat = ""; ver = ""
      if (sec ~ /^Unavailable/) next
      k = split(sec, w, " ")
      if (k != 2 || w[2] !~ /^[0-9]+(\.[0-9]+)*$/) next
      plat = w[1]; ver = w[2]
      next
    }
    /^==/ { plat = ""; next }
    plat != "" {
      if (!match($0, /\([0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+\)/)) next
      if (RLENGTH != 38) next
      # Any device (any state) makes its runtime count toward the newest;
      # an empty header never does, so a device-less newer runtime cannot
      # turn the runtime in use into an "older" one.
      if (!(plat in best) || vercmp(ver, best[plat]) > 0) best[plat] = ver
      if ($0 !~ /\(Shutdown\)[[:space:]]*$/) next
      udid = substr($0, RSTART + 1, 36)
      name = substr($0, 1, RSTART - 1)
      sub(/^[[:space:]]+/, "", name); sub(/[[:space:]]+$/, "", name)
      nd++; dudid[nd] = udid; dplat[nd] = plat; dver[nd] = ver; dname[nd] = name
    }
    END {
      for (i = 1; i <= nd; i++)
        if (vercmp(dver[i], best[dplat[i]]) < 0)
          printf "%s\t%s %s\t%s\n", dudid[i], dplat[i], dver[i], dname[i]
    }
  '
}

# xcode_list_old_runtime_simulators — runs the parser over a time-capped
# `xcrun simctl list devices` (MDOCTOR_CMD_TIMEOUT_S). Prints nothing when
# xcrun is missing; a failed or timed-out listing prints one
# "!<TAB>REASON<TAB>" record instead (the tcap notice goes to stderr so
# it never reaches a caller parsing stdout).
xcode_list_old_runtime_simulators() {
  is_macos || return 0
  command -v xcrun >/dev/null 2>&1 || return 0
  declare -f tcap >/dev/null 2>&1 || return 0
  local rc=0
  tcap "$MDOCTOR_CMD_TIMEOUT_S" "xcrun simctl list devices" xcrun simctl list devices >&2 || rc=$?
  if [ "$rc" -ne 0 ]; then
    # A failed or timed-out listing must not read as "none found": emit
    # one sentinel record ("!" UDID) the callers report as unknown.
    if [ "$rc" -eq 124 ]; then
      printf '!\ttimed out (timeout %ss)\t\n' "$MDOCTOR_CMD_TIMEOUT_S"
    else
      printf '!\tfailed (exit %s)\t\n' "$rc"
    fi
    return 0
  fi
  [ -n "$_TCAP_OUT" ] || return 0
  printf '%s\n' "$_TCAP_OUT" | xcode_parse_old_runtime_simulators
}

# xcode_simulator_prune_enabled — the strict opt-in, like
# MDOCTOR_ALLOW_DOCKER_PRUNE: only the literal "true" enables removal.
xcode_simulator_prune_enabled() {
  [ "${MDOCTOR_ALLOW_SIMULATOR_PRUNE:-false}" = true ]
}

# xcode_preview_old_simulators — the older-runtime simulator lines of a
# force-mode pre-flight summary, each with its size. Sets
# XCODE_PREVIEW_KB to their total only when removal is opted in (a kept
# device frees nothing).
export XCODE_PREVIEW_KB=0
xcode_preview_old_simulators() {
  XCODE_PREVIEW_KB=0
  local udid rt name dir n=0 sum=0 note listed=true
  if xcode_simulator_prune_enabled; then
    note="removed (MDOCTOR_ALLOW_SIMULATOR_PRUNE=true)"
  else
    note="kept — set MDOCTOR_ALLOW_SIMULATOR_PRUNE=true to remove"
  fi
  while IFS=$'\t' read -r udid rt name; do
    [ -n "$udid" ] || continue
    if [ "$udid" = "!" ]; then
      echo "  - Simulators on older runtimes: could not list (xcrun simctl list ${rt})"
      listed=false
      continue
    fi
    dir="${HOME}/Library/Developer/CoreSimulator/Devices/${udid}"
    local sz_rc=0 sz=""
    size_cache_kb "$dir" || sz_rc=$?
    [ "$sz_rc" -eq 0 ] && sz="${MDOCTOR_SIZE_KB:-}"
    case "$sz" in ''|*[!0-9]*) sz="" ;; esac
    if [ -n "$sz" ]; then
      printf '  - Simulator on older runtime %s: %s (~%s) — %s\n' "$rt" "$name" "$(human_readable_kb "$sz")" "$note"
      sum=$((sum + sz))
    else
      printf '  - Simulator on older runtime %s: %s (could not determine) — %s\n' "$rt" "$name" "$note"
    fi
    n=$((n + 1))
  done < <(xcode_list_old_runtime_simulators)
  if [ "$n" -eq 0 ]; then
    is_truthy "$listed" && echo "  - Simulators on older runtimes: none found"
  elif xcode_simulator_prune_enabled; then
    XCODE_PREVIEW_KB="$sum"
  fi
  return 0
}

clean_xcode() {
  local rc=0
  local days="${DAYS_OLD:-30}"
  header "Xcode cleanup (older than ${days} days)"

  # DerivedData (safe — rebuilt on next build). Task 11.2: the size comes
  # from the keyed per-process cache — the force-mode pre-flight already
  # measured this root, so the tree is walked once, not three times.
  local derived_data="${HOME}/Library/Developer/Xcode/DerivedData"
  if [ -d "$derived_data" ]; then
    local dd_size dd_rc=0
    size_cache_kb "$derived_data" || dd_rc=$?
    dd_size="${MDOCTOR_SIZE_KB:-}"
    if [ "$dd_rc" -ne 0 ]; then
      log "Xcode DerivedData: could not determine, skipping."
    elif (( dd_size > 0 )); then
      local dd_hr
      dd_hr=$(human_readable_kb "$dd_size")
      log "Xcode DerivedData: ${dd_hr}"
      safe_remove_children "${derived_data}" || rc=$?
    fi
  else
    log "No Xcode DerivedData directory found."
  fi

  # Old Archives (older than threshold)
  local archives="${HOME}/Library/Developer/Xcode/Archives"
  if [ -d "$archives" ]; then
    log "Cleaning Xcode Archives older than ${days} days..."
    safe_find_delete "${archives}" -mindepth 1 -maxdepth 1 -type d -mtime "+${days}" || rc=$?
  fi

  # Unavailable simulators
  if command -v xcrun >/dev/null 2>&1; then
    log "Removing unavailable simulators..."
    run_cmd_args xcrun simctl delete unavailable
  fi

  # Simulators on older runtimes (issue #260): listed with their size on
  # every run (dry-run included); deleted only with the opt-in.
  local _sim_udid _sim_rt _sim_name _sim_dir _sim_n=0 _sim_listed=true
  while IFS=$'\t' read -r _sim_udid _sim_rt _sim_name; do
    [ -n "$_sim_udid" ] || continue
    if [ "$_sim_udid" = "!" ]; then
      log "Simulators on older runtimes: could not list (xcrun simctl list ${_sim_rt}); skipping."
      _sim_listed=false
      continue
    fi
    _sim_n=$((_sim_n + 1))
    _sim_dir="${HOME}/Library/Developer/CoreSimulator/Devices/${_sim_udid}"
    local _sim_sz="" _sim_sz_rc=0 _sim_hr="could not determine"
    size_cache_kb "$_sim_dir" || _sim_sz_rc=$?
    [ "$_sim_sz_rc" -eq 0 ] && _sim_sz="${MDOCTOR_SIZE_KB:-}"
    case "$_sim_sz" in ''|*[!0-9]*) ;; *) _sim_hr="~$(human_readable_kb "$_sim_sz")" ;; esac
    if xcode_simulator_prune_enabled; then
      log "Simulator on older runtime ${_sim_rt}: ${_sim_name} (${_sim_hr}) — removing."
      run_cmd_args xcrun simctl delete "$_sim_udid" || rc=$?
    else
      log "Simulator on older runtime ${_sim_rt}: ${_sim_name} (${_sim_hr}) — kept. Set MDOCTOR_ALLOW_SIMULATOR_PRUNE=true to remove."
    fi
  done < <(xcode_list_old_runtime_simulators)
  if [ "$_sim_n" -eq 0 ] && is_truthy "$_sim_listed" && command -v xcrun >/dev/null 2>&1; then
    log "No simulators on older runtimes."
  fi

  # Simulator caches (same size-cache path as DerivedData, Task 11.2).
  local sim_caches="${HOME}/Library/Developer/CoreSimulator/Caches"
  if [ -d "$sim_caches" ]; then
    local sc_size sc_rc=0
    size_cache_kb "$sim_caches" || sc_rc=$?
    sc_size="${MDOCTOR_SIZE_KB:-}"
    if [ "$sc_rc" -ne 0 ]; then
      log "Simulator caches: could not determine, skipping."
    elif (( sc_size > 1024 )); then
      local sc_hr
      sc_hr=$(human_readable_kb "$sc_size")
      log "Simulator caches: ${sc_hr}"
      safe_remove_children "${sim_caches}" || rc=$?
    fi
  fi
  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'xcode' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'xcode')"
  return "$rc"
}
