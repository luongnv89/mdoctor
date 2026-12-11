# Agent Environment Notes (Pre.1)

Facts about this repo an agent cannot infer from code alone. Canonical
source for the build / test / lint commands also recorded in `CLAUDE.md`.

mdoctor is pure Bash. There is no package manifest (`package.json`,
`Makefile`, `pyproject.toml`, etc.), so there is no `npm test` / `make`
equivalent. The commands below are the complete workflow.

## 1. Test: `./tests/run.sh` (hermetic suite)

The test command of record is:

```bash
./tests/run.sh
```

## 2. Lint: `scripts/lint_shell.sh` (ShellCheck installed separately)

The real lint entry point is:

```bash
./scripts/lint_shell.sh
```

ShellCheck is **not** vendored: `command -v shellcheck` fails on a
clean machine.
Install it first:

```bash
# macOS
brew install shellcheck
# Debian/Ubuntu
sudo apt install -y shellcheck
```

Current gate is `-S warning` (raised from `-S error` under Task 2.1).

## 3. Pre-commit: install the hooks

No tracked document mentioned this step before these notes (F-CI-010).
Install once per checkout:

```bash
pip install pre-commit  # or: brew install pre-commit
pre-commit install
pre-commit install --hook-type pre-push
```

## 4. Bash 3.2 compatibility floor

Target Bash is **3.2** (Apple's unupgradable 3.2.57; canonical policy in `docs/DEVELOPMENT.md`). `./scripts/check_bash32.sh`
enforces the banned Bash 4+ constructs. Conventions it does not grep:

- `globstar` (`**`)
- `[[ ... ]]` regex subtleties beyond 3.2 support; prefer `case`
- `read -i`, `read -t 0`-style newer options
- process substitution edge cases (`<( )` is OK in 3.2 but keep minimal)

Parity check (useful before CI changes):

```bash
docker run --rm -v "$PWD":/repo -w /repo bash@sha256:3a13e5da38baa575985778cd09ce8ac736d4b4dafc91a430e71271f6e5311b89 bash ./tests/run.sh
```

## 5. No `.env` surface

Grep for the `"${VAR:-default}"` pattern to find every knob; never
create or read a `.env` file.
