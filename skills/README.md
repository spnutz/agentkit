# Shared Skills

Place each self-contained skill bundle under `skills/<name>/`.

## Registry Principle

AgentKit follows **standardize at import, validate at installation**:

- Normalize newly added or imported skills to AgentKit's curated front matter, invocation policy, and bundle layout when adding them to `skills/`.
- At installation and update time, the installer validates every selected and managed skill bundle deterministically and refuses invalid headers, unsupported entries, unsafe paths, case collisions, or conflicting destinations rather than repairing sources implicitly.

## Bundle Layout

Each skill directory `skills/<name>/` supports:

```text
skills/<name>/
  SKILL.md           # Required: UTF-8 text with curated front matter and body (installed 0600)
  scripts/           # Optional recursive helper files (0700 if executable in source, else 0600)
  references/        # Optional recursive reference documents (installed 0600)
  assets/            # Optional recursive text or binary assets (installed 0600)
```

Bundle rules:

- `agents/openai.yaml` is generated from `config/skill-policies.conf` for Codex/Antigravity (`~/.agents/skills/<name>/`). Do not commit an `agents/` directory inside `skills/<name>/` (metadata collisions are rejected).
- For Claude Code (`$CLAUDE_CONFIG_DIR/skills/<name>/`, default `~/.claude/skills/<name>/`), the installer renders `disable-model-invocation: true` into `SKILL.md` frontmatter for `manual` skills and omits it for `native` skills (without copying `agents/openai.yaml`). Do not hardcode `disable-model-invocation` in shared source `skills/<name>/SKILL.md` frontmatter.
- Other top-level files or directories inside `skills/<name>/` (for example `.DS_Store`, `README.md`, or unknown subdirectories) are rejected before publication.
- Symlinks (including broken links), hard links, special files (FIFOs, sockets, device nodes), control characters, and case-insensitive path collisions are rejected.
- Spaces in nested filenames and directory names are preserved. Binary assets (including embedded NUL bytes) are copied and verified with file-backed SHA-256 and `cmp`.
- Bundle scripts are never executed during installation or diagnostics.
- On install or update, adapter policy and supporting resources are published before `SKILL.md`. On removal or uninstall, `SKILL.md` is removed first, supporting resources next, and policy last.
- Previously managed bundle resources missing from a selected skill are treated as prune candidates and require separate interactive confirmation or `--non-interactive --allow-prune`.
- Unmanaged files inside an existing skill directory are preserved unless they collide with a managed destination path. Safe empty nested directories left behind by uninstall or rollback can be reused on reinstall.

## Selection vs. Invocation Policies

Skill selection and invocation policies are kept separate:

- `config/skills.conf` lists enabled skill directory names (one per line).
- `config/skill-policies.conf` maps skill names to an invocation policy (`manual` or `native`), one entry per line:

```text
# Per-skill invocation policies: <skill-name> <manual|native>
agentkit-handoff manual
agentkit-resume manual
example-review native
```

Rules for `config/skill-policies.conf`:

- Blank lines and `#`-comments are ignored; CRLF line endings are accepted.
- Duplicate skill entries, invalid skill names, unknown policies, or extra tokens block installation.
- Skills omitted from `config/skill-policies.conf` default to `manual`.
- Protected skills (`agentkit-handoff`, `agentkit-resume`) must remain `manual`.
- The installer renders native invocation policy per agent from the resolved policy: `agents/openai.yaml` (`allow_implicit_invocation: false|true`) under `~/.agents/skills/<name>/` for Codex/Antigravity, and `disable-model-invocation: true` in `SKILL.md` frontmatter (omitted for `native`) under `$CLAUDE_CONFIG_DIR/skills/<name>/` for Claude Code.
- Keep explicit invocation guidance inside shared `manual` `SKILL.md` documents so manual-only behavior stays clear across CLIs with different metadata capabilities. Verify native CLI behavior separately from generated metadata files.

See the repository [README](../README.md#shared-skills) for full front matter rules and installation commands.
