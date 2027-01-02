# AgentKit M2 — Three-Agent Compatibility & Handoff Experience

Approved implementation plan for M2 on integration branch `feat/m2-three-agent-compatibility` (branched from `main` at `1d61285`, post-M1 PR #9 merge).

## Objective and Design Principles

Extend AgentKit beyond Codex and Antigravity to natively support **Claude Code** and make local handoff storage **human-readable and directly browsable in an IDE**, while preserving all M1 installer safety guarantees.

Principles governing M2:

- **Native-first:** Preserve each agent's native CLI, instruction paths, skill directories, and invocation policy conventions.
- **File-first & human-readable:** Prefer meaningful directory and file names (`~/.agentkit/handoffs/<project>/<branch>/latest.md`) and readable metadata; use identity hashes only where needed for disambiguation and verification.
- **Minimal commands:** No unified CLI and no new user-facing handoff discovery or management commands.
- **Manual-first:** No hooks, automatic orchestration, or background processes.
- **No premature abstraction:** Keep scripts minimal, dependency-free, and macOS Bash 3.2 compatible.
- **M1 safety preservation:** Never overwrite unmanaged user files, never silently delete legacy handoffs, preserve ownership checks, atomic writes, locks, backups, rollback, and read-only dry-run/doctor behavior.

## Verified Native Discovery Conventions

| Agent | CLI Binary | Config Override | Global Instructions | Native Skills Root | Manual Invocation Policy |
| --- | --- | --- | --- | --- | --- |
| **Codex** | `codex` on `PATH` | `CODEX_HOME` (default `~/.codex`) | `$CODEX_HOME/AGENTS.md` | `~/.agents/skills/<name>/` | `agents/openai.yaml` (`policy.allow_implicit_invocation: false`) |
| **Antigravity** | `agy` on `PATH` or bundled `/Applications/Gemini.app/Contents/Helpers/agy` | None | `~/.gemini/AGENTS.md` | `~/.agents/skills/<name>/` | Explicit invocation guidance in `SKILL.md` |
| **Claude Code** | `claude` on `PATH` | `CLAUDE_CONFIG_DIR` (default `~/.claude`) | `$CLAUDE_CONFIG_DIR/CLAUDE.md` | `$CLAUDE_CONFIG_DIR/skills/<name>/` | `SKILL.md` frontmatter `disable-model-invocation: true` |

## Work Items and Acceptance Criteria

### M2.1 — Human-Readable Handoff Storage

**Target layout:**

```text
~/.agentkit/handoffs/
  <project-slug>/                # or <project-slug>-<hash8> on collision
    worktree.meta                # 0600 readable identity record
    <branch-slug>/               # or <branch-slug>-<hash8> on collision
      branch.meta                # 0600 readable identity record
      latest.md                  # 0600 YAML frontmatter + checksum + body
      backups/                   # 0700 rolling backups (keep=3)
      corrupt/                   # 0700 quarantined damaged notes/backups
```

**Design requirements:**

1. **Sanitization (`slugify`):** Lowercase ASCII `[a-z0-9]` with non-alphanumeric sequences collapsed to single `-`, trimmed, capped at 48 bytes; empty slugs fall back to `project-<hash8>` or `branch-<hash8>`. Eliminates path traversal, control chars, and APFS case-insensitive collisions.
2. **YAML-safe metadata encoding:** Encode `project`, `branch`, and `worktree` values as double-quoted YAML strings (escaping `\` and `"`, rejecting control characters) in `worktree.meta`, `branch.meta`, and `latest.md` frontmatter so unusual project names, branch names, and filesystem paths always yield valid YAML while remaining human-readable.
3. **Integrity verification (`agentkit-handoff-v2`):**
   - `latest.md` starts with YAML frontmatter containing `format: agentkit-handoff-v2`, `checksum: <64-hex>`, `worktree_id`, `branch_id`, `git_state`, `saved_at`, `project`, `branch`, `worktree`, closing `---`, and verbatim Markdown body bytes.
   - `checksum` hashes all bytes after `checksum: ...\n`, binding identity metadata, Git state, and exact body bytes together.
   - `parse_note` verifies `0600` regular file, size limit, checksum, `worktree_id == project_hash`, `branch_id == branch_hash`, valid `git_state`, and non-whitespace body.
4. **Stable two-pass storage resolution:**
   - Candidate slots in order: `<slug>`, `<slug>-<hash8>`, `<slug>-<hash64>`.
   - **Pass 1:** Scan all candidate slots for an existing valid `.meta` matching our exact `(id, value)`. If >1 match exists, fail closed (never silently pick or delete). If 1 match exists, always reuse it — even if an earlier slot was moved or removed — preventing duplicate handoff locations or silent relocation. If any inspected `.meta` is malformed/unsafe, fail closed.
   - **Pass 2:** Only if Pass 1 finds 0 owned slots: read-only operations return missing (exit 3 on `show`, no directories created); `save` claims the first unoccupied slot under `$base/.resolve-lock`.
5. **Concurrency & atomic initialization:**
   - Serialize directory claiming briefly under `$base/.resolve-lock` (bounded retry for simultaneous first-time agents, never holding `.resolve-lock` during stdin reads).
   - Stage each new project/branch directory with `mktemp -d` + write/verify `.meta` (`0600`) + `chmod 700` + atomic `mv` so a directory never appears without valid metadata.
   - Retain fail-closed per-branch `.write-lock` for competing note saves and recoveries.
6. **Non-migration policy:** Do not migrate or delete legacy hash-only directories; document manual archiving and interrupted lock/initialization recovery.
7. **Interface preservation:** Preserve exact helper subcommands (`save`, `show`, `backups`, `recover N [--approve CHECKSUM]`), exit codes (`0, 1, 2, 3, 4, 5`), and skill names (`agentkit-handoff`, `agentkit-resume`).

**Acceptance criteria (M2.1):**
- Human-readable paths match `<project-slug>/<branch-slug>/latest.md` for normal repos and branches.
- Unusual paths/names (spaces, quotes, colons, backslashes, `#`, traversal-like strings) produce safe single-segment paths and valid YAML frontmatter.
- Duplicate project names, linked worktrees, case-insensitive collisions, and punctuation-colliding branch names isolate cleanly via `<slug>-<hash8>`.
- Moving or removing an earlier occupied directory does not fork or relocate an already-disambiguated project/branch handoff; duplicate owners fail closed.
- Simultaneous first-time saves across colliding and identical worktrees/branches remain safe without corrupting metadata or notes.
- Existing stale detection, rolling backups, corrupt quarantine, explicit recovery approval, and uninstall retention all pass.
- Legacy hash-only directories remain untouched.

---

### M2.2 — Claude Code Adapter

**Design requirements:**

1. **Global instructions:** Add `claude/CLAUDE.md` adapter and manage `<!-- agentkit:start -->` ... `<!-- agentkit:end -->` in `$CLAUDE_CONFIG_DIR/CLAUDE.md` (default `~/.claude/CLAUDE.md`). Reject colliding config paths (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `~/.gemini`, `~/.agents`, `~/.agentkit*`). Warn on `$claude_dir/CLAUDE.local.md`, `$claude_dir/rules/*.md`, and `CLAUDE_CODE_DISABLE_CLAUDE_MDS`.
2. **Native skill installation:** When `claude` is detected on `PATH`, install selected skill bundles into `$CLAUDE_CONFIG_DIR/skills/<name>/`:
   - Render `SKILL.md` with `disable-model-invocation: true` in frontmatter for `manual` policy; omit for `native` policy. Reject hardcoded `disable-model-invocation` in shared source `skills/<name>/SKILL.md`.
   - Copy recursive `scripts/` (`0700`/`0600`), `references/` (`0600`), and binary-safe `assets/` (`0600`) without `agents/openai.yaml`.
   - Publish supporting resources before `SKILL.md`; delete `SKILL.md` before supporting resources.
   - Check `available_skill_dir "$claude_dir/skills/$name"` before first-time installation (including M1 → M2 upgrades) and under `.lock` revalidation so unmanaged user skills are never overwritten.
3. **Multi-agent availability:** Support all 8 combinations of `(codex, agy, claude)`. Only install `~/.agents/skills/` when `codex` or `agy` is available, and only install `$claude_dir/skills/` when `claude` is available. When a previously installed CLI is temporarily absent from `PATH`, `SKIP` and preserve its existing managed files and manifest records; explicit deselection and `uninstall.sh` remove verified managed files across all roots regardless of `PATH`.
4. **Manifest v4 compatibility & downgrade boundary:**
   - Extend Manifest v4 (same 7-column checksummed TSV schema) with `claude` and `claude-skills/<name>/...` keys.
   - Preserve verified M1 (`v2`/`v3`/`v4`) → M2 transactional upgrades and rollback.
   - Do **not** claim bidirectional compatibility: document and verify that older M1 installers fail safely (read-only rejection, zero modifications) when given an M2 manifest containing Claude-specific records.

**Acceptance criteria (M2.2):**
- All 8 CLI availability combinations (`000`..`111`) behave cleanly.
- M1 → M2 upgrade preserves Codex/Antigravity state, adds Claude Code cleanly, and rolls back completely on injected failure.
- Older M1 installer fails closed without modifying files on an M2 manifest containing Claude records.
- Per-skill policies (`manual`/`native`, policy-only updates, protected handoff/resume, metadata conflict rejection) work consistently across Codex, Antigravity, and Claude Code.
- Complete bundles (scripts modes, spaces, binary NUL assets, prune-gated removals) reconcile identically across both skill roots.
- Unmanaged user instructions and skills are never overwritten or deleted; safe uninstall and both doctor entry points pass.

---

### M2.3 — Three-Agent Integration Verification

**Acceptance criteria (M2.3):**
- Dedicated isolated suite `tests/three-agent.sh` plus all 5 M1 suites (`safety.sh`, `smoke.sh`, `interactive.sh`, `handoff.sh`, `bundle.sh`) and per-file `/bin/bash -n` pass on macOS Bash 3.2.
- All 6 directed cross-agent handoff/resume pairings (Codex ↔ Antigravity, Codex ↔ Claude, Antigravity ↔ Claude) verified in synthetic Git repos/worktrees.
- `docs/verification/m2-three-agent.md` strictly separates automated fixture verification from real authenticated CLI checks, recording unavailable Claude Code and unexecuted live authenticated sessions as **pending** (never passed) with reproducible manual verification steps.

## Explicitly Out of Scope

Unified AgentKit CLI, new user-facing handoff commands, automatic legacy handoff migration, hooks, automatic agent orchestration, background services, new runtime dependencies, work memory, task history, prompt audit, cloud sync, and M3+ milestones.
