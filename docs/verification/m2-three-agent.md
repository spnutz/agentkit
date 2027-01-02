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
| Git (isolated `env -i` system PATH) | `/usr/bin/git` (`git version 2.54.0 (Apple Git-157)`) |
| Git (interactive shell PATH) | `/opt/homebrew/bin/git` (`git version 2.56.0`) |
| Codex CLI | `/opt/homebrew/bin/codex` (`codex-cli 0.180.0`) |
| Antigravity CLI (`agy`) | `/opt/homebrew/bin/agy` (`1.6.2`) |
| Claude Code CLI (`claude`) | **Not installed on this machine** (`missing` from `PATH`) |

---

## 2. Automated Fixture Verification (Mock CLIs & Isolated `/private/tmp` Homes)

> [!NOTE]
> All automated checks below run with `env -i` in disposable `/private/tmp/agentkit*` directories, synthetic Git repositories/worktrees, controlled `PATH`, and mock CLI binaries. Automated fixture results prove installer, manifest, rollback, policy rendering, skill-doc wiring, and handoff helper behavior — they do **not** claim verification of live authenticated agent model sessions.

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

### Automated Verification Matrix

| Area Verified | Suite / Check | Result |
| --- | --- | --- |
| Bash 3.2 syntax across all 13 scripts and test files | Per-file `/bin/bash -n` | **PASS** |
| All 8 CLI availability combinations (`000`–`111`): fresh install, repeat install, source doctor, installed doctor (`N/A` on fresh `000`), safe uninstall | `tests/three-agent.sh` | **PASS** |
| Authentic M1 (`1d61285`) → M2 upgrade (Codex+Antigravity → adding Claude Code), post-rename failure rollback on both `agentkit-resume/SKILL.md` and `manifest.tsv` preserving CRLF `0640` `CLAUDE.md` & M1 scripts/manifest, and installed doctor | `tests/three-agent.sh` (`git archive 1d61285` block) | **PASS** |
| Downgrade safety: authentic M1 (`1d61285`) `install.sh --non-interactive`, `--dry-run`, `doctor.sh`, and `uninstall.sh` fail closed (`exit 1`, zero mutations) on M2 Claude manifest | `tests/three-agent.sh` (`git archive 1d61285` block) | **PASS** |
| Complete skill bundles (`SKILL.md`, `scripts/` `0700`/`0600`, nested `references/` with spaces, binary NUL-byte `assets/`) across `~/.agents/skills/` and `$CLAUDE_CONFIG_DIR/skills/` | `tests/three-agent.sh`, `tests/bundle.sh` | **PASS** |
| Per-skill invocation policies (`manual` → `openai.yaml` `false` + Claude `disable-model-invocation: true`; `native` → `openai.yaml` `true` + omitted in Claude; policy-only flip; hardcoded `disable-model-invocation` rejected; Claude-only conflict checks for inline & multiline `user-invocable: false` with `manual` and reserved name `synced`; protected handoff/resume) | `tests/three-agent.sh`, `tests/handoff.sh`, `tests/smoke.sh` | **PASS** |
| `SKIP` target revalidation under `.lock` (concurrent edit to skipped Claude skill, skipped shared skill, or skipped global block aborts and preserves user edits) | `tests/three-agent.sh` | **PASS** |
| Explicit skill deselection when no CLI is available (`000`) on both v4 and early v3 (without helper) manifests removes deselected skills across all roots while preserving fresh `000` and unchanged `000` no-op behavior | `tests/three-agent.sh`, `tests/smoke.sh` | **PASS** |
| Custom `CLAUDE_CONFIG_DIR` / `CODEX_HOME`, APFS case & Unicode NFC/NFD overlap rejection (`café`/`café`, `Ä`/`ä`, `.AGENTS`, `.AGENTKIT`, `~/.agentkit-backup`), control-byte rejection (`\001`), inactive symlink `~/.claude` compatibility on Codex-only & M1 uninstall, manifest self-validation, warnings, unmanaged preservation, interactive `Active CLIs` (`001`, `111`) | `tests/three-agent.sh` | **PASS** |
| Human-readable handoffs (`~/.agentkit/handoffs/<project>/<branch>/latest.md`), UTF-8/YAML-safe metadata validation (rejecting `\xff`, C1 `U+0080`, `U+FFFE`; Ruby `YAML.load_file` verified for Thai/special chars), identity hash recomputation on every slot, pre-publish & post-backup metadata re-verification, missing-metadata v2 detection (single & both levels), legacy hash-only directory preservation | `tests/handoff.sh` | **PASS** |
| Stable two-pass collision resolution (duplicate projects, linked worktree with same basename, APFS case-insensitive collisions, punctuation-colliding branches, moving/removing earlier occupied slots without relocation, duplicate-owner fail-closed, full-slots read-only `show=3`, empty-slug 3-slot scan) | `tests/handoff.sh` | **PASS** |
| Concurrency & quarantine safety (simultaneous colliding & same-branch first-time saves, atomic staged `.claim.*` publication, killed waiter never releasing owner's `.resolve-lock`, stale `.resolve-lock`, competing FIFO `.write-lock`, 7-digit sequence overflow `999999` → `1000000`, staged non-clobbering `corrupt/` quarantine) | `tests/handoff.sh` | **PASS** |
| Skill-doc + helper round-trip across all 6 directed cross-agent pairings (verifying each sender's native `agentkit-handoff/SKILL.md` references `handoff.sh save` and scope/criteria fields, each receiver's native `agentkit-resume/SKILL.md` references `handoff.sh show` and scope-mismatch checks, plus helper `save`/`show`, stale exit 4, backups, recovery, and retention across uninstall) | `tests/three-agent.sh`, `tests/handoff.sh` | **PASS** |
| Full M1 regression suite (safety, rollback gaps, stale-plan revalidation, interactive selection, deterministic canonicalization, manifest v2/v3 → v4 migration, binary bundles, large 110-asset inventory) | `tests/safety.sh`, `tests/smoke.sh`, `tests/interactive.sh`, `tests/bundle.sh` | **PASS** |

---

## 3. Real Authenticated CLI Verification (Pending / Unverified)

> [!IMPORTANT]
> Real authenticated CLI model behavior is **not** claimed as verified from mock binaries. Automated fixtures verify installed files, metadata, and helper round-trips only. Execute the reproducible steps below manually in a dedicated disposable profile on authorized machines.

| Direction / Agent | Skill Files + Helper Round-Trip (Automated) | Native Discovery | Authenticated Live Handoff → Resume |
| --- | --- | --- | --- |
| **Codex CLI** (`codex-cli 0.180.0`) | **PASS** | **Pending** *(independent review confirmed `skills/list` in disposable profile; full rule/policy/model session pending)* | **Pending** |
| **Antigravity CLI** (`agy 1.6.2`) | **PASS** | **Pending** | **Pending** |
| **Claude Code CLI** (`claude`) | **PASS** (mock fixture) | **Pending (CLI unavailable on host)** | **Pending (CLI unavailable on host)** |
| All 6 directed pairings (Codex ↔ Antigravity, Codex ↔ Claude, Antigravity ↔ Claude) | **PASS** (skill-doc + helper round-trip) | Partial / Pending | **Pending** |

### Reproducible Manual Verification Steps (Disposable Profile Only)

Never run live verification against your real `HOME`, and never copy credentials into test fixtures. Use only user-authorized sessions and synthetic repositories:

1. **Create an isolated disposable profile and synthetic Git repository (using a physical `/private/tmp` path without symlinks):**
   ```bash
   export DEMO_ROOT=$(cd "$(mktemp -d /private/tmp/agentkit-live-profile.XXXXXX)" && pwd -P)
   export TEST_HOME="$DEMO_ROOT/home"
   export TEST_CODEX_HOME="$TEST_HOME/.codex"
   export TEST_CLAUDE_DIR="$TEST_HOME/.claude"
   mkdir -p "$TEST_HOME" "$DEMO_ROOT/demo-repo"
   git -C "$DEMO_ROOT/demo-repo" init -b feat/m2-live-check
   printf 'hello\n' > "$DEMO_ROOT/demo-repo/demo.txt"
   git -C "$DEMO_ROOT/demo-repo" add demo.txt
   git -C "$DEMO_ROOT/demo-repo" commit -m "init"
   ```
2. **Install AgentKit into the disposable profile from a clean checkout copy:**
   ```bash
   cp -R /path/to/agentkit "$DEMO_ROOT/agentkit-checkout"
   printf '%s\n' agentkit-handoff agentkit-resume > "$DEMO_ROOT/agentkit-checkout/config/skills.conf"
   HOME="$TEST_HOME" CODEX_HOME="$TEST_CODEX_HOME" CLAUDE_CONFIG_DIR="$TEST_CLAUDE_DIR" \
       "$DEMO_ROOT/agentkit-checkout/install.sh" --non-interactive
   HOME="$TEST_HOME" CODEX_HOME="$TEST_CODEX_HOME" CLAUDE_CONFIG_DIR="$TEST_CLAUDE_DIR" \
       "$TEST_HOME/.agentkit/scripts/doctor.sh"
   ```
   Confirm `0 failures` and verify `~/.claude/skills/agentkit-handoff/SKILL.md` inside `$TEST_CLAUDE_DIR` contains `disable-model-invocation: true` when `claude` is available.
3. **Verify global instruction loading in an authorized session (using the disposable profile):**
   - Launch each available CLI (`codex`, `agy`, `claude`) inside `$DEMO_ROOT/demo-repo` using the disposable profile (`HOME="$TEST_HOME"`, `CODEX_HOME="$TEST_CODEX_HOME"`, `CLAUDE_CONFIG_DIR="$TEST_CLAUDE_DIR"`).
   - Confirm each session follows the shared AgentKit instructions from its global file while respecting any project-local `AGENTS.md` / `CLAUDE.md`.
4. **Verify explicit manual invocation vs non-invocation:**
   - Mention "agentkit-handoff" in conversation without invoking it → confirm none of the agents run `handoff.sh save` implicitly.
   - Explicitly invoke `$agentkit-handoff` (Codex) or `/agentkit-handoff` (Antigravity / Claude Code) → confirm the note is saved under `$TEST_HOME/.agentkit/handoffs/demo-repo/feat-m2-live-check/latest.md` with objective, approved scope, acceptance criteria, decisions/rationale, branch, commit, and worktree.
5. **Verify cross-agent resume, stale detection, and scope-mismatch reporting:**
   - Open a second agent CLI in `$DEMO_ROOT/demo-repo` (same disposable profile) and explicitly invoke `$agentkit-resume` / `/agentkit-resume` → confirm it reads the handoff and verifies live Git state.
   - Test both a stale edit (`printf 'changed\n' >> "$DEMO_ROOT/demo-repo/demo.txt"`) and a conflicting scope request → confirm the receiving agent reports the stale state (exit `4`) or scope mismatch before continuing.
6. **Clean up & record results:** Remove `$DEMO_ROOT` when done and update Section 3 of this file with real CLI versions, commands, observed behavior, and any agent-specific quirks discovered.

---

## 4. Compatibility, Archiving & Recovery Reference

### Manifest v4 Compatibility & Downgrade Limitation

- **M1 → M2 upgrades** (and verified `v2`/`v3` → `v4` upgrades) run transactionally with full backup and rollback.
- **No bidirectional compatibility with Claude records:** Once an M2 installation tracks `claude` or `claude-skills/*` records in `~/.agentkit/manifest.tsv`, older M1 installers do not recognize those keys and fail closed (`corrupt manifest`, exit `1`) without modifying any file. Uninstall cleanly with the M2 installer first if downgrading.

### Archiving Legacy Hash-Only Handoffs (No Automatic Migration)

AgentKit M2 does not automatically migrate or delete legacy M1 hash-only handoff directories (`~/.agentkit/handoffs/<64-hex>/`).

- **Before creating any M2 handoffs** (and after verifying no `handoff.sh` process is running via `ps aux | grep handoff.sh`), archive the legacy directory cleanly:
  ```bash
  mv ~/.agentkit/handoffs ~/.agentkit/handoffs-legacy-$(date +%Y%m%d)
  ```
- **If legacy `<64-hex>/` directories and M2 human-readable directories already coexist**, do **not** move the entire `~/.agentkit/handoffs` tree (doing so would move active M2 handoffs out of lookup). Instead, inspect `~/.agentkit/handoffs`, verify no `handoff.sh` writer is active, and move only the specific legacy 64-hex directories individually into `~/.agentkit/handoffs-legacy-$(date +%Y%m%d)/`.

### Interrupted Handoff Initialization & Lock Recovery

1. **Check for an active writer before removing any lock:**
   ```bash
   ps aux | grep -E 'handoff\.sh'
   ```
2. **Stale `.resolve-lock` (`~/.agentkit/handoffs/.resolve-lock`)**: Only if no `handoff.sh` process is running and `.resolve-lock` is an empty directory, remove it with `rmdir ~/.agentkit/handoffs/.resolve-lock`.
3. **Abandoned `.claim.XXXXXX` staging directory** (possible only after `SIGKILL` mid-initialization): Confirm no `handoff.sh` process is running, inspect any `.claim.*` directory under `~/.agentkit/handoffs/` or `<project-dir>/` (it contains only a staged `.meta` file, never user notes), and remove it safely.
4. **Stale `.write-lock` (`<branch-dir>/.write-lock`)**: Confirm no `handoff.sh` process is running and the directory is empty, then remove it with `rmdir <branch-dir>/.write-lock`.
5. **Duplicate ownership or missing v2 metadata error**: If `handoff.sh` reports `Duplicate handoff directories detected` or `Missing branch/worktree metadata`, inspect the reported directory's `worktree.meta`, `branch.meta`, and `latest.md` manually before retrying.
