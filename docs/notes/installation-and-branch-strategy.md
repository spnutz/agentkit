# Installation and machine branches

**Resolved M1 design question**

When an enabled skill disappears after a merge, how does `install.sh` distinguish upstream retirement from an incomplete checkout?

- M1 validates discovery before planning removals: missing/unreadable `skills/`, missing selected skills, or damaged installed skill sources block installation even with `--allow-prune`.
- An available skill explicitly deselected in the interactive menu or `config/skills.conf` follows normal verified removal rules.
- Installed skills absent from both the registry and checkout, and previously managed bundle resources missing from a selected skill, are reported as **prune candidates** and require separate default-No interactive confirmation or `--non-interactive --allow-prune`.
- Switching the installed branch requires separate interactive confirmation or `--non-interactive --allow-branch-switch`. When both conditions apply, both flags are required.

## Current behavior

`skills/` provides complete skill bundles (`SKILL.md` plus optional recursive `scripts/`, `references/`, and `assets/`). `config/skills.conf` controls per-machine skill selection (empty by default on `main`), and `config/skill-policies.conf` controls per-skill invocation policies (`manual` default, `native` opt-in, with `agentkit-handoff` and `agentkit-resume` protected as `manual`).

`install.sh` calls `scripts/common.sh` to manage snapshots and `AGENTS.md` blocks tracked in `~/.agentkit/manifest.tsv` using **Manifest v4** (checksummed 7-column TSV with per-file modes and validated paths; v2 and v3 manifests upgrade transactionally to v4).

Switching branches in Git leaves installed snapshots unchanged until explicitly installed. Worktrees sharing `HOME` write to the same destinations, while [project handoffs](../../README.md#project-handoffs) stay local to each worktree and branch.

## Machine branch workflow

- Branch from updated `origin/main` and open a PR to `main`. Keep machine-specific selections out of PRs to `main`.
- Keep machine selections on a machine branch (for example `machine/p-mac`). Check local edits, fetch and merge `origin/main`, review `config/skills.conf` and `config/skill-policies.conf`, preview with `./install.sh --dry-run`, apply interactively with `./install.sh` (or `./install.sh --non-interactive` with explicit authorization flags when switching branches or pruning), and verify with `./scripts/doctor.sh`.
- Older v2/v3 installers cannot read Manifest v4. Merge updated installer scripts onto machine branches before upgrading.

## Installer audit status (resolved in M1)

All findings from the initial `d839c6a` audit have been addressed and verified on macOS Bash 3.2 in M1 (see [docs/verification/m1-installer.md](../verification/m1-installer.md)):

| ID | Original finding | M1 resolution |
| --- | --- | --- |
| H1 | Missing `skills/` could prompt removal of all skills and clear the registry | Resolved (PR 2): discovery validates `skills/` and installed sources before planning; missing/damaged sources block even with `--allow-prune`; orphan skills and missing bundle resources require separate confirmation or `--allow-prune`. |
| H2 | Simulated `stat` failure after rename left latest write outside rollback count | Resolved (PR 3): pending mutations (`pending_i`, staged `%d:%i:%Fm`, digest) are recorded before `mv`/`rm` and reverted or reported as conflicts during `cleanup`. |
| H3 | Reloading registry after selection could overwrite intervening edits | Resolved (PR 4): original registry bytes/identity, policy file, Git provenance, source/bundle inventory, manifest, and destinations are revalidated under `.lock` before any backup or write. |
| M1–M3 | Reverse-ordered registry rewrote manifest across modes; automated branch switches only warned; selection changes discarded comments | Resolved (PR 4–5): planner canonicalizes record order under C locale; branch switches require confirmation or `--allow-branch-switch`; `render_registry` preserves comments, blank lines, CRLF, and retained selection order. |
| M4–M6 | Doctor missed lost execute bits and branch drift; rollback tests relied on backup counts; standalone `! grep` masked errors; Git errors masqueraded as clean/unborn | Resolved (PR 1, 4–5, 7): doctor checks modes and branch/revision drift; tests assert full state snapshots and verified backups; `assert_absent` checks exit status 1; `read_git_provenance` checks Git statuses explicitly. |
| L1–L4 | Unbounded menu numbers; loose front matter checks; `common.sh` structure; machine selection leaking into test fixtures | Resolved (PR 1–2, 5, 7–8): bounded menu parsing, strict front matter validation, focused helpers, and isolated fixture copies. |

## References from tnptop/ccsetup

- [Branch policy](https://github.com/tnptop/ccsetup#machine-branches) and merges into [thanapbh](https://github.com/tnptop/ccsetup/commit/dac1653cee6b155054d2723b0b44c6d74eecab13) and [tnptop](https://github.com/tnptop/ccsetup/commit/fe77fbc45c595066203ef6de1884f852055d0528).
- [Shared feature](https://github.com/tnptop/ccsetup/pull/31) and [selected machine changes](https://github.com/tnptop/ccsetup/pull/17).
- [Skill update](https://github.com/tnptop/ccsetup/pull/23) and [pruning](https://github.com/tnptop/ccsetup/pull/24) informed AgentKit's explicit prune authorization design.
