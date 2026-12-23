# Safety & Recovery Guide

This document explains how mdoctor reduces cleanup risk, what still can go wrong, and how to recover quickly.

## Safety Model (Defense in Depth)

mdoctor cleanup uses multiple safety layers:

1. **Dry-run by default**
   - `mdoctor clean` previews actions without deleting files.
   - Real deletion requires `--force`.

2. **Force-mode preflight summary + confirmation gate**
   - Before destructive runs, mdoctor prints touched targets and reclaim
     estimates. The summary is informational only — it is not a
     review-then-approve step.
   - After the summary, a `Proceed with deletion? [y/N]` prompt is the
     approval gate: only an explicit `y` proceeds. Any other answer (`n`,
     Enter) cancels with no files deleted and exit 0 ("Cancelled: nothing
     was deleted."); no answer at all (EOF) refuses with exit 1.
   - `--yes` (`-y`) or `MDOCTOR_ASSUME_YES=true` skips the prompt
     (automation/CI). With either there is no confirmation — `--force`
     deletes immediately after the summary.
   - `--force` on a non-tty without `--yes` or `MDOCTOR_ASSUME_YES=true`
     refuses outright and names both. `--yes` without `--force` is a
     no-op (the run stays dry-run); with `--interactive` the module menu
     is still read from stdin.

3. **Deletion safety primitives**
   - Cleanup modules route through guarded helpers in `lib/safety.sh`.
   - Protected targets, traversal patterns, and unsafe symlink deletes are blocked.
   - Every deletion target must sit under an allowed deletion root (see
     below); anything else is rejected even if no denylist rule matches.
   - The denylist stays as a backstop, including carve-outs for the two
     legitimate subtrees under broadly-protected parents (`/var/crash`,
     `/var/tmp`).

### Allowed deletion roots

Single source of truth: `_mdoctor_allowed_deletion_roots()` in
`lib/safety.sh`. This list mirrors it (regenerate by reading that
function if they disagree — the code wins):

- Temp: `${TMPDIR:-/tmp}`, `/tmp` (`/private/tmp`, the directory it links
  to on macOS), `/var/tmp`
- Crash intake: `/var/crash`, `/var/lib/systemd/coredump`
- macOS Trash / caches / logs / developer data: `~/.Trash`,
  `~/Library/Caches`, `~/Library/Logs`, `~/Library/Developer`,
  `~/Library/Application Support/MobileSync`
- Linux Trash / logs / apport / pnpm: `~/.local/share/Trash`,
  `~/.local/share/mdoctor`, `~/.local/share/apport`,
  `~/.local/share/pnpm`
- mdoctor's own bounded state: `~/.mdoctor/history` (issue #113 — the
  history retention prune validates each entry through
  `validate_deletion_path` and honors the cleanup whitelist; only this
  subdirectory is carved out, not the rest of `~/.mdoctor`)
- Developer caches: `~/.cache`, `~/.npm`, `~/.yarn`, `~/.m2`,
  `~/.gradle`, `~/.cargo`, `~/go`, `~/miniconda3`, `~/anaconda3`,
  `~/Library/pnpm/store`
- Android emulators: `~/.android/avd` (only emulators named with
  `clean -m large_items --items`)
- Stale `node_modules`: any `<project>/node_modules` under `$HOME`
  (basename rule — parents and siblings are never covered)
- Project build output under `$HOME`: `target` beside `Cargo.toml` or
  `pom.xml`, `.build` beside `Package.swift`, `build` beside
  `pubspec.yaml` or `build.gradle(.kts)`, `.dart_tool` beside
  `pubspec.yaml`, `.next` beside `next.config.*`. The directory itself
  only; `build_artifacts` also requires that git ignores it and tracks
  nothing in it, and that it is idle and not in use

Deliberately excluded: `/home`, `/root`, `/opt`, `/srv`, `/mnt`,
`/media`, `/usr/local/bin`, system-wide
`/Library/Logs/DiagnosticReports` (macOS crash cleanup covers the user
domain `~/Library/Logs/DiagnosticReports` only), `~/Downloads` (no
module deletes there today), `~/.config`, `~/.local`.

### Operations outside the safety primitives

These operations reachable from a forced clean do **not** route through
the guarded helpers, so `validate_deletion_path` and the whitelist do
**not** apply to them:

- `docker system prune -af --volumes` — `cleanups/dev_caches.sh`.
  Deletes unused containers, images **and
  named volumes** (database data, not caches). Gated by the opt-in flag
  `MDOCTOR_ALLOW_DOCKER_PRUNE=true` (Task 0.6): without it the prune is
  skipped and logged.
- `docker builder prune -af` / `docker image prune -af` —
  `cleanups/dev_caches.sh` (issue #260). The safe Docker tier: removes
  the build cache and images no container uses, both rebuildable or
  re-pullable, and **never** volumes. Runs on a forced clean by default;
  `MDOCTOR_DOCKER_SAFE_PRUNE=false` opts out. Both Docker tiers are
  skipped when a time-capped `docker info` finds the daemon down.
- `xcrun simctl delete <UDID>` — `cleanups/xcode.sh` (issue #260).
  Removes simulator devices on a runtime older than the newest runtime
  of the same platform that has devices; a device holds its apps' data. Gated by
  the opt-in flag `MDOCTOR_ALLOW_SIMULATOR_PRUNE=true`: without it the
  devices are only listed with their size. Booted devices are never
  selected.
- `sudo apt-get clean` / `autoclean` / `autoremove -y` —
  `cleanups/apt.sh` (`clean_apt_cache`). Runs the system package manager with
  privilege, including an unattended `autoremove` that uninstalls
  packages. Not filtered by any path check. The packages are named
  first: an `apt-get -s autoremove` simulation feeds the dry-run
  ("would remove package: <name>") and the force pre-flight ("apt
  autoremove: N package(s): …"); autoremove runs only when that list is
  non-empty and never when the simulation fails. `clean`/`autoclean` run
  only when `/var/cache/apt/archives` holds `.deb` files.
- `sudo paccache -r` / `pacman -Sc --noconfirm` / `pacman -Rns
  --noconfirm <orphans>` — `cleanups/pacman.sh`. Same class on
  Arch-family: privileged package-manager runs, including an unattended
  orphan removal that uninstalls packages. Not filtered by any path
  check.

- `git worktree remove <path>` / `git worktree prune` —
  `cleanups/worktrees.sh` (every full clean, and `clean -m worktrees`). Linked
  worktrees live in project trees outside the allowed deletion roots,
  so removal is delegated to git instead of `safe_remove`. The module
  still applies `is_protected_deletion_path`, the cleanup whitelist and
  the scope `EXCLUDE_GLOB`s, and only selects a worktree that is clean
  (untracked included), unlocked, not mid-operation, has no submodules,
  has a HEAD some ref contains, holds only regenerable ignored files and
  has been inactive for `DAYS_OLD` days (default 7). `--force` is never
  passed to git, so a worktree that turns dirty after the scan is
  refused by git itself. Branches are never deleted. A stale entry
  (directory missing, e.g. an unmounted disk) is pruned only when it
  passes the same protected/whitelist/scope checks, its admin dir
  `<common>/worktrees/<id>` is inactive for `DAYS_OLD` days, and a
  detached HEAD is contained by some ref. Because `git worktree prune`
  is repo-wide, it runs (with `--expire <DAYS_OLD>.days.ago`) only when
  every stale entry in that repository was vetted; one kept stale entry
  holds back the prune for the whole repository.
- `docker container rm <id>` / `docker image rm <id|repo:tag>` and
  `git worktree remove <path>` — `cleanups/reclaim.sh`
  (`clean -m reclaim`, and every full clean, issue #280). In a full clean
  it covers Docker only, since the worktrees step has handled the
  worktrees, and `MDOCTOR_DOCKER_SAFE_PRUNE=false` skips it. Candidates are the worktrees the
  `worktrees` rules select, containers in the `exited` or `created`
  state, and images no other container uses (matched on full image IDs).
  The pre-flight scan records the listed items as a plan; `--force`
  removes only planned items that a fresh scan still reports, and
  without a recorded plan it removes nothing. Removal is by full ID,
  never with `-f` or `-v`, so Docker refuses a container that started
  again or an image still in use; an image with more than one tag, or
  references in more than one repository, is removed by its `repo:tag`
  references, since Docker refuses to remove it by ID. Running containers and volumes are never
  touched. Containers go first, and an image whose container could not
  be removed is kept.
- `ollama rm <model>` / `xcrun simctl delete <UDID>` /
  `docker volume rm <name>` — `cleanups/large_items.sh`. Run only for
  items named with `--items` (or typed at the prompt), never by a full
  clean and never from an environment variable. An unknown key stops the
  run before anything is deleted. Booted simulators and volumes a
  container uses are not offered, and no force flag is passed. Hugging
  Face models, tool caches and Android emulators chosen the same way go
  through `safe_remove`.

All of these are additionally covered by the layer-2 confirmation gate
(Task 0.5): an interactive `--force` asks `[y/N]` after the pre-flight
summary, and a non-tty `--force` without `--yes` or
`MDOCTOR_ASSUME_YES=true` refuses. The gate limits *when* they run; it
does not filter *what* they touch — review the pre-flight summary before answering `y`.

4. **User protection controls**
   - Whitelist: `~/.config/mdoctor/cleanup_whitelist`
   - Scope control (dev caches): `~/.config/mdoctor/cleanup_scope.conf`

5. **Operational traceability**
   - Persistent operation log: `~/.config/mdoctor/operations.log`
   - Cleanup runtime log: `~/Library/Logs/macos_cleanup.log` (macOS) or `~/.local/share/mdoctor/mdoctor_cleanup.log` (Linux)

## Safe Operating Checklist

Before using `--force`:

- Run dry-run first: `mdoctor clean` or `mdoctor clean -m <module>`
- For guided selection, use: `mdoctor clean --interactive`
- Confirm whitelist/scope config reflects your environment
- Close apps that heavily mutate caches during cleanup (Xcode, Docker, browsers)
- Know the gate: interactive `--force` asks once per run (`[y/N]`,
  default no); non-interactive runs need `--yes` (or
  `MDOCTOR_ASSUME_YES=true`), under which there is no confirmation and
  `--force` deletes immediately

## Configuration Controls

### Cleanup whitelist

Path: `~/.config/mdoctor/cleanup_whitelist`

Use it to protect important cache/model/data paths from cleanup.

Examples:

```text
~/.ollama/models
~/.cache/huggingface
~/.m2/repository/*
```

Rules:
- One path per line
- `#` comments and blank lines are ignored
- `~` is expanded to your home directory — a leading `~` only; a tilde
  anywhere else in the path stays literal and will not match
- Exact path protects itself + descendants
- `/*` protects the base path itself + descendants under it
- `MDOCTOR_CLEANUP_WHITELIST_FILE` points mdoctor at another file. An
  absent file is an empty whitelist. A path that exists but cannot be
  read as a whitelist (unreadable, a directory, not a regular file) fails
  closed: `--force` refuses to run (exit 1, before the pre-flight; `--yes`
  does not bypass it) and a dry-run previews with one warning. The
  dry-run header names the file in effect and its entry count

### Cleanup scope (dev_caches node_modules scan, worktrees repo scan)

Path: `~/.config/mdoctor/cleanup_scope.conf`

Use it to tune stale `node_modules` scanning in `dev_caches` and the
repository search roots of `worktrees` (`INCLUDE_PATH` sets the roots,
`EXCLUDE_GLOB` keeps a matching worktree). `build_artifacts` uses it too;
without `INCLUDE_PATH` lines it also searches every other folder in your
home directory that holds a git repository at most three levels down.
`EXCLUDE_GLOB` applies to `agent_scratch` as well.

Examples:

```text
INCLUDE_PATH=~/workspace
INCLUDE_PATH=~/projects
EXCLUDE_GLOB=*important-monorepo/node_modules*
```

Rules:
- `INCLUDE_PATH=` adds one scan root per line, `EXCLUDE_GLOB=` drops
  matching candidates; in both, `~` is expanded to your home directory —
  a leading `~` only, the same rule the whitelist uses
- Exclude globs are shell-style globs matched against the full
  candidate path before deletion
- With no active `INCLUDE_PATH` lines — the default state, since the
  generated file ships every rule commented out — the scan keeps its
  built-in defaults: six roots (`~/Projects`, `~/projects`, `~/code`,
  `~/workspace`, `~/dev`, `~/src`), each searched to a depth of 5
  (`find -maxdepth 5`), and a `node_modules` counts as stale when it was
  last modified more than `DAYS_OLD_NODE_MODULES` days ago (default: 30).
  A forced clean recursively deletes every stale `node_modules` found
  under those roots.

## Recovery Playbook

If you suspect an unwanted cleanup:

1. **Stop additional destructive operations**
   - Do not run more `--force` commands until triage is done.

2. **Inspect operation logs**
   - `~/.config/mdoctor/operations.log`
   - `~/Library/Logs/macos_cleanup.log` (macOS) or `~/.local/share/mdoctor/mdoctor_cleanup.log` (Linux)

3. **Check recoverable locations first**
   - For user files, check the trash (`~/.Trash` on macOS, `~/.local/share/Trash/files` on Linux) and app-level recovery features.

4. **Restore from backups**
   - Use Time Machine (macOS), Timeshift (Linux), or other backups for non-recoverable deletions.

5. **Harden before next run**
   - Add missing protected paths to `cleanup_whitelist`
   - Narrow `cleanup_scope.conf` includes/excludes
   - Re-run in dry-run and confirm output before using `--force`

## Known Limitations

- `--force` deletions are not automatically undoable.
- Reclaim estimates are approximate (some command-driven cleanup cannot be sized in advance).
- Some system paths are intentionally blocked by safety policy.
- `docker system prune -af --volumes` and the privileged package-manager
  runs (`sudo apt-get clean/autoclean/autoremove -y` on Debian,
  `sudo paccache -r` / `pacman -Sc` / orphan `pacman -Rns` on Arch) run
  outside the safety primitives (see
  "Operations outside the safety primitives" above) — the whitelist and
  protected-path checks do not filter them; only the Docker opt-in flag
  and the confirmation gate constrain them.
- Certain macOS-protected areas (SIP/read-only zones) may report permission-like failures.
- On Linux, SELinux or AppArmor restrictions may cause similar permission-like failures.
- Scope config currently targets stale `node_modules` behavior under `dev_caches`, the `worktrees` repo scan, `build_artifacts` and `agent_scratch` (not every cleanup module).
- Sizes come from `du`, which counts blocks shared by APFS clones once per copy. Clearing a uv cache, for example, can free much less than its listed size.

## Platform Differences

| Aspect | macOS | Linux (Debian / Arch) |
|--------|-------|----------------|
| Trash location | `~/.Trash` | `~/.local/share/Trash/files` |
| User cache dir | `~/Library/Caches` | `~/.cache` |
| User log dir | `~/Library/Logs` | `~/.local/share/mdoctor` |
| Crash reports | `~/Library/Logs/DiagnosticReports` | `/var/crash` (apport), `~/.local/share/apport`, `/var/lib/systemd/coredump` |
| Protected paths | SIP/read-only system volume | `/boot`, `/proc`, `/sys`, `/dev`, SELinux |
| Config dir | `~/.config/mdoctor/` | `~/.config/mdoctor/` (same) |

## Recommended Defaults

- Prefer module-targeted cleanup over full-force cleanup.
- Keep a current backup strategy (Time Machine on macOS, Timeshift or rsync on Linux).
- Use `mdoctor update` regularly for safety improvements.
