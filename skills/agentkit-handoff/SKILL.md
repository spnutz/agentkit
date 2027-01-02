---
name: agentkit-handoff
description: Save a local worktree handoff for another agent or session when the user explicitly invokes this skill.
---

Run this workflow only on an explicit invocation in the current turn. A mention or quoted example is insufficient.

In the current Git worktree, prepare a concise Markdown note with:
- Objective, approved scope, and acceptance criteria
- Completed work and pending tasks
- Key decisions and rationale
- Affected files
- Git branch, commit, and worktree path
- Test results and known issues
- Recommended next steps

Explicitly state which information is unknown or still needs verification; do not fabricate missing facts. Omit credentials, secrets, and company data. Use a sanitized summary if project details cannot be stored in personal storage.

Pass the note as literal standard input to `"$HOME/.agentkit/scripts/handoff.sh" save` from the current worktree. Do not interpolate note text into shell code. The helper replaces the latest note for the current worktree and branch. If the helper is missing or fails, report the error and keep the draft in the conversation. If it reports a damaged handoff, do not repair it. Tell the user that the `agentkit-resume` skill can review backups, and keep the draft. Report a successful save, the branch it applies to, and the saved path.
