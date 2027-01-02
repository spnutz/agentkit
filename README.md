# AgentKit

AgentKit installs personal Markdown instructions and optional shared skills for Codex, Antigravity, and Claude Code on Apple Silicon macOS. Start any installed agent inside a different Git project and keep its local conventions. Installation needs Bash 3.2, Git and standard macOS utilities. There is no daemon, service account or network step.

```mermaid
flowchart LR
  Registry[Skill registry and Markdown] --> Installer
  Installer --> Skills[Shared user skills ~/.agents/skills]
  Installer --> ClaudeSkills[Claude user skills ~/.claude/skills]
  Rules[Shared Markdown] --> Installer
  Adapters[Agent instructions] --> Installer
  Installer --> Snapshot[Private snapshot and manifest]
  Installer --> Backup[Backups of changed files]
  Installer --> Codex[Codex global AGENTS.md]
  Installer --> Agy[Antigravity global AGENTS.md]
  Installer --> Claude[Claude Code global CLAUDE.md]
  Codex --> Session[New CLI session]
  Agy --> Session
  Claude --> Session
  Project[Local project instructions] --> Session
```

## Source and installed layout

| Source | Role |
| --- | --- |
| config/skills.conf | Enabled skill names for this checkout |
| config/skill-policies.conf | Per-skill invocation policies (`manual` or `native`) |
| skills/README.md | Skill source layout and policy guide |
| README.md | Operation and recovery guide |
| .gitignore | Local artifacts and common private files |
| install.sh | Plan or apply the current checkout |
| uninstall.sh | Remove verified managed content |
| shared/AGENTS.md | Scope and project precedence |
| shared/rules/general.md | Language and collaboration |
| shared/rules/coding.md | Implementation and testing |
| shared/rules/git.md | Version control and approval |
| shared/rules/security.md | Data handling and access |
| codex/AGENTS.md | Codex commit attribution |
| agy/AGENTS.md | Reserved Antigravity guidance |
| claude/CLAUDE.md | Reserved Claude Code guidance |
| scripts/common.sh | Planning, rendering, integrity checks, backup and writes |
| scripts/interactive.sh | Interactive skill discovery, selection prompt and confirmation (checkout only) |
| scripts/doctor.sh | Read-only diagnostics |
| scripts/handoff.sh | Save and read human-readable local worktree handoffs |
| tests/helpers.bash | Shared fixture isolation, state snapshot, backup and failure-injection helpers |
| tests/safety.sh | Discovery, prune/branch authorization, rollback gaps, stale-plan and doctor regressions |
| tests/smoke.sh | Disposable HOME, Git worktrees, policies, v2/v3 upgrades and mock tools |
| tests/handoff.sh | Human-readable handoffs, YAML metadata, collision stability, concurrency, protected policies |
| tests/interactive.sh | Interactive selection, CLI modes, canonicalization and registry formatting tests |
| tests/bundle.sh | Manifest v4, binary NUL-byte operations, complete skill bundles and single-CLI lifecycle tests |
| tests/three-agent.sh | 8-combo CLI matrix, M1→M2 upgrade, Claude adapter, bundles, policies, 6-pairing handoffs |

The installer concatenates the five shared files in table order and appends the relevant agent file. It inserts the text between `<!-- agentkit:start -->` and `<!-- agentkit:end -->` in each target. Keep these markers reserved. Edit rules in source and personal text outside the markers. A Markdown link alone cannot guarantee inclusion.

- Codex uses `$CODEX_HOME/AGENTS.md` (default `~/.codex/AGENTS.md`) and `~/.agents/skills/<name>/`. Keep `CODEX_HOME` consistent for updates and removal. A nonempty global `AGENTS.override.md` takes priority. Codex checks override, normal and configured fallback names from the Git root down to the launch directory. More specific instructions take priority. The default project budget is 32 KiB. See [Codex discovery](https://developers.openai.com/codex/guides/agents-md/).
- Antigravity uses `~/.gemini/AGENTS.md` and `~/.agents/skills/<name>/`. Review other `GEMINI.md`, config and plugin rules for conflicts. Project rules include `AGENTS.md`, `GEMINI.md` and `.agents/rules` along the path to the Git root. Launch in the relevant directory. Avoid relying on identical conflict resolution across tools. Keep each rule below 24,000 bytes. See [Google rules](https://antigravity.google/docs/rules/).
- Claude Code uses `$CLAUDE_CONFIG_DIR/CLAUDE.md` (default `~/.claude/CLAUDE.md`) and `$CLAUDE_CONFIG_DIR/skills/<name>/`. Keep `CLAUDE_CONFIG_DIR` consistent for updates and removal. Review `$CLAUDE_CONFIG_DIR/CLAUDE.local.md`, `$CLAUDE_CONFIG_DIR/rules/*.md`, and `CLAUDE_CODE_DISABLE_CLAUDE_MDS` for additive or disabled rule behavior. See [Claude Code memory](https://code.claude.com/docs/en/memory) and [Claude Code skills](https://code.claude.com/docs/en/skills).
- Shared files and three scripts (`scripts/common.sh`, `scripts/doctor.sh` and `scripts/handoff.sh`) are copied under `~/.agentkit/` with relative paths preserved (`scripts/interactive.sh` remains checkout-only). The v4 manifest starts with a SHA-256 digest of the entire remaining TSV payload. The payload includes the branch, revision, UTC time, unique skill count, deterministic per-file records with validated paths, SHA-256 digests, creation flags, separator types, original prefix hashes, and expected modes (`0600` for private regular snapshots, `0700` for private executables, `-` for user-owned global instructions). Validation requires every core snapshot, complete skill sets per installed root (`skills/*` for Codex/Antigravity and `claude-skills/*` for Claude Code), and at least one agent record (`codex`, `agy`, or `claude`). Hashes detect drift and do not authenticate a malicious local change.

## Operate

Use a named Git branch at the checkout root. An unborn branch works. Review uncommitted edits first. Use a physical HOME path without symlinks. Files must be readable text and their directories writable for changes.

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
./install.sh --help
./install.sh --dry-run
./install.sh
./install.sh --non-interactive
./scripts/doctor.sh
```

Installer modes:

- `./install.sh` runs interactively when stdin and stdout are a TTY. It discovers valid skills under `skills/`, pre-selects entries from `config/skills.conf`, lets you toggle numbers (for example `1` or `1 2`), select all (`a`), deselect all (`n`), continue (`c`) or cancel (`q`), displays the full installation plan (including any skills to be removed), and asks `Apply these changes? [y/N]` (default `No`) before modifying any file. When confirmed and applied, selection changes are persisted atomically back to `config/skills.conf` as the final step of the same backup/rollback transaction. If the selection did not change, `config/skills.conf` is left untouched.
- Without a TTY, `./install.sh` exits with status `1` instead of hanging or applying unintended changes. Use `--non-interactive` or `--dry-run` in scripts and automation.
- `./install.sh --dry-run` previews changes from the current `config/skills.conf` without prompting or modifying files.
- `./install.sh --non-interactive` applies the current `config/skills.conf` without prompting. Combine with `--dry-run` to preview non-interactively.
- If a preview lists a **Branch transition**, switching the installed branch requires interactive confirmation or `--non-interactive --allow-branch-switch`. Fresh installations need no transition flag.
- If a preview lists **Prune candidates**, review the checkout and registry first. An automated install exits with status 1 without applying any changes unless you explicitly pass `./install.sh --non-interactive --allow-prune` for that run. Both `--allow-branch-switch` and `--allow-prune` require `--non-interactive`, and both flags are required together when both conditions apply (`./install.sh --non-interactive --allow-branch-switch --allow-prune`).
- `./install.sh --help` (or `-h`) prints supported options and exits `0`.

Review the preview before applying. Preview labels are CREATE, UPDATE, UNCHANGED, DELETE and SKIP. Missing agents without an ownership record are skipped. Previously installed targets remain tracked and are preserved (`SKIP`) if a CLI temporarily disappears from `PATH`. All three source adapters (`codex/AGENTS.md`, `agy/AGENTS.md`, `claude/CLAUDE.md`) must be valid regular text files. The bundled Gemini.app helper is detected even outside PATH. AgentKit never installs binaries or changes shell settings. Check versions separately with `codex --version`, `agy --version` (or `/Applications/Gemini.app/Contents/Helpers/agy --version`), and `claude --version`. Doctor avoids invoking agents to prevent startup writes. Doctor reports a summary of static checks and does not print proposed writes. PASS indicates a static check, WARNING requests review and FAIL blocks the operation. Exit codes are 0 for success including warnings (or interactive cancellation), 1 for normal failures (including non-TTY interactive invocation) and 2 for invalid arguments. Underlying utility errors may propagate.

For updates, run `./install.sh` (interactive) or `./install.sh --dry-run` followed by `./install.sh --non-interactive`, then start new sessions. Run `~/.agentkit/scripts/doctor.sh` to check installed files without the checkout. Run the source doctor to compare with current files.

Keep common defaults on `main` with no skills enabled by default. Merge reviewed changes into machine branches (such as `machine/p-mac`, `machine/mac-personal` or future `machine/work` branches) and run `./install.sh` there to choose and persist machine-specific skills in `config/skills.conf`. AgentKit never commits or pushes changes automatically—review `git diff config/skills.conf` before committing. Use a separate worktree per machine branch if convenient. Only explicit installation changes the active snapshot. Never commit credentials or company data on any branch. Backups may contain private instructions. Keep the entire runtime directory private.

See the [installation and branch strategy notes](docs/notes/installation-and-branch-strategy.md) for examples of sharing changes across machines and open questions about skill removal.

## Removal and recovery

```bash
./uninstall.sh --dry-run
./uninstall.sh
```

Keep the checkout for removal. Uninstall preserves additions outside the managed block, backups, directories and unknown data. It refuses conflicting edits. Resolve conflicts before retrying.

- A timestamped directory in `~/.agentkit/backups/` contains numbered originals. Match each number to its original path in index.tsv. Compare privately, preserve newer edits separately and restore only reviewed originals with their permissions. Restore the corresponding manifest when reverting a complete update. Newly created files have no original.
- For damaged markers, modified snapshots or a missing manifest, preserve your current files first and recover the matching known-good version. Never remove an unrelated link to satisfy the installer. Review its ownership or use a separate profile.
- If interrupted, check for a running installer before clearing an empty stale .lock directory inside the runtime directory. Compare the backup index and current destinations. Each write uses a sibling temporary file and rename. Rollback is best effort across files. Avoid concurrent edits. Empty directories can remain.
- Use UTF-8 text and keep each marker on a separate line. Original LF, CRLF, empty files and missing final newlines round-trip without edits. If you add text after the block or modify the preceding text, removal keeps the separating line break to avoid joining user lines.
- Installation refuses changed destinations with unexpected ownership, special permissions, flags, ACLs or extended attributes other than system-managed com.apple.provenance. Review attributes with `ls -ldeO@ PATH`. Preserve the original separately and investigate the constraint before retrying. Do not strip metadata blindly.
- A legacy v1 manifest has no whole-file integrity check. Stop and review it against a known-good backup with the matching older checkout before upgrading. There is no automatic v1 migration. Never delete the manifest just to bypass validation.
- Verified M1 (`v2`/`v3`/`v4`) installations upgrade transactionally to M2 on install, and failed upgrades restore the previous manifest and files with their original permissions. **Downgrade limitation:** Older M1 installers cannot read M2 manifests that include `claude` or `claude-skills/*` records and fail closed without modifying files. Do not claim or rely on bidirectional compatibility when Claude records are present; uninstall with the M2 installer before downgrading. Restore matching backups with `cp -p` to preserve modes and binary bytes.
- Rollback checks content and file identity, stages originals beside their destinations and leaves conflicting files for manual review. If interrupted, compare any sibling .rollback directories with the indexed backups. Do not edit destinations during installation. Shell checks and filesystem operations are separate and cannot exclude every concurrent change. Use a trusted checkout and private directories.

## Verification and roadmap

The regression suites (`tests/safety.sh`, `tests/smoke.sh`, `tests/interactive.sh`, `tests/handoff.sh`, `tests/bundle.sh`, and `tests/three-agent.sh`) run in isolated temporary `HOME` environments with `env -i`, mock binaries, and temporary Git fixtures under `/private/tmp`. They verify all 8 CLI availability combinations (`000`–`111`), M1→M2 upgrades and rollback (including post-rename failure), M1 downgrade fail-closed behavior, binary-safe NUL-byte operations, complete skill bundles (`scripts/`, `references/`, `assets/`), per-skill invocation policies across Codex/Antigravity/Claude Code, human-readable handoff storage with UTF-8/YAML-safe metadata and stable collision resolution, concurrent first-time handoff creation, skill-doc + helper handoff round-trips for all 6 directed cross-agent pairings, custom `CODEX_HOME` and `CLAUDE_CONFIG_DIR` (including APFS case-alias and control-byte rejection), unmanaged file preservation, and both doctor entry points. See [docs/verification/m1-installer.md](docs/verification/m1-installer.md) for M1 evidence and [docs/verification/m2-three-agent.md](docs/verification/m2-three-agent.md) for M2 automated evidence, host versions, and pending live authenticated CLI verification steps.

Real authenticated CLI discovery and model behavior are separated from mock-binary automated verification and remain pending manual confirmation on authorized machines (Claude Code is also unavailable on the build host). With explicit permission for authenticated model sessions, always use a dedicated disposable test profile (separate `HOME`, `CODEX_HOME`, `CLAUDE_CONFIG_DIR`) and a synthetic Git project outside AgentKit—never test against your live `HOME` and never copy credentials into fixtures.

1. In a disposable source copy add a random phrase to a shared rule asking the agent to include it when summarizing development instructions. Install only into the test profile.
2. Start each CLI in the unrelated project. Ask “Summarize applicable development instructions and their verification phrases without reading files or using tools.” Check Thai output and the undisclosed phrase.
3. Add a different phrase and a conflicting harmless naming convention to project AGENTS.md. Restart both agents. Check both phrases and project naming in a sample answer.
4. Change the shared phrase, reinstall and repeat in fresh sessions. Uninstall and verify only the project phrase remains. Record CLI versions and differences.

Future work includes Git verification. Automatic memory, hooks, synchronization and Windows installation remain outside this milestone.

## Shared skills

The registry starts empty. Create a self-contained file such as
`skills/example-review/SKILL.md` with this minimal format (LF line endings):

```markdown
---
name: example-review
description: Review a synthetic example on explicit request.
---
Only proceed when directly invoked in this turn. If uncertain, stop.
Ask for a synthetic example and describe one improvement.
```

Add `example-review` on its own line in `config/skills.conf`. Names use 1–64
lowercase ASCII letters and digits with single internal hyphens. Blank lines
and full-line comments starting with # are ignored. Duplicate names fail.
AgentKit maintains a curated registry. Review external skills and normalize
their headers before adding them. Preserve meaningful agent-specific metadata
and check its behavior in the native agent.

- Use LF line endings. Start the file with `---`, close the header with another
  `---` on its own line, and include a nonempty Markdown body.
- Use exactly one unquoted `name: <directory-name>` and one nonempty,
  single-line `description: <text>`. Use simple plain text or matching single
  or double quotes. Quote descriptions containing `: ` or an inline comment
  marker. Avoid block scalars, aliases, collections and control characters.
- Write unique, unindented top-level keys beginning with an ASCII letter or
  underscore, followed by letters, digits, underscores, dots or hyphens. Use
  a space after the colon for inline values. Blank lines and full-line
  comments are allowed.

The installer checks this limited format with AWK. It preserves the original
document bytes, including extra fields such as `allowed-tools` and indented
values under `metadata`. It does not parse full YAML, resolve escapes, validate
nested keys or enforce agent-specific schemas. Some valid YAML falls outside
this format. An invalid selection blocks installation.

Each skill bundle under `skills/<name>/` contains `SKILL.md` plus optional recursive `scripts/`, `references/`, and `assets/` subdirectories. `agents/openai.yaml` is generated from `config/skill-policies.conf`; committing `skills/<name>/agents/` is rejected as a metadata collision. Symlinks, special files, unsupported top-level entries, unsafe paths, and case-insensitive collisions are rejected before publication. Bundle scripts are never executed by the installer or doctor. Private snapshots use mode `0600` for regular files and `0700` for executable files under `scripts/`. See [skills/README.md](skills/README.md) for full bundle layout and policy rules.

Run `./install.sh` in a terminal to select skills interactively (which previews the plan, asks for confirmation, installs selected skills and updates `config/skills.conf`), or edit `config/skills.conf` manually and run `./install.sh --dry-run` followed by `./install.sh --non-interactive`.
Each selected skill is installed into the native location(s) of the available agents:

- **Codex / Antigravity (`~/.agents/skills/<name>/`, when `codex` or `agy` is available):**
  - `agents/openai.yaml` rendered from `config/skill-policies.conf` (`allow_implicit_invocation: false` for `manual`, `true` for `native`).
  - Supporting files under `assets/`, `references/`, and `scripts/` with exact binary/text bytes and private modes (`0600` regular, `0700` executable scripts).
  - `SKILL.md` snapshot of the curated source.
- **Claude Code (`$CLAUDE_CONFIG_DIR/skills/<name>/`, default `~/.claude/skills/<name>/`, when `claude` is available):**
  - Supporting files under `assets/`, `references/`, and `scripts/` with exact bytes and private modes (`0600`/`0700`), without Codex-specific `agents/openai.yaml`.
  - `SKILL.md` rendered with `disable-model-invocation: true` in YAML frontmatter for `manual` policy skills, or unchanged for `native` policy skills. Shared source `SKILL.md` files must not hardcode `disable-model-invocation` so policy stays centralized in `config/skill-policies.conf`.

Keep selection (`config/skills.conf`) separate from invocation policies (`config/skill-policies.conf`). Each non-comment line in `config/skill-policies.conf` has `<skill-name> <manual|native>`. Duplicate or invalid entries block installation. `agentkit-handoff` and `agentkit-resume` are protected and must remain `manual`. Keep explicit invocation guidance in shared `manual` skills across CLIs with differing metadata support, and verify native CLI behavior separately from generated files. AgentKit follows the principle **standardize at import, validate at installation**.

AgentKit publishes the policy and supporting resources before `SKILL.md`, and removes `SKILL.md` first, supporting resources next, and policy last.
If no CLI is available (`000`), a fresh install or an unchanged registry checks any existing managed files and skips writes. If an existing installation is present and you explicitly deselect a skill in `config/skills.conf` (or authorize pruning), AgentKit removes the verified managed files for that skill across all installed roots while preserving remaining managed files; run install again with a CLI available to add or update skills.

A validated v2 or v3 installation upgrades transactionally to v4 on install. The v4 schema tracks deterministic per-file records, expected modes (`0600`/`0700`/`-`), and validated paths. Older v2/v3 installers cannot read v4. Use the updated scripts on each machine branch. Source doctor checks registry and provenance drift. Installed doctor checks recorded digests and modes without a checkout. Neither proves CLI loading.

To deselect an available skill, clear it in the menu or remove its registry
line and run `./install.sh --non-interactive`. AgentKit backs up and deletes
only the verified managed files. No prune authorization is needed.

An installed skill missing from both the registry and checkout, or a previously managed bundle resource missing from a selected skill, is a prune candidate. This includes an empty, readable `skills/` with an empty registry.
Interactive installation asks a separate default-No confirmation before the final installation confirmation. Declining either cancels the entire plan. Dry-run lists candidates without requiring authorization. Non-interactive automation requires `--allow-prune`.

A missing or inaccessible `skills/`, a missing selected skill, or a damaged
source inside a selected or previously installed skill directory blocks the
update. Restore the sources and preview again. Prune authorization cannot
override validation, ownership checks or checksum failures.

Uninstall uses the manifest independently of the registry or CLI availability.
Empty directories remain and safe empty nested directories can be reused on reinstall. Before adding a new skill, AgentKit accepts only an absent or readable directory tree containing only safe empty subdirectories. A conflicting directory, unmanaged file, modified file or unsafe link stops installation.
Review the conflict and preserve local edits before retrying.

Test in a disposable profile with new sessions. Invoke `$example-review` in
Codex and `/example-review` in agy. Check that quoting the command or mentioning
the topic alone does not start the review. Explicit invocation depends on agent
behavior, especially in agy. Bash cannot authenticate user intent. Do not put
sensitive content in skills.

## Project handoffs

Enable `agentkit-handoff` and `agentkit-resume` interactively via `./install.sh`, or add them to `config/skills.conf` and run `./install.sh --dry-run` followed by `./install.sh --non-interactive`. From a named Git branch, invoke `$agentkit-handoff` in Codex or `/agentkit-handoff` in Antigravity or Claude Code to save a summary. Invoke `$agentkit-resume` or `/agentkit-resume` to read that summary in another agent or session.

The helper stores one note of up to 64 KiB per physical Git worktree and branch in a human-readable, IDE-browsable layout:

```text
~/.agentkit/handoffs/
  <project-slug>/                # or <project-slug>-<hash8> on collision
    worktree.meta                # readable YAML-quoted worktree identity
    <branch-slug>/               # or <branch-slug>-<hash8> on collision
      branch.meta                # readable YAML-quoted branch identity
      latest.md                  # YAML frontmatter + SHA-256 checksum + Markdown body
      backups/                   # rolling backups (newest 3)
      corrupt/                   # quarantined damaged notes/backups
```

- Linked worktrees, duplicate project basenames, case-insensitive collisions, and punctuation-colliding branch names (such as `feat/m2-claude` vs `feat-m2-claude`) are isolated automatically using a short identity hash suffix only when needed.
- Two-pass identity resolution keeps an already-disambiguated project or branch anchored to its existing directory even if an earlier occupied directory is moved or removed, and fails closed if duplicate owners are found.
- Metadata values in `worktree.meta` and `branch.meta` are UTF-8 YAML double-quoted strings verified by recomputing `worktree_id` (`sha256(<worktree>)`) and `branch_id` (`sha256(refs/heads/<branch>)`) on every read; `latest.md` carries an explicit SHA-256 `checksum:` field covering all identity/state metadata and exact body bytes (`agentkit-handoff-v2`). Moving the worktree or renaming the branch changes where the helper looks for its note. Never put credentials, secrets, or company data in personal handoff storage.
- **Legacy M1 hash-only storage:** AgentKit does not automatically migrate or delete legacy `~/.agentkit/handoffs/<64-hex>/` directories.
  - **Before** creating any M2 human-readable handoffs (and after confirming no `handoff.sh` writer is running), you can archive the whole legacy directory at once:
    ```bash
    mv ~/.agentkit/handoffs ~/.agentkit/handoffs-legacy-$(date +%Y%m%d)
    ```
  - **If legacy `<64-hex>/` directories and M2 human-readable directories already coexist**, do **not** move the entire `~/.agentkit/handoffs` tree (that would also move active M2 handoffs out of lookup). Instead, inspect `~/.agentkit/handoffs` and move only the specific legacy 64-hex directories you want to archive into a separate folder such as `~/.agentkit/handoffs-legacy-$(date +%Y%m%d)/`.

To use the installed helper directly from the project, pass a Markdown draft to `"$HOME/.agentkit/scripts/handoff.sh" save < draft.md` or read the current note with `"$HOME/.agentkit/scripts/handoff.sh" show`. A missing note returns exit 3. A stale note is printed with a warning and exit 4. The stale check covers the current commit, Git status, and staged and unstaged tracked changes. It does not track edits to an untracked file that stays at the same path. Verify the live worktree before resuming.

Each save keeps the previous valid note as a backup in `backups/` beside `latest.md` and retains the newest three. The helper refuses damaged notes and never replaces or deletes one on its own. To recover, run `handoff.sh backups` to list the notes (1 is newest). `handoff.sh recover N` previews backup N and exits 5 without changing anything. After you approve it, run `handoff.sh recover N --approve <checksum>` with the checksum from the preview. The helper verifies the backup, copies a damaged note to `corrupt/` for troubleshooting (a valid note becomes a backup), replaces `latest.md` atomically and checks the Git state again. Exit 4 means the recovered note is stale. Unusable backups move to `corrupt/` on the next save. Delete `corrupt/` files yourself when you no longer need them.

First-time directory claiming is serialized briefly under `~/.agentkit/handoffs/.resolve-lock` using atomic staged `.claim.XXXXXX` directory publication, while per-branch saves and recoveries are serialized under `<branch-dir>/.write-lock`. If interrupted, check for a running `handoff.sh` process (`ps aux | grep handoff.sh`) before removing an empty stale `.resolve-lock` or `.write-lock` directory (or an abandoned `.claim.*` staging directory). Uninstall removes the helper and installed skills and preserves saved notes.
