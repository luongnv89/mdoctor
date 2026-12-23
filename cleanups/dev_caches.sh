#!/usr/bin/env bash
#
# cleanups/dev_caches.sh
# Developer caches cleanup with size reporting
# Risk: LOW
#
# Cleans package manager caches, build caches, and stale node_modules.
# Reports size of each cache before cleaning.
#

# How many days before a node_modules is considered stale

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

DAYS_OLD_NODE_MODULES="${DAYS_OLD_NODE_MODULES:-30}"

# dev_caches_tilde PATH — PATH with a leading $HOME shown as ~.
dev_caches_tilde() {
  local p="${1-}"
  case "$p" in
    "$HOME") p="~" ;;
    "$HOME"/*) p="~${p#"$HOME"}" ;;
  esac
  printf '%s' "$p"
}

# ── Docker tiers (issue #260) ──
# Safe tier: `docker builder prune -af` + `docker image prune -af` —
# build cache and images no container uses, both rebuildable or
# re-pullable. On by default for a forced clean; never touches volumes.
# MDOCTOR_DOCKER_SAFE_PRUNE=false opts out. The volume tier
# (`docker system prune -af --volumes`) stays a separate opt-in behind
# MDOCTOR_ALLOW_DOCKER_PRUNE=true, because named volumes are user data.

# dev_caches_docker_safe_enabled — 0 unless MDOCTOR_DOCKER_SAFE_PRUNE is
# an explicit false/0/no.
dev_caches_docker_safe_enabled() {
  case "${MDOCTOR_DOCKER_SAFE_PRUNE:-true}" in
    [fF][aA][lL][sS][eE]|0|[nN][oO]|[nN]) return 1 ;;
  esac
  return 0
}

# dev_caches_docker_up — 0 when a time-capped `docker info`
# (MDOCTOR_DOCKER_TIMEOUT_S) answers; else its exit code (124 = timeout).
# Gates both tiers and the reclaim probe, so a stopped or hung Docker
# Desktop can neither run a prune nor stall a pre-flight summary.
dev_caches_docker_up() {
  command -v docker >/dev/null 2>&1 || return 127
  local rc=0
  mdoctor_timeout "$MDOCTOR_DOCKER_TIMEOUT_S" docker info >/dev/null 2>&1 || rc=$?
  return "$rc"
}

# dev_caches_docker_reclaim — sets DOCKER_RECLAIM_BUILD_KB and
# DOCKER_RECLAIM_IMAGES_KB from the "Build Cache" and "Images"
# RECLAIMABLE columns of one time-capped `docker system df` (the same
# source as the storage check). A value stays "" when it could not be
# determined (docker missing, timeout, unknown unit). Always returns 0:
# the empty values carry the failure (callers run under set -e).
export DOCKER_RECLAIM_BUILD_KB="" DOCKER_RECLAIM_IMAGES_KB=""
dev_caches_docker_reclaim() {
  DOCKER_RECLAIM_BUILD_KB="" DOCKER_RECLAIM_IMAGES_KB=""
  command -v docker >/dev/null 2>&1 || return 0
  declare -f tcap >/dev/null 2>&1 || return 0
  local rc=0
  tcap "$MDOCTOR_DOCKER_DF_TIMEOUT_S" "docker system df probe" \
    docker system df --format '{{.Type}}|{{.Size}}|{{.Reclaimable}}' || rc=$?
  [ "$rc" -eq 0 ] && [ -n "$_TCAP_OUT" ] || return 0
  local dtype recl kb
  while IFS='|' read -r dtype _ recl; do
    kb=$(docker_size_to_kb "${recl%% *}" 2>/dev/null) || kb=""
    case "$dtype" in
      "Build Cache") DOCKER_RECLAIM_BUILD_KB="$kb" ;;
      Images) DOCKER_RECLAIM_IMAGES_KB="$kb" ;;
    esac
  done <<< "$_TCAP_OUT"
  return 0
}

# dev_caches_size_label KB — "~1.2 GB" for a measured size, else
# "size unknown".
dev_caches_size_label() {
  case "${1:-}" in
    ''|*[!0-9]*) printf 'size unknown' ;;
    *) printf '~%s' "$(kb_to_human "$1")" ;;
  esac
}

# dev_caches_preview_docker — the Docker lines of a force-mode pre-flight
# summary (mdoctor clean -m dev_caches --force and the full clean
# --force), each with its estimated size. Adds the safe tier's measured
# reclaim to DEV_CACHES_PREVIEW_KB; the opt-in volume tier is never sized.
export DEV_CACHES_PREVIEW_KB=0
dev_caches_preview_docker() {
  DEV_CACHES_PREVIEW_KB=0
  if ! command -v docker >/dev/null 2>&1; then
    echo "  - docker not found; Docker tiers skipped"
    return 0
  fi
  local up_rc=0
  dev_caches_docker_up || up_rc=$?
  if [ "$up_rc" -ne 0 ]; then
    echo "  - docker prune skipped (daemon not reachable: docker info exit ${up_rc}, timeout ${MDOCTOR_DOCKER_TIMEOUT_S}s)"
    return 0
  fi
  if dev_caches_docker_safe_enabled; then
    dev_caches_docker_reclaim
    printf '  - %s (%s)\n' "docker builder prune -af (build cache)" "$(dev_caches_size_label "$DOCKER_RECLAIM_BUILD_KB")"
    printf '  - %s (%s)\n' "docker image prune -af (unused images)" "$(dev_caches_size_label "$DOCKER_RECLAIM_IMAGES_KB")"
    DEV_CACHES_PREVIEW_KB=$(( ${DOCKER_RECLAIM_BUILD_KB:-0} + ${DOCKER_RECLAIM_IMAGES_KB:-0} ))
  else
    echo "  - docker builder/image prune skipped (MDOCTOR_DOCKER_SAFE_PRUNE=false)"
  fi
  echo "  - docker system prune -af --volumes (size estimate: n/a) — ONLY with MDOCTOR_ALLOW_DOCKER_PRUNE=true; --volumes deletes named volumes (database data, not just caches)"
}

# dev_caches_preview_node_modules — pre-flight line and DEV_CACHES_NM_PREVIEW_KB
# for the stale node_modules clean_dev_caches removes: the same scope dirs
# and find, minus scope-excluded and whitelisted dirs. Sized through the
# keyed cache, so the module's own probe is a cache hit. Call bare.
dev_caches_preview_node_modules() {
  DEV_CACHES_NM_PREVIEW_KB=0
  local d nm_dir n=0 wl=false
  # Read the whitelist only when its file exists (never created here).
  [ -f "${MDOCTOR_CLEANUP_WHITELIST_FILE:-}" ] && wl=true
  local find_cmd=(find)
  if command -v timeout >/dev/null 2>&1; then
    find_cmd=(timeout "$MDOCTOR_DEV_FIND_TIMEOUT_S" find)
  fi
  while IFS= read -r d; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    while IFS= read -r -d '' nm_dir; do
      cleanup_scope_is_excluded "$nm_dir" && continue
      if is_truthy "$wl" && { is_whitelisted_cleanup_path "$nm_dir" ||
         cleanup_whitelist_has_descendant "$nm_dir"; }; then
        continue
      fi
      size_cache_kb "$nm_dir" || continue
      DEV_CACHES_NM_PREVIEW_KB=$((DEV_CACHES_NM_PREVIEW_KB + MDOCTOR_SIZE_KB))
      n=$((n + 1))
    done < <("${find_cmd[@]}" "$d" -maxdepth 5 -type d -name "node_modules" -prune -mtime "+${DAYS_OLD_NODE_MODULES}" -print0 2>/dev/null)
  done < <(cleanup_scope_get_search_dirs)
  local nm_unit="dirs"
  [ "$n" -eq 1 ] && nm_unit="dir"
  printf '  - %s (~%s)\n' "Stale node_modules (>${DAYS_OLD_NODE_MODULES}d): ${n} ${nm_unit}" "$(human_readable_kb "$DEV_CACHES_NM_PREVIEW_KB")"
}

clean_dev_caches() {
  local rc=0
  header "Developer caches cleanup"

  local total_kb=0

  # Helper: measure, log, and clean a cache directory
  # Usage: _clean_cache "Label" "/path/to/cache"
  _clean_cache() {
    local label="$1"
    local cache_dir="$2"

    if [ -d "$cache_dir" ]; then
      # Task 11.2: sizes come from the keyed per-process cache — the
      # force-mode pre-flight already measured these roots, so this is a
      # cache hit there and the tree is never walked twice.
      local sz_kb="" sz_rc=0
      size_cache_kb "$cache_dir" || sz_rc=$?
      sz_kb="${MDOCTOR_SIZE_KB:-}"

      if [ "$sz_rc" -eq "$MDOCTOR_SIZE_ERR_TIMEOUT" ]; then
        # Too large to size in time is not a reason to keep it: uv caches
        # reach millions of files, and were the ones never cleaned.
        log "${label}: size unknown, too large to measure in time (${cache_dir})"
        safe_remove_children "${cache_dir}" || rc=$?
      elif [ "$sz_rc" -ne 0 ]; then
        log "${label}: could not determine (${cache_dir}), skipping."
      elif (( sz_kb > 0 )); then
        local sz_hr
        sz_hr=$(kb_to_human "$sz_kb")
        log "${label}: ${sz_hr} (${cache_dir})"
        safe_remove_children "${cache_dir}" || rc=$?
        total_kb=$((total_kb + sz_kb))
      else
        log "${label}: empty, skipping."
      fi
    fi
  }

  # ── npm ──
  _clean_cache "npm cache" "${HOME}/.npm"

  # ── Yarn ──
  _clean_cache "Yarn cache (v2+)" "${HOME}/.yarn/cache"
  _clean_cache "Yarn cache (classic)" "${HOME}/.cache/yarn"

  # ── pnpm ──
  _clean_cache "pnpm store (XDG)" "${HOME}/.local/share/pnpm/store"

  # ── pip ──
  _clean_cache "pip cache (XDG)" "${HOME}/.cache/pip"

  # ── Conda packages ──
  _clean_cache "Conda packages (miniconda3)" "${HOME}/miniconda3/pkgs"
  _clean_cache "Conda packages (anaconda3)" "${HOME}/anaconda3/pkgs"

  # ── Maven ──
  _clean_cache "Maven repository" "${HOME}/.m2/repository"

  # ── Gradle ──
  _clean_cache "Gradle caches" "${HOME}/.gradle/caches"

  # ── Go modules ──
  _clean_cache "Go module cache" "${HOME}/go/pkg/mod/cache"

  # ── Cargo ──
  _clean_cache "Cargo registry cache" "${HOME}/.cargo/registry/cache"

  # ── uv / pre-commit / Puppeteer (issue #260) ──
  # Cleared by path (not `uv cache prune` / `pre-commit clean`) so every
  # deletion stays behind the lib/safety.sh validators and is sized.
  # All three re-populate on next use (Puppeteer re-downloads its
  # browsers with `npx puppeteer browsers install`).
  _clean_cache "uv cache" "${HOME}/.cache/uv"
  _clean_cache "pre-commit cache" "${HOME}/.cache/pre-commit"
  _clean_cache "Puppeteer browsers" "${HOME}/.cache/puppeteer"

  # macOS-specific cache paths
  if is_macos; then
    _clean_cache "npm cache (Library)" "${HOME}/Library/Caches/npm"
    _clean_cache "Yarn cache (Library)" "${HOME}/Library/Caches/Yarn"
    _clean_cache "pnpm store (Library)" "${HOME}/Library/pnpm/store"
    _clean_cache "pip cache (Library)" "${HOME}/Library/Caches/pip"
    # Homebrew keeps symlinks in its cache that the safety layer blocks on
    # every run; `brew cleanup -s` below owns that cache (issue #262).
    if command -v brew >/dev/null 2>&1; then
      log "Homebrew cache: left to brew cleanup (${HOME}/Library/Caches/Homebrew)."
    else
      _clean_cache "Homebrew cache" "${HOME}/Library/Caches/Homebrew"
    fi
    _clean_cache "CocoaPods cache" "${HOME}/Library/Caches/CocoaPods"
    _clean_cache "Xcode DerivedData" "${HOME}/Library/Developer/Xcode/DerivedData"
  fi

  # ── Homebrew ──
  # Folded in from the retired dev module (issue #89): the two brew
  # commands were its only work not already covered here.
  if command -v brew >/dev/null 2>&1; then
    log "Homebrew detected – running cleanup."
    run_cmd_args brew cleanup -s
    run_cmd_args brew autoremove
  else
    log "Homebrew not found; skipping."
  fi

  # ── Docker ──
  # Two tiers (issue #260, see dev_caches_docker_safe_enabled above).
  # Both are skipped when a time-capped `docker info` says the daemon is
  # down, so a stopped Docker Desktop cannot hang the cleanup.
  # Task 0.6: `docker system prune -af --volumes` deletes NAMED VOLUMES
  # (database data, not caches), so it sits behind an explicit opt-in
  # and never runs by default.
  local _docker_rc=0
  dev_caches_docker_up || _docker_rc=$?
  if [ "$_docker_rc" -eq 127 ]; then
    log "Docker not found; skipping."
  elif [ "$_docker_rc" -ne 0 ]; then
    log "Docker daemon not reachable (docker info exit ${_docker_rc}, timeout ${MDOCTOR_DOCKER_TIMEOUT_S}s); skipping prune."
  else
    if dev_caches_docker_safe_enabled; then
      dev_caches_docker_reclaim
      local _prune_rc
      log "Docker build cache: $(dev_caches_size_label "$DOCKER_RECLAIM_BUILD_KB") reclaimable."
      _prune_rc=0
      run_cmd_args docker builder prune -af || _prune_rc=$?
      if [ "$_prune_rc" -eq 0 ]; then
        total_kb=$(( total_kb + ${DOCKER_RECLAIM_BUILD_KB:-0} ))
      else
        rc="$_prune_rc"
      fi
      log "Docker unused images: $(dev_caches_size_label "$DOCKER_RECLAIM_IMAGES_KB") reclaimable."
      _prune_rc=0
      run_cmd_args docker image prune -af || _prune_rc=$?
      if [ "$_prune_rc" -eq 0 ]; then
        total_kb=$(( total_kb + ${DOCKER_RECLAIM_IMAGES_KB:-0} ))
      else
        rc="$_prune_rc"
      fi
    else
      log "Docker build cache/image prune skipped (MDOCTOR_DOCKER_SAFE_PRUNE=false)."
    fi
    if [ "${MDOCTOR_ALLOW_DOCKER_PRUNE:-false}" = true ]; then
      log "Docker detected – pruning unused data (MDOCTOR_ALLOW_DOCKER_PRUNE=true)."
      run_cmd_args docker system prune -af --volumes || rc=$?
    else
      log "Docker volume prune skipped (named volumes are user data, not caches). Set MDOCTOR_ALLOW_DOCKER_PRUNE=true to opt in."
    fi
  fi

  # ── Stale node_modules ──
  log "Scanning for stale node_modules (unused >${DAYS_OLD_NODE_MODULES} days)..."

  # Issue #288 (clean-safety-10): name each configured INCLUDE_PATH root
  # that does not exist, instead of the generic "no project directories"
  # line. Loaded here in this shell first: cleanup_scope_get_search_dirs
  # filters through a pipeline subshell. Default candidates (no
  # INCLUDE_PATH configured) are never reported — most homes lack some.
  load_cleanup_scope
  local _scope_root _scope_missing=0
  for _scope_root in "${_MDOCTOR_SCOPE_INCLUDE_PATHS[@]+"${_MDOCTOR_SCOPE_INCLUDE_PATHS[@]}"}"; do
    [ -e "$_scope_root" ] && continue
    _scope_missing=$((_scope_missing + 1))
    log "Scope INCLUDE_PATH $(dev_caches_tilde "$_scope_root") does not exist (from $(dev_caches_tilde "$MDOCTOR_CLEANUP_SCOPE_FILE"))"
  done

  local search_dirs=()
  local d

  # lib/cleanup_scope.sh is sourced on every path before this module runs
  # (cleanup.sh / lib/clean_common.sh), so the function is always present;
  # the else-branch duplicating _mdoctor_scope_default_dirs is gone.
  while IFS= read -r d; do
    [ -z "$d" ] && continue
    [ -d "$d" ] && search_dirs+=("$d")
  done < <(cleanup_scope_get_search_dirs)

  if (( ${#search_dirs[@]} > 0 )); then
    local nm_count=0
    local nm_total_kb=0

    for search_dir in "${search_dirs[@]}"; do
      # Task 3.6: NUL-delimited (filenames may contain newlines; a
      # newline-delimited loop would split one name into two and could
      # hand a fragment to safe_remove).
      # timeout(1) is GNU-only; where it is missing (e.g. macOS) run
      # find directly instead of silently scanning nothing.
      # Task 11.3 (issue #97): `-name node_modules -prune` stops the
      # descent into every matched node_modules — a nested one was
      # already unreachable output (the old -not -path exclusion), and
      # its subtree is removed with the parent anyway, so the traversal
      # never walks inside a match.
      local find_cmd=(find)
      if command -v timeout >/dev/null 2>&1; then
        find_cmd=(timeout "$MDOCTOR_DEV_FIND_TIMEOUT_S" find)
      fi
      while IFS= read -r -d '' nm_dir; do
        [ -z "$nm_dir" ] && continue

        if cleanup_scope_is_excluded "$nm_dir"; then
          local nm_skip
          nm_skip="${nm_dir/#$HOME/~}"
          log "Skipping node_modules by cleanup scope: ${nm_skip}"
          continue
        fi

        local nm_sz nm_rc=0
        # Task 11.2: route the probe through the keyed size cache so a
        # path already measured this process is never walked twice and
        # MDOCTOR_SIZE_CACHE_MEASUREMENTS counts every real du.
        size_cache_kb "$nm_dir" || nm_rc=$?
        nm_sz="${MDOCTOR_SIZE_KB:-}"
        if [ "$nm_rc" -ne 0 ]; then
          log "Stale node_modules: could not determine — ${nm_dir}"
        elif (( nm_sz > 0 )); then
          local nm_hr
          nm_hr=$(kb_to_human "$nm_sz")
          local nm_parent
          nm_parent=$(dirname "$nm_dir")
          nm_parent="${nm_parent/#$HOME/~}"
          log "Stale node_modules: ${nm_hr} — ${nm_parent}"
          safe_remove "${nm_dir}" || rc=$?
          # A whitelisted dir is skipped by safe_remove: not counted.
          if ! is_whitelisted_cleanup_path "$nm_dir" &&
             ! cleanup_whitelist_has_descendant "$nm_dir"; then
            nm_total_kb=$((nm_total_kb + nm_sz))
            nm_count=$((nm_count + 1))
          fi
        fi
      done < <("${find_cmd[@]}" "${search_dir}" -maxdepth 5 -type d -name "node_modules" -prune -mtime "+${DAYS_OLD_NODE_MODULES}" -print0 2>/dev/null)
    done

    if (( nm_count > 0 )); then
      # Issue #288 (clean-safety-11): the dry-run summary says "would be
      # removed", and the unit is singular for one directory.
      local nm_total_hr nm_unit=directories _nm_dry_rc=0
      nm_total_hr=$(kb_to_human "$nm_total_kb")
      [ "$nm_count" -eq 1 ] && nm_unit=directory
      is_dry_run || _nm_dry_rc=$?
      if [ "$_nm_dry_rc" -ne 1 ]; then
        log "Stale node_modules that would be removed: ${nm_count} ${nm_unit}, ${nm_total_hr}"
      else
        log "Stale node_modules removed: ${nm_count} ${nm_unit}, ${nm_total_hr}"
      fi
      total_kb=$((total_kb + nm_total_kb))
    else
      log "No stale node_modules found (threshold: ${DAYS_OLD_NODE_MODULES} days)."
    fi
  elif [ "$_scope_missing" -eq 0 ]; then
    # Missing INCLUDE_PATH roots were already named above.
    log "No common project directories found; skipping node_modules scan."
  fi

  # ── Summary ──
  if (( total_kb > 0 )); then
    local total_hr
    total_hr=$(kb_to_human "$total_kb")
    log "Developer caches cleanup total: ${total_hr}"
  else
    log "Developer caches cleanup: nothing to clean."
  fi

  # Unset the helper function to avoid polluting the namespace
  unset -f _clean_cache
  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'dev_caches' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'dev_caches')"
  return "$rc"
}
