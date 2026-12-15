# Keystone

@AGENTS.md

## Claude Code specifics

- The rules in AGENTS.md apply to Claude Code exactly as to any other agent.
- Use `EnterWorktree` (or `git worktree add`) for your phase; do not work in the main checkout.
- Build/test commands: `make project`, `make build`, `make run`, `scripts/check.sh`.
  `check.sh` takes about two minutes from cold; run it once before handing back.
