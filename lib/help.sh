#!/usr/bin/env bash
#
# lib/help.sh
# Help rendering + shared common-flag parser (Task 8.4, god-module part 2).
# Per-command usage lives in usage_* functions OUTSIDE the option-parse loops;
# every user-facing count is computed from the platform-filtered registry at
# render time, per type. parse_common_args handles --debug/--help once for all
# five command parsers.
#
# Sourcing contract: lib/platform.sh, lib/metadata.sh and lib/registry.sh must
# be sourced first. Color variables (BOLD/GREEN/...) are optional.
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

if is_truthy "${_MDOCTOR_HELP_LOADED:-}"; then
  return 0 2>/dev/null || true
fi
_MDOCTOR_HELP_LOADED=true

# _COMMON_REST — remaining args after parse_common_args strips common flags.
_COMMON_REST=()

# parse_common_args USAGE_FN [ARGS...]
# Single shared common-flag parser for all command option loops: consumes
# --debug (enables MDOCTOR_DEBUG globally) and --help|-h (prints the given
# usage function), collecting everything else into _COMMON_REST. Callers run
# `set --` over _COMMON_REST and parse only command-specific options.
# Returns 0 normally; returns 0 via the caller's `|| return 0` after printing
# help (help has always exited 0).
parse_common_args() {
  local usage_fn="$1"
  shift
  _COMMON_REST=()
  local _a
  for _a in "$@"; do
    case "$_a" in
      --debug)
        MDOCTOR_DEBUG=true
        export MDOCTOR_DEBUG
        ;;
      --help|-h)
        help_show "$usage_fn"
        return 2
        ;;
      *)
        _COMMON_REST+=("$_a")
        ;;
    esac
  done
  return 0
}

# usage_hint TEXT — the "Run 'mdoctor …' for usage." line that follows an
# error. Errors go to stderr (error/ui_error), so the hint belongs on the
# same stream: a usage error leaves stdout empty (issue #292,
# cli-basics-11). All six call sites route through this one helper.
usage_hint() {
  echo "$*" >&2
}

# reject_extra_args [ARGS...]
# Shared usage-error gate for the commands that define no options of
# their own — info, list, benchmark, version, help (issue #233). --debug
# is accepted only by the commands routed through parse_common_args;
# -h/--help is handled first via has_help_flag (issue #295). Any other
# argument — global flag or stray positional — is a clean 'unknown
# option' error, never a value passed through to an inner function that
# would misinterpret it under set -u (a bare '--debug' reached
# history_show's `(( total > count ))` as the variable `debug`).
reject_extra_args() {
  [ "$#" -eq 0 ] && return 0
  if declare -f error >/dev/null 2>&1; then
    error "Unknown option: $1"
  else
    echo "Error: Unknown option: $1" >&2
  fi
  usage_hint "Run 'mdoctor help' for usage."
  return 1
}

# has_help_flag [ARGS...] — true when any argument is -h or --help. The
# commands with no options of their own (info, list, history, benchmark,
# version) check it before reject_extra_args, so --help prints their
# usage page and exits 0 while every other flag stays a usage error.
has_help_flag() {
  local _a
  for _a in "$@"; do
    case "$_a" in
      -h|--help) return 0 ;;
    esac
  done
  return 1
}

# usage_check — check command help (counts from the registry).
usage_check() {
  register_all_modules
  echo "Usage: mdoctor check [options]"
  echo
  echo "Run system health audit (read-only, changes nothing)."
  echo
  echo "Options:"
  echo "  -m, --module <name>   Run only a specific check module"
  echo "  --json                Output results as JSON"
  echo "  --debug               Enable structured debug diagnostics"
  echo "  -h, --help            Show this help"
  echo
  echo "Check modules (${_REG_COUNT_CHECK}, all [SAFE] read-only):"
  registry_check_names_plain check
}

# usage_clean — clean command help (counts from the registry).
usage_clean() {
  register_all_modules
  echo "Usage: mdoctor clean [options]"
  echo
  echo "Run system cleanup. Default is dry-run mode (shows what would"
  echo "be deleted without actually removing anything). Without -m or -i it"
  echo "runs every module below, including git worktrees that are safe to"
  echo "delete and stopped Docker containers; --force removes them."
  echo
  echo "Options:"
  echo "  -n, --dry-run         Preview only (the default; nothing is deleted)"
  echo "  -f, --force           Actually delete files (cannot be combined with -n)"
  echo "  -m, --module <name>   Run only one cleanup module (give -m once; use -i for several)"
  echo "  -i, --interactive     Interactively choose cleanup modules"
  echo "  --items <key,...>     With -m large_items: the items to delete, by the key it lists"
  echo "  -y, --yes             Skip the --force confirmation (needed on a non-tty)"
  echo "  --verbose             Terminal view: full timestamped log lines (not condensed)"
  echo "  --debug               Enable structured debug diagnostics"
  echo "  -h, --help            Show this help"
  echo
  echo "Cleanup modules (${_REG_COUNT_CLEANUP}, risk-rated by blast radius):"
  registry_help_group cleanup
  if is_debian; then
    echo "  (apt also autoremoves unused packages; module descriptions: mdoctor list)"
  else
    echo "  (module descriptions: mdoctor list)"
  fi
  echo
  echo "Whitelist file: ~/.config/mdoctor/cleanup_whitelist"
  echo "Scope file: ~/.config/mdoctor/cleanup_scope.conf (dev_caches node_modules scan, worktrees and reclaim repo scan, build_artifacts project scan)"
  echo
  echo "Environment Variables:"
  echo "  DAYS_OLD_OVERRIDE=N              Override cleanup age threshold (per-module defaults 3/7/30/90)"
  echo "  DAYS_OLD_NODE_MODULES=N          Override stale node_modules threshold (default: 30)"
  echo "  MDOCTOR_WORKTREE_SCAN_DEPTH=N    Repo search depth under scope roots for worktrees/reclaim (default: 4)"
  echo "  MDOCTOR_ASSUME_YES=true          Skip the --force confirmation (same as --yes)"
  echo "  MDOCTOR_DOCKER_SAFE_PRUNE=false  Full clean and dev_caches: leave Docker build cache, images and stopped containers alone"
  echo "  MDOCTOR_ALLOW_DOCKER_PRUNE=true  Also run docker system prune -af --volumes (deletes named volumes)"
  # xcode is macOS-only: Linux help must never name it (module-list parity).
  if is_macos; then
    echo "  MDOCTOR_ALLOW_SIMULATOR_PRUNE=true  Let xcode remove simulators on older runtimes (default: list only)"
  fi
}

# usage_fix — fix command help (targets from the registry).
usage_fix() {
  register_all_modules
  echo "Usage: mdoctor fix [--debug] <target>"
  echo
  echo "Preview common fixes for system issues (dry-run only — commands print with a [DRY RUN] prefix and are never executed)."
  echo
  echo "Targets (${_REG_COUNT_FIX}):"
  registry_target_lines fix
  if is_macos; then
    printf '  %-14s %-5s  %s\n' all "" "Run all applicable fixes (except timemachine — standalone only)"
  else
    printf '  %-14s %-5s  %s\n' all "" "Run all applicable fixes"
  fi
  echo
  echo "Options:"
  echo "  --debug       Enable structured debug diagnostics"
  echo "  -h, --help    Show this help"
}

# usage_diagnose — diagnose command help (static copy).
usage_diagnose() {
  echo "Usage: mdoctor diagnose [options]"
  echo
  echo "Run active performance diagnosis with bottleneck detection."
  echo "Checks CPU, memory, disk I/O, swap, and system configuration."
  echo
  echo "Output includes a prioritized list of actionable recommendations."
  echo
  echo "Options:"
  echo "  --debug       Enable structured debug diagnostics"
  echo "  -h, --help    Show this help"
  echo
  echo "Checks performed:"
  echo "  CPU           Load average, top consumers, user/sys ratio (Linux)"
  echo "  Memory        Usage %, pressure level, OOM risk, swap usage"
  echo "  Disk I/O      I/O wait percentage, disk usage hotspots"
  echo "  Swap          Swap usage %, swap thrashing detection"
  echo "  Zombie        Zombie process count and parent identification"
  echo "  System Config FD limits, open connections"
  echo "  Correlation   Swap+I/O thrashing, CPU+I/O contention"
}

# usage_update — update command help (static copy).
usage_update() {
  echo "Usage: mdoctor update [options]"
  echo
  echo "Update mdoctor to the latest stable release tag."
  echo
  echo "Options:"
  echo "  --check              Check for updates without applying"
  echo "  --channel <name>     Update channel: stable (latest vX.Y.Z tag,"
  echo "                       default) or main (branch head — opt in to"
  echo "                       track main)"
  echo "  --debug              Enable structured debug diagnostics"
  echo "  -h, --help           Show this help"
  echo
  echo "Environment Variables:"
  echo "  MDOCTOR_UPDATE_REMOTE   Override git remote name (default: origin;"
  echo "                          must be a configured remote, never a URL)"
  echo "  MDOCTOR_UPDATE_BRANCH   Branch for --channel main (default: main)"
  echo "  MDOCTOR_CHANNEL         Same as --channel (default: stable)"
  echo "  MDOCTOR_REQUIRE_TAG_SIGNATURE"
  echo "                          Refuse unsigned release tags (default: false)"
}

# usage_info — info command help (static copy).
usage_info() {
  echo "Usage: mdoctor info"
  echo
  echo "Show a read-only system information summary: OS, architecture, host,"
  echo "uptime, disk, memory, CPU (with core count), load and installed tools."
  echo
  echo "Options:"
  echo "  -h, --help    Show this help"
  echo
  echo "Example:"
  echo "  mdoctor info                     # Quick system overview"
}

# usage_list — list command help (static copy).
usage_list() {
  echo "Usage: mdoctor list"
  echo
  echo "List all check, cleanup, diagnose and fix modules with category & risk level."
  echo "Piped or redirected, each module is one tab-separated record:"
  echo "type, name, risk, category, description."
  echo
  echo "Options:"
  echo "  -h, --help    Show this help"
  echo
  echo "Example:"
  echo "  mdoctor list | grep '^cleanup'   # Only the cleanup modules"
}

# usage_history — history command help (static copy).
usage_history() {
  echo "Usage: mdoctor history [count]"
  echo
  echo "View health score trends over time: the last COUNT check runs (default: 10)."
  echo "Piped or redirected, each run is one tab-separated record:"
  echo "timestamp, score, trend, rating, warnings, failures."
  echo
  echo "Arguments:"
  echo "  count         Number of recent runs to show (positive integer, default: 10)"
  echo
  echo "Options:"
  echo "  -h, --help    Show this help"
  echo
  echo "Example:"
  echo "  mdoctor history 5                # The last five runs"
}

# usage_benchmark — benchmark command help (static copy).
usage_benchmark() {
  echo "Usage: mdoctor benchmark"
  echo
  echo "Run disk, network and CPU speed tests and print a results table."
  echo
  echo "Options:"
  echo "  -h, --help    Show this help"
  echo
  echo "Environment Variables:"
  echo "  MDOCTOR_BENCH_HOST   Host for the DNS + HTTPS probes (default: example.com)"
  echo "  MDOCTOR_BENCH_DIR    Disk benchmark scratch dir (default: per-user cache dir)"
  echo
  echo "Example:"
  echo "  mdoctor benchmark                # Run speed tests"
}

# usage_version — version command help (static copy).
usage_version() {
  echo "Usage: mdoctor version"
  echo
  echo "Show the mdoctor version (also: mdoctor -v, mdoctor --version)."
  echo
  echo "Options:"
  echo "  -h, --help    Show this help"
  echo
  echo "Example:"
  echo "  mdoctor version                  # Print the installed version"
}

########################################
# STYLED HELP
########################################
# Help text is written once, as the plain text every pipe, test and doc
# example sees. On a styled terminal help_show re-renders those same
# lines: headings in the title role, command/flag/variable names in the
# accent role, risk badges in their level colors, comments dim, and every
# description wrapped to the width under its own column (or under a
# 6-cell indent when the column leaves too little room).

# _help_badges LINE — color every [SAFE]/[LOW]/[MED]/[HIGH] token, into _UI_S.
_help_badges() {
  local s="$1" out="" tok
  while :; do
    case "$s" in
      *"["*"]"*)
        out="${out}${s%%"["*}"
        s="${s#*"["}"
        tok="${s%%"]"*}"
        s="${s#*"]"}"
        case "$tok" in
          SAFE|LOW|MED|HIGH) ui_badge "$tok"; out="${out}${_UI_B}" ;;
          *) out="${out}[${tok}]" ;;
        esac
        ;;
      *) out="${out}${s}"; break ;;
    esac
  done
  _UI_S="$out"
}

# _help_emit_wrapped INDENT TEXT STYLE — wrap TEXT at the width under
# INDENT cells; STYLE is "dim", "title" or "" (badges colored unless dim).
_help_emit_wrapped() {
  local indent="$1" text="$2" style="${3:-}" pad l
  ui_rep " " "$indent"; pad="$_UI_R"
  ui_wrap $(( UI_WIDTH - indent )) "$text"
  for l in "${_UI_WRAP[@]}"; do
    case "$style" in
      dim) printf '%s\n' "${pad}${UI_C_DIM}${l}${UI_C_RESET}" ;;
      title) _help_badges "$l"; printf '%s\n' "${pad}${UI_C_TITLE}${_UI_S}${UI_C_RESET}" ;;
      *) _help_badges "$l"; printf '%s\n' "${pad}${_UI_S}" ;;
    esac
  done
}

# _help_row INDENT NAME GAP TEXT — "name  description" with the
# description wrapped under its own column, or under a 4-cell deeper
# indent on its own lines when the column leaves under 20 cells.
_help_row() {
  local indent="$1" name="$2" gap="$3" rest="$4" style="" nstyled col
  case "$rest" in "# "*) style=dim ;; esac
  case "$name" in
    *:) nstyled="${UI_C_DIM}${name}${UI_C_RESET}" ;;
    *)  nstyled="${UI_C_ACCENT}${name}${UI_C_RESET}" ;;
  esac
  col=$(( indent + ${#name} + ${#gap} ))
  ui_rep " " "$indent"
  local lead="$_UI_R"
  if [ $(( UI_WIDTH - col )) -lt 20 ]; then
    # Narrow: the name on its own line(s) — a name wider than the line
    # breaks at the width — then the description 4 cells deeper.
    local nl
    ui_wrap $(( UI_WIDTH - indent )) "$name"
    for nl in "${_UI_WRAP[@]}"; do
      case "$name" in
        *:) printf '%s\n' "${lead}${UI_C_DIM}${nl}${UI_C_RESET}" ;;
        *)  printf '%s\n' "${lead}${UI_C_ACCENT}${nl}${UI_C_RESET}" ;;
      esac
    done
    _help_emit_wrapped $(( indent + 4 )) "$rest" "$style"
    return 0
  fi
  # A leading risk badge keeps its own gap (ui_wrap collapses spaces), so
  # badged and unbadged rows start their descriptions in the same column.
  local badge=""
  case "$rest" in
    "["*"]  "*)
      badge="${rest%%"]"*}]"
      case "$badge" in *" "*) badge="" ;; esac
      ;;
  esac
  if [ -n "$badge" ]; then
    local bgap="${rest#"$badge"}"
    bgap="${bgap%%[! ]*}"
    if [ $(( UI_WIDTH - col - ${#badge} - ${#bgap} )) -ge 20 ]; then
      rest="${rest#"$badge$bgap"}"
      col=$(( col + ${#badge} + ${#bgap} ))
      _help_badges "$badge"
      nstyled="${nstyled}${gap}${_UI_S}"
      gap="$bgap"
    fi
  fi
  local first=1 l pad
  ui_rep " " "$col"; pad="$_UI_R"
  ui_wrap $(( UI_WIDTH - col )) "$rest"
  for l in "${_UI_WRAP[@]}"; do
    if [ "$style" = dim ]; then
      l="${UI_C_DIM}${l}${UI_C_RESET}"
    else
      _help_badges "$l"; l="$_UI_S"
    fi
    if [ "$first" -eq 1 ]; then
      printf '%s\n' "${lead}${nstyled}${gap}${l}"
      first=0
    else
      printf '%s\n' "${pad}${l}"
    fi
  done
}

# help_render — stdin plain help lines → styled help on stdout. Runs of
# unindented prose lines are rejoined into one paragraph before wrapping.
help_render() {
  local line indent body name rest gap para=""
  while IFS= read -r line || [ -n "$line" ]; do
    ui_strip "$line"; line="$_UI_S"
    body="${line#"${line%%[! ]*}"}"
    indent=$(( ${#line} - ${#body} ))
    # Prose: unindented, not a heading or usage line — buffer it.
    if [ -n "$line" ] && [ "$indent" -eq 0 ]; then
      case "$line" in
        "Usage: "*|*:) ;;
        [a-z\(]*)
          # Lowercase start: the previous sentence continues — join it.
          if [ -n "$para" ]; then para="${para} ${line}"; else para="$line"; fi
          continue
          ;;
        *)
          [ -n "$para" ] && _help_emit_wrapped 0 "$para"
          para="$line"
          continue
          ;;
      esac
    fi
    if [ -n "$para" ]; then
      _help_emit_wrapped 0 "$para"
      para=""
    fi
    if [ -z "$line" ]; then
      printf '\n'
      continue
    fi
    if [ "$indent" -eq 0 ]; then
      case "$line" in
        "Usage: "*)
          ui_wrap $(( UI_WIDTH - 7 )) "${line#Usage: }"
          local ul ufirst=1
          for ul in "${_UI_WRAP[@]}"; do
            if [ "$ufirst" -eq 1 ]; then
              printf '%s\n' "${UI_C_TITLE}Usage:${UI_C_RESET} ${UI_C_ACCENT}${ul}${UI_C_RESET}"
              ufirst=0
            else
              printf '%s\n' "       ${UI_C_ACCENT}${ul}${UI_C_RESET}"
            fi
          done
          ;;
        *) _help_emit_wrapped 0 "$line" title ;;
      esac
      continue
    fi
    name="" rest="" gap=""
    case "$body" in
      *"  "*)
        name="${body%%"  "*}"
        rest="${body#"$name"}"
        gap="${rest%%[! ]*}"
        rest="${rest#"$gap"}"
        ;;
    esac
    if [ -z "$name" ] || [ -z "$rest" ]; then
      # "Label: a, b, c" lines hang under the text after the label.
      case "$body" in
        *": "*)
          name="${body%%" "*}"
          case "$name" in
            *:) rest="${body#"$name" }"; gap=" " ;;
            *) name="" ;;
          esac
          ;;
        *) name="" ;;
      esac
    fi
    if [ -z "$name" ] || [ -z "$rest" ]; then
      _help_emit_wrapped "$indent" "$body"
      continue
    fi
    _help_row "$indent" "$name" "$gap" "$rest"
  done
  [ -n "$para" ] && _help_emit_wrapped 0 "$para"
  return 0
}

# help_show FN [ARGS...] — run a help printer; restyle it on a styled
# terminal, pass it through untouched everywhere else.
help_show() {
  if is_truthy "${UI_STYLED:-false}" && declare -f help_render >/dev/null 2>&1; then
    "$@" | help_render
  else
    "$@"
  fi
}
