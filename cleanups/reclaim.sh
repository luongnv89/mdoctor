#!/usr/bin/env bash
#
# cleanups/reclaim.sh
# Reclaim disk space in one run: git worktrees that are safe to delete,
# stopped/created Docker containers and Docker images no remaining
# container uses (issue #280).
#
# On its own (`mdoctor clean -m reclaim [--force]`) it covers all three.
# In a full `mdoctor clean` the engine sets _RECLAIM_FULL_RUN=true: the
# worktrees step has already handled the worktrees, so only Docker is
# scanned, and MDOCTOR_DOCKER_SAFE_PRUNE=false (the opt-out for the
# dev_caches image prune) skips that too.
#
# Scan, then plan: reclaim_preflight (called by the `reclaim)` arm of
# cmd_clean_preflight_summary_module in mdoctor, in the caller's shell)
# scans all three categories, prints the candidates with their sizes and
# records them in MDOCTOR_RECLAIM_PLAN. clean_reclaim removes only items
# in that plan which a fresh scan still reports; an item the fresh scan
# adds is never removed. An unset plan fails closed: nothing is scanned
# or removed.
#
# Removal never forces: `docker container rm <id>` and
# `docker image rm <id|repo:tag>` run without -f (and never -v), so
# Docker refuses a container that started again or an image a container
# still uses; worktrees go through `git worktree remove` without --force
# (see cleanups/worktrees.sh for the selection rules). Running containers
# and volumes are never touched.
#
# Rows (RECLAIM_ROWS, MDOCTOR_RECLAIM_PLAN): one per line, tab-separated
# KIND KEY KB LABEL EXTRA. No field is ever empty ("-" stands in), since
# `read` with IFS=tab collapses empty fields.
#   worktree   path       size   branch label     git common dir
#   container  full id    size   name             full image id
#   image      full id    size   repo:tag list    removal targets
#   notice     -          -      text             -

# Module context contract (Task 9.1): fail loudly when sourced without the
# initializer instead of running on uncontrolled defaults.
# Required cleanups inputs: DRY_RUN, DAYS_OLD, LOGFILE, STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi

_RECLAIM_MODULE_DIR="${BASH_SOURCE[0]%/*}"
[ "$_RECLAIM_MODULE_DIR" = "${BASH_SOURCE[0]}" ] && _RECLAIM_MODULE_DIR="."
if ! declare -f worktree_scan_candidates >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_RECLAIM_MODULE_DIR}/worktrees.sh"
fi
if ! declare -f dev_caches_docker_up >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  source "${_RECLAIM_MODULE_DIR}/dev_caches.sh"
fi
unset _RECLAIM_MODULE_DIR

RECLAIM_ROWS=""
RECLAIM_LISTED_KB=0

# _reclaim_row KIND KEY KB LABEL EXTRA — append one row to RECLAIM_ROWS.
_reclaim_row() {
  RECLAIM_ROWS="${RECLAIM_ROWS}${1}"$'\t'"${2:--}"$'\t'"${3:--}"$'\t'"${4:--}"$'\t'"${5:--}"$'\n'
}

# _reclaim_scan_worktrees — one worktree row per linked worktree that
# worktree_scan_candidates marks "remove". Stale entries (directory
# already gone) free no space and stay with `clean -m worktrees`.
_reclaim_scan_worktrees() {
  if ! command -v git >/dev/null 2>&1; then
    _reclaim_row notice - - "git not found: worktree scan skipped." -
    return 0
  fi
  local action common wt label _reason
  while IFS=$'\t' read -r action common wt label _reason; do
    [ "$action" = remove ] || continue
    # Direct call (never $(...)): MDOCTOR_SIZE_KB carries the result.
    size_cache_kb "$wt" || MDOCTOR_SIZE_KB=""
    _reclaim_row worktree "$wt" "$MDOCTOR_SIZE_KB" "$label" "$common"
  done < <(worktree_scan_candidates)
}

# _reclaim_scan_docker — container and image rows, or a notice row when
# Docker is missing, down, or a listing fails. A failed listing yields no
# rows for its category (never "nothing to remove"), and without the full
# container list no image is a candidate: the in-use set would be unknown.
_reclaim_scan_docker() {
  local up_rc=0 rc=0
  dev_caches_docker_up || up_rc=$?
  if [ "$up_rc" -eq 127 ]; then
    _reclaim_row notice - - "Docker not installed: Docker containers and images skipped." -
    return 0
  fi
  if [ "$up_rc" -ne 0 ]; then
    _reclaim_row notice - - "Docker daemon not reachable (docker info exit ${up_rc}, timeout ${MDOCTOR_DOCKER_TIMEOUT_S}s): Docker containers and images skipped." -
    return 0
  fi

  # --size computes each writable layer, hence the docker-df timeout.
  tcap "$MDOCTOR_DOCKER_DF_TIMEOUT_S" "docker container listing" \
    docker ps -a --no-trunc --size --format '{{.ID}}|{{.State}}|{{.Names}}|{{.Size}}' || rc=$?
  if [ "$rc" -ne 0 ]; then
    _reclaim_row notice - - "Could not list Docker containers (docker ps exit ${rc}): Docker containers and images skipped." -
    return 0
  fi
  local ps_out="$_TCAP_OUT"

  # Full image ID of every container, in one batched inspect: images are
  # matched on full IDs, never on names or truncated IDs.
  local -a ids=()
  local id state name size image_id kb repos targets
  while IFS='|' read -r id _; do
    [ -n "$id" ] && ids+=("$id")
  done <<< "$ps_out"
  local inspect_out=""
  if [ "${#ids[@]}" -gt 0 ]; then
    rc=0
    tcap "$MDOCTOR_DOCKER_DF_TIMEOUT_S" "docker container inspect" \
      docker container inspect --format '{{.Id}}|{{.Image}}' "${ids[@]}" || rc=$?
    if [ "$rc" -ne 0 ]; then
      _reclaim_row notice - - "Could not inspect Docker containers (docker container inspect exit ${rc}): Docker containers and images skipped." -
      return 0
    fi
    inspect_out="$_TCAP_OUT"
  fi

  # Containers: only exited/created ones are candidates; every other
  # state (running, paused, restarting, dead…) keeps its image in use.
  local used=""
  while IFS='|' read -r id state name size image_id; do
    [ -n "$id" ] || continue
    case "$state" in
      exited|created)
        # "180MB (virtual 639MB)": the writable layer is the first word.
        kb="$(docker_size_to_kb "${size%% *}" 2>/dev/null)" || kb=""
        _reclaim_row container "$id" "$kb" "$name" "$image_id"
        ;;
      *)
        used="${used}${image_id}"$'\n'
        ;;
    esac
  done < <(awk -F'|' 'NR == FNR { if ($1 != "") img[$1] = $2; next }
    $1 != "" { print $0 "|" img[$1] }' <(printf '%s\n' "$inspect_out") <(printf '%s\n' "$ps_out"))

  rc=0
  tcap "$MDOCTOR_DOCKER_DF_TIMEOUT_S" "docker image listing" \
    docker image ls --no-trunc --format '{{.ID}}|{{.Repository}}|{{.Tag}}|{{.Size}}' || rc=$?
  if [ "$rc" -ne 0 ]; then
    _reclaim_row notice - - "Could not list Docker images (docker image ls exit ${rc}): Docker images skipped." -
    return 0
  fi

  # One row per unused image ID (a multi-tagged image is listed once and
  # sized once). Docker removes an image by ID only when all its
  # references sit in one repository with at most one tag; otherwise it
  # refuses without -f. Such an image is removed by its repo:tag
  # references instead; any other image (dangling <none> rows included)
  # by ID.
  local refs ntags
  while IFS='|' read -r id size repos ntags refs; do
    [ -n "$id" ] || continue
    kb="$(docker_size_to_kb "$size" 2>/dev/null)" || kb=""
    targets="$id"
    if { [ "$repos" -gt 1 ] || [ "$ntags" -gt 1 ]; } && [ -n "$refs" ]; then
      targets="$refs"
    fi
    _reclaim_row image "$id" "$kb" "${refs:-<none>}" "$targets"
  done < <(awk -F'|' 'NR == FNR { if ($1 != "") used[$1] = 1; next }
    $1 == "" || ($1 in used) { next }
    !($1 in seen) { seen[$1] = 1; order[++n] = $1; size[$1] = $4; refs[$1] = ""; nrepo[$1] = 0; ntag[$1] = 0 }
    {
      if ($2 != "<none>" && $3 != "<none>") { refs[$1] = refs[$1] (refs[$1] == "" ? "" : " ") $2 ":" $3; ntag[$1]++ }
      if ($2 != "<none>" && !(($1 SUBSEP $2) in repo)) { repo[$1 SUBSEP $2] = 1; nrepo[$1]++ }
    }
    END { for (i = 1; i <= n; i++) { id = order[i]; print id "|" size[id] "|" nrepo[id] "|" ntag[id] "|" refs[id] } }' \
    <(printf '%s' "$used"; printf '\n') <(printf '%s\n' "$_TCAP_OUT"))
}

# reclaim_scan — fill RECLAIM_ROWS: worktrees first, then containers, then
# images (the removal order: an image is free only once the containers
# using it are gone). The worktree scan never depends on Docker. Call it
# bare, never inside $(...): the rows must reach the caller's shell.
reclaim_scan() {
  RECLAIM_ROWS=""
  if ! is_truthy "${_RECLAIM_FULL_RUN:-false}"; then
    _reclaim_scan_worktrees
  elif ! dev_caches_docker_safe_enabled; then
    _reclaim_row notice - - "Docker containers and images skipped (MDOCTOR_DOCKER_SAFE_PRUNE=false)." -
    return 0
  fi
  _reclaim_scan_docker
}

# _reclaim_size_label KB — "~1.2 GB" for a measured size, else
# "size unknown".
_reclaim_size_label() {
  case "${1:-}" in
    ''|*[!0-9]*) printf 'size unknown' ;;
    *) printf '~%s' "$(human_readable_kb "$1")" ;;
  esac
}

# _reclaim_short_id ID — the 12-character ID Docker prints by default.
_reclaim_short_id() {
  local id="${1#sha256:}"
  printf '%s' "${id:0:12}"
}

# reclaim_print_listing ROWS — the candidate listing: each category with
# its items, sizes and subtotal, the notices, and the total. Sets
# RECLAIM_LISTED_KB to the total; call it bare.
reclaim_print_listing() {
  local rows="${1-}"
  local cat cats="worktree container image" title kind key kb label extra disp n sub
  # In a full run the worktrees step lists the worktrees.
  is_truthy "${_RECLAIM_FULL_RUN:-false}" && cats="container image"
  RECLAIM_LISTED_KB=0
  for cat in $cats; do
    case "$cat" in
      worktree) title="Git worktrees safe to delete (git worktree remove, branches kept)" ;;
      container) title="Docker containers, stopped or never started (docker container rm)" ;;
      image) title="Docker images no remaining container uses (docker image rm)" ;;
    esac
    echo "${title}:"
    n=0 sub=0
    while IFS=$'\t' read -r kind key kb label extra; do
      [ "$kind" = "$cat" ] || continue
      n=$((n + 1))
      case "$kb" in ''|*[!0-9]*) ;; *) sub=$((sub + kb)) ;; esac
      case "$kind" in
        worktree)
          disp="$key"
          # shellcheck disable=SC2088 # literal ~ is the intended display prefix
          case "$key" in "${HOME}/"*) disp="~/${key#"${HOME}"/}" ;; esac
          printf '  - %s [%s] (%s)\n' "$disp" "$label" "$(_reclaim_size_label "$kb")"
          ;;
        container)
          printf '  - %s %s (%s)\n' "$label" "$(_reclaim_short_id "$key")" "$(_reclaim_size_label "$kb")"
          ;;
        image)
          printf '  - %s %s (%s)\n' "$label" "$(_reclaim_short_id "$key")" "$(_reclaim_size_label "$kb")"
          ;;
      esac
    done <<< "$rows"
    if [ "$n" -eq 0 ]; then
      echo "  (none)"
    else
      echo "  Subtotal: ${n} item(s), ~$(human_readable_kb "$sub")"
    fi
    RECLAIM_LISTED_KB=$((RECLAIM_LISTED_KB + sub))
  done
  while IFS=$'\t' read -r kind key kb label extra; do
    [ "$kind" = notice ] && echo "Notice: ${label}"
  done <<< "$rows"
  echo "Total reclaimable (sum of listed items): ~$(human_readable_kb "$RECLAIM_LISTED_KB")"
  echo "Image sizes include layers shared with other images, so the total is an upper bound."
  return 0
}

# reclaim_preflight — scan, record the plan clean_reclaim may act on, and
# print the listing (RECLAIM_LISTED_KB holds its total). Called by the
# reclaim arm of cmd_clean_preflight_summary_module, bare, in the shell
# that later runs clean_reclaim — on a dry-run its output is discarded and
# clean_reclaim prints the same listing instead.
reclaim_preflight() {
  reclaim_scan
  MDOCTOR_RECLAIM_PLAN="$RECLAIM_ROWS"
  reclaim_print_listing "$MDOCTOR_RECLAIM_PLAN"
}

clean_reclaim() {
  local rc=0
  if is_truthy "${_RECLAIM_FULL_RUN:-false}"; then
    header "Reclaiming disk space: Docker containers, Docker images"
  else
    header "Reclaiming disk space: git worktrees, Docker containers, Docker images"
  fi

  # Fail closed: without the pre-flight plan there is no list the user
  # saw, so nothing may be removed — and no fresh scan stands in for it.
  if [ -z "${MDOCTOR_RECLAIM_PLAN+x}" ]; then
    log "[ERROR] No reclaim plan was recorded by a pre-flight scan; nothing was removed. Run 'mdoctor clean -m reclaim' (or pick reclaim in 'mdoctor clean -i'), which scans first."
    return "$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE"
  fi
  local plan="$MDOCTOR_RECLAIM_PLAN"
  # One plan per run: a later run must scan again.
  unset MDOCTOR_RECLAIM_PLAN

  local dry=true _dry_rc=0
  is_dry_run || _dry_rc=$?
  [ "$_dry_rc" -eq 1 ] && dry=false

  local current="$plan"
  if [ "$dry" = true ]; then
    reclaim_print_listing "$plan"
  else
    # Act only on planned items a fresh scan still reports: an item that
    # changed state since the pre-flight is kept, a new one is ignored.
    reclaim_scan
    current="$RECLAIM_ROWS"
  fi

  local mark kind key kb label extra disp
  local n_done=0 done_kb=0 failed_images=""
  local -a argv=()
  while IFS=$'\t' read -r mark kind key kb label extra; do
    [ -n "$kind" ] || continue
    disp="$key"
    # shellcheck disable=SC2088 # literal ~ is the intended display prefix
    case "$key" in "${HOME}/"*) disp="~/${key#"${HOME}"/}" ;; esac
    if [ "$mark" = new ]; then
      log "Not in the pre-flight list, not removed: ${kind} ${disp}"
      continue
    fi
    if [ "$mark" = gone ]; then
      log "No longer a candidate, kept: ${kind} ${disp}"
      safety_record_skip "$disp" "${kind} no longer a reclaim candidate"
      continue
    fi
    argv=()
    case "$kind" in
      worktree) argv=(git --git-dir="$extra" worktree remove "$key") ;;
      container) argv=(docker container rm "$key") ;;
      image)
        case "$failed_images" in
          *"|${key}|"*)
            log "Kept image ${label} $(_reclaim_short_id "$key"): a container using it was not removed"
            safety_record_skip "$label" "a container using this image was not removed"
            continue
            ;;
        esac
        read -r -a argv <<< "$extra"
        argv=(docker image rm "${argv[@]}")
        ;;
      *) continue ;;
    esac
    if run_cmd_args "${argv[@]}"; then
      n_done=$((n_done + 1))
      case "$kb" in ''|*[!0-9]*) ;; *) done_kb=$((done_kb + kb)) ;; esac
    else
      # run_cmd_args recorded the failure with its suggested fix.
      rc="$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE"
      [ "$kind" = container ] && failed_images="${failed_images}|${extra}|"
    fi
  done < <(awk -F'\t' '
    NR == FNR { if ($1 != "notice" && $1 != "") cur[$1 FS $2] = $0; next }
    $1 == "notice" || $1 == "" { next }
    { k = $1 FS $2; planned[k] = 1; print ((k in cur) ? "keep" FS cur[k] : "gone" FS $0) }
    END { for (k in cur) if (!(k in planned)) print "new" FS cur[k] }
  ' <(printf '%s\n' "$current") <(printf '%s\n' "$plan"))

  if [ "$dry" = true ]; then
    log "Would reclaim (sum of listed items): ~$(human_readable_kb "$done_kb") from ${n_done} item(s)."
  else
    log "Reclaimed (sum of removed items): ~$(human_readable_kb "$done_kb") from ${n_done} item(s)."
  fi

  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'reclaim' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'reclaim')"
  return "$rc"
}
