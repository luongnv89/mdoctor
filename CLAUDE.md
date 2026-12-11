# CLAUDE.md

@AGENTS.md

Claude-specific project context for mdoctor (pure-Bash macOS/Linux
system-health tool). Full agent-environment rationale lives in
`docs/AGENT_ENVIRONMENT.md`; this file keeps the commands Claude needs
every session.

## Test

Command of record: `./tests/run.sh` (every file must pass).

## Lint

```bash
./scripts/lint_shell.sh
```

ShellCheck is not vendored — install first (`brew install shellcheck` on
macOS, `sudo apt install -y shellcheck` on Debian/Ubuntu).

Also run once per checkout: `pre-commit install` (plus
`pre-commit install --hook-type pre-push`).

## Bash 3.2 floor

Target Bash is **3.2** (macOS system Bash; deliberate — policy in `docs/DEVELOPMENT.md`). `./scripts/check_bash32.sh`
enforces it; also avoid `globstar` (`**`) and newer `read` options, which it does not grep.
