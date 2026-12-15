#!/usr/bin/env bats
# Issue #291: `mdoctor update` output — the equals flag form, a concise
# version-from-to summary with no raw git fast-forward/diffstat noise, and
# the same completion block (incl. "Current version") on both channels.

load 'helpers/assert'
load 'helpers/fixture'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

setup_file() {
  cd "$ROOT_DIR" || return 1
  export TEST_TMP
  FIXTURE_ROOT="$(fixture_root)"
  export FIXTURE_ROOT
  TEST_TMP="$(mktemp -d "$FIXTURE_ROOT/mdoctor-test-upd.$(fixture_run_id).XXXXXX")"
  fixture_trap_cleanup "$TEST_TMP"
  mkdir -p "$TEST_TMP/home" "$TEST_TMP/bin"
  export MDOCTOR_ASSUME_YES=true
  export MDOCTOR_SKIP_PLATFORM_CHECK=true
  # Fixture remote = the working tree (including uncommitted fixes) copied
  # and committed fresh, so the installed mdoctor carries this branch's
  # code (a plain `git clone` would miss uncommitted edits).
  mkdir -p "$TEST_TMP/remote"
  cp -r "$ROOT_DIR"/. "$TEST_TMP/remote"/
  rm -rf "$TEST_TMP/remote/.git"
  git -C "$TEST_TMP/remote" init -q
  git -C "$TEST_TMP/remote" config user.name "mdoctor test"
  git -C "$TEST_TMP/remote" config user.email "test@example.com"
  git -C "$TEST_TMP/remote" add -A
  git -C "$TEST_TMP/remote" commit -qm "fixture"
  git -C "$TEST_TMP/remote" checkout -q -B main
  # Install mdoctor from the fixture remote on channel main, so the
  # installed copy is a git checkout (MDOCTOR_DIR) with origin = the remote.
  MDOCTOR_REPO_URL="$TEST_TMP/remote" MDOCTOR_INSTALL_DIR="$TEST_TMP/install" \
  MDOCTOR_BIN_DIR="$TEST_TMP/bin" MDOCTOR_BINARY_NAME="mdoctor" \
  HOME="$TEST_TMP/home" ./install.sh --channel main >"$TEST_TMP/install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/install.out"; return 1; }
}

teardown_file() {
  [ -n "${TEST_TMP:-}" ] && rm -rf "$TEST_TMP"
  return 0
}

setup() {
  [ -d "${TEST_TMP:-}" ] || skip "fixture missing"
  [ -d "$TEST_TMP/install/.git" ] || skip "install is not a git checkout"
}

@test "update accepts the equals form --channel=<name>" {
  local rc=0
  HOME="$TEST_TMP/home" "$TEST_TMP/install/mdoctor" update --channel=bogus >"$TEST_TMP/eq.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected non-zero exit for a bogus channel"
  assert_contains "$TEST_TMP/eq.out" "Unsupported update channel"
  ! grep -q "Unknown option" "$TEST_TMP/eq.out" \
    || fail "--channel=<name> was not parsed as the channel option"
}

@test "update accepts a valid channel in the equals form end-to-end" {
  # Positive counterpart of the bogus-channel test: `--channel=main` must
  # not merely parse, it must drive a real branch update. The default
  # channel is stable, so reaching "Update complete" on the branch channel
  # proves the equals-form value actually won.
  echo "# eq-positive" >>"$TEST_TMP/remote/README.md"
  git -C "$TEST_TMP/remote" add -A
  git -C "$TEST_TMP/remote" -c user.name=t -c user.email=t@e commit -qm "eq-positive bump"
  HOME="$TEST_TMP/home" "$TEST_TMP/install/mdoctor" update --channel=main >"$TEST_TMP/eqpos.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/eqpos.out"; fail "update --channel=main failed"; }
  assert_contains "$TEST_TMP/eqpos.out" "Update complete:"
  [ "$(git -C "$TEST_TMP/install" rev-parse HEAD)" = "$(git -C "$TEST_TMP/remote" rev-parse main)" ] \
    || fail "update --channel=main did not advance HEAD to remote main"
}

@test "main-channel update prints a concise summary with no raw git noise" {
  echo "# bump" >>"$TEST_TMP/remote/README.md"
  git -C "$TEST_TMP/remote" add -A
  git -C "$TEST_TMP/remote" -c user.name=t -c user.email=t@e commit -qm "bump"
  HOME="$TEST_TMP/home" "$TEST_TMP/install/mdoctor" update --channel main >"$TEST_TMP/upd-main.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/upd-main.out"; fail "main-channel update failed"; }
  assert_contains "$TEST_TMP/upd-main.out" "Update complete:"
  assert_contains "$TEST_TMP/upd-main.out" "Current version:"
  ! grep -q "Fast-forward" "$TEST_TMP/upd-main.out" || fail "raw Fast-forward line leaked"
  ! grep -qE "files? changed" "$TEST_TMP/upd-main.out" || fail "diffstat summary leaked"
  ! grep -q "create mode" "$TEST_TMP/upd-main.out" || fail "create-mode lines leaked"
  ! grep -qE "^From .*/\.git|FETCH_HEAD" "$TEST_TMP/upd-main.out" || fail "raw fetch line leaked"
}

@test "main-channel update --check reports the available update without merging" {
  git -C "$TEST_TMP/remote" -c user.name=t -c user.email=t@e commit -q --allow-empty -m "bump2"
  local before
  before="$(git -C "$TEST_TMP/install" rev-parse HEAD)"
  HOME="$TEST_TMP/home" "$TEST_TMP/install/mdoctor" update --channel main --check >"$TEST_TMP/chk.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/chk.out"; fail "main-channel update --check failed"; }
  assert_contains "$TEST_TMP/chk.out" "Update available:"
  [ "$(git -C "$TEST_TMP/install" rev-parse HEAD)" = "$before" ] || fail "--check moved HEAD"
}

# --- Stable channel (annotated unsigned tags; no gpg needed) — issue #291 --

@test "stable install suppresses git's detached-HEAD advice block" {
  git -C "$TEST_TMP/remote" tag -a v9.9.9 -m "rel" 2>/dev/null || true
  mkdir -p "$TEST_TMP/st/bin"
  # --channel stable pinned explicitly: the default channel is stable, but
  # an ambient MDOCTOR_CHANNEL=main must not be able to flip this test.
  MDOCTOR_REPO_URL="$TEST_TMP/remote" MDOCTOR_INSTALL_DIR="$TEST_TMP/install-st" \
    MDOCTOR_BIN_DIR="$TEST_TMP/st/bin" HOME="$TEST_TMP/home" \
    ./install.sh --channel stable >"$TEST_TMP/st.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/st.out"; fail "stable install failed"; }
  [ -d "$TEST_TMP/install-st/.git" ] || fail "stable install did not produce a git checkout"
  ! grep -qi "detached HEAD" "$TEST_TMP/st.out" \
    || fail "git detached-HEAD advice leaked into the stable install output"
  # The advice suppression must be process-scoped (`git -c ... clone`):
  # `git clone -c` would write the setting into the clone's own config.
  # --local: the assertion means the clone's own config file — a merged
  # read would also see the runner's global/system gitconfig, which is
  # environment outside this test's control.
  [ -z "$(git -C "$TEST_TMP/install-st" config --local --get advice.detachedHead 2>/dev/null || true)" ] \
    || fail "advice.detachedHead=false persisted in the install clone's config"
}

@test "stable update ends with the same completion block as main (Current version, no diffstat)" {
  git -C "$TEST_TMP/remote" tag -a v9.9.9 -m "rel" 2>/dev/null || true
  mkdir -p "$TEST_TMP/st2/bin"
  MDOCTOR_REPO_URL="$TEST_TMP/remote" MDOCTOR_INSTALL_DIR="$TEST_TMP/install-st2" \
    MDOCTOR_BIN_DIR="$TEST_TMP/st2/bin" HOME="$TEST_TMP/home" \
    ./install.sh --channel stable >"$TEST_TMP/st2-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/st2-install.out"; fail "stable install (parity) failed"; }
  # Advance the remote with a new commit and a newer annotated tag.
  echo "# rel2" >>"$TEST_TMP/remote/README.md"
  git -C "$TEST_TMP/remote" add -A
  git -C "$TEST_TMP/remote" -c user.name=t -c user.email=t@e commit -qm "rel2"
  git -C "$TEST_TMP/remote" tag -a v9.9.10 -m "rel2"
  HOME="$TEST_TMP/home" "$TEST_TMP/install-st2/mdoctor" update --channel stable >"$TEST_TMP/upd-stable.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/upd-stable.out"; fail "stable update failed"; }
  assert_contains "$TEST_TMP/upd-stable.out" "Update complete:"
  assert_contains "$TEST_TMP/upd-stable.out" "Current version:"
  ! grep -q "Fast-forward" "$TEST_TMP/upd-stable.out" || fail "stable update leaked Fast-forward output"
  ! grep -qE "files? changed" "$TEST_TMP/upd-stable.out" || fail "stable update leaked a diffstat"
}

# --- FETCH_HEAD resolution when the refspec does not cover the branch ---
# Regression for the review finding on #291: `git fetch <remote> <branch>`
# guarantees a fresh FETCH_HEAD only — refs/remotes/<remote>/<branch> is
# refreshed just when the remote's configured fetch refspec covers the
# branch. Stable-tag clones pin that refspec to one tag, so origin/main
# stays absent (or stale) and resolving/merging it updates the wrong
# commit or fails outright.

@test "main-channel update tracks FETCH_HEAD when the fetch refspec does not cover the branch" {
  mkdir -p "$TEST_TMP/fh/bin"
  MDOCTOR_REPO_URL="$TEST_TMP/remote" MDOCTOR_INSTALL_DIR="$TEST_TMP/install-fh" \
    MDOCTOR_BIN_DIR="$TEST_TMP/fh/bin" HOME="$TEST_TMP/home" \
    ./install.sh --channel main >"$TEST_TMP/fh-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/fh-install.out"; fail "main install (fetch-head) failed"; }
  # Pin the fetch refspec to a single tag (what a stable-tag clone has)
  # and drop the remote-tracking ref, so the explicit branch fetch cannot
  # refresh refs/remotes/origin/main — only FETCH_HEAD carries the object.
  git -C "$TEST_TMP/install-fh" config remote.origin.fetch "+refs/tags/v9.9.9:refs/tags/v9.9.9"
  git -C "$TEST_TMP/install-fh" update-ref -d refs/remotes/origin/main 2>/dev/null || true
  echo "# fetch-head" >>"$TEST_TMP/remote/README.md"
  git -C "$TEST_TMP/remote" add -A
  git -C "$TEST_TMP/remote" -c user.name=t -c user.email=t@e commit -qm "fetch-head bump"
  HOME="$TEST_TMP/home" "$TEST_TMP/install-fh/mdoctor" update --channel main >"$TEST_TMP/fh.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/fh.out"; fail "update failed although the explicit fetch succeeded"; }
  assert_contains "$TEST_TMP/fh.out" "Update complete:"
  assert_contains "$TEST_TMP/fh.out" "Current version:"
  [ "$(git -C "$TEST_TMP/install-fh" rev-parse HEAD)" = "$(git -C "$TEST_TMP/remote" rev-parse main)" ] \
    || fail "HEAD did not advance to the fetched remote main"
  ! grep -q "Fast-forward" "$TEST_TMP/fh.out" || fail "raw Fast-forward line leaked"
  ! grep -qE "files? changed" "$TEST_TMP/fh.out" || fail "diffstat summary leaked"
}

@test "main-channel update resolves FETCH_HEAD for a branch named with the not-for-merge substring" {
  # `not-for-merge` is a structural FIELD of FETCH_HEAD, not a substring:
  # a branch whose name merely contains it must still resolve as the
  # for-merge entry instead of being skipped as if nothing was fetched.
  mkdir -p "$TEST_TMP/nfm/bin"
  MDOCTOR_REPO_URL="$TEST_TMP/remote" MDOCTOR_INSTALL_DIR="$TEST_TMP/install-nfm" \
    MDOCTOR_BIN_DIR="$TEST_TMP/nfm/bin" HOME="$TEST_TMP/home" \
    ./install.sh --channel main >"$TEST_TMP/nfm-install.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/nfm-install.out"; fail "main install (not-for-merge) failed"; }
  git -C "$TEST_TMP/remote" checkout -q -b main-not-for-merge
  echo "# not-for-merge branch" >>"$TEST_TMP/remote/README.md"
  git -C "$TEST_TMP/remote" add -A
  git -C "$TEST_TMP/remote" -c user.name=t -c user.email=t@e commit -qm "not-for-merge bump"
  git -C "$TEST_TMP/remote" checkout -q main
  MDOCTOR_UPDATE_BRANCH="main-not-for-merge" HOME="$TEST_TMP/home" \
    "$TEST_TMP/install-nfm/mdoctor" update --channel main >"$TEST_TMP/nfm.out" 2>&1 \
    || { tail -n 20 "$TEST_TMP/nfm.out"; fail "update failed for a branch named with the not-for-merge substring"; }
  assert_contains "$TEST_TMP/nfm.out" "Update complete:"
  [ "$(git -C "$TEST_TMP/install-nfm" rev-parse HEAD)" = "$(git -C "$TEST_TMP/remote" rev-parse main-not-for-merge)" ] \
    || fail "HEAD did not advance to the fetched not-for-merge-named branch"
  ! grep -q "Fast-forward" "$TEST_TMP/nfm.out" || fail "raw Fast-forward line leaked"
  ! grep -qE "files? changed" "$TEST_TMP/nfm.out" || fail "diffstat summary leaked"
}
