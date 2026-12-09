#!/usr/bin/env bats
#
# test_cleanup_reclaim.bats — issue #280.
#
# `clean -m reclaim` scans git worktrees, stopped/created Docker
# containers and unused Docker images in one run, lists every candidate
# with its size and a total, and under --force (after the confirmation)
# removes only the listed items that a fresh scan still reports,
# containers before images, never with -f. A missing or stopped Docker
# skips the Docker categories with a notice; worktrees still complete.
#
# Hermetic: HOME sandbox, real git on throwaway repos, and a per-test
# docker stub that logs argv and answers from fixture files — it never
# reaches a daemon. Bash 3.2 compatible.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

C_OLD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
C_DB=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
C_NEW=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
C_LATE=dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
I_OLD=sha256:1111111111111111111111111111111111111111111111111111111111111111
I_PG=sha256:2222222222222222222222222222222222222222222222222222222222222222
I_BOX=sha256:3333333333333333333333333333333333333333333333333333333333333333
I_MULTI=sha256:4444444444444444444444444444444444444444444444444444444444444444
I_DANGLING=sha256:5555555555555555555555555555555555555555555555555555555555555555
I_APP=sha256:6666666666666666666666666666666666666666666666666666666666666666
I_LATE=sha256:7777777777777777777777777777777777777777777777777777777777777777

setup() {
  cd "$ROOT_DIR" || return 1
  command -v git >/dev/null 2>&1 || skip "git not installed"
  FIXTURE_ROOT="$(fixture_root)"
  TMPHOME="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-reclaim.$(fixture_run_id).XXXXXX")"
  TMPHOME="$(cd "$TMPHOME" && pwd -P)"
  fixture_trap_cleanup "$TMPHOME"
  mkdir -p "$TMPHOME/.config/mdoctor" "$TMPHOME/stubs" "$TMPHOME/fix" "$TMPHOME/Projects"
  printf '# empty whitelist for test\n' > "$TMPHOME/.config/mdoctor/cleanup_whitelist"
  STUB_LOG="$TMPHOME/stub.log"
  : > "$STUB_LOG"
  DOCKER_FIX="$TMPHOME/fix"
  export TMPHOME STUB_LOG DOCKER_FIX
  export PATH="$TMPHOME/stubs:$ROOT_DIR/tests/helpers/bin:$PATH"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_NOSYSTEM=1
  REPO="$TMPHOME/Projects/repo"
  git init -q "$REPO"
  git -C "$REPO" checkout -q -b main
  echo a > "$REPO/a"
  git -C "$REPO" add .
  git -C "$REPO" commit -qm init
  git -C "$REPO" worktree add -q "$TMPHOME/Projects/wt-old" -b old
  age_all

  # Three containers: exited, running, created. Six image IDs: one per
  # container, one tagged in two repositories, one dangling, one with
  # two tags in the same repository (Docker removes an image by ID only
  # when it has at most one tag, so the last two go by repo:tag).
  printf '%s\n' \
    "$C_OLD|exited|old-web|180MB (virtual 639MB)" \
    "$C_DB|running|db|1.2MB (virtual 500MB)" \
    "$C_NEW|created|never-started|0B (virtual 4.3MB)" > "$DOCKER_FIX/ps"
  printf '%s\n' \
    "$C_OLD|$I_OLD" "$C_DB|$I_PG" "$C_NEW|$I_BOX" "$C_LATE|$I_LATE" > "$DOCKER_FIX/inspect"
  printf '%s\n' \
    "$I_OLD|old-web-img|1.0|600MB" \
    "$I_PG|postgres|16|400MB" \
    "$I_BOX|busybox|latest|4.3MB" \
    "$I_MULTI|repo-a|1|100MB" \
    "$I_MULTI|repo-b|2|100MB" \
    "$I_DANGLING|<none>|<none>|50MB" \
    "$I_APP|app|1|70MB" \
    "$I_APP|app|latest|70MB" > "$DOCKER_FIX/images"
}

teardown() {
  [ -n "${TMPHOME:-}" ] && rm -rf "$TMPHOME"
  return 0
}

# age_all — push every mtime 30 days back so the inactivity rule passes.
age_all() {
  local stamp
  stamp="$(date -r "$(( $(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M 2>/dev/null ||
    date -d "@$(( $(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M)"
  find "$TMPHOME/Projects" -exec touch -t "$stamp" {} +
}

# _docker_stub INFO_RC — docker that logs argv and exits INFO_RC for
# `docker info`. `ps` / `image ls` print fix/ps and fix/images; from the
# second call on, fix/ps.2 and fix/images.2 replace them when present.
# `container inspect` prints the fix/inspect line of each requested ID.
# `container rm` fails for an ID that has a fix/fail.<id> file. After the
# first `image ls` (the end of the pre-flight scan) fix/late.sh runs once.
_docker_stub() {
  cat > "$TMPHOME/stubs/docker" <<EOF
#!/usr/bin/env bash
printf 'docker %s\n' "\$*" >> "$STUB_LOG"
F="$DOCKER_FIX"
_count() { local n; n=\$(cat "\$F/\$1.count" 2>/dev/null || echo 0); n=\$((n + 1)); echo "\$n" > "\$F/\$1.count"; echo "\$n"; }
case "\$1 \$2" in
  "info "*) exit $1 ;;
  "ps "*)
    if [ "\$(_count ps)" -ge 2 ] && [ -f "\$F/ps.2" ]; then cat "\$F/ps.2"; else cat "\$F/ps"; fi ;;
  "container inspect")
    shift 4
    for id in "\$@"; do grep "^\$id|" "\$F/inspect"; done ;;
  "container rm")
    [ -f "\$F/fail.\$3" ] && { echo "Error response from daemon: conflict" >&2; exit 1; } ;;
  "image ls")
    n=\$(_count images)
    if [ "\$n" -ge 2 ] && [ -f "\$F/images.2" ]; then cat "\$F/images.2"; else cat "\$F/images"; fi
    if [ "\$n" -eq 1 ] && [ -f "\$F/late.sh" ]; then bash "\$F/late.sh" >/dev/null 2>&1; fi ;;
esac
exit 0
EOF
  chmod +x "$TMPHOME/stubs/docker"
}

run_reclaim() {
  HOME="$TMPHOME" ./mdoctor clean -m reclaim "$@" >"$TMPHOME/out" 2>&1
}

# line_of PATTERN — first stub-log line number matching PATTERN.
line_of() {
  grep -n -- "$1" "$STUB_LOG" | head -1 | cut -d: -f1
}

@test "#280 AC1: reclaim is a registered opt-in module, outside the full run" {
  HOME="$TMPHOME" ./mdoctor clean --help >"$TMPHOME/help" 2>&1
  assert_contains "$TMPHOME/help" "reclaim \\[MED\\]"
  run grep -E '^[[:space:]]*CLEANUP_STEPS.*reclaim' cleanup.sh
  [ "$status" -ne 0 ]
}

@test "#280 AC1+AC2: dry-run lists worktrees, containers and images with sizes, removes nothing" {
  _docker_stub 0
  run_reclaim
  assert_contains "$TMPHOME/out" "dry-run mode"
  # Worktrees
  assert_contains "$TMPHOME/out" "~/Projects/wt-old \\[old\\] (~"
  # Containers: the exited and the created one, never the running one.
  assert_contains "$TMPHOME/out" "old-web aaaaaaaaaaaa (~"
  assert_contains "$TMPHOME/out" "never-started cccccccccccc (~"
  assert_not_contains "$TMPHOME/out" " db bbbbbbbbbbbb"
  # Images: unused ones only, each ID listed once.
  assert_contains "$TMPHOME/out" "old-web-img:1.0 111111111111 (~"
  assert_contains "$TMPHOME/out" "busybox:latest 333333333333 (~"
  assert_contains "$TMPHOME/out" "repo-a:1 repo-b:2 444444444444 (~"
  assert_contains "$TMPHOME/out" "<none> 555555555555 (~"
  assert_contains "$TMPHOME/out" "app:1 app:latest 666666666666 (~"
  assert_not_contains "$TMPHOME/out" "postgres"
  [ "$(grep -c '666666666666 (~' "$TMPHOME/out")" -eq 1 ]
  # Per-category subtotals and one total, in the listing and the footer.
  [ "$(grep -c 'Subtotal:' "$TMPHOME/out")" -eq 3 ]
  assert_contains "$TMPHOME/out" "Subtotal: 2 item(s)"
  assert_contains "$TMPHOME/out" "Subtotal: 5 item(s)"
  assert_contains "$TMPHOME/out" "Total reclaimable (sum of listed items): ~"
  assert_contains "$TMPHOME/out" "Estimated space that COULD be freed: ~"
  # The listing prints once, and nothing is removed.
  [ "$(grep -c 'Total reclaimable' "$TMPHOME/out")" -eq 1 ]
  assert_not_contains "$STUB_LOG" " rm "
  assert_not_contains "$STUB_LOG" "prune"
  assert_dir_exists "$TMPHOME/Projects/wt-old"
}

@test "#280 AC3: --force removes exactly the listed items, containers before images, never forced" {
  _docker_stub 0
  run_reclaim --force --yes
  assert_contains "$TMPHOME/out" "Pre-flight Safety Summary"
  [ "$(grep -c 'Total reclaimable' "$TMPHOME/out")" -eq 1 ]
  assert_contains "$STUB_LOG" "docker container rm $C_OLD"
  assert_contains "$STUB_LOG" "docker container rm $C_NEW"
  assert_not_contains "$STUB_LOG" "rm $C_DB"
  assert_contains "$STUB_LOG" "docker image rm $I_OLD"
  assert_contains "$STUB_LOG" "docker image rm $I_BOX"
  assert_contains "$STUB_LOG" "docker image rm repo-a:1 repo-b:2"
  assert_contains "$STUB_LOG" "docker image rm $I_DANGLING"
  assert_contains "$STUB_LOG" "docker image rm app:1 app:latest"
  assert_not_contains "$STUB_LOG" "$I_PG"
  assert_not_contains "$STUB_LOG" " -f"
  assert_not_contains "$STUB_LOG" " -v"
  assert_not_contains "$STUB_LOG" "prune"
  [ "$(grep -c ' rm ' "$STUB_LOG")" -eq 7 ]
  # Containers go first: an image is only free once its containers are gone.
  [ "$(line_of "container rm $C_NEW")" -lt "$(line_of "image rm")" ]
  [ ! -d "$TMPHOME/Projects/wt-old" ]
  git -C "$REPO" rev-parse --verify -q refs/heads/old >/dev/null
}

@test "#280 AC3: an item that appears or changes after the scan is not removed" {
  _docker_stub 0
  # Between the pre-flight and the removal: a new exited container and
  # its image appear, the created container starts, a new worktree ages.
  printf '%s\n' \
    "$C_OLD|exited|old-web|180MB (virtual 639MB)" \
    "$C_DB|running|db|1.2MB (virtual 500MB)" \
    "$C_NEW|running|never-started|0B (virtual 4.3MB)" \
    "$C_LATE|exited|late-one|5MB (virtual 9MB)" > "$DOCKER_FIX/ps.2"
  { cat "$DOCKER_FIX/images"; printf '%s\n' "$I_LATE|late-img|1|9MB"; } > "$DOCKER_FIX/images.2"
  cat > "$DOCKER_FIX/late.sh" <<EOF
git -C "$REPO" worktree add -q "$TMPHOME/Projects/wt-late" -b late
stamp="\$(date -r "\$(( \$(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M 2>/dev/null ||
  date -d "@\$(( \$(date +%s) - 30 * 86400 ))" +%Y%m%d%H%M)"
find "$TMPHOME/Projects" -exec touch -t "\$stamp" {} +
EOF
  run_reclaim --force --yes
  # Planned and still a candidate: removed.
  assert_contains "$STUB_LOG" "docker container rm $C_OLD"
  assert_contains "$STUB_LOG" "docker image rm $I_OLD"
  [ ! -d "$TMPHOME/Projects/wt-old" ]
  # Planned but running now: kept, and so is the image it uses.
  assert_not_contains "$STUB_LOG" "rm $C_NEW"
  assert_not_contains "$STUB_LOG" "rm $I_BOX"
  assert_contains "$TMPHOME/out" "No longer a candidate, kept: container"
  # Never planned: never removed.
  assert_not_contains "$STUB_LOG" "rm $C_LATE"
  assert_not_contains "$STUB_LOG" "$I_LATE"
  assert_dir_exists "$TMPHOME/Projects/wt-late"
  assert_contains "$TMPHOME/out" "Not in the pre-flight list, not removed: worktree ~/Projects/wt-late"
  assert_contains "$TMPHOME/out" "Not in the pre-flight list, not removed: container $C_LATE"
}

@test "#280 AC3: picked from the clean -i menu, the plan reaches the removal" {
  _docker_stub 0
  local n
  n="$(HOME="$TMPHOME" ./mdoctor clean -i </dev/null 2>&1 | sed -n 's/^ *\[\([0-9][0-9]*\)\] *reclaim .*/\1/p')"
  [ -n "$n" ]
  printf '%s\n' "$n" | HOME="$TMPHOME" ./mdoctor clean -i --force --yes >"$TMPHOME/out" 2>&1
  assert_contains "$STUB_LOG" "docker container rm $C_OLD"
  assert_contains "$STUB_LOG" "docker image rm $I_OLD"
  [ ! -d "$TMPHOME/Projects/wt-old" ]
  assert_not_contains "$TMPHOME/out" "No reclaim plan was recorded"
}

@test "#280 AC3: no removal without --force, nor when the confirmation is declined" {
  _docker_stub 0
  run_reclaim
  printf 'n\n' | HOME="$TMPHOME" ./mdoctor clean -m reclaim --force >"$TMPHOME/out" 2>&1 || true
  assert_contains "$TMPHOME/out" "Total reclaimable"
  assert_not_contains "$STUB_LOG" " rm "
  assert_dir_exists "$TMPHOME/Projects/wt-old"
}

@test "#280 AC3: clean_reclaim without a recorded plan fails closed" {
  _docker_stub 0
  run_unplanned() {
    source "$ROOT_DIR/lib/context.sh"
    mdoctor_context_init
    source "$ROOT_DIR/lib/constants.sh"
    source "$ROOT_DIR/lib/platform.sh"
    source "$ROOT_DIR/lib/common.sh"
    source "$ROOT_DIR/lib/logging.sh"
    source "$ROOT_DIR/lib/disk.sh"
    source "$ROOT_DIR/lib/preflight.sh"
    source "$ROOT_DIR/lib/safety.sh"
    source "$ROOT_DIR/lib/cleanup_scope.sh"
    source "$ROOT_DIR/cleanups/reclaim.sh"
    unset MDOCTOR_RECLAIM_PLAN
    LOGFILE="$TMPHOME/reclaim.log" DRY_RUN=false clean_reclaim
  }
  HOME="$TMPHOME" run run_unplanned
  [ "$status" -ne 0 ]
  [[ "$output" == *"No reclaim plan was recorded"* ]]
  assert_not_contains "$STUB_LOG" " rm "
  assert_not_contains "$STUB_LOG" "docker ps"
  assert_dir_exists "$TMPHOME/Projects/wt-old"
}

@test "#280 AC3: a container that fails to go keeps its image" {
  _docker_stub 0
  : > "$DOCKER_FIX/fail.$C_OLD"
  run run_reclaim --force --yes
  [ "$status" -ne 0 ]
  assert_contains "$STUB_LOG" "docker container rm $C_OLD"
  assert_not_contains "$STUB_LOG" "image rm $I_OLD"
  assert_contains "$STUB_LOG" "docker image rm $I_BOX"
  assert_contains "$TMPHOME/out" "a container using it was not removed"
}

@test "#280 AC4: --force reports the summed reclaimed total and the df delta" {
  _docker_stub 0
  run_reclaim --force --yes
  assert_contains "$TMPHOME/out" "Reclaimed (sum of removed items): ~"
  assert_contains "$TMPHOME/out" "from 8 item(s)"
  assert_contains "$TMPHOME/out" "Actual space freed (df before/after):"
}

@test "#280 AC5: Docker not installed (docker info 127) skips Docker, worktrees still run" {
  _docker_stub 127
  run_reclaim --force --yes
  assert_contains "$TMPHOME/out" "Docker not installed: Docker containers and images skipped."
  assert_not_contains "$STUB_LOG" "docker ps"
  assert_contains "$TMPHOME/out" "~/Projects/wt-old \\[old\\]"
  [ ! -d "$TMPHOME/Projects/wt-old" ]
}

@test "#280 AC5: Docker daemon down (docker info 1) skips Docker, worktrees still run" {
  _docker_stub 1
  run_reclaim
  assert_contains "$TMPHOME/out" "Docker daemon not reachable (docker info exit 1"
  assert_not_contains "$STUB_LOG" "docker ps"
  assert_contains "$TMPHOME/out" "~/Projects/wt-old \\[old\\]"
  run_reclaim --force --yes
  [ ! -d "$TMPHOME/Projects/wt-old" ]
}

@test "#280: a failed container listing is not read as nothing to remove" {
  _docker_stub 0
  cat > "$TMPHOME/stubs/docker" <<EOF
#!/usr/bin/env bash
printf 'docker %s\n' "\$*" >> "$STUB_LOG"
[ "\$1" = ps ] && exit 1
exit 0
EOF
  run_reclaim
  assert_contains "$TMPHOME/out" "Could not list Docker containers (docker ps exit 1): Docker containers and images skipped."
  assert_not_contains "$STUB_LOG" "image ls"
}
