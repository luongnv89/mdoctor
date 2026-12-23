#!/usr/bin/env bash
#
# cleanups/large_items.sh
# Large items only the user can judge: AI models (Hugging Face, Ollama),
# large tool caches under ~/.cache, iOS simulators, Android emulators and
# Docker volumes nothing uses. mdoctor lists each with its size and a KEY
# and never picks one itself.
#
#   mdoctor clean -m large_items                             # list
#   mdoctor clean -m large_items --items KEY,KEY             # preview those
#   mdoctor clean -m large_items --items KEY,KEY --force     # delete those
#   mdoctor clean -m large_items --force                     # terminal: ask
#
# In a full `mdoctor clean` the engine sets _LARGE_ITEMS_FULL_RUN=true:
# the module then only lists, --force included.
#
# Rows (LARGE_ITEMS_ROWS, LARGE_ITEMS_PLAN): one per line, tab-separated
# KEY KB LABEL NOTE. No field is ever empty ("-" stands in), since `read`
# with IFS=tab collapses empty fields. KEY is KIND:NAME:
#   hf:models--org--name   ollama:name:tag   cache:name
#   sim:UDID               avd:name          volume:name
#
# Removal: hf, cache and avd go through safe_remove (allowed roots and
# whitelist apply); the others through their own tool (ollama rm, xcrun
# simctl delete, docker volume rm), which refuses an item in use.

# Module context contract (Task 9.1): fail loudly when sourced without the
# initializer instead of running on uncontrolled defaults.
# Required cleanups inputs: DRY_RUN, DAYS_OLD, LOGFILE, STEP_CURRENT, STEP_TOTAL, MDOCTOR_DEBUG.
if [ "${_MDOCTOR_CONTEXT_READY:-false}" != true ]; then
  echo "${BASH_SOURCE[0]##*/}: module context not initialized (_MDOCTOR_CONTEXT_READY) — call mdoctor_context_init from lib/context.sh first" >&2
  return 1 2>/dev/null || exit 1
fi

if ! declare -f space_scan_rows >/dev/null 2>&1; then
  _SPACE_MODULE_DIR="${BASH_SOURCE[0]%/*}"
  [ "$_SPACE_MODULE_DIR" = "${BASH_SOURCE[0]}" ] && _SPACE_MODULE_DIR="."
  # shellcheck source=/dev/null
  source "${_SPACE_MODULE_DIR}/../lib/space_scan.sh"
  unset _SPACE_MODULE_DIR
fi

# Kept when the file is sourced again: `clean -m` does so after the pre-flight.
LARGE_ITEMS_ROWS="${LARGE_ITEMS_ROWS-}"
LARGE_ITEMS_SMALL="${LARGE_ITEMS_SMALL-}"

# _large_items_age FIELD PATH... — whole days since the newest time stamp of
# the paths: FIELD is a (last read) or m (last changed). GNU and BSD stat
# spell the format differently; the wrong one prints nothing.
_large_items_age() {
  local field="$1" gnu=%X bsd=%a newest
  shift
  if [ "$field" = m ]; then gnu=%Y; bsd=%m; fi
  newest="$({ stat -Lc "$gnu" "$@" 2>/dev/null || stat -Lf "$bsd" "$@" 2>/dev/null; } | sort -rn | head -n 1)" || newest=""
  is_uint "$newest" || return 1
  printf '%s' "$(( ($(date +%s) - newest) / 86400 ))"
}

# _large_items_add KEY KB LABEL NOTE — a row when KB reaches the listing
# floor; smaller items are only counted, per kind.
_large_items_add() {
  is_uint "${2:-}" || return 0
  if [ "$2" -lt "$MDOCTOR_LARGE_ITEM_MIN_KB" ]; then
    LARGE_ITEMS_SMALL="${LARGE_ITEMS_SMALL}${1%%:*} ${2}"$'\n'
    return 0
  fi
  case "${1}${3}${4}" in *$'\t'*|*$'\n'*) return 0 ;; esac
  LARGE_ITEMS_ROWS="${LARGE_ITEMS_ROWS}${1}"$'\t'"${2}"$'\t'"${3:--}"$'\t'"${4:--}"$'\n'
}

_large_items_scan_hf() {
  local d name age note
  local -a blobs=()
  for d in "${HOME}/.cache/huggingface/hub"/models--*/ "${HOME}/.cache/huggingface/hub"/datasets--*/; do
    d="${d%/}"
    if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
    size_cache_kb "$d" || continue
    name="${d##*/}"
    note="-"
    blobs=("$d"/blobs/*)
    # Access times are approximate: the system does not record every read.
    if age="$(_large_items_age a "${blobs[@]}")"; then note="last read about ${age} days ago"; fi
    _large_items_add "hf:${name}" "$MDOCTOR_SIZE_KB" "Hugging Face ${name#*--}" "$note"
  done
  return 0
}

# Models are read from Ollama's manifests, so the list needs no server.
_large_items_scan_ollama() {
  local root="${HOME}/.ollama/models/manifests/registry.ollama.ai" f name kb age note
  [ -d "$root" ] || return 0
  while IFS= read -r -d '' f; do
    name="${f#"$root"/}"
    name="${name#library/}"
    name="${name%/*}:${name##*/}"
    kb="$(grep -oE '"size":[[:space:]]*[0-9]+' "$f" 2>/dev/null |
      awk -F: '{ s += $2 } END { printf "%d", s / 1024 }')" || continue
    note="-"
    if age="$(_large_items_age m "$f")"; then note="pulled ${age} days ago"; fi
    _large_items_add "ollama:${name}" "$kb" "Ollama ${name}" "$note"
  done < <(find "$root" -type f -not -name '.*' -print0 2>/dev/null)
  return 0
}

# macOS only: on Linux the caches module already empties ~/.cache.
_large_items_scan_cache() {
  is_macos || return 0
  local d name age note
  for d in "${HOME}"/.cache/*/; do
    d="${d%/}"
    name="${d##*/}"
    if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
    case "$name" in
      huggingface|uv|pre-commit|puppeteer|pip|yarn) continue ;; # listed above, or dev_caches
    esac
    size_cache_kb "$d" || continue
    note="-"
    if age="$(_large_items_age m "$d")"; then note="changed ${age} days ago"; fi
    _large_items_add "cache:${name}" "$MDOCTOR_SIZE_KB" "Cache ~/.cache/${name}" "$note"
  done
  return 0
}

_large_items_scan_simulators() {
  is_macos || return 0
  command -v xcrun >/dev/null 2>&1 || return 0
  local out udid name dir
  out="$(mdoctor_timeout "$MDOCTOR_CMD_TIMEOUT_S" xcrun simctl list devices 2>/dev/null)" || return 0
  while IFS=$'\t' read -r udid name; do
    dir="${HOME}/Library/Developer/CoreSimulator/Devices/${udid}"
    if [ -z "$udid" ] || [ ! -d "$dir" ]; then continue; fi
    size_cache_kb "$dir" || continue
    _large_items_add "sim:${udid}" "$MDOCTOR_SIZE_KB" "iOS simulator ${name}" "deletes its apps' data"
  done < <(printf '%s\n' "$out" | awk '
    /\(Shutdown\)/ && match($0, /\([0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+\)/) && RLENGTH == 38 {
      name = substr($0, 1, RSTART - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
      printf "%s\t%s\n", substr($0, RSTART + 1, 36), name
    }')
  return 0
}

_large_items_scan_avds() {
  local d name age note
  for d in "${HOME}"/.android/avd/*.avd/; do
    d="${d%/}"
    if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
    name="${d##*/}"
    name="${name%.avd}"
    size_cache_kb "$d" || continue
    note="deletes its data"
    if age="$(_large_items_age m "$d")"; then note="changed ${age} days ago; ${note}"; fi
    _large_items_add "avd:${name}" "$MDOCTOR_SIZE_KB" "Android emulator ${name}" "$note"
  done
  return 0
}

_large_items_scan_volumes() {
  command -v docker >/dev/null 2>&1 || return 0
  mdoctor_timeout "$MDOCTOR_DOCKER_TIMEOUT_S" docker info >/dev/null 2>&1 || return 0
  local out name links size kb
  out="$(mdoctor_timeout "$MDOCTOR_DOCKER_DF_TIMEOUT_S" docker system df -v \
    --format '{{range .Volumes}}{{.Name}}|{{.Links}}|{{.Size}}{{"\n"}}{{end}}' 2>/dev/null)" || return 0
  while IFS='|' read -r name links size; do
    if [ -z "$name" ] || [ "$links" != 0 ]; then continue; fi
    kb="$(docker_size_to_kb "$size" 2>/dev/null)" || continue
    _large_items_add "volume:${name}" "$kb" "Docker volume ${name}" "no container uses it; may hold a database"
  done <<< "$out"
  return 0
}

# large_items_scan — fill LARGE_ITEMS_ROWS, largest first. Call it bare.
large_items_scan() {
  LARGE_ITEMS_ROWS=""
  LARGE_ITEMS_SMALL=""
  _large_items_scan_hf
  _large_items_scan_ollama
  _large_items_scan_cache
  _large_items_scan_simulators
  _large_items_scan_avds
  _large_items_scan_volumes
  LARGE_ITEMS_ROWS="$(printf '%s' "$LARGE_ITEMS_ROWS" | sort -t $'\t' -k2,2rn)"
  return 0
}

# large_items_print ROWS — numbered listing with each item's KEY.
large_items_print() {
  local key kb label note n=0 sum=0
  while IFS=$'\t' read -r key kb label note; do
    [ -n "$key" ] || continue
    n=$((n + 1))
    sum=$((sum + kb))
    [ "$note" = "-" ] && note="" || note=" — ${note}"
    printf '  [%d] ~%s  %s%s\n        key: %s\n' "$n" "$(human_readable_kb "$kb")" "$label" "$note" "$key"
  done <<< "$1"
  if [ "$n" -eq 0 ]; then
    echo "  (none of at least $(human_readable_kb "$MDOCTOR_LARGE_ITEM_MIN_KB"))"
  else
    echo "  Total: ${n} item(s), ~$(human_readable_kb "$sum")"
  fi
  if [ -n "$LARGE_ITEMS_SMALL" ]; then
    printf '%s' "$LARGE_ITEMS_SMALL" | awk -v gb="$MDOCTOR_KB_PER_GB" -v min="$(human_readable_kb "$MDOCTOR_LARGE_ITEM_MIN_KB")" '
      { n[$1]++; kb[$1] += $2 }
      END { for (k in n) printf "  Not listed, each under %s: %d %s item(s), %.1f GB together\n", min, n[k], k, kb[k] / gb }' | sort
  fi
  return 0
}

# _large_items_select CHOICE — record in LARGE_ITEMS_PLAN the rows CHOICE
# names: comma-separated keys or listing numbers. Returns 1, with nothing
# planned, when one of them matches no listed item.
_large_items_select() {
  local choice="$1," token n row found plan=""
  while [ -n "$choice" ]; do
    token="${choice%%,*}"
    choice="${choice#*,}"
    token="${token#"${token%%[![:space:]]*}"}"
    token="${token%"${token##*[![:space:]]}"}"
    [ -n "$token" ] || continue
    n=0 found=""
    while IFS= read -r row; do
      n=$((n + 1))
      if [ -n "$row" ] && { [ "$token" = "${row%%$'\t'*}" ] || [ "$token" = "$n" ]; }; then
        found="$row"
        break
      fi
    done <<< "$LARGE_ITEMS_ROWS"
    if [ -z "$found" ]; then
      echo "Error: '${token}' is not a listed item. Run 'mdoctor clean -m large_items' to see the keys." >&2
      return 1
    fi
    case $'\n'"$plan" in *$'\n'"$found"$'\n'*) continue ;; esac
    plan="${plan}${found}"$'\n'
  done
  LARGE_ITEMS_PLAN="$plan"
  return 0
}

# large_items_preflight — scan, resolve the choice (--items, or a prompt on
# a terminal in force mode) and record the plan. Sets LARGE_ITEMS_KB to its
# total, and MDOCTOR_PREFLIGHT_STOP to "error" for an unknown key or
# "cancel" when a forced run has nothing chosen, so the caller stops before
# asking to confirm. Call it bare.
large_items_preflight() {
  local choice="${MDOCTOR_LARGE_ITEMS:-}" dry_rc=0 key kb label note
  LARGE_ITEMS_KB=0
  LARGE_ITEMS_PLAN=""
  is_dry_run || dry_rc=$?
  large_items_scan
  if [ "$dry_rc" -eq 1 ] && [ -z "$choice" ]; then
    large_items_print "$LARGE_ITEMS_ROWS"
    if [ -n "$LARGE_ITEMS_ROWS" ] && [ -t 0 ] && [ -t 2 ]; then
      printf 'Enter the numbers to delete (comma-separated), or press Enter to cancel:\n> ' >&2
      IFS= read -r choice || choice=""
    fi
  fi
  if ! _large_items_select "$choice"; then
    MDOCTOR_PREFLIGHT_STOP=error
    return 0
  fi
  if [ "$dry_rc" -eq 1 ] && [ -z "$LARGE_ITEMS_PLAN" ]; then
    echo "No items chosen: nothing was deleted. Name them with --items KEY[,KEY]."
    export MDOCTOR_PREFLIGHT_STOP=cancel
    return 0
  fi
  while IFS=$'\t' read -r key kb label note; do
    [ -n "$key" ] || continue
    LARGE_ITEMS_KB=$((LARGE_ITEMS_KB + kb))
    printf '  - %-30s %s (~%s)\n' "$label" "$key" "$(human_readable_kb "$kb")"
  done <<< "$LARGE_ITEMS_PLAN"
  return 0
}

# _large_items_avd_running NAME — true when an emulator runs NAME: started
# as `-avd NAME` or `@NAME`, or with a path inside its directory.
_large_items_avd_running() {
  case "${_SPACE_BUSY}"$'\n' in
    *"-avd ${1}"[[:space:]]*|*" @${1}"[[:space:]]*) return 0 ;;
  esac
  space_in_use "${HOME}/.android/avd/${1}.avd"
}

# _large_items_remove KEY — delete one chosen item.
_large_items_remove() {
  local name="${1#*:}" rc=0
  case "$1" in
    hf:*) safe_remove "${HOME}/.cache/huggingface/hub/${name}" || rc=$? ;;
    cache:*) safe_remove "${HOME}/.cache/${name}" || rc=$? ;;
    avd:*)
      if ! is_truthy "$_SPACE_BUSY_KNOWN"; then
        log "Kept Android emulator ${name}: could not check whether it is running"
        safety_record_skip "$1" "could not check whether the emulator is running"
        return 0
      fi
      if _large_items_avd_running "$name"; then
        log "Kept Android emulator ${name}: it is running"
        safety_record_skip "$1" "the emulator is running"
        return 0
      fi
      safe_remove "${HOME}/.android/avd/${name}.avd" || rc=$?
      if [ "$rc" -eq 0 ]; then
        safe_remove "${HOME}/.android/avd/${name}.ini" || rc=$?
      fi
      ;;
    ollama:*) run_cmd_args ollama rm "$name" || rc="$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE" ;;
    sim:*) run_cmd_args xcrun simctl delete "$name" || rc="$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE" ;;
    volume:*) run_cmd_args docker volume rm "$name" || rc="$MDOCTOR_SAFE_ERR_RUNTIME_FAILURE" ;;
    *) rc="$MDOCTOR_SAFE_ERR_INVALID_TARGET" ;;
  esac
  return "$rc"
}

clean_large_items() {
  local rc=0 one key kb label _note line
  header "Large items to review (deleted only when you name them)"

  if is_truthy "${_LARGE_ITEMS_FULL_RUN:-false}"; then
    LARGE_ITEMS_PLAN=""
    large_items_scan
  elif [ -z "${LARGE_ITEMS_PLAN+x}" ]; then
    # No pre-flight ran, so nothing was chosen: list only.
    LARGE_ITEMS_PLAN=""
    large_items_scan
  fi
  local plan="$LARGE_ITEMS_PLAN"
  unset LARGE_ITEMS_PLAN

  if [ -z "$plan" ]; then
    while IFS= read -r line; do
      log "$line"
    done < <(large_items_print "$LARGE_ITEMS_ROWS")
    if [ -n "$LARGE_ITEMS_ROWS" ]; then
      log "To delete some: mdoctor clean -m large_items --items KEY[,KEY] --force"
    fi
    return 0
  fi

  space_scan_snapshot
  while IFS=$'\t' read -r key kb label _note; do
    [ -n "$key" ] || continue
    log "${label} (~$(human_readable_kb "$kb"))"
    one=0
    _large_items_remove "$key" || one=$?
    [ "$one" -eq 0 ] || rc="$one"
  done <<< "$plan"

  rc="$(handle_cleanup_rc "$rc")"
  [ "$rc" -eq 0 ] || log "Module 'large_items' finished with $(safety_error_name "$rc"): $(safety_error_hint "$rc" 'large_items')"
  return "$rc"
}
