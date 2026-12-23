# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- `build_artifacts` cleanup module: removes project build output (Rust and Maven `target`, SwiftPM `.build`, Flutter and Gradle `build`, `.dart_tool`, Next.js `.next`) that git ignores and nothing has touched for 7 days, and lists what it keeps with the size and the reason. It searches the cleanup scope roots plus every other folder in the home directory that holds git repositories
- `agent_scratch` cleanup module: removes Claude Code scratch directories under `/tmp/claude-<uid>` idle for 3 days, keeping any that is in use or holds uncommitted or unpushed work
- `large_items` cleanup module: lists Hugging Face and Ollama models, iOS simulators, Android emulators, unused Docker volumes and large tool caches with their sizes, and deletes only the ones named with the new `clean --items KEY[,KEY]` option
- `check -m storage` reports project build output and agent scratch files, and its actions name the module that clears each finding
- The landing page shows the current release version and a Changelog section with the three latest releases; `scripts/check_version.sh` fails when its version differs from `MDOCTOR_VERSION`

### Changed
- **Breaking:** a full `mdoctor clean --force` also runs `build_artifacts` and `agent_scratch`; `large_items` only lists there

### Fixed
- `dev_caches` cleans a cache that is too large to size within the time limit, reporting its size as unknown. It used to skip it, so the largest uv caches were never cleaned
- `dev_caches` can clear the macOS pnpm store (`~/Library/pnpm/store`), which the safety policy used to block
- Card tag and Copy button labels on the landing page use the main text color, and the `[PASS]`/`[WARN]` text in the hero terminal uses darker colors in light mode, so their contrast there rises from about 4.4:1 (labels) and 2:1 (status text) to above the WCAG AA minimum of 4.5:1 (#312)
- The landing page no longer scrolls sideways on phones: the long `git clone` command in the install card wraps instead of widening the page (#313)
- `mdoctor update` names an invalid `MDOCTOR_UPDATE_REMOTE` (such as a URL) before it checks for a git checkout, so the update URL test also passes from a git worktree (#314)
- The forced clean pre-flight (full run and `-m crash_reports`) no longer lists `/Library/Logs/DiagnosticReports` under "Touched targets" or counts its files in the estimated reclaim size: it leaves out every crash directory mdoctor never deletes from (#308)

## [5.0.0] - 2026-12-22

### Added
- A full `mdoctor clean` ends with a summary of the modules cleaned (previewed in dry-run) and their change counts, and `clean -i` names the modules cleaned. Every run, `-m` included, then lists each failed operation with its reason and a `Fix:` line giving what to check and the command to run by hand. Failed external commands (`apt-get`, `docker`, `brew`, `git worktree remove`, …) are now listed there too, including the ones whose failure used to be ignored; a failed command no longer counts as a change (#306)

### Changed
- **Breaking:** a full `mdoctor clean` runs every registered cleanup module; `browser`, `worktrees`, `reclaim` and the report-only `downloads` used to need `-m`. `mdoctor clean --force` therefore also removes git worktrees that are safe to delete (clean, unlocked, inactive for 7 days; branches kept), stopped or never-started Docker containers and the images only they used (images without any container were already pruned), all named in the pre-flight before the confirmation. Keep a worktree with the cleanup whitelist or `git worktree lock`; `MDOCTOR_DOCKER_SAFE_PRUNE=false` leaves Docker alone (#306)
- `browser` caches skipped because the browser is running are listed under "Skipped targets" (#306)

### Fixed
- `crash_reports` on macOS no longer lists `/Library/Logs/DiagnosticReports`, which mdoctor never deletes from, under "Failed targets" when `~/Library/Logs/DiagnosticReports` exists: it is now under "Skipped targets", in dry runs too. When every crash directory on the machine is out of scope, a forced run still fails (exit 22) and names each one under "Failed targets" (#307)

## [4.0.1] - 2026-12-16

### Added
- `info`, `list`, `history`, `benchmark` and `version` accept `-h`/`--help` (exit 0) and print a usage page, and `mdoctor help <command>` prints the same page for them (`mdoctor help history` used to fail with "Unknown option"). `help -h` and `help --help` print the full help. Every other flag, `--debug` included, is still rejected with "Unknown option" (#295)

### Changed
- **Breaking:** `mdoctor clean` and `./cleanup.sh` reject `--dry-run` together with `--force` (either order) with "Use either --dry-run or --force, not both." and exit 1, and `mdoctor clean` rejects a repeated `-m`; both used to resolve last-wins, so `clean -n -f` deleted (#288)
- Answering `n` (or Enter) at the `--force` confirmation prompt is a cancel: "Cancelled: nothing was deleted." and exit 0. No answer at all (EOF) still refuses with exit 1, now on its own line after the prompt. `clean -i --force` reports an all-declined run as "Interactive cleanup cancelled", never "finished with errors" (#288)
- Regression test covering the `dev_caches` node_modules preview singular/plural lines in the force pre-flight ("1 dir" / "N dirs", never "1 dirs"), including the zero-entry case and the confirmation-gate refusal (#303, closes #302)

### Fixed
- `install.sh` accepts `--channel=<name>` (equals form) as equivalent to `--channel <name>`, and `install.sh --help` now documents `MDOCTOR_ASSUME_YES` and the `MDOCTOR_BIN_DIR` rules (must be an existing directory ending in `/bin`). Re-installing prints the "Need sudo to write to …" notice at most once, a stable tag install suppresses git's detached-HEAD advice without persisting it in the clone's config, a custom `MDOCTOR_BINARY_NAME` is used in the Get started text and the post-install check, and the success block is printed only when the binary name resolves to the just-installed symlink — a shadowing same-named executable on PATH now warns instead (#291)
- `mdoctor update` (and `install.sh`) accept `--channel=<name>`; update prints a concise "Update complete: X -> Y" summary without the raw fast-forward line or diffstat, and both the main and stable channels end with the same completion block including "Current version" (#291)
- A cleanup whitelist that exists but cannot be read (unreadable, a directory) fails closed: `--force` refuses to run before the pre-flight (`--yes` does not bypass it) instead of treating it as empty and deleting protected paths; the raw "Is a directory" bash error and the doubled warning are gone, and a dry-run previews with one warning (#288)
- The apt module names what `apt-get autoremove -y` would uninstall: "would remove package: <name>" in dry-run and "apt autoremove: N package(s): …" in the force pre-flight. Autoremove runs only when that list is non-empty and never after a failed simulation; `apt-get clean`/`autoclean` run only when the archives dir holds `.deb` files, so an empty cache is 0 changes and ~0 KB (#288)
- Force pre-flights no longer list absent targets as "(could not determine)"; they print "N target(s) not present (skipped)" (#288)
- The dry-run header names the whitelist file in effect and its entry count (#288)
- `clean -m dev_caches` names a configured `INCLUDE_PATH` that does not exist, and its node_modules summary says "would be removed" in dry-run with a correct singular/plural (#288)
- `clean -m downloads` lists each large file with its size, a total and an empty-state line, and says `--force` has no effect on this report-only module (#288)
- "No modules selected. Cancelled." from `clean -i` goes to stderr with the menu (#288)
- `mdoctor history` reads each entry with the `read` builtin instead of forking `cat` per entry: listing 104 entries takes ~0.1 s instead of ~0.7 s, and 1004 entries ~0.35 s instead of ~5 s; the output is unchanged (#293)
- `mdoctor diagnose` on Linux no longer reports iowait alone as swap pressure: "Potential swap pressure" needs swap above 30%, or swap above 20% together with iowait above 20%, so a brief iowait spike at low swap (e.g. swap=13% iowait=21%) yields one "Disk I/O wait … elevated" finding and one recommendation instead of three. The duplicate "I/O contention detected" warning is gone (CPU+I/O contention still fails when load exceeds the core count), and with it the `MDOCTOR_DIAG_IO_ALONE` threshold (#294)
- `mdoctor info` shows the logical core count on the CPU row, e.g. `Apple M2, 10 cores` (`1 core` singular; `Unknown, N cores` when the brand is unknown; the brand alone when no count is available). The count comes from `sysctl hw.logicalcpu` on macOS and `nproc`, `getconf _NPROCESSORS_ONLN` or `/proc/cpuinfo` on Linux (#295)
- The `fix` command badge is `[SAFE] read-only` in `mdoctor help`, the bare-`mdoctor` table, the README and the installer's first screen (was `[MED] modifies`): `fix` only previews, printing its commands without running them. Per-target badges are unchanged (#295)
- An unknown or missing module or target prints one error line and a hint, both on stderr, with exit 1 and nothing on stdout: `Error: Unknown check module: X` (or `Unknown cleanup module`, `-m/--module requires a module name`) then `Run 'mdoctor list' to see available modules.`; `fix` prints `Error: Unknown fix target: X` (or, with no target, `Error: fix requires a target`) then `Run 'mdoctor list' to see available targets.` The multi-line "Available check modules:" dump and the "Available modules: a, b" line are gone, and `fix`'s hints moved from stdout to stderr; a bare `mdoctor fix` no longer prints its usage page (`mdoctor fix --help` still does) (#295)
- `FORCE_COLOR` now wins over `TERM=dumb` (or an unset `TERM`): a set `FORCE_COLOR` styles the output, without erase-to-eol on a dumb terminal. `NO_COLOR`, `MDOCTOR_NO_COLOR`, `--no-color` and `--json` still win over it, and `TERM=dumb` without `FORCE_COLOR` stays plain (#295)
- `check -m updates` and `check -m apt` (and the full `check`) print a `... <what>` progress note on stderr before each slow probe (`softwareupdate -l`, `apt list --upgradable`, `apt-get -s upgrade`, `apt-mark showhold`, `dpkg --audit`, the APT cache size, `apt-get -s autoremove`) when no spinner runs, so piped or redirected output no longer goes silent for seconds. Never on stdout, and never under `--json` (#293)
- CLI output polish (#300, closes #292): error-path usage hints go to stderr through a shared helper so stdout stays empty; the styled command table and the `list` tables are width-aware at 80 columns (descriptions wrap instead of being hidden) with pluralised per-table footer hints; the plain `benchmark` summary table is aligned and the styled benchmark header agrees with its risk badge; empty `diagnose` sections print "none found" lines; `diagnose --debug` emits structured per-probe debug records; `fix pacman` is gated on Arch (error and exit 1 on other platforms); a global `--debug` before the subcommand is accepted; the `history` footer counts only readable runs and reports skipped entries separately
- Linux user-test findings, display and diagnose (#287, closes #289): with color off or `TERM=dumb` the progress line is cleared before each result line; on Linux, macOS-only modules say "macOS-only" in `check`, `clean` and `fix`; `diagnose` fills in the top-processes list, names `top`/`htop` in Linux advice, shows swap in a single unit and no longer feeds the `ps` header to arithmetic; ARM CPU names come from `lscpu` plus the architecture and uptime prints as a duration; the VPN check ignores the kernel's default tunnel devices while they are down; the shell check no longer warns about a `source` line guarded by `[ -f ]`
- Linux user-test findings, benchmark/info/fix/history (#287, closes #289): `check --json` with an unknown module leaves stdout empty; `benchmark` reports a failed DNS lookup or HTTPS fetch as failed instead of a timing and its summary gains an HTTPS fetch row; `info` reads npm's version without starting node (~0.8 s down to ~0.07 s); `fix` preview wording and styled help rows are aligned, `dns` shows as skipped when no resolver exists and the `systemctl` hint appears only when `systemctl` exists; `history` rejects huge, negative and zero counts
- Linux user-test findings, installer and safety (#287, closes #289): a non-interactive `install.sh` with a custom bin dir refuses before cloning and both installer scripts work on a tty without `TERM`; `uninstall.sh` removes the bin link only when it points into the removed install, gains `--help`, rejects unknown flags, no longer reports success when nothing was installed and warns that score history is deleted; `update` on the stable channel no longer prints "Update available"/"Update complete" when the checkout is ahead of the latest tag and names the tag when HEAD is on one; a bad `DAYS_OLD_*` value exits 2; a directory containing a whitelisted path is skipped whole

## [4.0.0] - 2026-12-12

### Added
- Styled terminal output (`lib/ui.sh`, btop-inspired): on a terminal every command draws boxes, tables, meters and colored status glyphs wrapped to the width. `check` opens with a header box and ends with a health box (score meter, ok/warn/fail/info counts), a "needs attention" table and a next-steps box; `diagnose` ends with a diagnosis box; help is restyled with colored risk badges. `clean` opens with a box naming the mode (`DRY-RUN` / `FORCE`), condenses each log line to a glyph and a few words (`→ would run: …`, `→ would remove: …`, `✓ removed: …`), and ends with a per-module table (changes, failed and skipped targets) and a summary box (estimate or space freed, disk-use meter, log file); `fix` prints `→ would run:` lines between a mode box and a summary (per-target table for `fix all`); `info` shows disk and memory meters and a tools table; `list` prints one table per module type; `history` a table with a trend sparkline; `benchmark` numbered section rules and a results table; `update` a header box and status glyph lines. Errors print as `✗ error: …` when stderr is a terminal. Piped and redirected output stays plain text with no escape codes, and its content never depends on the width; `--json` is always plain
- Global `--no-color` flag (any command, before or after it) and `FORCE_COLOR=1` (styled output even when piped; `NO_COLOR` wins). `COLUMNS=N` sets the styled layout width. Outside a UTF-8 locale the boxes, meters and glyphs fall back to ASCII
- `mdoctor clean --verbose` (also `./cleanup.sh --verbose`): on a terminal, keep the full timestamped log lines instead of the condensed view. The log file and piped output always carry the full lines
- `reclaim` cleanup module (`mdoctor clean -m reclaim [--force]`, opt-in, never part of a full `clean`; `clean -i` `all` skips it) (#280): one scan of the git worktrees the `worktrees` module would remove, stopped or never-started Docker containers, and Docker images no remaining container uses. It lists each item with its size, per-category subtotals and a total. `--force` removes only listed items that a fresh scan still reports: containers first, then images, with `docker container rm` / `docker image rm` and never `-f` (by full ID; an image with more than one tag goes by its `repo:tag` references, which Docker requires). It then reports "Reclaimed (sum of removed items)" next to the df-based footer. When Docker is not installed or the daemon is down, the Docker categories are skipped with a notice and the worktrees still run. Running containers and volumes are never touched

### Changed
- **Breaking:** `mdoctor list` piped or redirected prints one tab-separated record per module with no header: `type  name  risk  category  description` (type `check`/`cleanup`/`diagnose`/`fix`, risk without brackets). Scripts that parsed the `Check Modules (N …)` headings or the `[RISK]` columns need updating
- **Breaking:** `mdoctor history` piped or redirected prints one tab-separated record per run, oldest first, with no header: `timestamp  score  trend  rating  warnings  failures` (trend `up`/`down`/`same`, `-` on the first row). "No history yet" and the score-regression warning go to stderr, so stdout holds only records
- **Breaking:** Plain (piped) check, fix and clean output marks status with `[ok]`, `[warn]`, `[FAIL]` and `[info]` instead of emoji, so grep and column alignment no longer depend on emoji widths
- CI and tooling (#285): pre-commit hooks and CI quality gates tuned (test lanes no longer wait on Lint, PR hooks run over the PR diff, only superseded PR runs are cancelled, pre-commit and kcov caches), and a new Code analysis workflow (gitleaks full-history scan, zizmor workflow audit, Semgrep on PRs); `AGENTS.md` and IDD config added
- Agent-instruction rules replaced with lint and test checks, and restated prose pruned from the agent docs (#283)
- The log-timestamp performance test times the timestamp helper alone, with a re-mirrored calibration (#275, #282)

### Fixed
- `mdoctor info` no longer prints a tool's raw error as its version: on macOS without a JDK the `/usr/bin/java` stub showed "The operation couldn't be completed. Unable to locate a Java Runtime."; it now reads `stub only (no Java runtime installed)`, and any other failing version probe reads `installed (version check failed, exit N)`
- The full `check` step counter counts check modules only (`[1/20]`), not every registered module type (`[1/41]`)


## [3.3.0] - 2026-12-09

### Added
- Cleanup coverage (#260): `dev_caches` gains a safe Docker tier — `docker builder prune -af` + `docker image prune -af` (build cache and unused images, never volumes), on for a forced clean by default, `MDOCTOR_DOCKER_SAFE_PRUNE=false` to skip — kept separate from the opt-in `docker system prune -af --volumes` (`MDOCTOR_ALLOW_DOCKER_PRUNE=true`); both are skipped when a time-capped `docker info` finds the daemon down. `dev_caches` also clears `~/.cache/uv`, `~/.cache/pre-commit` and `~/.cache/puppeteer`. `xcode` lists simulators on runtimes older than the newest one per platform that has devices with their size and removes them (`xcrun simctl delete <UDID>`) only with `MDOCTOR_ALLOW_SIMULATOR_PRUNE=true`. The dry-run log and both force pre-flight summaries show each new target with its estimated size (Docker reclaim from a time-capped `docker system df`)
- `mdoctor check -m storage` now reports `~/.cache` with its largest subfolders, `~/.ollama` and every other home dot-directory above the report floor (directories other scans already measure are skipped), Docker usage per type (images, containers, volumes, build cache) with its reclaimable size from one time-capped `docker system df`, and the subfolder behind `~/Library/Developer` one level down (e.g. `CoreSimulator/Devices`) (#259)
- `mdoctor clean --yes` (`-y`): confirms `clean --force` without a prompt, for scripts and agents on a non-tty; the flag form of `MDOCTOR_ASSUME_YES=true`, which `mdoctor --help` and `mdoctor clean --help` now document. A non-tty `--force` without either still refuses and deletes nothing (#264)
- `worktrees` cleanup module (`mdoctor clean -m worktrees [--force]`, opt-in, never part of a full `clean`): scans every git repository under the cleanup scope roots for linked worktrees and removes only the ones that are safe to delete — clean (untracked included), unlocked, no operation in progress, no submodules, HEAD reachable from a ref, only regenerable ignored files (e.g. `node_modules`, `.venv`; a `.env` keeps the worktree), and inactive for `DAYS_OLD` days (default 7). Removal is `git worktree remove` without `--force`, stale entries whose directory is gone are cleared with `git worktree prune`, and branches are always kept

### Changed
- `tests/run.sh` runs each test under bats-core's native per-test timeout (`BATS_TEST_TIMEOUT`), 420 s by default and overridable with `MDOCTOR_TEST_TIMEOUT`: a hung test fails alone as `not ok N <name> # timeout after Ns` and the rest of its file still runs. The per-file `timeout` (`MDOCTOR_TEST_FILE_TIMEOUT`, default 600 s) stays as the outer cap, and `tests/helpers/bats_timeout.bash` works around bats-core #1206 so a failing test no longer waits out the timeout (#258)
- Cleanup deletion errors are aggregated: instead of one `rm: … Permission denied` line per file, each target prints one line such as `812 file(s) not removed in <path>: permission denied (3 entries, first: <entry>)`, and each hint prints once per run. The per-file list stays in the log file, the operations log and `--debug` output. Homebrew's cache is left to `brew cleanup` when `brew` is installed, so its symlinks no longer report `SYMLINK_BLOCKED` on every run (#262)
- Storage check actions are tied to findings: each action names the finding, the command that frees it (an `mdoctor clean -m <module>` only where a module cleans it on this platform, else a manual suggestion such as `docker builder prune` or `huggingface-cli delete-cache`) and an "up to" reclaimable size, ordered largest first and capped at 8. The generic "run 'mdoctor clean'" action is gone (#265)

### Fixed
- Log timestamps follow a daylight-saving change mid-run (#256): the fork-free timestamp re-reads the UTC offset with one `date` exec whenever the clock enters a new 15-minute UTC slot, so the first log line after a DST transition shows the new local time instead of staying one hour off until restart. The `YYYY-MM-DD HH:MM:SS` format is unchanged
- `mdoctor diagnose` on macOS no longer fakes a 30% iowait to flag swap thrashing (#255): the verdict comes from the memory-pressure level and swap use, and the thrashing and swap-pressure lines read `swap=X% memory pressure=<level>` (`normal`, `elevated`, `critical`, or `unknown` when the level is unreadable) instead of an iowait figure macOS never sampled. Linux output is unchanged
- Freed-space reporting is consistent (#263): a dry-run `clean` and `clean -m <module>` now print "Estimated space that COULD be freed: ~X (pre-flight estimate…)", the same figure the `--force` pre-flight's "Estimated reclaim size" shows for the same targets, instead of a df delta that was always 0 KB. A forced run's footer reads "Actual space freed (df before/after): X (pre-flight estimate: ~Y)" in place of the misleading "Estimated space freed"
- `clean` no longer reads as aborted by one undeletable file: every module still runs, the run ends with a "Failed targets" summary (each target with its reason) and a "Skipped targets" list, and the exit code is the first failure's code instead of the last one's; the footer names every failing module. `clean -m` and `clean -i` print the same summary. The `caches` module skips (and lists) the cache of an app that is running, matched best-effort by exact process name (the entry name, the last segment of a bundle id, or the first word of a hyphenated name), e.g. `claude-cli-nodejs` while `claude` runs (#261)

## [3.2.1] - 2026-09-18

### Fixed
- `install.sh` never `rm -rf`s the install dir — a state-only `~/.mdoctor` (e.g., only `history/` from plain `mdoctor check`) is adopted in place instead of deadlocking `install.sh`/`uninstall.sh`; failed fast-forwards reseed in place and the move-aside fallback carries `history/` forward; foreign content is still refused with recovery instructions (#249, closes #250)

## [3.2.0] - 2026-09-18

### Added
- Arch-family Linux support (Omarchy, Arch, EndeavourOS, Manjaro, CachyOS): new `pacman` check/cleanup/fix modules (`checks/pacman.sh`, `cleanups/pacman.sh`, `fixes/pacman.sh`), `is_arch`/`is_omarchy` predicates in `lib/platform.sh` (with `MDOCTOR_DISTRO_LIKE` from `ID_LIKE`), installer and agent-skill support, and Arch-specific install/upgrade advice in the devtools and git_config checks (#247)
- Apple-style landing page (`site/index.html`) deployed via GitHub Pages — PAS-framework copy, light/dark Apple design tokens, copy buttons on the install command and terminal output (#245)

### Changed
- README fix-target docs now state commands print with a `[DRY RUN]` prefix and are never executed, and that `timemachine` is macOS-only (#243)

## [3.1.0] - 2026-09-16

### Added
- `mdoctor diagnose` — read-only, cross-platform performance diagnosis for CPU, memory, disk I/O, swap, zombie processes and connection pressure, with prioritized remedies and timeout-capped shared probes (#13)
- An install-and-operate `mdoctor-agent` skill with dependency checks, local/remote install modes, verification and safe-use guidance (#8)
- A centralized module registry, named threshold constants, explicit module context initialization and shared disk, preflight, help, timeout and performance-probe libraries (#184, #185, #186, #187, #190, #191, #198, #199)
- Signed release-tag verification for install and update flows, plus a tag-triggered GitHub Release workflow with version-agreement checks (#156, #164)
- Secret scanning in pre-commit and CI, Dependabot configuration and a kcov coverage lane (#133, #154, #165)

### Changed
- Cleanup and check dispatch now derive from the platform-filtered registry; the legacy `dev` cleanup was retired in favor of `dev_caches`, and command help reflects only modules available on the current platform (#184, #195, #200, #213)
- `mdoctor clean` now accepts an explicit `--dry-run`, names the selected cleanup mode and always ends with a run summary; command badges, bare invocation guidance and installer risk labels are clearer (#209, #215, #216)
- The regression suite migrated to bats-core and gained broad behavioral coverage for CLI parsing, checks, cleanups, fixes, installers, safety, JSON, cross-platform behavior and Bash 3.2 compatibility (#167–#179, #197, #234)
- Contributor, safety, deployment, development, guidebook, README and agent-facing documentation now reflect the current two-platform behavior, release gates, module inventories and configuration rules (#121, #224–#232, #236)
- CI now uses pinned actions and runner images, aligned ShellCheck gates, hardened permissions/timeouts/concurrency, hermetic release checks and sharded macOS test legs (#132, #138–#148, #238)

### Fixed
- `mdoctor clean` no longer aborts when cleanup scope configuration has no active `EXCLUDE_GLOB`; unavailable Docker daemons no longer stop later development-cache cleanup (#15)
- Deletion safety now fails closed for invalid `HOME` values and unknown roots, validates install directories, rejects unsafe symlinks by default, canonicalizes targets and requires confirmation before destructive execution (#124–#129, #150, #151)
- Check-module names are allowlisted before sourcing, string-evaluated command paths were removed, fix modules consistently honor dry-run, and platform-incompatible fixes are gated (#131, #152, #161, #162)
- Linux and Bash 3.2 behavior is more reliable, including host-command guards, correct ping timeout units, empty-array handling, Arch compatibility, platform-specific advice and valid JSON output (#7, #142, #146, #180, #181, #218)
- JSON status helpers now record checks correctly and fully escape output; numeric probes reject malformed readings and report collection failures instead of presenting misleading values (#180, #219)
- Cleanup now honors per-module staleness thresholds, safely handles size-probe failures, scans stale `node_modules` with NUL delimiters, skips caches for running browsers, reports downloads honestly and de-duplicates physical scope roots (#155, #194, #196, #221, #237)
- Benchmarking now measures real disk targets over HTTPS and refuses temporary filesystems (#212)
- History validation, state-file modes, ordered exit hooks and decimal normalization prevent malformed state, hangs and leading-zero arithmetic errors (#153, #163, #223, #242)
- CLI parsing now guards missing module arguments and rejects unknown global flags cleanly (#214, #240)
- Color initialization now honors `NO_COLOR` and terminal detection (#217)
- `fix all --dry-run` now succeeds on hosts where optional platform tools are unavailable (#235)

### Performance
- Network and daemon probes are time-capped, independent checks run in parallel, and slow command output is captured only once (#208, #210)
- Check parsing and logging use fewer subprocesses, while the spinner uses one worker per run (#205, #207, #211)
- Storage scans and force-cleanup size estimation collapse repeated traversals into shared passes with per-process caching (#201–#203)

### Security
- Installer overrides are validated without clobbering existing installs, temporary files use `mktemp`, and release/update flows verify signed tags (#157, #158, #156)
- CI dependencies are pinned and automatically maintained; workflow permissions and destructive test paths are hardened (#122, #132, #133, #143)

### Dependencies
- Updated `actions/upload-artifact` from 4.6.2 to 7.0.1 and `pre-commit-hooks` from 5.0.0 to 6.0.0 (#222, #135)

## [3.0.0] - 2026-05-05

### Added
- Linux (Debian/Ubuntu) cross-platform support:
  - Platform detection layer (`lib/platform.sh`) with OS/distro predicates and platform-aware paths
  - Linux-specific modules: `checks/apt.sh`, `cleanups/apt.sh`, `fixes/apt.sh`
  - Platform-conditional module loading throughout `doctor.sh`, `cleanup.sh`, and `mdoctor`
  - Installer support for Debian-family distros (Ubuntu, Pop!_OS, Mint, Raspbian, etc.)
- End-to-end safe mode test (`tests/test_e2e_safe_mode.sh`) — 25+ assertions across all CLI commands
- CI: Linux/Ubuntu test job, Bash 3.2 compatibility job, timeout guards
- Cross-platform test suite (trash path, module assertions adapt to platform)

### Changed
- Rebranded from "System Doctor" to **"Machine Doctor"** to reflect cross-platform scope
- `clean` preflight no longer exits silently when `du` fails (#9, #11)

### Fixed
- CI lint script compatibility with Bash 3.2 (removed `mapfile` dependency in `scripts/lint_shell.sh`)
- Test harness portability on macOS runners for temporary directories in cleanup tests
- Bash 3.2 empty-array edge cases:
  - whitelist matching in `lib/safety.sh`
  - full cleanup dispatch in `mdoctor clean`
- Pre-commit shellcheck severity aligned to match `lint_shell.sh` policy
- Executable permissions on 7 files with shebangs

## [2.1.0] - 2026-02-24

### Added
- Centralized deletion safety primitives with guarded APIs (`safe_remove`, `safe_remove_children`, `safe_find_delete`) and protection checks
- Destructive error taxonomy with actionable hints (`INVALID_TARGET`, `PROTECTED_TARGET`, `SYMLINK_BLOCKED`, `PERMISSION_DENIED`, `SIP_OR_READONLY`, `RUNTIME_FAILURE`)
- Persistent operation logging at `~/.config/mdoctor/operations.log`
- Structured `--debug` diagnostics for `check`, `clean`, and `fix`
- Cleanup whitelist support (`~/.config/mdoctor/cleanup_whitelist`)
- Custom cleanup scope config for stale `node_modules` scanning (`~/.config/mdoctor/cleanup_scope.conf`)
- Shell regression harness (`tests/run.sh`) with coverage for parsing, metadata routing, safety, dry-run semantics, and interactive cleanup
- `mdoctor update` command (stable channel) with check mode (`mdoctor update --check`)
- Interactive cleanup module selection (`mdoctor clean --interactive`)
- Dedicated safety and recovery documentation (`docs/SAFETY.md`)

### Changed
- Cleanup modules migrated to centralized safety primitives
- Force-mode cleanup now provides explicit pre-flight safety summaries
- CI expanded into lint/test/release-sanity lanes with shared local scripts for parity
- Shell lint policy standardized via `.shellcheckrc` and `scripts/lint_shell.sh`
- Installer/uninstaller gained optional env overrides for isolated CI/dev sanity runs

### Fixed
- Removed shared cleanup runner dependence on `eval`-based command execution
- Improved destructive failure reporting consistency across cleanup paths

## [2.0.0] - 2026-02-14

### Added
- 11 new check modules: battery, hardware, bluetooth, usb, security, startup, performance, storage, apps, git_config, containers — total now 20
- 4 new cleanup modules: crash_reports, ios_backups, xcode, dev_caches — total now 10
- 4 new fix targets: bluetooth, audio, wifi, timemachine — total now 9
- `mdoctor list` command with category & risk level display
- `mdoctor history` command with trend detection
- `mdoctor benchmark` command (disk, network, CPU)
- JSON output support (`--json` flag)
- Module registry with metadata (category, risk level)
- Health score history and trend tracking

## [1.1.1] - 2026-02-13

### Fixed
- Use `/System/Volumes/Data` for accurate disk usage on macOS APFS (previously reported only the read-only system snapshot, showing ~11 GB instead of actual usage)

## [1.1.0] - 2026-02-12

### Added
- Animated spinner with progress bar (`[████████░░░░░░░░] 44%`) shown while checks run
- Version string now includes short git commit hash (e.g. `1.1.0+d2d9a90`)
- Version displayed at the start of `mdoctor check` and `mdoctor clean`

### Changed
- `mdoctor version` now outputs full version with commit hash
- Banner in `mdoctor help` shows version with commit hash
- Spinner is automatically hidden when output is piped or redirected
- Status output (ok/warn/fail/info) pauses spinner to prevent garbled lines

## [1.0.0] - 2025-12-01

### Added
- Unified `mdoctor` CLI with subcommands: `check`, `clean`, `fix`, `info`, `version`, `help`
- 9 health check modules: system, disk, updates, homebrew, node, python, devtools, shell, network
- 6 cleanup modules: trash, caches, logs, downloads, browser, dev
- 5 fix targets: homebrew, dns, disk, permissions, spotlight
- One-line installer via `curl | bash`
- Uninstall script
- Dry-run mode for all cleanup operations
- Health scoring system (0-100)
- Markdown report generation
- Module-level execution (`-m` flag)
- Shared library: colors, logging, disk utilities
