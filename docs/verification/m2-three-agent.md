# AgentKit M2 — Three-Agent Compatibility & Handoff Verification

- **Branch:** `feat/m2-three-agent-compatibility`
- **Base commit (`main`):** `1d61285` (M1 PR #9 merged)
- **Date (UTC):** 2027-01-02
- **Plan:** [docs/plans/m2-three-agent-compatibility.md](../plans/m2-three-agent-compatibility.md)
- **Progress:** [docs/progress/m2.md](../progress/m2.md)

---

## 1. Host Environment & Real CLI Availability

Observed read-only on the test host (never modifying the user's real `~/.agentkit`, `~/.codex`, `~/.gemini`, `~/.agents`, or `~/.claude` directories, and never copying credentials into fixtures):

| Component | Detected Value |
| --- | --- |
| OS | macOS 27.3.1 (Build `26C91`, `arm64`) |
| Shell | `GNU bash, version 3.2.57(1)-release (arm64-apple-darwin26)` |
| Git | `git version 2.56.0` |
| Codex CLI | `/opt/homebrew/bin/codex` (`codex-cli 0.180.0`) |
| Antigravity CLI (`agy`) | `/opt/homebrew/bin/agy` (`1.6.2`) |
| Claude Code CLI (`claude`) | **Not installed on this machine** (`missing` from `PATH`) |

---

## 2. Automated Fixture Verification (Mock CLIs & Isolated `/private/tmp` Homes)

> [!NOTE]
> All automated checks below run with `env -i` in disposable `/private/tmp/agentkit*` directories, synthetic Git repositories/worktrees, controlled `PATH`, and mock CLI binaries. Automated fixture results prove installer, manifest, rollback, policy rendering, and handoff helper behavior — they do **not** claim verification of live authenticated agent model sessions.

### Commands Executed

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

Plus two standalone isolated cross-version checks against M1 commit `1d61285` extracted via `git archive 1d61285`:
- **M1 (`1d61285`) → M2 upgrade check:** Installed Codex + Antigravity + `agentkit-handoff`/`agentkit-resume` using M1 `1d61285`, added mock `claude`, upgraded with M2 `./install.sh --non-interactive`, verified existing Codex/Antigravity blocks `UNCHANGED`, Claude `CLAUDE.md` and `~/.claude/skills/` created with `disable-model-invocation: true`, and installed `doctor.sh` passed with `0 failures`.
- **M1 (`1d61285`) downgrade guard check:** Installed M2 with Codex + Antigravity + Claude, then executed M1 `1d61285`'s `./install.sh --non-interactive`, `./install.sh --dry-run`, `./uninstall.sh`, and `./scripts/doctor.sh` against the M2 home; verified all 4 exited `1` with `corrupt manifest` and **zero filesystem mutations** (`snapshot_state` byte-and-inode identical).

### Automated Verification Matrix

| Area Verified | Suite / Check | Result |
| --- | --- | --- |
| Bash 3.2 syntax across all 13 scripts and test files | Per-file `/bin/bash -n` | **PASS** |
| All 8 CLI availability combinations (`000`, `100`, `010`, `001`, `110`, `101`, `011`, `111`): install, idempotency, both doctors, safe uninstall | `tests/three-agent.sh` | **PASS** |
| Authentic M1 (`1d61285`) → M2 upgrade + Claude addition + installed doctor | Isolated `git archive 1d61285` check + `tests/three-agent.sh` | **PASS** |
| M1 → M2 upgrade rollback on injected publish failure (backup verification & pre-upgrade state restoration) | `tests/three-agent.sh` | **PASS** |
| Downgrade safety: older M1 (`1d61285`) installer/dry-run/uninstall/doctor fail closed with zero mutations on M2 Claude manifest | Isolated `git archive 1d61285` check + `tests/three-agent.sh` | **PASS** |
| Complete skill bundles (`SKILL.md`, `scripts/` `0700`/`0600`, nested `references/` with spaces, binary NUL-byte `assets/`) across `~/.agents/skills/` and `$CLAUDE_CONFIG_DIR/skills/` | `tests/three-agent.sh`, `tests/bundle.sh` | **PASS** |
| Per-skill invocation policies (`manual` → `openai.yaml` `false` + Claude `disable-model-invocation: true`; `native` → `openai.yaml` `true` + omitted in Claude; policy-only flip; hardcoded `disable-model-invocation` source rejection; protected handoff/resume) | `tests/three-agent.sh`, `tests/handoff.sh`, `tests/smoke.sh` | **PASS** |
| Publish/removal ordering across both roots + prune-gated resource removal across both roots | `tests/three-agent.sh`, `tests/bundle.sh` | **PASS** |
| Custom `CLAUDE_CONFIG_DIR`, path collision checks, `CLAUDE.local.md`/`rules/*.md`/`CLAUDE_CODE_DISABLE_CLAUDE_MDS` warnings, unmanaged file & skill preservation, temporarily missing CLI `SKIP`, manifest-only uninstall with no CLIs on `PATH` | `tests/three-agent.sh` | **PASS** |
| Human-readable handoffs (`~/.agentkit/handoffs/<project>/<branch>/latest.md`), YAML-safe double-quoted metadata (`"`, `:`, `#`, `\`), empty-slug fallback, legacy hash-only directory preservation | `tests/handoff.sh`, `tests/three-agent.sh` | **PASS** |
| Stable two-pass collision resolution (duplicate project names, linked worktree with same basename, APFS case-insensitive collisions, punctuation-colliding branches, moving/removing earlier occupied slots without relocation or duplication, fail-closed duplicate owners) | `tests/handoff.sh` | **PASS** |
| Concurrency (simultaneous first-time storage creation for colliding projects and same-branch writers, atomic staged `.claim.*` publication, stale `.resolve-lock`, competing FIFO `.write-lock`) | `tests/handoff.sh` | **PASS** |
| All 6 directed cross-agent handoff/resume pairings (Codex ↔ Antigravity, Codex ↔ Claude, Antigravity ↔ Claude), stale detection (exit 4), rolling backups (keep 3), corrupt quarantine, explicit approval recovery, retention across uninstall | `tests/three-agent.sh`, `tests/handoff.sh` | **PASS** |
| Full M1 regression suite (safety, rollback gaps, stale-plan revalidation, interactive selection, deterministic canonicalization, manifest v2/v3 → v4 migration, binary bundles, large 110-asset inventory) | `tests/safety.sh`, `tests/smoke.sh`, `tests/interactive.sh`, `tests/bundle.sh` | **PASS** |

---

## 3. Real Authenticated CLI Verification (Pending / Unverified)

> [!IMPORTANT]
> Real authenticated CLI behavior is **not** claimed as verified from mock binaries. Execute the reproducible steps below manually in authenticated sessions on authorized machines.

| Real CLI Check | Status | Notes |
| --- | --- | --- |
| Live authenticated **Codex CLI** (`codex-cli 0.180.0`): global `AGENTS.md` loading, `$agentkit-handoff` / `$agentkit-resume` explicit invocation, `native` skill discovery & resource access | **Pending** | CLI installed on host; requires user-authorized live authenticated session without modifying personal AgentKit installation or copying credentials into test fixtures. |
| Live authenticated **Antigravity CLI** (`agy 1.6.2`): global `~/.gemini/AGENTS.md` loading, `/agentkit-handoff` / `/agentkit-resume` explicit invocation, `native` skill discovery & resource access | **Pending** | Same as above. |
| Live authenticated **Claude Code CLI** (`claude`): global `~/.claude/CLAUDE.md` loading, `~/.claude/skills/` discovery, `/agentkit-handoff` / `/agentkit-resume` with `disable-model-invocation: true`, `native` skill auto-invocation, and live Codex/Antigravity ↔ Claude handoff/resume | **Pending (CLI unavailable on current host)** | `claude` is not installed on this machine; verify on an authorized machine with Claude Code installed (e.g., company machine on or after 2027-01-19, using a synthetic repository per company policy). |

### Reproducible Manual Verification Steps

1. **Prepare an isolated synthetic Git repository** (never use company confidential data or real credentials):
   ```bash
   mkdir -p /tmp/agentkit-live-demo && cd /tmp/agentkit-live-demo
   git init -b feat/m2-live-check
   printf 'hello\n' > demo.txt && git add demo.txt && git commit -m "init"
   ```
2. **Verify installed state read-only on the target machine:**
   ```bash
   ~/.agentkit/scripts/doctor.sh
   ```
   Confirm `0 failures`, `Codex available` / `agy available` / `Claude Code available` (whichever CLIs are installed on that machine), and check `~/.claude/skills/agentkit-handoff/SKILL.md` contains `disable-model-invocation: true`.
3. **Verify global instruction loading:**
   - Start a fresh session in each available CLI (`codex`, `agy`, `claude`) inside `/tmp/agentkit-live-demo`.
   - Confirm each session follows the shared AgentKit instructions from its global file (`~/.codex/AGENTS.md`, `~/.gemini/AGENTS.md`, `~/.claude/CLAUDE.md`) while respecting any project-local `AGENTS.md` / `CLAUDE.md`.
4. **Verify explicit manual invocation vs non-invocation:**
   - Mention "agentkit-handoff" in conversation without invoking it -> confirm none of the agents run `handoff.sh save` implicitly (for Claude Code, `disable-model-invocation: true` keeps it hidden from model auto-routing; for Codex, `allow_implicit_invocation: false` disables implicit routing).
   - Explicitly invoke `$agentkit-handoff` (Codex) or `/agentkit-handoff` (Antigravity / Claude Code) -> confirm the note is saved to `~/.agentkit/handoffs/agentkit-live-demo/feat-m2-live-check/latest.md` and readable directly in an IDE.
5. **Verify cross-agent resume & stale detection:**
   - Open a second agent CLI in `/tmp/agentkit-live-demo` and explicitly invoke `$agentkit-resume` / `/agentkit-resume` -> confirm it reads the handoff and verifies live Git state.
   - Modify `demo.txt`, invoke resume again -> confirm `handoff.sh show` returns exit `4` and the agent reports the stale discrepancy before continuing.
6. **Record results:** Update Section 3 of this file with real CLI versions, commands, observed behavior, and any agent-specific quirks discovered.

---

## 4. Compatibility, Archiving & Recovery Reference

### Manifest v4 Compatibility & Downgrade Limitation

- **M1 → M2 upgrades** (and verified `v2`/`v3` → `v4` upgrades) run transactionally with full backup and rollback.
- **No bidirectional compatibility with Claude records:** Once an M2 installation tracks `claude` or `claude-skills/*` records in `~/.agentkit/manifest.tsv`, older M1 installers do not recognize those keys and fail closed (`corrupt manifest`, exit `1`) without modifying any file. Do not run an older M1 checkout against an M2 installation containing Claude records; uninstall cleanly with the M2 installer first if downgrading.

### Archiving Legacy Hash-Only Handoffs (No Automatic Migration)

AgentKit M2 does not automatically migrate or delete legacy M1 hash-only handoff directories (`~/.agentkit/handoffs/<64-hex>/`). To archive them manually before or after adopting the human-readable layout:

```bash
mv ~/.agentkit/handoffs ~/.agentkit/handoffs-legacy-$(date +%Y%m%d)
```

New saves then create `~/.agentkit/handoffs/<project>/<branch>/latest.md` cleanly.

### Interrupted Handoff Initialization & Lock Recovery

1. **Check for an active writer before removing any lock:**
   ```bash
   ps aux | grep -E 'handoff\.sh'
   ```
2. **Stale `.resolve-lock` (`~/.agentkit/handoffs/.resolve-lock`)**: Only if no `handoff.sh` process is running and `.resolve-lock` is an empty directory, remove it with `rmdir ~/.agentkit/handoffs/.resolve-lock`.
3. **Abandoned `.claim.XXXXXX` staging directory** (possible only after `SIGKILL` mid-initialization): Confirm no `handoff.sh` process is running, inspect any `.claim.*` directory under `~/.agentkit/handoffs/` or `<project-dir>/` (it contains only a staged `.meta` file, never user notes), and remove it safely.
4. **Stale `.write-lock` (`<branch-dir>/.write-lock`)**: Confirm no `handoff.sh` process is running and the directory is empty, then remove it with `rmdir <branch-dir>/.write-lock`.
5. **Duplicate ownership error**: If `handoff.sh` reports `Duplicate handoff directories detected`, inspect both directories (their `worktree.meta`/`branch.meta` and `latest.md` files) manually and archive or remove the unwanted copy before retrying.
