# AGENTS.md

## Project

mdoctor is a pure-Bash system-health tool for macOS and Debian Linux:
`mdoctor` (unified CLI) drives `doctor.sh` (audit), `cleanup.sh`
(cleanup), `checks/` + `cleanups/` + `fixes/` modules, `lib/` shared
libraries. No build step, no vendored dependencies. Invariants: dry-run
is the default for every destructive path; every deletion routes through
`lib/safety.sh` validators.

## Commands

Canonical build / test / lint commands live in `CLAUDE.md` (and the
rationale in `docs/AGENT_ENVIRONMENT.md`) — use those, not this file.

## Layout

- `mdoctor`, `doctor.sh`, `cleanup.sh`, `install.sh`, `uninstall.sh` —
  entry points (never rename; referenced by tests and docs).
- `checks/`, `cleanups/`, `fixes/` — one file per module/target.
- `docs/` — user/developer docs; `docs/AGENT_ENVIRONMENT.md` is the
  agent-runbook source of truth.

## Conventions

- **Platform branching:** every platform-specific code path gates on
  `lib/platform.sh` predicates — `is_macos`, `is_linux`, `is_debian`
  (Debian-family only). Never assume a macOS-only binary exists on Linux
  (guard with `is_macos` AND `command -v`). New modules follow the same
  shape: shared logic first, `if is_macos ... elif is_linux` arms after.
- **Adding a module:** one `register_module` line in `lib/registry.sh` (matching group and platform gate), then source and call it
  from the owning engine's `main()`; `fixes/` targets go through `cmd_fix`'s case blocks. Walkthrough: `CONTRIBUTING.md`.
- Commit style: Conventional Commits (`feat:`, `fix:`, `docs:`,
  `refactor:`, `test:`, `chore:`); feature branches off `main`.

## Constraints

- Never push to `main` except through a reviewed PR.
- Never create or read a `.env` file — env vars only.

## Done when

`./tests/run.sh` passes; `./scripts/lint_shell.sh` exits 0 (it includes
the `bash -n` sweep); `git status` shows only intended files.

## Read when needed

- Commands/quirks → `CLAUDE.md`, `docs/AGENT_ENVIRONMENT.md`
- Test/CI lanes → `docs/DEVELOPMENT.md`
- Safety model → `docs/SAFETY.md`
- Contributing flow → `CONTRIBUTING.md`

## Token Efficiency

- Never re-read files you just wrote or edited. You know the contents.
- Prefer `grep`/`glob` over full-file reads for locating code.
- Batch independent tool calls in one block; keep responses concise.
- Verify only uncertain outcomes — do not re-run green commands.
