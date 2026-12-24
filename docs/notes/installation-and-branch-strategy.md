# Installation and machine branches

**Open question**

When an enabled skill disappears after a merge, how can `install.sh` distinguish upstream retirement from an incomplete checkout?

## Current behavior

At [d839c6a](https://github.com/spnutz/agentkit/tree/d839c6a907673b4fb50aeb99900aa7a05d13a4fd), `skills/` offers `agentkit-handoff` and `agentkit-resume`. The registry (`config/skills.conf`) selects neither by default. `install.sh` calls `scripts/common.sh` to check managed files against `~/.agentkit/manifest.tsv`. Its `v3` identifies the schema. Branch and commit record the source.

Switching branches leaves installed snapshots unchanged. Worktrees sharing HOME write to the same destinations, while [project handoffs](../../README.md#project-handoffs) stay local to each worktree and branch.

## Proposed workflow

No AgentKit `machine/*` branches were visible during review. These examples use `machine/p-mac`.

- Branch from updated `origin/main` and open a PR to `main`. To share a local experiment, transfer only relevant commits or hunks. Check dependencies, private paths and company data. Keep machine settings out of the PR.
- Keep selections on the machine branch. Check local edits, fetch and merge `origin/main`, then review the registry. Preview with `./install.sh --dry-run`, select and confirm with `./install.sh`, then run `./scripts/doctor.sh`. [Non-interactive installs](../../README.md#operate) apply the registry without prompting.
- Check dependencies before picking a fix. Merging an older tag cannot downgrade a branch. Release tags, `VERSION`, profiles, `update.sh` and `agentkit-promote` remain proposals.

## Installer audit

Line numbers refer to the reviewed commit. Recheck HEAD before acting. All nine scripts passed syntax checks. Evidence includes code review and in-memory simulations on Linux/Bash 5.2. Full macOS tests and client loading remain unverified.

| ID | Finding | Evidence |
|---|---|---|
| H1 | Missing `skills/` can prompt removal of all skills and clear the registry on confirmation. Two skills yielded four deletes and two updates. A missing selected skill inside an existing directory stops discovery. | `scripts/interactive.sh:65–76,104–117,193–203` |
| H2 | A simulated stat failure after rename left the latest write outside the rollback count. | `scripts/common.sh:196–205,242–255` |
| H3 | Reloading the registry after selection can overwrite intervening edits. Recheck branch, revision, registry and sources before writing. | `scripts/common.sh:483–507,545–550` |
| M1–M3 | With a reverse-ordered registry, switching modes rewrites the manifest. Automated branch switches only warn. Selection changes discard comments. | `scripts/common.sh:302–353,535–550`, `scripts/interactive.sh:41–63,262–270` |
| M4–M6 | Doctor can miss lost execute bits and branch drift. Rollback tests count retained backups. Standalone `! grep` under `set -e` can mask failures. Git errors can look like clean or unborn states. | `scripts/common.sh:60–65,483–487,526–537`, `tests/interactive.sh:30–33,135,187–221` |
| L1–L4 | Bound menu numbers, tighten front matter validation, split responsibilities in `common.sh` and isolate test fixtures from machine selections. | `scripts/interactive.sh:238–254`, `scripts/common.sh:271–284`, `tests/interactive.sh:20` |

## Next steps

Decide what evidence allows removal in both modes. Cover additions, updates, retirement, explicit deselection and unreadable sources. Test H1–H3 in an isolated macOS HOME with Bash 3.2. Repeating identical selections across modes should produce zero writes.

## References from tnptop/ccsetup

- [Branch policy](https://github.com/tnptop/ccsetup#machine-branches) and merges into [thanapbh](https://github.com/tnptop/ccsetup/commit/dac1653cee6b155054d61b0b0b44c6d74eecab13) and [tnptop](https://github.com/tnptop/ccsetup/commit/fe77fbc45c595066203ef6de1884f852055d0528).
- [Shared feature](https://github.com/tnptop/ccsetup/pull/31) and [selected machine changes](https://github.com/tnptop/ccsetup/pull/17). [Promote](https://github.com/tnptop/ccsetup/blob/main/claude/skills/promote-to-shared/SKILL.md) copies selected HOME files into a checkout. AgentKit's installed `AGENTS.md` combines multiple sources and may include private text.
- [Skill update](https://github.com/tnptop/ccsetup/pull/23) and [pruning](https://github.com/tnptop/ccsetup/pull/24) use old and new locks plus source absence before backing up removed skills. AgentKit's registry records local choices, so deselection alone cannot establish upstream retirement.
