#!/usr/bin/env bats
#
# Regression test for Task 8.3 (#77, part 1):
#   the pre-flight estimator lives in lib/preflight.sh, sourced by both
#   entry points; both produce byte-identical estimates for the same target.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR
source "$ROOT_DIR/lib/context.sh"
mdoctor_context_init

@test "estimator helpers are declared once in lib/preflight.sh" {
  count=$(find "$ROOT_DIR" -type f \( -name '*.sh' -o -name mdoctor -o -name cleanup.sh \) -not -path "$ROOT_DIR/tests/*" | xargs grep -l '^preflight_path_kb()\|^preflight_find_kb()' 2>/dev/null | wc -l | tr -d ' ')
  [ "$count" -eq 1 ]
  dupes=$(find "$ROOT_DIR" -type f \( -name '*.sh' -o -name mdoctor -o -name cleanup.sh \) -not -path "$ROOT_DIR/tests/*" | xargs grep -l 'md_path_size_kb\|md_find_size_kb\|md_human_kb\|cleanup_preflight_path_kb\|cleanup_preflight_find_kb' 2>/dev/null || true)
  [ -z "$dupes" ]
}

@test "both entry points source the shared preflight module" {
  grep -q 'lib/preflight.sh' "$ROOT_DIR/mdoctor"
  grep -q 'lib/preflight.sh' "$ROOT_DIR/cleanup.sh"
}

@test "mdoctor and direct probe give byte-identical trash estimates" {
  export HOME="$BATS_TEST_TMPDIR/home"
  source "$ROOT_DIR/lib/constants.sh"
  source "$ROOT_DIR/lib/platform.sh"
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  trash_dir="$(platform_trash_dir)"
  mkdir -p "$trash_dir" "$HOME/.cache"
  echo hello > "$trash_dir/f.txt"
  expected_kb=$(preflight_path_kb "$trash_dir")
  expected_hr=$(human_readable_kb "$expected_kb")
  out=$(printf 'n\n' | "$ROOT_DIR/mdoctor" clean -m trash --force 2>&1 || true)
  [[ "$out" == *"Trash"*"${trash_dir}"*" (~${expected_hr})"* ]]
  [[ "$out" == *"Estimated reclaim size: ~${expected_hr}"* ]]
}

@test "pre-flight path carries no per-entry du -sk (Task 11.1)" {
  # Acceptance guard: the two entry points must not spawn `du -sk`.
  dupes=$(grep -l 'du -sk' "$ROOT_DIR/cleanup.sh" "$ROOT_DIR/mdoctor" 2>/dev/null || true)
  [ -z "$dupes" ]
}

@test "preflight_find_kb total matches the retired per-entry du total" {
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  local dir="$BATS_TEST_TMPDIR/size-fixture"
  mkdir -p "$dir/sub/deep"
  printf 'x' > "$dir/a.bin"
  head -c 5000 /dev/zero > "$dir/b.bin" 2>/dev/null || dd if=/dev/zero of="$dir/b.bin" bs=1000 count=5 2>/dev/null
  head -c 12345 /dev/zero > "$dir/sub/c.bin" 2>/dev/null || dd if=/dev/zero of="$dir/sub/c.bin" bs=1000 count=12 2>/dev/null
  printf 'x' > "$dir/sub/deep/d.bin"

  # File matches: expected = sum of the old per-entry `du -sk` figures.
  local expected=0 f sz
  while IFS= read -r -d '' f; do
    sz=$(du -sk "$f" | awk 'NR==1{print $1+0}')
    expected=$((expected + sz))
  done < <(find "$dir" -type f -print0)
  local got
  got=$(preflight_find_kb "$dir" -type f)
  [ "$got" = "$expected" ]

  # Directory matches: a matched dir must still contribute its whole
  # subtree, exactly as `du -sk dir` did.
  expected=0
  while IFS= read -r -d '' f; do
    sz=$(du -sk "$f" | awk 'NR==1{print $1+0}')
    expected=$((expected + sz))
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d -print0)
  got=$(preflight_find_kb "$dir" -mindepth 1 -maxdepth 1 -type d)
  [ "$got" = "$expected" ]
}

@test "preflight_find_kb falls back to stat when find lacks -printf" {
  # The bash:3.2 CI lane (busybox find, no -printf) must reach the stat
  # arm and still match the retired per-entry du total — the same arm
  # macOS takes via `stat -f %b` (GNU/busybox take `-c %b`, picked by
  # the _preflight_stat_blocks_flag probe).
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  local dir="$BATS_TEST_TMPDIR/noprintf-fixture"
  mkdir -p "$dir/sub"
  printf 'x' > "$dir/a.bin"
  head -c 5000 /dev/zero > "$dir/b.bin" 2>/dev/null || dd if=/dev/zero of="$dir/b.bin" bs=1000 count=5 2>/dev/null
  printf 'x' > "$dir/sub/c.bin"

  # Stub `find` to reject -printf like BSD/busybox find; every other
  # call (matcher pass, -exec) delegates to the real binary.
  local stubbin="$BATS_TEST_TMPDIR/noprintf-stubbin"
  mkdir -p "$stubbin"
  local real_find
  real_find="$(command -v find)"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do if [ "$a" = "-printf" ]; then echo "find: unrecognized: -printf" >&2; exit 1; fi; done\nexec "%s" "$@"\n' "$real_find" > "$stubbin/find"
  chmod +x "$stubbin/find"

  # Both capability probes memoize per process — reset so the stubbed
  # find drives the same probe outcome a busybox/macOS process gets.
  _MDOCTOR_FIND_PRINTF_OK=""
  _MDOCTOR_STAT_BLOCKS_FLAG=""

  local expected=0 f sz
  while IFS= read -r -d '' f; do
    sz=$(du -sk "$f" | awk 'NR==1{print $1+0}')
    expected=$((expected + sz))
  done < <(find "$dir" -type f -print0)

  local got
  got=$(PATH="$stubbin:$PATH" preflight_find_kb "$dir" -type f)
  [ "$got" = "$expected" ]
}

@test "preflight_find_kb sizes the match set in a bounded number of passes" {
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  local dir="$BATS_TEST_TMPDIR/count-fixture"
  mkdir -p "$dir"
  local i
  for i in $(seq 1 40); do
    printf 'data %s\n' "$i" > "$dir/f$i.txt"
  done

  # argv-recorder stubs: `find` logs each invocation then execs the real
  # binary; `du` must never run on the sizing path at all.
  local stubbin="$BATS_TEST_TMPDIR/stubbin"
  local calls="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$stubbin" "$calls"
  local real_find
  real_find="$(command -v find)"
  printf '#!/usr/bin/env bash\necho x >> "%s/find.calls"\nexec "%s" "$@"\n' "$calls" "$real_find" > "$stubbin/find"
  printf '#!/usr/bin/env bash\necho x >> "%s/du.calls"\nexit 0\n' "$calls" > "$stubbin/du"
  chmod +x "$stubbin/find" "$stubbin/du"

  local got
  got=$(PATH="$stubbin:$PATH" preflight_find_kb "$dir" -type f)
  [ -n "$got" ]
  # find runs = capability probe + matcher pass + one sizing pass — a
  # small constant, never one call per entry.
  [ -f "$calls/find.calls" ]
  local nfind
  nfind=$(wc -l < "$calls/find.calls" | tr -d ' ')
  [ "$nfind" -le 3 ]
  [ ! -s "$calls/du.calls" ]
}

# Issue #288 (clean-10, clean-safety-9): a target that does not exist is
# not listed as "(could not determine)"; the pre-flight counts it once.
@test "pre-flights skip absent targets and count them (issue #288)" {
  local h="$BATS_TEST_TMPDIR/absent-home"
  mkdir -p "$h/.npm"
  echo hi >"$h/.npm/f"
  local out
  out=$(printf 'n\n' | HOME="$h" "$ROOT_DIR/mdoctor" clean -m dev_caches --force 2>&1 || true)
  [[ "$out" == *"$h/.npm (~"* ]] || fail "present target not listed: $out"
  [[ "$out" != *"$h/.cache/pip"* ]] || fail "absent target listed: $out"
  [[ "$out" != *"(could not determine)"* ]] || fail "absent target shown as could not determine: $out"
  [[ "$out" == *"target(s) not present (skipped)"* ]] || fail "no absent-target count: $out"

  out=$(MDOCTOR_PREFLIGHT_ONLY=true HOME="$h" "$ROOT_DIR/cleanup.sh" --force 2>&1 || true)
  [[ "$out" == *"$h/.npm"*"(~"* ]] || fail "full: present target not listed: $out"
  [[ "$out" != *"$h/.cache/pip"* ]] || fail "full: absent target listed: $out"
  [[ "$out" == *"target(s) not present (skipped)"* ]] || fail "full: no absent-target count: $out"
}

@test "preflight_target_line keeps (could not determine) for a present target it cannot measure (issue #288)" {
  source "$ROOT_DIR/lib/constants.sh"
  source "$ROOT_DIR/lib/disk.sh"
  source "$ROOT_DIR/lib/preflight.sh"
  preflight_absent_reset
  local out
  out="$(preflight_target_line "$BATS_TEST_TMPDIR" "" "" "  - %s" "x")"
  [ "$out" = "  - x (could not determine)" ] || fail "got: $out"
  preflight_target_line "$BATS_TEST_TMPDIR/nope" "" "" "  - %s" "y" >/dev/null
  preflight_target_line "$BATS_TEST_TMPDIR/nope2" "5" "" "  - %s" "z" >/dev/null
  [ "$PREFLIGHT_ABSENT_COUNT" -eq 2 ] || fail "count: $PREFLIGHT_ABSENT_COUNT"
  [ "$(preflight_absent_note)" = "  - 2 target(s) not present (skipped)" ] || fail "note: $(preflight_absent_note)"
}
