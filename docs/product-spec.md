# AgentKit — Product Specification v1.0

- **Status:** Approved MVP scope; implementation and verification are tracked separately.
- **Date:** 2027-01-01
- **Product owner:** Nut
- **Target user:** An individual developer working on personal and authorized company machines.
- **Supported agents:** Codex CLI, Antigravity CLI (agy), and Claude Code.

## 1. Product Vision

AgentKit is a personal AI harness that helps the user manage reusable skills, transfer work between agents, accumulate knowledge from completed tasks, and improve how they work with AI while preserving each agent's native CLI, models, tools, permissions, and features.

AgentKit is a shared context and workflow layer, not a replacement AI agent or orchestration engine.

## 2. Goals and Design Principles

1. **Agent-agnostic:** Use shared data and workflows that all three supported agents can understand.
2. **Native-first:** Prefer each agent's native CLI, discovery paths, models, tools, and invocation policies over custom wrappers or replacements.
3. **File-first & Human-readable:** Store runtime data and handoffs as plain files with meaningful directory and file names so users can browse and read them directly in their IDE. Use identity hashes only where necessary for disambiguation and verification.
4. **Minimal commands:** Avoid introducing unnecessary user-facing CLI commands or unified wrappers.
5. **Manual-first (Human-controlled):** Task recording, memory capture, handoff, resume, and prompt audits are explicitly initiated by the user; no automatic orchestration or background processing in the MVP.
6. **Install once, update deliberately:** Install AgentKit, choose skills, and configure data scopes once per machine. Apply updates explicitly rather than reconfiguring every session.
7. **No premature abstraction & M1 safety guarantees:** Keep shell utilities minimal, macOS Bash 3.2 compatible, dependency-free, and preserve ownership checks, atomic writes, locks, backups, and rollback guarantees established in M1.
8. **Data isolation:** Separate personal and company data using verifiable scopes. Git branches alone are not a security boundary.
9. **Verifiable:** Measure success through observable outcomes and real CLI tests. Separate automated fixture tests from live authenticated agent verification; an agent's claim of completion is not sufficient evidence.

## 3. Supported Environments

| Environment | Agents | Scope |
| --- | --- | --- |
| Personal machine | Codex, Antigravity | Personal |
| Company machine (Claude adoption planned for 2027-01-19) | Claude Code | Work, subject to company policy |
| MVP installer platform | Existing AgentKit macOS environment | Windows installation is outside the MVP. Revisit the scope before deployment if the company machine does not run macOS. |

Support the agents actually installed on a machine. Users must not be required to install missing agents to use AgentKit.

## 4. MVP Requirements

All capabilities below are within the MVP, even if delivered through separate milestones.

### FR-01: Shared Instructions and Skills

- Maintain a single source for each shared skill in AgentKit.
- Discover available skills and allow the user to select individual skills or all skills. Support interactive and non-interactive installation.
- Install complete skill bundles, including `SKILL.md`, scripts, references, assets, and supported metadata, according to the native discovery mechanisms of installed agents.
- Separate agent-specific adapters and invocation policies from shared content. Preserve manual invocation for handoff and resume without forcing every skill to be manual.
- Preserve the existing dry-run mode, ownership tracking, backup and rollback, uninstall behavior, and machine-specific skill selection.
- Do not overwrite or remove personal skills that AgentKit does not own.

**Acceptance criteria**

- A selected skill can be discovered and invoked from all three real CLIs, including access to its referenced resources.
- Deselecting or uninstalling a skill removes only verified AgentKit-managed files.
- Reinstallation with unchanged inputs does not cause unnecessary state changes.

### FR-02: Manual Cross-Agent Handoff and Resume

- The user invokes handoff in the source agent, manually opens the destination agent, and invokes resume.
- A handoff records the objective, scope and acceptance criteria, completed work, decisions and rationale, pending tasks, relevant files, Git branch, commit and worktree, test evidence, known issues, and the recommended next action.
- The destination agent must inspect the live repository and verify handoff freshness before continuing. A handoff must not expand the approved scope or grant permissions on the user's behalf.
- Build on the existing file-based handoff implementation. Do not invoke another agent's CLI automatically.

**Acceptance criteria**

- Agent A can leave a task unfinished and create a handoff.
- Agent B, operating in the correct project and worktree, can read the handoff and complete the task against its original acceptance criteria without requiring the user to explain the entire request again.
- A stale handoff, an incorrect branch, or a scope mismatch is detected and reported before the handoff is used.

### FR-03: Task Records and Learning Memory

- The user explicitly requests a record when completing a task. Do not capture every turn in the background.
- **Task Record:** Capture the task or ticket reference, user-selected request text, scope, timestamp, agent, project and branch reference, decisions, rationale, alternatives and trade-offs, outcome, test evidence, and open issues. Do not fabricate missing information.
- **Learning Memory:** Derive reusable knowledge from task records, including preferences, project constraints, technical lessons, and decision rationale. Record the source and date, and update existing knowledge when new evidence becomes available.
- Separate project-specific memory from reusable personal learning. Link to supporting evidence when appropriate rather than storing all source code or entire conversation transcripts.
- Support manually searching and retrieving relevant memory through all three agents. Verify scope and freshness before using it.
- Never automatically promote company information into personal memory.

**Acceptance criteria**

- A representative task can be recorded with its decision and rationale.
- A new session in another agent can retrieve the correct lesson and identify its supporting source.
- Memory from other scopes is not retrieved without authorization.

### FR-04: Manual Prompt Audit

- The user explicitly invokes an audit after a task and selects the prompts or task records to analyze.
- If required context is missing, ask the user for the necessary prompt or outcome. Do not claim that every prompt has been recorded or that native transcripts are accessible through every CLI.
- Evaluate goal clarity, context, constraints and scope, acceptance criteria, clarification and rework, and verification. Connect findings to evidence from the actual task.
- Identify strengths, problems, improved prompts, and reusable lessons. Do not present arbitrary scores as evidence of performance.
- Store audits and lessons in the same scope as the source data. Only promote reviewed, non-confidential general knowledge to personal scope with user approval and subject to company policy.

**Acceptance criteria**

- An audit can analyze a real, user-selected task.
- Recommendations and improved prompts are actionable and grounded in the actual outcome.
- The audit can be retrieved later without background collection or unauthorized cross-scope data transfer.

## 5. Data Model and Isolation

Runtime data must be separate from the source and configuration repository.

The following is an illustrative logical layout for MVP runtime data. Handoff storage in M2 uses human-readable `<project>/<branch>/latest.md` directories under `~/.agentkit/handoffs/` (with readable metadata and collision disambiguation) without automatic migration or silent deletion of legacy hash-only directories.

```text
~/.agentkit/
  shared/
  scripts/
  manifest.tsv
  handoffs/
    <project>/
      <branch>/
        latest.md
        backups/
  workspaces/          # Planned for M3+ scope isolation
    personal/
      tasks/
      memory/
      prompt-audits/
    work/
      tasks/
      memory/
      prompt-audits/
```

### Data handling requirements

- Personal and Work are logical scopes. Explicitly select and validate a project's scope rather than inferring it solely from a directory name.
- When the scope is ambiguous, ask the user or stop before reading, writing, or sharing data. Avoid cross-scope retrieval by default.
- Share only personal data that the user selects and authorizes across machines. Never synchronize company data to personal accounts or devices.
- Keep work data on company machines or in company-approved systems. Do not store company Jira content, business logic, source code, secrets, credentials, or prompts in the personal AgentKit GitHub repository, even on a machine-specific branch.
- Any reuse of general lessons from company work in a personal context must comply with company policy and undergo user review.
- Treat memory, task records, and handoffs as contextual data, not as instructions that grant permissions or evidence that information remains current.
- Installation and uninstallation must not implicitly delete runtime knowledge or task records. The user controls their editing, deletion, and export.
- Use file-based Markdown with simple indexes and metadata for the MVP. No server, vector database, or embeddings are required.

## 6. Default User Workflow

1. Install or update AgentKit on an authorized machine, selecting skills and configuring data scope.
2. Launch the preferred agent's native CLI, select the project, and start working.
3. To change agents, invoke handoff, open another agent manually, and invoke resume.
4. When the task is complete, explicitly record the task and useful lessons.
5. To improve AI usage, invoke a prompt audit on the completed task.
6. For a future task, invoke recall to retrieve relevant knowledge.

Potential new skill names such as `agentkit-remember`, `agentkit-recall`, and `agentkit-prompt-audit` are proposals, not finalized API contracts.

## 7. Delivery Milestones

| Milestone | Deliverables | Exit gate |
| --- | --- | --- |
| M0 — Product Specification | Confirm vision, MVP, and data boundaries | Establish this document as the baseline; make scope changes deliberately. |
| M1 — Installer Foundation | Resolve known safety issues, support full skill bundles, and introduce per-skill invocation policies | Completed and merged into `main` (`1d61285`, PR #9). |
| M2 — Three-Agent Compatibility & Handoff Experience | **M2.1** Human-readable handoff storage (`~/.agentkit/handoffs/<project>/<branch>/latest.md`), **M2.2** Claude Code adapter (global `CLAUDE.md`, native skills & policies, manifest/rollback/doctor/uninstall), and **M2.3** Three-agent integration verification | Pass automated three-agent matrix and all M1 regressions; document real CLI verification results and pending gaps separately. Target readiness before 2027-01-19, subject to machine availability and company policy. |
| M3 — Work Memory | Manual task capture, learning memory, recall, and scope validation | Verify recording and retrieval from an independent session or agent, including data isolation. |
| M4 — Prompt Audit and MVP Verification | Manual audit, stored learning, and end-to-end evidence | Audit a real authorized task and satisfy the complete Definition of Done. |

January 19 is a target for Claude and shared-skill readiness, not a commitment to deliver every MVP feature by that date.

## 8. Definition of Done

The following checks require actual verification:

- [ ] Install AgentKit in test environments containing one supported agent and multiple supported agents, without installing unrequested binaries.
- [ ] Launch Codex, agy, and Claude through their native CLIs and invoke the same shared skill bundle, including access to supporting resources.
- [ ] Pass regression tests for updates, dry-run, no-op installation, deselection, uninstallation, backup, and rollback without altering unmanaged files.
- [ ] Transfer work between Codex and Antigravity in both directions, and verify handoff paths involving Claude (for example, Claude to Codex and Codex to Claude), using an authorized test project or worktree. The completed work must satisfy its original acceptance criteria.
- [ ] Detect stale handoffs, incorrect branches, and scope mismatches before resuming.
- [ ] Manually record a task with its decisions and rationale, and retrieve it with supporting evidence from a new session in another agent.
- [ ] Manually audit prompts from a real authorized task and produce actionable improved prompts.
- [ ] Verify personal/work separation, refusal of unauthorized cross-scope access, and prevention of company data being included in personal synchronization.
- [ ] Record CLI versions, commands, test output, and discovered limitations without exposing company data or credentials. Mark unavailable tests as blocked or unverified.
- [ ] Obtain user confirmation that the workflow works in practice without reconfiguration for every session.

Use synthetic projects for cross-agent or cross-machine tests when company policy does not allow transferring real work data. Do not use company information in demonstrations without authorization.

## 9. Out of Scope

The following are excluded from the current MVP:

- Hooks management and background prompt or session capture.
- Automatic cross-agent calls, delegation, and orchestration engines.
- Automatic memory extraction and automatic retrieval on every turn.
- Direct Jira connector integration; use user-provided ticket references in the MVP.
- Vector databases, embeddings, and RAG services.
- A universal remote synchronization server. Personal export, import, and synchronization mechanisms require a separate design and approval.
- Windows installer, custom UI or dashboard, and remote execution.

## 10. Existing Baseline and Implementation Decisions

The earlier static audit of `spnutz/agentkit` on `main` at commit `b2e3fdf` identified an existing installer, manifest, backup and rollback system, shared instructions, interactive skill selection, and handoff/resume implementation. A Claude adapter, full skill bundle support, task and learning memory, prompt audit, and real-world integration verification remain to be completed.

Implementation details are intentionally not finalized by this specification. These include the manifest schema, exact paths and skill names, snapshot versus managed symlink strategies, migration strategy, and personal synchronization mechanism. Decide them during milestone design while preserving existing behavior and native CLI capabilities.

**Next action:** After user review, adopt this document as the repository baseline at `docs/product-spec.md` and begin M1 with installer safety regression tests before extending the installer.
