# Shared Skills

Place each self-contained skill under `skills/<name>/SKILL.md`.

## Registry Principle

AgentKit follows **standardize at import, validate at installation**:

- Normalize newly added or imported skills to AgentKit's curated front matter and bundle conventions when adding them to `skills/`.
- At installation and update time, the installer validates every selected and managed skill deterministically and refuses invalid headers, unsafe paths, or conflicting destinations rather than repairing sources implicitly.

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
- The installer renders adapter metadata such as `agents/openai.yaml` from the resolved policy (`allow_implicit_invocation: false` for `manual`, `allow_implicit_invocation: true` for `native`).
- Keep explicit invocation guidance inside shared `manual` `SKILL.md` documents so manual-only behavior stays clear across CLIs with different metadata capabilities. Verify native CLI behavior separately from generated metadata files.

See the repository [README](../README.md#shared-skills) for full front matter rules and installation commands.
