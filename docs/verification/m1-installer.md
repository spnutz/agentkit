# AgentKit M1 — Installer Verification & Recovery Evidence

- **Milestone:** M1 — Installer Foundation
- **Branch:** `feat/m1-installer-foundation`
- **Roadmap:** [docs/plans/m1-installer-foundation.md](../plans/m1-installer-foundation.md)
- **Date:** 2027-01-02

## 1. Environment & Tool Versions

Recorded from read-only inspection on the verification host (no user `HOME` or live `~/.agentkit` files were modified):

| Component | Version / Path |
| --- | --- |
| Operating system | macOS 27.3.1 (Build 26C91), `arm64` |
| Shell | GNU bash `3.2.57(1)-release (arm64-apple-darwin26)` (`/bin/bash`) |
| Git | `git version 2.56.0` |
| Codex CLI | `/opt/homebrew/bin/codex` — `codex-cli 0.180.0` (version check only) |
| Antigravity CLI (PATH) | `/opt/homebrew/bin/agy` — `1.6.2` (version check only) |
| Bundled Gemini.app helper | `/Applications/Gemini.app/Contents/Helpers/agy` — `1.5.5` (version check only) |
| Claude Code CLI | Outside M1 scope (planned for M2) |

## 2. Verification Commands

All automated checks run inside disposable `/private/tmp/agentkit*` directories with `env -i` and mock CLIs, leaving the host `HOME` untouched:

```bash
for file in install.sh uninstall.sh scripts/*.sh tests/helpers.bash tests/*.sh; do
    /bin/bash -n "$file" || exit 1
done
./tests/safety.sh
./tests/smoke.sh
./tests/interactive.sh
./tests/handoff.sh
./tests/bundle.sh
```

## 3. Lifecycle Matrix & Exit Criteria Evidence

| Verification area | Coverage & suites | Outcome |
| --- | --- | --- |
| Bash 3.2 syntax across all entry points, helpers, and tests | `for file in install.sh uninstall.sh scripts/*.sh tests/helpers.bash tests/*.sh; do /bin/bash -n "$file" \|\| exit 1; done` | **PASS** |
| Fresh install, update, dry-run, cancellation, no-op, deselection, uninstall, reinstall (both CLIs) | `tests/smoke.sh`, `tests/interactive.sh`, `tests/bundle.sh` | **PASS** |
| Single CLI (`codex` only with custom `CODEX_HOME` containing spaces; `agy` only) and missing CLIs | `tests/smoke.sh`, `tests/safety.sh`, `tests/bundle.sh` | **PASS** |
| Read-only & no-op guarantees (exact bytes, inodes `%i`, modes `%Lp`, timestamps `%Fm`/`%Fc`, backup inventory) | `assert_read_only` / `snapshot_state` in `tests/safety.sh`, `tests/smoke.sh`, `tests/interactive.sh`, `tests/bundle.sh` | **PASS** |
| Branch transition preview & `--allow-branch-switch` + `--allow-prune` independently and together | `tests/safety.sh`, `tests/interactive.sh` | **PASS** |
| Discovery fail-closed (missing/unreadable/symlink `skills/`, malformed front matter, damaged installed source, menu integer bounds) | `tests/safety.sh`, `tests/interactive.sh` | **PASS** |
| Pending rollback transactions (post-rename `stat`, post-rename `mv` error, post-delete `rm` error, manifest & registry errors, concurrent edits during final staged `cmp` & recreation preserved, 240-char asset filename staging & rollback) | `tests/safety.sh`, `tests/smoke.sh`, `tests/interactive.sh`, `tests/bundle.sh` | **PASS** |
| Stale plan revalidation under `.lock` and pre-queue baseline binding (managed block edits after `load`, managed asset edits after ownership verification before prune, same-length source edits after `load`, registry, policy file, source, skills/bundle inventory, manifest, Git branch/rev, destinations) & Git errors / detached & unborn HEAD | `tests/safety.sh`, `tests/interactive.sh` | **PASS** |
| Deterministic C-locale ordering, historical order normalization, zero subsequent writes across modes, registry comments/blank lines/CRLF/retained order preservation, registry render `sort` failure abort | `tests/interactive.sh`, `tests/safety.sh` | **PASS** |
| Per-skill invocation policies (`config/skill-policies.conf`, `manual` default, `native` opt-in, protected `agentkit-handoff`/`agentkit-resume`, policy-only updates, conflicts, rollback, no-op) | `tests/smoke.sh`, `tests/handoff.sh`, `tests/safety.sh` | **PASS** |
| Manifest v4 schema (7-column checksummed TSV, modes `0600`/`0700`/`-`, path validation, required `scripts/handoff.sh` record in v4 with v2/early-v3 compatibility, duplicate/v1/unknown rejection), v2 & v3 transactional migration + failed migration rollback | `tests/smoke.sh`, `tests/interactive.sh`, `tests/bundle.sh` | **PASS** |
| Binary-safe NUL-byte operations (file-backed SHA-256, sibling staging, backup, mode restoration, rollback, manifest-only uninstall) | `tests/bundle.sh` | **PASS** |
| Complete skill bundles (`SKILL.md`, recursive `scripts/`, `references/`, `assets/`, spaces, literal backslashes `a\tb`, 240-char filenames, 110-asset ~192 KB large inventory without `SIGPIPE`, modes, publish/delete order, metadata/case/special-file/link rejections, single-read prune-gated resource removal with producer-failure fail-closed, unmanaged nested files, safe empty dir reuse, scripts never executed) | `tests/bundle.sh`, `tests/safety.sh` | **PASS** |
| Source doctor (`./scripts/doctor.sh`) & installed doctor (`~/.agentkit/scripts/doctor.sh`), helper mode drift, branch/revision drift | `tests/safety.sh`, `tests/smoke.sh`, `tests/bundle.sh`, `tests/interactive.sh` | **PASS** |
| Project handoff helper & rolling backups/recovery retained across uninstall/reinstall | `tests/handoff.sh` | **PASS** |

## 4. Unverified / Blocked Checks

| Check | Status | Reason / Scope |
| --- | --- | --- |
| Live authenticated Codex CLI skill discovery & invocation (`$skill-name`) | **Unverified** | Requires authenticated CLI session in a disposable profile; deferred per M1 plan (mock CLI tests pass; real three-agent CLI verification is the exit gate for M2). |
| Live authenticated Antigravity CLI skill discovery & invocation (`/skill-name`) | **Unverified** | Same as above; deferred to M2 real CLI verification. |
| Claude Code adapter and CLI invocation | **Out of M1 scope** | Scheduled for M2 — Three-Agent Compatibility. |
| Hard interruption (`SIGKILL` / sudden power loss) mid-rename | **Not automatically testable** | Shell traps cannot run on `SIGKILL`; mitigated by atomic sibling rename, pre-mutation backups with `index.tsv`, and manual recovery procedures below. |

## 5. Compatibility Boundary & Manual Recovery Procedures

### Compatibility boundary

- **Upgrading from v2 or v3 to v4:** Verified v2 and v3 manifests upgrade transactionally on `./install.sh` (interactive or `--non-interactive`). Failed migrations restore the previous manifest and files with their original bytes and permissions.
- **Older installers cannot read v4:** Merge or update to the v4 installer scripts on each machine branch before running installation.
- **Legacy v1 manifests:** Rejected without automatic migration. Inspect and recover with the matching historical checkout and backup before upgrading.

### Recovering from an interrupted or conflicted transaction

1. **Check for an active process before clearing `.lock`:**
   ```bash
   ps aux | grep -E 'install\.sh|uninstall\.sh'
   ```
   Only if no installer process is running and `~/.agentkit/.lock` is an empty directory, remove it with `rmdir ~/.agentkit/.lock`.
2. **Inspect the latest backup directory and index:**
   ```bash
   ls -lt ~/.agentkit/backups/
   cat ~/.agentkit/backups/<timestamp.XXXXXX>/index.tsv
   ```
   Each row maps `<id>\t<original-path>`. Compare the backed-up copy against the current file (and any sibling `.agentkit.rollback.XXXXXX` directory left after a conflict warning) before overwriting anything.
3. **Preserve concurrent edits, then restore verified originals with permissions:**
   ```bash
   cp -p ~/.agentkit/backups/<timestamp.XXXXXX>/<id> <destination-path>
   ```
   Use `cp -p` so private modes (`0600` regular / `0700` executable) and exact binary bytes are preserved. When reverting an incomplete upgrade or update, restore the matching `manifest.tsv` backup together with the matching file backups.
4. **Verify installed state read-only:**
   ```bash
   ~/.agentkit/scripts/doctor.sh
   ./scripts/doctor.sh
   ```
   Confirm `0 failures` before retrying `./install.sh --dry-run`.
