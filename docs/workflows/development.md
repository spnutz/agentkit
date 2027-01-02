# AgentKit Development Workflow

This document captures the working conventions, safety rules, and verification practices for developing AgentKit.

## Core Principles

- **Source of truth:** Follow [docs/product-spec.md](../product-spec.md), active milestone plans under `docs/plans/`, and the live source code and test suites.
- **Skill registry principle — standardize at import, validate at installation:**
  - Curated skills are normalized to AgentKit's supported front matter, invocation policy, and bundle conventions when imported into `skills/`.
  - At installation and update time, the installer validates every selected and managed skill deterministically and fails closed on invalid metadata, unsafe paths, or ownership conflicts instead of mutating or guessing source intent.
- **Runtime constraints:** Target macOS system utilities and Bash 3.2 (`/bin/bash`). Avoid external runtimes, daemons, or unnecessary dependencies.
- **Data and environment isolation:** Never test against the user's real `HOME` or installed `~/.agentkit`, `~/.codex`, `~/.gemini`, `~/.agents`, or `~/.claude` directories. Use disposable `/private/tmp` fixtures with `env -i` and isolated Git repositories.

## Branching and Commits

- Keep `main` clean with no skills enabled in `config/skills.conf`.
- Develop milestone work on a dedicated feature or integration branch from `main` (never commit or push directly to `main`, and never force-push).
- Structure work as logically scoped, verifiable commits—one per roadmap work item or cohesive change—so history remains reviewable and resumable.
- Update milestone progress logs under `docs/progress/` after each completed work item with commit SHAs, test evidence, key decisions, blockers, and the next action so a fresh session can resume safely.

## Work Item Execution Loop

1. Inspect the current implementation and roadmap acceptance criteria.
2. Design focused changes that fit existing scripts without introducing unrelated abstractions.
3. Implement the scoped change while preserving backward compatibility, unmanaged files, and read-only guarantees for dry-run and doctor.
4. Add or extend regression tests covering happy paths, edge cases, and injected failures.
5. Run syntax checks (`bash -n`) and all relevant test suites on macOS Bash 3.2.
6. Review diffs against acceptance criteria and fix any gaps.
7. Update `docs/progress/<milestone>.md` with decisions, evidence, and risks, then commit.

## Test Suites

Run from the repository root (each script isolates itself under `/private/tmp` with `env -i`):

```bash
for file in install.sh uninstall.sh scripts/*.sh tests/helpers.bash tests/*.sh; do
    /bin/bash -n "$file" || exit 1
done
./tests/safety.sh
./tests/smoke.sh
./tests/interactive.sh
./tests/handoff.sh
./tests/bundle.sh
./tests/three-agent.sh
```

## Language Conventions

- Keep code, scripts, comments, technical documentation, commit messages, and pull requests in English.
- Communicate with the user in Thai unless instructed otherwise.
