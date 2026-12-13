#!/usr/bin/env bash
#
# cleanups/apt.sh
# APT package cache cleanup and autoremove of unused packages
# Risk: LOW
# Platform: Linux (Debian-family) only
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

# Downloaded package archives (overridable so tests can point at a fixture).
APT_ARCHIVES_DIR="${MDOCTOR_APT_ARCHIVES_DIR:-/var/cache/apt/archives}"

# apt_autoremove_candidates — what `apt-get autoremove` would uninstall
# (issue #288), from one `apt-get -s autoremove` per process: a
# simulation needs no root and changes nothing, so it runs directly (not
# through the dry-run gate of run_cmd_args), time-capped, in the C locale
# so the "Remv <pkg>" lines parse. Sets APT_AUTOREMOVE_STATE to "ok" (the
# simulation ran; the list may be empty) or "unknown" (apt-get missing,
# failed or timed out — never read as "none"), and APT_AUTOREMOVE_PKGS to
# the space-separated package names. Call bare, never inside $(...), so
# the memo reaches the module run after the pre-flight.
# Reset only on the first source: `clean -m apt` sources this file in the
# pre-flight and again to run it, and the memo must survive that.
if ! declare -f apt_autoremove_candidates >/dev/null 2>&1; then
  APT_AUTOREMOVE_STATE=""
  APT_AUTOREMOVE_PKGS=""
fi
apt_autoremove_candidates() {
  [ -n "$APT_AUTOREMOVE_STATE" ] && return 0
  APT_AUTOREMOVE_STATE=unknown
  APT_AUTOREMOVE_PKGS=""
  command -v apt-get >/dev/null 2>&1 || return 0
  local out="" sim_rc=0 line pkg
  if declare -f mdoctor_timeout >/dev/null 2>&1; then
    out="$(mdoctor_timeout "${MDOCTOR_APT_SIM_TIMEOUT_S:-30}" env LC_ALL=C apt-get -s autoremove 2>/dev/null)" || sim_rc=$?
  else
    out="$(env LC_ALL=C apt-get -s autoremove 2>/dev/null)" || sim_rc=$?
  fi
  [ "$sim_rc" -eq 0 ] || return 0
  while IFS= read -r line; do
    case "$line" in
      "Remv "*)
        pkg="${line#Remv }"
        pkg="${pkg%% *}"
        [ -n "$pkg" ] && APT_AUTOREMOVE_PKGS="${APT_AUTOREMOVE_PKGS}${APT_AUTOREMOVE_PKGS:+ }${pkg}"
        ;;
    esac
  done <<<"$out"
  APT_AUTOREMOVE_STATE=ok
  return 0
}

# apt_cache_has_debs — true when the archives dir (or a readable partial/)
# holds a .deb. The lock file and an empty partial/ are not a cache to
# clean (issue #288). partial/ is root-only on Debian, so a non-root run
# cannot see into it and treats it as empty.
apt_cache_has_debs() {
  local f
  for f in "${APT_ARCHIVES_DIR}"/*.deb "${APT_ARCHIVES_DIR}"/partial/*.deb; do
    [ -e "$f" ] && return 0
  done
  return 1
}

# apt_preflight_autoremove_line FORMAT — the pre-flight line naming the
# packages autoremove would uninstall; FORMAT renders the head in the
# caller's column layout.
apt_preflight_autoremove_line() {
  local fmt="${1:-  - %s}" n=0 pkg list=""
  apt_autoremove_candidates
  # shellcheck disable=SC2059 # FORMAT is the caller's layout, not data.
  printf "$fmt" "apt autoremove:"
  if [ "$APT_AUTOREMOVE_STATE" != ok ]; then
    printf ' could not determine (apt-get -s autoremove failed)\n'
    return 0
  fi
  for pkg in $APT_AUTOREMOVE_PKGS; do
    n=$((n + 1))
    list="${list}${list:+, }${pkg}"
  done
  if [ "$n" -eq 0 ]; then
    printf ' none\n'
  else
    printf ' %s package(s): %s\n' "$n" "$list"
  fi
}

clean_apt_cache() {
  local rc=0
  header "APT cache cleanup"

  if ! command -v apt-get >/dev/null 2>&1; then
    log "APT not available; skipping."
    return 0
  fi

  # Clean downloaded .deb files and old partial downloads — only when
  # there is something to clean (issue #288: an empty cache used to count
  # as changes and an estimate).
  if apt_cache_has_debs; then
    log "Cleaning APT package cache..."
    run_cmd_args sudo apt-get clean || rc=$?
    run_cmd_args sudo apt-get autoclean || rc=$?
  else
    log "APT cache: nothing to clean (no .deb files in ${APT_ARCHIVES_DIR})."
  fi

  # Remove auto-installed packages no longer needed — named first (issue
  # #288), and never run blind when the simulation could not list them.
  apt_autoremove_candidates
  if [ "$APT_AUTOREMOVE_STATE" != ok ]; then
    log "Unused packages: could not determine (apt-get -s autoremove failed); skipping autoremove."
  elif [ -z "$APT_AUTOREMOVE_PKGS" ]; then
    log "No unused packages to autoremove."
  else
    local pkg _dry_rc=0
    is_dry_run || _dry_rc=$?
    if [ "$_dry_rc" -ne 1 ]; then
      for pkg in $APT_AUTOREMOVE_PKGS; do
        log "would remove package: ${pkg}"
      done
    else
      log "Removing unused auto-installed packages: ${APT_AUTOREMOVE_PKGS}"
    fi
    run_cmd_args sudo apt-get autoremove -y || rc=$?
  fi
  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'apt' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'apt')"
  return "$rc"
}
