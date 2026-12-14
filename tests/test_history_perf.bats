#!/usr/bin/env bats
#
# test_history_perf.bats
# Issue #293 (history-4): `mdoctor history` cost grew linearly with the
# number of shown entries — one forked `cat` per entry — so listing 100
# entries took 0.55-0.88 s. The listing now reads each entry with the
# `read` builtin. Proven by exec count, not wall clock: the number of
# `cat` processes is the same for 10 and 100 shown entries.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-histperf.$(fixture_run_id).XXXXXX")"
  export TEST_TMP
  fixture_trap_cleanup "$TEST_TMP"

  # Counting `cat`: log one line per exec, then run the real binary.
  STUB_DIR="$TEST_TMP/stub-bin"
  export STUB_DIR
  mkdir -p "$STUB_DIR"
  REAL_CAT="$(command -v cat)"
  export REAL_CAT
  cat > "$STUB_DIR/cat" <<'STUBEOF'
#!/usr/bin/env bash
printf 'cat\n' >> "$MDOCTOR_STUB_LOG"
exec "$REAL_CAT" "$@"
STUBEOF
  chmod +x "$STUB_DIR/cat"
}

teardown_file() {
  rm -rf "$TEST_TMP"
}

setup() {
  export TEST_BASE="$TEST_TMP/$BATS_TEST_NUMBER"
  mkdir -p "$TEST_BASE"
}

# _make_history HOME N — N valid newline-terminated entries, scores
# varying so the trend column takes every value.
_make_history() {
  local dir="$1/.mdoctor/history" n="$2" i=1 ts score
  mkdir -p "$dir"
  while [ "$i" -le "$n" ]; do
    ts="$(printf '20260101_%06d' "$i")"
    score=$(( 50 + (i * 7) % 50 ))
    printf '{"timestamp":"2026-01-01T00:00:%02dZ","score":%d,"rating":"Good","warnings":%d,"failures":0}\n' \
      "$(( i % 60 ))" "$score" "$(( i % 3 ))" > "$dir/${ts}-1-${i}.json"
    i=$((i + 1))
  done
}

# _cat_execs HOME — how many `cat` processes `mdoctor history 100000`
# spawns (piped, so plain records); records land in HOME/out.
_cat_execs() {
  local log="$1/cat.log"
  : > "$log"
  HOME="$1" MDOCTOR_STUB_LOG="$log" PATH="$STUB_DIR:$PATH" \
    ./mdoctor history 100000 > "$1/out" 2> "$1/err"
  grep -c '^cat$' "$log" || true
}

@test "history: cat exec count does not grow with the number of shown entries" {
  local h10="$TEST_BASE/h10" h100="$TEST_BASE/h100" n10 n100
  mkdir -p "$h10" "$h100"
  _make_history "$h10" 10
  _make_history "$h100" 100
  n10="$(_cat_execs "$h10")"
  n100="$(_cat_execs "$h100")"
  [ "$(grep -c . "$h10/out")" -eq 10 ] || fail "expected 10 records, got: $(cat "$h10/out")"
  [ "$(grep -c . "$h100/out")" -eq 100 ] || fail "expected 100 records, got $(grep -c . "$h100/out")"
  [ "$n10" -eq "$n100" ] || fail "cat execs grew with entries: 10 entries=$n10, 100 entries=$n100"
}

@test "history: builtin read keeps the record for each entry shape" {
  local h="$TEST_BASE/h" d
  d="$h/.mdoctor/history"
  mkdir -p "$d"
  # Newline-terminated (how history_save writes), no trailing newline,
  # extra trailing blank lines, a quoted and a non-ASCII rating, and an
  # empty file — which must still be rejected, not silently dropped.
  printf '{"timestamp":"2026-02-01T00:00:01Z","score":80,"rating":"Good","warnings":1,"failures":0}\n' > "$d/20260201_000001-1-1.json"
  printf '{"timestamp":"2026-02-01T00:00:02Z","score":85,"rating":"Good","warnings":0,"failures":2}' > "$d/20260201_000002-1-1.json"
  printf '{"timestamp":"2026-02-01T00:00:03Z","score":85,"rating":"Tr\xc3\xa8s bien","warnings":0,"failures":0}\n\n\n' > "$d/20260201_000003-1-1.json"
  : > "$d/20260201_000000-1-1.json"
  printf '{"timestamp":"2026-02-01T00:00:05Z","score":70,"rating":"Needs attention","warnings":4,"failures":1}\n' > "$d/20260201_000005-1-1.json"
  HOME="$h" ./mdoctor history 100000 > "$h/out" 2> "$h/err"
  local tab=$'\t' expected
  expected="2026-02-01T00:00:01Z${tab}80${tab}-${tab}Good${tab}1${tab}0
2026-02-01T00:00:02Z${tab}85${tab}up${tab}Good${tab}0${tab}2
2026-02-01T00:00:03Z${tab}85${tab}same${tab}Très bien${tab}0${tab}0
2026-02-01T00:00:05Z${tab}70${tab}down${tab}Needs attention${tab}4${tab}1"
  [ "$(cat "$h/out")" = "$expected" ] || fail "unexpected records: $(cat "$h/out")"
  assert_contains "$h/err" "invalid score in $d/20260201_000000-1-1.json"
  assert_contains "$h/err" "Score dropped from 85 to 70 (down 15 points) since last run."
}
