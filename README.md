<p align="center">
  <img src="assets/logo/logo-full.svg" alt="mdoctor" width="400">
</p>

<p align="center">
  <strong>Machine Doctor -- Keep your system healthy.</strong><br>
  A comprehensive CLI to diagnose, clean, fix, and benchmark your macOS and Linux system. Pure Bash, zero dependencies.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT"></a>
  <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/platform-macOS-brightgreen.svg" alt="macOS"></a>
  <a href="https://ubuntu.com/"><img src="https://img.shields.io/badge/platform-Linux%20(Debian%2FUbuntu)-brightgreen.svg" alt="Linux"></a>
  <a href="https://www.gnu.org/software/bash/"><img src="https://img.shields.io/badge/shell-bash-green.svg" alt="Bash"></a>
</p>

## Why mdoctor?

- **Comprehensive** -- health checks across Hardware, System, and Software categories (20 on macOS / 18 on Linux; `mdoctor list` shows the live set)
- **Safe by default** -- health checks are read-only, cleanup runs in dry-run mode
- **Risk-rated** -- every operation is classified `[SAFE]` `[LOW]` `[MED]` `[HIGH]`
- **Modular** -- run everything or target a single module
- **Actionable** -- provides a health score and specific next steps to fix issues
- **Trackable** -- JSON output, historical scores with trend detection
- **Cross-platform** -- macOS, Debian-based Linux (Ubuntu, Pop!_OS, Mint, etc.) and Arch-based Linux (Omarchy, Arch, EndeavourOS, Manjaro, CachyOS)
- **Zero dependencies** -- pure Bash, uses only standard system tools

## Quick Install

Works on macOS, Debian-based Linux (Ubuntu, Pop!_OS, Mint, Raspbian, etc.) and Arch-based Linux (Omarchy, Arch, EndeavourOS, Manjaro, CachyOS):

```bash
curl -fsSL https://raw.githubusercontent.com/luongnv89/mdoctor/main/install.sh | bash
```

Or clone manually:

```bash
git clone https://github.com/luongnv89/mdoctor.git ~/.mdoctor
cd ~/.mdoctor && ./install.sh
```

> **Linux prerequisite:** `git` must be installed (`sudo apt install git` on Debian-family, `sudo pacman -S git` on Arch-family).

## Usage

```bash
mdoctor <command> [options]
```

### Commands

Every command carries a safety badge from the same risk vocabulary as the
module registry: `[SAFE]` read-only, `[LOW]`/`[MED]` modifies,
`[HIGH]` deletes. Bare `mdoctor` prints the badged table plus a
recommended first command.

| Command | Badge | Description |
|---------|-------|-------------|
| `mdoctor check` | `[SAFE]` | Run full system health audit (20 checks on macOS / 18 on Linux, read-only) |
| `mdoctor check --json` | `[SAFE]` | JSON output for automation |
| `mdoctor clean` | `[HIGH]` | Run system cleanup (dry-run by default, 14 on macOS / 13 on Linux) |
| `mdoctor fix <target>` | `[SAFE]` | Preview common fixes (dry-run only, 9 on macOS / 2 on Linux) |
| `mdoctor diagnose` | `[SAFE]` | Run active performance diagnosis (read-only — prints remedies, never runs them) |
| `mdoctor info` | `[SAFE]` | Show system information summary |
| `mdoctor list` | `[SAFE]` | List all modules with category & risk level |
| `mdoctor history` | `[SAFE]` | View health score trends over time |
| `mdoctor benchmark` | `[LOW]` | Run disk, network, CPU speed tests |
| `mdoctor update` | `[MED]` | Update to latest stable release |
| `mdoctor version` | `[SAFE]` | Show version |
| `mdoctor help` | `[SAFE]` | Show help |

### Global Options

Flags shared across commands (command-specific options live under each
command's heading and in `mdoctor <command> --help`):

| Option | Accepted by | Description |
|--------|-------------|-------------|
| `--debug` | `check`, `clean`, `fix`, `diagnose`, `update` | Enable structured debug diagnostics on stderr — sets `MDOCTOR_DEBUG=true` for the run; `diagnose` emits one `[DEBUG] probe=<name> source=… duration_s=… rc=…` record per probe, plus per-probe `sampled=…`/`threshold=…` records |
| `-h`, `--help` | every command | Print that command's usage (`mdoctor help <command>` prints the same page) |
| `--no-color` | every command | Disable colored output for this run (same as `NO_COLOR=1`) |

#### Terminal output

On a terminal, mdoctor draws boxes, tables, meters and colored status
glyphs, wrapped to the terminal width. Piped or redirected output stays
plain text with no escape codes, and its content never depends on the
width; `list` and `history` print one tab-separated record per line.
`--json` output is always plain.

| Variable | Effect |
|----------|--------|
| `NO_COLOR`, `MDOCTOR_NO_COLOR` | Any non-empty value drops every color; the layout stays (same as `--no-color`) |
| `FORCE_COLOR=1` | Styled output even when piped or `TERM=dumb` (`NO_COLOR` still wins) |
| `COLUMNS=N` | Layout width for styled output (default: the terminal width) |

Outside a UTF-8 locale the boxes, meters and glyphs use ASCII.

`MDOCTOR_DEBUG` is also an environment variable — the two forms are
equivalent (the flag exists for one-off runs, the variable for scripts):

```bash
mdoctor check --debug             # flag form
MDOCTOR_DEBUG=true mdoctor check  # environment form (same effect)
```

The version has three equivalent spellings:

```bash
mdoctor version
mdoctor -v
mdoctor --version
```

The update channel selects what `mdoctor update` tracks:

```bash
mdoctor update --channel stable   # newest verified vX.Y.Z release tag (default)
mdoctor update --channel main     # track the main branch head
```

`MDOCTOR_CHANNEL` sets the default channel when `--channel` is not
passed; `install.sh --channel` picks it at install time. Install-time
variables (install dir, symlink location, channel, and more) are
tabulated in [Deployment → Installer Environment Variables](docs/DEPLOYMENT.md#installer-environment-variables).

### Health Check

Run a full system audit (read-only, changes nothing):

```bash
mdoctor check
```

Check a specific module only:

```bash
mdoctor check -m battery
mdoctor check -m security
mdoctor check -m performance
```

Output as JSON for automation:

```bash
mdoctor check --json | python3 -m json.tool
```

#### Check Modules (all `[SAFE]` — read-only)

| Category | macOS | Linux (Debian / Arch) |
|----------|-------|----------------|
| **Hardware** | `battery`, `hardware`, `bluetooth`, `usb` | `battery`, `hardware` |
| **System** | `system`, `disk`, `updates`, `security`, `startup`, `network`, `performance`, `storage` | `system`, `disk`, `updates`, `security`, `startup`, `network`, `performance`, `storage` |
| **Software** | `homebrew`, `node`, `python`, `devtools`, `shell`, `apps`, `git_config`, `containers` | `node`, `python`, `devtools`, `shell`, `apps`, `git_config`, `containers`, `apt` (Debian) / `pacman` (Arch) |

The health check:
- Scores your system 0-100
- Reports warnings and failures
- Generates a markdown report in `/tmp/`
- Saves score history for trend tracking
- Provides actionable next steps

### Cleanup

Dry-run mode (shows what would be deleted, nothing removed):

> Safety model and recovery guidance: see [`docs/SAFETY.md`](docs/SAFETY.md).

```bash
mdoctor clean
mdoctor clean --dry-run   # explicit form of the default (same as no flag)
```

Force mode (actually deletes):

```bash
mdoctor clean --force
```

`--dry-run` and `--force` cannot be combined (either order exits 1), and
`-m` takes one module per run; use `-i` to pick several.

Force mode prints a pre-flight summary of touched targets, then asks
`Proceed with deletion? [y/N]` — only an explicit `y` proceeds; `n` or
Enter cancels ("Cancelled: nothing was deleted.", exit 0). For
non-interactive runs, `mdoctor clean --force --yes` (or `-y`, or the
equivalent `MDOCTOR_ASSUME_YES=true`) skips the prompt; with it there is
no confirmation and `--force` deletes immediately after the summary.
`--yes` without `--force` changes nothing: the run stays dry-run. With
`--interactive`, the module menu is still read from stdin. Piping from a
non-tty without `--yes` or that variable refuses outright. The summary
itself is informational, not an approval step.

A full `mdoctor clean` runs every registered cleanup module:
a step list of 14 on macOS / 13 on Linux. With `--force` that includes:

- `worktrees`: removes the git worktrees that are safe to delete (clean,
  unlocked, inactive for 7 days). Branches are kept, and anything in
  doubt is kept. Protect one with the cleanup whitelist or `git worktree lock`.
- `reclaim`: removes stopped Docker containers and unused images.
  `MDOCTOR_DOCKER_SAFE_PRUNE=false` leaves them alone.
- `build_artifacts`: removes project build output (Rust and Maven `target`,
  SwiftPM `.build`, Flutter and Gradle `build`, `.dart_tool`, `.next`) that
  git ignores and nothing has touched for 7 days. The next build recreates it.
- `agent_scratch`: removes Claude Code scratch directories (`/tmp/claude-<uid>`)
  idle for 3 days, unless a checkout in one has uncommitted or unpushed work.
- `large_items`: only lists AI models, simulators, emulators, Docker volumes and
  big tool caches. It deletes the ones you name, with `-m large_items --items`.
- `downloads`: only lists large files, never deletes.

Run a single module with `mdoctor clean -m <name>`, or pick several with
`mdoctor clean --interactive`.

The run ends with a summary of the modules cleaned, with their change
counts. Every failed operation follows, with its reason and a suggested
manual fix:

```text
Modules with failures (1 of 10, fixes listed below):
  - apt: nothing changed, 1 failed
Failed targets (1):
  - sudo apt-get clean — COMMAND_FAILED: exit 100
    Fix: wait for any other apt/dpkg to finish, repair an interrupted one (sudo dpkg --configure -a), then run: sudo apt-get clean
```

On a terminal, a cleanup run opens with a box that names the mode
(`DRY-RUN` or `FORCE`), condenses each log line to a status glyph and a
few words (`→ would run: brew cleanup -s`), and ends with a per-module
table (changes, failed and skipped targets) and a summary box (estimate
or space freed, disk use, log file). `--verbose` keeps the full
timestamped log lines instead. The log file and piped output always carry
the full lines.

```bash
mdoctor clean --verbose
```

Clean a specific target only:

```bash
mdoctor clean -m trash
mdoctor clean -m crash_reports --force
mdoctor clean -m xcode
mdoctor clean -m worktrees           # scan git worktrees, list the safe-to-delete ones
mdoctor clean -m worktrees --force   # remove them (git worktree remove; branches kept)
mdoctor clean -m reclaim             # list safe worktrees, stopped containers, unused images + sizes
mdoctor clean -m reclaim --force     # remove only the listed items, then report the total
mdoctor clean -m build_artifacts     # idle project build output, with the reason for each one kept
mdoctor clean -m large_items         # AI models, simulators, emulators, volumes: size + key of each
mdoctor clean -m large_items --items ollama:qwen3:14b,avd:pixel --force   # delete those two
```

Interactive cleanup selection:

```bash
mdoctor clean --interactive
mdoctor clean --interactive --force
```

#### Cleanup Modules (risk-rated by blast radius)

| Category | macOS | Linux (Debian / Arch) |
|----------|-------|----------------|
| **System** | `trash` [MED], `caches` [LOW], `logs` [MED], `downloads` [SAFE] (report-only), `crash_reports` [MED], `ios_backups` [HIGH] | `trash` [MED], `caches` [LOW], `logs` [MED], `downloads` [SAFE] (report-only), `crash_reports` [MED], `apt` [MED] (Debian) / `pacman` [MED] (Arch) |
| **Software** | `browser` [LOW], `xcode` [MED], `dev_caches` [MED], `worktrees` [MED], `reclaim` [MED], `build_artifacts` [MED], `agent_scratch` [MED], `large_items` [HIGH] (lists; deletes only what you name) | `browser` [LOW], `dev_caches` [MED], `worktrees` [MED], `reclaim` [MED], `build_artifacts` [MED], `agent_scratch` [MED], `large_items` [HIGH] (lists; deletes only what you name) |

### Fix

Preview common fixes for system issues (dry-run only: each command is
printed with a `[DRY RUN]` prefix and never executed — there is
currently no `--force` flag to apply a fix from the CLI):

**macOS:**

```bash
mdoctor fix homebrew       # [LOW]  Update & fix Homebrew
mdoctor fix dns            # [LOW]  Flush DNS cache
mdoctor fix disk           # [LOW]  Free disk space
mdoctor fix bluetooth      # [LOW]  Reset Bluetooth module
mdoctor fix audio          # [LOW]  Restart Core Audio
mdoctor fix wifi           # [LOW]  Renew DHCP, flush DNS, cycle Wi-Fi
mdoctor fix permissions    # [MED]  Reset file permissions
mdoctor fix spotlight      # [MED]  Rebuild Spotlight index
mdoctor fix timemachine    # [MED]  Verify Time Machine backup (standalone only — excluded from `fix all`)
mdoctor fix all            # Run all fixes except timemachine
```

**Linux (Debian):**

```bash
mdoctor fix dns            # [LOW]  Flush DNS cache (systemd-resolved)
mdoctor fix apt            # [LOW]  Fix APT packages (update, upgrade, autoremove)
mdoctor fix all            # Run all fixes
```

**Linux (Arch / Omarchy):**

```bash
mdoctor fix dns            # [LOW]  Flush DNS cache (systemd-resolved)
mdoctor fix pacman         # [LOW]  Fix pacman packages (keyring refresh, full upgrade)
mdoctor fix all            # Run all fixes
```

On a terminal, each command a fix would run prints as
`→ would run: <command>`, and `fix all` ends with a per-target count;
piped output keeps the `[DRY RUN] <command>` log lines.

### Diagnose

When the machine feels slow, run an active performance diagnosis
(`[SAFE]`, read-only — it prints remedies, never runs them):

```bash
mdoctor diagnose
mdoctor diagnose --debug   # structured per-probe [DEBUG] records on stderr
```

Probes CPU load and top consumers, memory usage and pressure, disk I/O
wait and usage hotspots, swap usage and thrashing, zombie processes,
file-descriptor limits and open connections, then correlates the
signals into a prioritized remedy list (critical first).

### History & Trends

View health score history with trend arrows:

```bash
mdoctor history
```

Shows recent scores, detects regressions ("Score dropped from 92 to 64 since last run").
On a terminal it is a table with a trend sparkline. Piped, each run is one
tab-separated record, oldest first, with no header:
`timestamp  score  trend  rating  warnings  failures` (trend is `up`,
`down`, `same` or `-` for the first row). Notes such as the regression
warning go to stderr, so stdout holds only records:

```bash
mdoctor history 30 | awk -F'\t' '{print $1, $2}'   # timestamp and score
```

### Benchmark

Run disk I/O, network, and CPU benchmarks:

```bash
mdoctor benchmark
```

Tests include:
- Disk write/read speed (256 MB test file staged in the per-user cache
  dir — never `/tmp`, which is tmpfs/RAM on most Linux installs; the run
  is skipped rather than misreported when the target filesystem is
  RAM-backed or `dd` cannot flush to media, the write flushes via
  `conv=fdatasync`, and the read pass uses `iflag=direct` — or is
  skipped when no page-cache bypass is available)
- DNS resolution latency
- HTTPS fetch time
- CPU gzip compression (10 MB)

Both network probes use one configurable host — `MDOCTOR_BENCH_HOST`
(default `example.com`, fetched over HTTPS only). `MDOCTOR_BENCH_DIR`
overrides where the disk test file is staged (must be an existing
writable directory outside the protected system paths).

### System Info

Quick system overview:

```bash
mdoctor info
```

Shows: OS version, architecture, memory, disk, CPU, uptime, and installed dev tools.

### Module List

Show all available modules with categories and risk levels:

```bash
mdoctor list
```

On a terminal: one table per module type. Piped: one tab-separated record
per module, no header — `type  name  risk  category  description`, with
type `check`, `cleanup`, `diagnose` or `fix` and risk `SAFE`, `LOW`,
`MED` or `HIGH`:

```bash
mdoctor list | awk -F'\t' '$1 == "cleanup" {print $2, $3}'   # cleanup modules and risk
```

### Update

Check whether a stable update is available:

```bash
mdoctor update --check
```

Apply the latest stable update:

```bash
mdoctor update
```

## Risk Levels

| Level | Badge | Meaning | Examples |
|-------|-------|---------|---------|
| **Safe** | `[SAFE]` | Read-only, no system modifications | All check modules |
| **Low** | `[LOW]` | Easily reversible, minimal impact | Clearing caches, flushing DNS |
| **Medium** | `[MED]` | May require manual reversal | Resetting permissions, rebuilding indexes |
| **High** | `[HIGH]` | Destructive or hard to reverse | Deleting backups, resetting SMC |

## Configuration

Override cleanup age thresholds (per-module defaults: 3 for agent_scratch, 7 for logs/downloads/worktrees/build_artifacts, 30 for crash_reports/xcode, 90 for ios_backups):

```bash
DAYS_OLD_OVERRIDE=14 mdoctor clean --force
DAYS_OLD_NODE_MODULES=60 mdoctor clean --force   # stale node_modules in dev_caches (default 30)
```

Cleanup whitelist path override:

```bash
MDOCTOR_CLEANUP_WHITELIST_FILE="$HOME/.config/mdoctor/cleanup_whitelist" mdoctor clean
```

Cleanup scope path override (dev_caches stale `node_modules` scan, the `worktrees` repo scan and the `build_artifacts` project scan):

```bash
MDOCTOR_CLEANUP_SCOPE_FILE="$HOME/.config/mdoctor/cleanup_scope.conf" mdoctor clean -m dev_caches
```

Docker and simulator tiers (`dev_caches` / `xcode`):

```bash
MDOCTOR_DOCKER_SAFE_PRUNE=false mdoctor clean -m dev_caches --force    # skip docker builder/image prune (on by default, never volumes)
MDOCTOR_DOCKER_SAFE_PRUNE=false mdoctor clean --force                  # full clean: also keep stopped containers and unused images (reclaim)
MDOCTOR_ALLOW_DOCKER_PRUNE=true mdoctor clean -m dev_caches --force    # also docker system prune -af --volumes (deletes named volumes)
MDOCTOR_ALLOW_SIMULATOR_PRUNE=true mdoctor clean -m xcode --force      # remove simulators on older runtimes (listed only by default)
```

Update remote/branch override (advanced use):

```bash
MDOCTOR_UPDATE_REMOTE=origin MDOCTOR_UPDATE_BRANCH=main mdoctor update --check
```

Runtime diagnostics and the update channel (`MDOCTOR_DEBUG`,
`MDOCTOR_CHANNEL`) are covered under
[Global Options](#global-options). Install-time variables
(`MDOCTOR_INSTALL_DIR`, `MDOCTOR_BIN_DIR`, `MDOCTOR_BINARY_NAME`, and
the rest of the installer/uninstaller surface) are tabulated in
[Deployment → Installer Environment Variables](docs/DEPLOYMENT.md#installer-environment-variables).

## Project Structure

```
mdoctor/
├── mdoctor              # Unified CLI entry point
├── install.sh           # One-line installer
├── uninstall.sh         # Uninstaller
├── doctor.sh            # Health check engine (20 on macOS / 18 on Linux)
├── cleanup.sh           # Cleanup engine (cleanup modules: 14 on macOS / 13 on Linux)
├── lib/                 # Shared libraries (22 files)
│   ├── platform.sh      # OS/distro detection (macOS, Debian, Arch/Omarchy, etc.)
│   ├── constants.sh     # Named thresholds/timeouts + truthy predicate
│   ├── context.sh       # Module context contract (shared globals)
│   ├── common.sh        # Colors, icons, UI helpers, progress spinner
│   ├── logging.sh       # Logging + operation session records
│   ├── disk.sh          # Disk utilities
│   ├── metadata.sh      # Module registry primitives (categories, risk levels)
│   ├── registry.sh      # Module declarations (single source of truth)
│   ├── json.sh          # Pure-Bash JSON output support
│   ├── history.sh       # Health score history & trends
│   ├── benchmark.sh     # System benchmark tests
│   ├── perf_probes.sh   # Timeout-capped performance samplers
│   ├── preflight.sh     # Pre-flight size estimators
│   ├── timeout.sh       # Portable command time-capping
│   ├── help.sh          # usage_* renderers + shared flag parser
│   ├── safety.sh        # Deletion safety primitives + whitelist policy
│   ├── cleanup_scope.sh # Dev cache scope include/exclude config
│   ├── space_scan.sh    # Shared scan: idle build output and agent scratch
│   ├── clean_common.sh  # Single-module + interactive cleanup helpers
│   ├── ui.sh            # Terminal style engine: output modes, theme, boxes, tables, meters
│   ├── check_view.sh    # Styled check report (header, health box, attention table)
│   └── clean_view.sh    # Styled clean/fix runs (mode box, per-module counts, summary box)
├── checks/              # Health check modules (23 files)
│   ├── battery.sh       # Battery health & cycle count
│   ├── hardware.sh      # CPU, RAM, thermals
│   ├── bluetooth.sh     # Bluetooth status (macOS)
│   ├── usb.sh           # USB device audit (macOS)
│   ├── system.sh        # OS, memory, load average
│   ├── disk.sh          # Disk usage
│   ├── updates.sh       # System updates (macOS + APT/pacman)
│   ├── security.sh      # Firewall, encryption, security settings
│   ├── startup.sh       # Startup services & agents
│   ├── network.sh       # Connectivity, DNS, Wi-Fi signal
│   ├── performance.sh   # Memory pressure, CPU, processes
│   ├── storage.sh       # Large files & storage analysis
│   ├── diagnose_performance.sh # Active performance diagnosis
│   ├── homebrew.sh      # Homebrew checks (macOS)
│   ├── node.sh          # Node.js & npm
│   ├── python.sh        # Python & pip
│   ├── devtools.sh      # Developer tools, Git, Docker
│   ├── shell.sh         # Shell config syntax
│   ├── apps.sh          # Crash reports, app health
│   ├── git_config.sh    # Git & SSH config
│   ├── containers.sh    # Docker & containers
│   ├── apt.sh           # APT package manager health (Debian Linux)
│   └── pacman.sh        # pacman package manager health (Arch Linux)
├── cleanups/            # Cleanup modules (16 files)
│   ├── trash.sh         # Trash cleanup
│   ├── caches.sh        # User caches
│   ├── logs.sh          # Old logs
│   ├── downloads.sh     # Large files in Downloads (report-only)
│   ├── browser.sh       # Browser caches
│   ├── crash_reports.sh # Old crash/diagnostic reports
│   ├── ios_backups.sh   # Old iOS device backups (macOS)
│   ├── xcode.sh         # Xcode DerivedData, archives, simulators (macOS)
│   ├── dev_caches.sh    # Developer dependency & package caches
│   ├── worktrees.sh     # Git worktrees safe to delete
│   ├── reclaim.sh       # Worktrees + stopped containers + unused images
│   ├── build_artifacts.sh # Idle project build output
│   ├── agent_scratch.sh # Idle Claude Code scratch directories
│   ├── large_items.sh   # AI models, simulators, emulators, volumes (you choose)
│   ├── apt.sh           # APT package cache cleanup + autoremove (Debian Linux)
│   └── pacman.sh        # pacman package cache cleanup (Arch Linux)
├── fixes/               # Fix modules (11 files)
│   ├── homebrew.sh      # Homebrew update & repair (macOS)
│   ├── dns.sh           # Flush DNS cache
│   ├── disk.sh          # Free disk space (macOS)
│   ├── permissions.sh   # Reset permissions (macOS)
│   ├── spotlight.sh     # Rebuild Spotlight index (macOS)
│   ├── bluetooth.sh     # Reset Bluetooth (macOS)
│   ├── audio.sh         # Restart Core Audio (macOS)
│   ├── wifi.sh          # Fix Wi-Fi connection (macOS)
│   ├── timemachine.sh   # Time Machine repair (macOS)
│   ├── apt.sh           # Fix APT packages (Debian Linux)
│   └── pacman.sh        # Fix pacman packages (Arch Linux)
├── scripts/             # Repo scripts (4 files)
│   ├── lint_shell.sh    # Shared ShellCheck policy entrypoint (local + CI)
│   ├── check_bash32.sh  # Bash 3.2 banned-construct scanner
│   ├── check_version.sh # Version consistency check
│   └── base-hook-gate.py # CI: re-runs the base branch's hooks when a PR changes them
├── tests/
│   ├── run.sh            # bats-core delegation, filter, JUnit, per-test timeout, per-file watchdog
│   ├── helpers/          # assert.bash, bats_timeout.bash, fixture.bash, fixes_lane.bash, PATH stubs (bin/, bin-macos/)
│   └── test_*.bats       # Regression coverage for parsing/safety/cleanup behavior
├── openspec/            # Task-scoped change artifacts and archived specs
└── docs/                # Documentation (8 files)
    ├── GUIDEBOOK.md
    ├── ARCHITECTURE.md
    ├── DEVELOPMENT.md
    ├── AGENT_ENVIRONMENT.md
    ├── DEPLOYMENT.md
    ├── SAFETY.md
    ├── LINUX_DEBIAN_PLAN.md
    └── CHANGELOG.md
```

## Documentation

All project documents — `docs/` holds the guides, the repo root holds the
project documents:

- [Guidebook](docs/GUIDEBOOK.md) -- Quick problem → command lookup
- [Architecture](docs/ARCHITECTURE.md) -- System design and component overview
- [Development](docs/DEVELOPMENT.md) -- Local setup and debugging guide
- [Agent Environment](docs/AGENT_ENVIRONMENT.md) -- Agent runbook: environment quirks, Bash 3.2 floor
- [Deployment](docs/DEPLOYMENT.md) -- Distribution and release process
- [Safety & Recovery](docs/SAFETY.md) -- Cleanup safety model, recovery playbook, known limitations
- [Linux Debian Plan](docs/LINUX_DEBIAN_PLAN.md) -- completed plan; Debian-based Linux support shipped in v3.0.0
- [Changelog](docs/CHANGELOG.md) -- Version history
- [Contributing](CONTRIBUTING.md) -- How to contribute
- [Security](SECURITY.md) -- Vulnerability reporting
- [Code of Conduct](CODE_OF_CONDUCT.md) -- Community standards
- [Release Notes](RELEASE_NOTES.md) -- Pointer to the authoritative changelog (docs/CHANGELOG.md) and GitHub Releases
- [Agents](AGENTS.md) -- Agent-facing project rules and conventions
- [Claude](CLAUDE.md) -- Claude-specific commands (includes AGENTS.md)
- [Code Review](CODE_REVIEW.md) -- Latest code-review artifact
- [Modernization Plan](MODERNIZATION_PLAN.md) -- Tasked improvement plan
- [Modernization Report](MODERNIZATION_REPORT.md) -- Plan execution report
- [README](README.md) -- This file

## Contributing

Contributions are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on:
- Adding new health check modules
- Adding new cleanup modules
- Commit conventions and PR process

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/luongnv89/mdoctor/main/uninstall.sh | bash
```

Or manually:

```bash
rm -f /usr/local/bin/mdoctor
rm -rf ~/.mdoctor
```

Installed with a custom prefix or binary name? Point the uninstaller at
the same locations — it removes exactly `MDOCTOR_INSTALL_DIR` and
`MDOCTOR_BIN_LINK`, so the defaults remove nothing when the install was
customized:

```bash
MDOCTOR_INSTALL_DIR=/opt/mdoctor MDOCTOR_BIN_LINK="$HOME/.local/bin/mdoctor" ./uninstall.sh
```

The full override surface is tabulated in
[Deployment → Installer Environment Variables](docs/DEPLOYMENT.md#installer-environment-variables).

## License

[MIT](LICENSE) -- Use freely.
