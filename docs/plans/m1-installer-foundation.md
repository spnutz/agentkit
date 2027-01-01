# AgentKit M1 — Installer Foundation

Approved implementation roadmap. The [M0 product specification](../product-spec.md)
defines the milestone and its exit gate. This plan uses the skill names, paths and
CLI options in the checkout reviewed at `b2e3fdf`. Each PR has its own review gate.

## Objective and constraints

Fix the installer safety findings in the [original audit](../notes/installation-and-branch-strategy.md)
before extending installation to complete bundles and per-skill policies.
Retain macOS system utilities, Bash 3.2, managed snapshots, the three entry
points, managed instruction blocks, machine branches and the existing
`config/skills.conf` selection format. Preserve private instructions, personal
skills, backups and runtime handoff data. Keep dry-run and doctor read-only.

Claude support, work memory, prompt audit, hooks, synchronization, orchestration
and handoff workflow changes are outside M1. Three-agent verification belongs to M2.

## Approved decisions

### Removal authorization

Validate discovery before computing removals. A missing or unreadable skills
root or an invalid selected skill blocks installation, even with `--allow-prune`.
An available skill explicitly deselected in the menu or registry follows normal
removal rules. List installed skills absent from both registry and checkout,
and previously managed resources missing from a selected bundle. Require a
separate default-No confirmation for these ambiguous removals or
`--allow-prune` in automation. Verify ownership and back up every removal.
Preserve unowned content and stop on managed drift. Explicit uninstall uses
the verified manifest independently of the checkout registry.

### Branch transitions

Show the installed and proposed branches in previews. Allow dry-run without
authorization. Require interactive confirmation or `--allow-branch-switch` for
non-interactive changes of installed branch. Fresh installation needs no
transition flag. Require both flags when both conditions apply.

```bash
./install.sh --non-interactive --allow-branch-switch --allow-prune
```

### Invocation policies

Keep selection separate from `config/skill-policies.conf`. Each entry contains
a skill name and one policy. Reject duplicate and invalid entries. Default
existing and new skills to `manual`. Require manual invocation for handoff and
resume. Allow individual skills to opt into native invocation.

```text
agentkit-handoff manual
agentkit-resume manual
example-review native
```

Render adapter metadata such as `agents/openai.yaml` from the resolved policy.
Keep explicit invocation guidance in shared manual skills. Verify native CLI
behavior separately from generated files.

## Architecture

- Revalidate registry bytes and identity, Git provenance, source inventory,
  manifest and destination preconditions under lock before applying a confirmed
  plan. Abort on drift. Verify backups before publishing changes.
- Record pending operations before rename or deletion. Check staged identity
  and digest before reverting a pending write. Roll back in reverse order,
  preserve concurrent edits and report recovery paths for unresolved conflicts.
  Publish the manifest before the final registry write. Keep manual recovery
  for interruptions that cannot run cleanup.
- Extend checksummed TSV to v4 with deterministic per-file records, expected
  modes and validated paths. Keep managed-block metadata and provenance.
  Read verified v2/v3 state for uninstall and transactional upgrade. Reject
  legacy v1, unknown versions and invalid manifests. Document the older
  installer compatibility boundary.
- Support `SKILL.md`, recursive `scripts/`, `references/`, `assets/` and
  supported adapter metadata. Preserve relative paths and exact bytes. Use
  file-backed SHA-256, sibling staging and verified restores for binary files.
  Use modes 0600 and 0700 for private regular and executable snapshots.
  Preserve existing global instruction metadata.
- Reject links, special files, unsafe paths, conflicting destinations and
  metadata collisions. Review unsupported bundle entries before publication.
  Publish policy and supporting resources before a fresh document. Remove
  the document first and policy last. Never execute bundle scripts during
  installation or diagnostics. Delete only verified files and support reuse
  of safe empty directories. Keep installed diagnostics independent of source.

## Pull requests in execution order

### 1. Stabilize installer regression tests

Start from the M0 baseline. Isolate machine selections, replace unreliable
negative assertions, verify rollback state and retained backups independently,
and share failure injection in the test suites. Limit changes to tests.
Guard against masking data loss by checking original bytes, unmanaged files,
backup indexes, lock cleanup and staging paths. Verify dry-run, cancellation,
failure at manifest and registry publication, no-op and fixture isolation.

### 2. Prevent unintended skill removal

After PR 1, update discovery and planning in `scripts/interactive.sh` and
`scripts/common.sh`. Apply the removal rules above, bound menu integers and
tighten minimal front matter validation. Document the automation change.
Exercise missing and unreadable roots, invalid selections, empty discovery,
explicit deselection, orphan authorization, cancellation, overflow and malformed
metadata in interactive and safety tests. Discovery errors must prevent writes.

### 3. Close rollback transaction gaps

After PR 2, track pending mutations in the shared transaction code. An identity
lookup can fail after publication but before completion accounting. Inject
post-rename, post-delete, manifest and registry errors in safety, smoke and
interactive tests. Restore verified originals, retain backups and report
conflicts when concurrent edits or recreation prevent safe rollback.

### 4. Protect installation plans from stale inputs

After PR 3, capture the original registry before selection and revalidate plan
inputs under lock. Check Git command statuses and enforce branch authorization
in shared and interactive code. Document the automation flags. Additional reads
reduce the race window. Test registry, source, manifest, revision, branch and
destination changes, Git errors, unborn and detached HEAD, preview and both
flags together. Reject stale plans before publication.

### 5. Make installations deterministic and improve diagnostics

After PR 4, canonicalize record order under the C locale in the planner.
Preserve registry comments, blank lines and retained selection order. Check
helper modes and report branch and revision drift in doctor. Extract focused
functions as needed. Allow one normalization of historical ordering. Require
zero subsequent writes across modes. Cover reverse order, comments, CRLF,
missing execute bits and source and installed doctor in installer tests.

### 6. Introduce per-skill invocation policies

After PR 5, add the policy file and validation to source planning, stale input
checks and metadata rendering. Document policy syntax in the skill guide and
README. Test defaults, mixed policies, duplicates, invalid values, protected
skills, policy-only updates, conflicts, rollback and no-op in smoke and handoff
tests. Preserve manual skill guidance across different CLI capabilities.

### 7. Introduce manifest v4 and binary-safe file operations

After PR 6, extend the manifest parser, writer and transaction code before
expanding production inventory. Update interactive version reporting and
recovery instructions. Use historical v2/v3 fixtures in smoke, interactive,
safety and bundle tests. Verify migration, rollback, corrupt and duplicate
records, invalid paths, binary NUL bytes, mode restoration, installed doctor
and manifest-only uninstall. Failed migrations must restore the previous state.

### 8. Install and reconcile complete skill bundles

After PR 7, add recursive discovery and per-file reconciliation to shared and
interactive planning. Document bundle layout. Include ambiguous resource
removal in prune authorization. Multiple files can be visible mid-update.
Test ordering, nested references, spaces, binary assets, modes, special files,
unsafe paths, case collisions, metadata conflicts, add/update/rename/removal,
rollback, unmanaged nested files and reinstall in bundle and safety suites.
Require exact bytes and repeatable installation.

### 9. Verify installer lifecycle and document recovery

After PR 8, run the lifecycle matrix below. Update README, skill guidance and
installation strategy notes. Record commands, versions, outcomes and recovery
steps in `docs/verification/m1-installer.md`. Record unavailable real CLI
checks as blocked or unverified. Use authorized disposable profiles and
synthetic projects for optional native discovery checks.

## Verification and exit criteria

Use isolated temporary homes, Git fixtures, controlled PATH and mock CLIs.
Run Bash syntax checks and the applicable smoke, interactive, handoff, safety
and bundle suites on macOS Bash 3.2.

- Pass fresh install, update, dry-run, cancellation, no-op, deselection,
  uninstall and reinstall with single, multiple and missing CLIs and custom
  CODEX_HOME. Verify bytes, file identities, modes, timestamps and backup
  inventory for read-only operations and no-op installs.
- Exercise both authorization flags independently and together. Preserve
  registry comments, unmanaged content and runtime data through the lifecycle.
- Verify v2/v3 migration and rollback under injected failures. Check original
  bytes, modes, backup indexes, lock cleanup and concurrent-edit preservation.
- Verify complete bundle contents, executable resources, per-skill invocation
  policies and both doctor entry points. Publish verification evidence and
  recovery instructions before closing M1.
