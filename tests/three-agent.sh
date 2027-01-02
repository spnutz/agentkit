#!/bin/bash
set -euo pipefail
set -E
if [[ ${1:-} != isolated ]]; then
    t=$(mktemp -d /private/tmp/agentkit-three-agent.XXXXXX)
    trap 'rm -rf "$t"' EXIT
    env -i TMPDIR="$t" HOME="$t/home" PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        AGENTKIT_DISABLE_BUNDLED=1 /bin/bash "$0" isolated "$t"
    exit
fi
t=$2
[[ $t = /private/tmp/agentkit-three-agent.* && $HOME = "$t/home" && ! -e $HOME ]]
trap 'echo "Failure at line $LINENO"; cat "$t/log" 2>/dev/null || true' ERR
: > "$t/log"
mkdir "$HOME" "$t/bin" "$t/repo"
src_repo=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$src_repo"
source tests/helpers.bash
copy_installer_fixture "$t/repo"
cd "$t/repo"
git init -qb main

bad() { if "$@" > "$t/log" 2>&1; then echo "Expected failure: $*" >&2; exit 1; fi; }

set_clis() {
    local c_on=$1 a_on=$2 l_on=$3
    rm -f "$t/bin/codex" "$t/bin/agy" "$t/bin/claude"
    if [[ $c_on = 1 ]]; then ln -s /usr/bin/true "$t/bin/codex"; fi
    if [[ $a_on = 1 ]]; then ln -s /usr/bin/true "$t/bin/agy"; fi
    if [[ $l_on = 1 ]]; then ln -s /usr/bin/true "$t/bin/claude"; fi
}

# ---------------------------------------------------------------------------
# 1. All 8 CLI availability combinations (000..111)
# ---------------------------------------------------------------------------
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf

for combo in 000 100 010 001 110 101 011 111; do
    c_on=${combo:0:1}
    a_on=${combo:1:1}
    l_on=${combo:2:1}
    combo_home="$t/combo-$combo"
    mkdir "$combo_home"
    set_clis "$c_on" "$a_on" "$l_on"

    HOME="$combo_home" ./install.sh --non-interactive > "$t/log"

    if [[ $combo = 000 ]]; then
        grep -q 'No CLI available, skipping installation' "$t/log"
        [[ -z $(ls -A "$combo_home") ]]
        # Verify repeat install, source doctor, and uninstall keep empty HOME untouched (installed doctor is N/A).
        HOME="$combo_home" ./install.sh --non-interactive > "$t/log"
        grep -q 'No CLI available, skipping installation' "$t/log"
        HOME="$combo_home" ./scripts/doctor.sh > "$t/log"
        grep -q '^Summary: .*0 failures' "$t/log"
        HOME="$combo_home" ./uninstall.sh > "$t/log"
        grep -q '^Nothing installed$' "$t/log"
        [[ -z $(ls -A "$combo_home") ]]
        continue
    fi

    # Verify global instruction files match exact CLI availability.
    if [[ $c_on = 1 ]]; then
        [[ -f "$combo_home/.codex/AGENTS.md" ]]
        grep -q 'Co-authored-by: Codex' "$combo_home/.codex/AGENTS.md"
    else
        [[ ! -e "$combo_home/.codex" ]]
    fi
    if [[ $a_on = 1 ]]; then
        [[ -f "$combo_home/.gemini/AGENTS.md" ]]
        grep -q 'Communicate in Thai' "$combo_home/.gemini/AGENTS.md"
    else
        [[ ! -e "$combo_home/.gemini" ]]
    fi
    if [[ $l_on = 1 ]]; then
        [[ -f "$combo_home/.claude/CLAUDE.md" ]]
        grep -q 'Communicate in Thai' "$combo_home/.claude/CLAUDE.md"
        grep -q 'Claude Code-specific guidance' "$combo_home/.claude/CLAUDE.md"
    else
        [[ ! -e "$combo_home/.claude" ]]
    fi

    # Verify native skill roots match exact CLI availability.
    if [[ $c_on = 1 || $a_on = 1 ]]; then
        for sk in agentkit-handoff agentkit-resume; do
            cmp "skills/$sk/SKILL.md" "$combo_home/.agents/skills/$sk/SKILL.md"
            grep -qx '  allow_implicit_invocation: false' "$combo_home/.agents/skills/$sk/agents/openai.yaml"
        done
    else
        [[ ! -e "$combo_home/.agents" ]]
    fi
    if [[ $l_on = 1 ]]; then
        for sk in agentkit-handoff agentkit-resume; do
            [[ -f "$combo_home/.claude/skills/$sk/SKILL.md" ]]
            grep -qx 'disable-model-invocation: true' "$combo_home/.claude/skills/$sk/SKILL.md"
            [[ ! -e "$combo_home/.claude/skills/$sk/agents" ]]
        done
    fi

    # Idempotency (no-op repeat install), both doctors, and safe uninstall.
    snap=$(snapshot_state "$combo_home")
    HOME="$combo_home" ./install.sh --non-interactive > "$t/log"
    grep -q 'install changes: 0' "$t/log"
    assert_state "$snap" "$combo_home"

    HOME="$combo_home" ./scripts/doctor.sh > "$t/log"
    grep -q '^Summary: .*0 failures' "$t/log"
    HOME="$combo_home" "$combo_home/.agentkit/scripts/doctor.sh" > "$t/log"
    grep -q '^Summary: .*0 failures' "$t/log"
    assert_state "$snap" "$combo_home"

    HOME="$combo_home" ./uninstall.sh > "$t/log"
    [[ ! -e "$combo_home/.agentkit/manifest.tsv" ]]
    [[ ! -e "$combo_home/.codex/AGENTS.md" ]]
    [[ ! -e "$combo_home/.gemini/AGENTS.md" ]]
    [[ ! -e "$combo_home/.claude/CLAUDE.md" ]]
    [[ ! -e "$combo_home/.agents/skills/agentkit-handoff/SKILL.md" ]]
    [[ ! -e "$combo_home/.claude/skills/agentkit-handoff/SKILL.md" ]]
done
echo "PASS all 8 CLI availability combinations (000..111): install, idempotency, doctors and uninstall"

# ---------------------------------------------------------------------------
# 2. M1 -> M2 upgrade (Codex + Antigravity -> adding Claude Code) + rollback + downgrade guard
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# 2. Authentic M1 (1d61285) -> M2 upgrade, post-rename rollback, M1 downgrade guard,
#    M2-03 SKIP revalidation, M2-07 early v3 & v4 000 deselection, M2-14 Active CLIs
# ---------------------------------------------------------------------------
if git -C "$src_repo" cat-file -e 1d61285^{commit} 2>/dev/null; then
    m1_dir="$t/m1-checkout"
    mkdir -p "$m1_dir"
    git -C "$src_repo" archive 1d61285 | tar -x -C "$m1_dir"
    git -C "$m1_dir" init -qb main
    printf '%s\n' agentkit-handoff agentkit-resume > "$m1_dir/config/skills.conf"

    # Install authentic M1 (1d61285) directly into $HOME (110) with pre-existing CRLF 0640 CLAUDE.md.
    set_clis 1 1 0
    (cd "$m1_dir" && ./install.sh --non-interactive > "$t/log")
    [[ ! -e "$HOME/.claude" ]]
    mkdir -p -m 700 "$HOME/.claude" "$HOME/.agentkit/backups"
    printf 'user line 1\r\nuser line 2' > "$HOME/.claude/CLAUDE.md"
    chmod 640 "$HOME/.claude/CLAUDE.md"
    cp "$HOME/.claude/CLAUDE.md" "$t/m1-claude-orig"
    cp "$HOME/.agentkit/manifest.tsv" "$t/m1-manifest-orig"
    cp "$HOME/.agentkit/scripts/common.sh" "$t/m1-common-orig"
    cp "$HOME/.agentkit/scripts/handoff.sh" "$t/m1-handoff-orig"

    # M2-11: Inject post-rename failure on Claude agentkit-resume/SKILL.md on the authentic M1 HOME.
    set_clis 1 1 1
    mkdir -p -m 700 "$HOME/.claude/skills/agentkit-handoff" "$HOME/.claude/skills/agentkit-resume"
    m1_snap=$(snapshot_state --rollback "$HOME" "$PWD/config")
    inject_post_rename_error "$HOME/.claude/skills/agentkit-resume/SKILL.md"
    bad ./install.sh --non-interactive
    verify_publish_failure
    backup_dir=$(sed -n 's/^.*Backup //p' "$t/log")
    assert_state "$m1_snap" --rollback --exclude-backup "$backup_dir" "$HOME" "$PWD/config"
    cmp "$t/m1-claude-orig" "$HOME/.claude/CLAUDE.md"
    [[ $(stat -f %Lp "$HOME/.claude/CLAUDE.md") = 640 ]]
    cmp "$t/m1-manifest-orig" "$HOME/.agentkit/manifest.tsv"
    cmp "$t/m1-common-orig" "$HOME/.agentkit/scripts/common.sh"
    cmp "$t/m1-handoff-orig" "$HOME/.agentkit/scripts/handoff.sh"

    # M2-11: Also inject post-rename failure on manifest.tsv during authentic M1 -> M2 upgrade.
    inject_post_rename_error "$HOME/.agentkit/manifest.tsv"
    bad ./install.sh --non-interactive
    verify_publish_failure
    backup_dir2=$(sed -n 's/^.*Backup //p' "$t/log")
    rm -rf "$backup_dir"
    assert_state "$m1_snap" --rollback --exclude-backup "$backup_dir2" "$HOME" "$PWD/config"
    cmp "$t/m1-claude-orig" "$HOME/.claude/CLAUDE.md"
    [[ $(stat -f %Lp "$HOME/.claude/CLAUDE.md") = 640 ]]
    cmp "$t/m1-manifest-orig" "$HOME/.agentkit/manifest.tsv"
    rm -rf "$backup_dir2"

    # Now apply the authentic M1 -> M2 upgrade cleanly.
    ./install.sh --non-interactive > "$t/log"
    grep -q "^UNCHANGED $HOME/.codex/AGENTS.md" "$t/log"
    grep -q "^UNCHANGED $HOME/.gemini/AGENTS.md" "$t/log"
    grep -q "^UNCHANGED $HOME/.agents/skills/agentkit-handoff/agents/openai.yaml" "$t/log"
    grep -q "^UPDATE $HOME/.agents/skills/agentkit-handoff/SKILL.md" "$t/log"
    grep -q "^UPDATE $HOME/.claude/CLAUDE.md" "$t/log"
    grep -q "^CREATE $HOME/.claude/skills/agentkit-handoff/SKILL.md" "$t/log"
    [[ $(stat -f %Lp "$HOME/.claude/CLAUDE.md") = 640 ]]
    ./scripts/doctor.sh > "$t/log"
    grep -q '^Summary: .*0 failures' "$t/log"
    "$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
    grep -q '^Summary: .*0 failures' "$t/log"

    # Authentic M1 (1d61285) installer, dry-run, doctor, and uninstall MUST fail closed with zero mutations.
    m2_snap=$(snapshot_state "$HOME")
    for m1_cmd in "./install.sh --non-interactive" "./install.sh --dry-run" "./scripts/doctor.sh" "./uninstall.sh"; do
        m1_rc=0
        (cd "$m1_dir" && $m1_cmd > "$t/log" 2>&1) || m1_rc=$?
        [[ $m1_rc = 1 ]]
        grep -q 'corrupt manifest' "$t/log"
        assert_state "$m2_snap" "$HOME"
    done

    # M2-15: Codex-only M1 install with an unrelated symlink ~/.claude -> ~/dot must pass M2 doctor & uninstall.
    m15_home="$t/m15-home"
    mkdir -p "$m15_home/dot"
    ln -s "$m15_home/dot" "$m15_home/.claude"
    set_clis 1 0 0
    (cd "$m1_dir" && HOME="$m15_home" ./install.sh --non-interactive > "$t/log")
    HOME="$m15_home" ./scripts/doctor.sh > "$t/log"
    grep -q '^Summary: .*0 failures' "$t/log"
    HOME="$m15_home" ./uninstall.sh > "$t/log"
    [[ -L "$m15_home/.claude" && ! -e "$m15_home/.agentkit/manifest.tsv" ]]
    # Fresh M2 Codex-only install with symlink ~/.claude must also succeed cleanly.
    HOME="$m15_home" ./install.sh --non-interactive > "$t/log"
    HOME="$m15_home" "$m15_home/.agentkit/scripts/doctor.sh" > "$t/log"
    grep -q '^Summary: .*0 failures' "$t/log"
    HOME="$m15_home" ./uninstall.sh > "$t/log"
    [[ -L "$m15_home/.claude" ]]

    # Clean up CRLF user CLAUDE.md before continuing on $HOME.
    set_clis 1 1 1
    ./uninstall.sh > "$t/log"
    cmp "$t/m1-claude-orig" "$HOME/.claude/CLAUDE.md"
    [[ $(stat -f %Lp "$HOME/.claude/CLAUDE.md") = 640 ]]
    rm -rf "$HOME/.claude" "$HOME/.agentkit/backups"
    ./install.sh --non-interactive > "$t/log"
else
    echo "SKIP authentic M1 (1d61285) cross-version block (commit unavailable)"
    set_clis 1 1 0
    ./install.sh --non-interactive > "$t/log"
    set_clis 1 1 1
    ./install.sh --non-interactive > "$t/log"
fi

# M2-07: Early v3 fixture (without scripts/handoff.sh) explicitly deselecting a skill under 000.
v3_home="$t/v3-000-home"
mkdir "$v3_home"
set_clis 1 1 0
HOME="$v3_home" ./install.sh --non-interactive > "$t/log"
rm "$v3_home/.agentkit/scripts/handoff.sh"
tail -n +2 "$v3_home/.agentkit/manifest.tsv" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v3"; print; next} $1!="scripts/handoff.sh" {NF=6; print}' > "$t/v3-payload"
write_manifest "$t/v3-payload" "$v3_home/.agentkit/manifest.tsv"
HOME="$v3_home" "$v3_home/.agentkit/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
set_clis 0 0 0
printf 'agentkit-handoff\n' > config/skills.conf
HOME="$v3_home" ./install.sh --non-interactive > "$t/log"
[[ ! -e "$v3_home/.agents/skills/agentkit-resume/SKILL.md" ]]
[[ -f "$v3_home/.agents/skills/agentkit-handoff/SKILL.md" ]]
[[ -x "$v3_home/.agentkit/scripts/handoff.sh" ]]
v3_after=$(snapshot_state "$v3_home")
HOME="$v3_home" ./install.sh --non-interactive > "$t/log"
grep -q 'No CLI available, skipping installation' "$t/log"
assert_state "$v3_after" "$v3_home"
HOME="$v3_home" "$v3_home/.agentkit/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
HOME="$v3_home" ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
HOME="$v3_home" ./uninstall.sh > "$t/log"
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf
set_clis 1 1 1

# M2-03: Concurrent edit to SKIPped targets (Claude skill, shared skill, global block) under .lock MUST abort.
cp shared/rules/general.md "$t/general.orig"
set_clis 1 1 0
printf '\n- Temporary rule trigger for SKIP revalidation.\n' >> shared/rules/general.md
inject_lock_hook "printf '\n# user edit\n' >> \"$HOME/.claude/skills/agentkit-resume/SKILL.md\""
bad ./install.sh --non-interactive
verify_lock_hook
grep -q "Stale plan: destination changed $HOME/.claude/skills/agentkit-resume/SKILL.md" "$t/log"
grep -q '# user edit' "$HOME/.claude/skills/agentkit-resume/SKILL.md"
# Restore edited skill and verify SKIPped global block (~/.claude/CLAUDE.md) also aborts.
sed -i '' '/^# user edit$/d' "$HOME/.claude/skills/agentkit-resume/SKILL.md"
sed -i '' '$ { /^$/d; }' "$HOME/.claude/skills/agentkit-resume/SKILL.md"
inject_lock_hook "printf '\nuser block edit\n' >> \"$HOME/.claude/CLAUDE.md\""
bad ./install.sh --non-interactive
verify_lock_hook
grep -q "Stale plan: destination changed $HOME/.claude/CLAUDE.md" "$t/log"
grep -q 'user block edit' "$HOME/.claude/CLAUDE.md"
sed -i '' '/^user block edit$/d' "$HOME/.claude/CLAUDE.md"
sed -i '' '$ { /^$/d; }' "$HOME/.claude/CLAUDE.md"
# Mirror case (001): SKIPped shared skill (~/.agents/skills/agentkit-resume/SKILL.md) aborts under .lock.
set_clis 0 0 1
inject_lock_hook "printf '\n# shared edit\n' >> \"$HOME/.agents/skills/agentkit-resume/SKILL.md\""
bad ./install.sh --non-interactive
verify_lock_hook
grep -q "Stale plan: destination changed $HOME/.agents/skills/agentkit-resume/SKILL.md" "$t/log"
grep -q '# shared edit' "$HOME/.agents/skills/agentkit-resume/SKILL.md"
sed -i '' '/^# shared edit$/d' "$HOME/.agents/skills/agentkit-resume/SKILL.md"
sed -i '' '$ { /^$/d; }' "$HOME/.agents/skills/agentkit-resume/SKILL.md"
cp "$t/general.orig" shared/rules/general.md
set_clis 1 1 1
"$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"

# M2-07: Explicit skill deselection with 000 (no CLI on PATH) removes deselected skills across both roots.
set_clis 0 0 0
# Unchanged registry with 000 still skips with zero mutations.
snap_000=$(snapshot_state "$HOME" "$PWD/config")
./install.sh --non-interactive > "$t/log"
grep -q 'No CLI available, skipping installation' "$t/log"
assert_state "$snap_000" "$HOME" "$PWD/config"
# Deselecting agentkit-resume with 000 removes it from BOTH ~/.agents/skills and ~/.claude/skills.
printf 'agentkit-handoff\n' > config/skills.conf
./install.sh --non-interactive > "$t/log"
[[ ! -e "$HOME/.agents/skills/agentkit-resume/SKILL.md" ]]
[[ ! -e "$HOME/.claude/skills/agentkit-resume/SKILL.md" ]]
[[ -f "$HOME/.agents/skills/agentkit-handoff/SKILL.md" ]]
[[ -f "$HOME/.claude/skills/agentkit-handoff/SKILL.md" ]]
[[ -f "$HOME/.claude/CLAUDE.md" ]]
"$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
# Re-enable both skills with all 3 CLIs for subsequent checks.
set_clis 1 1 1
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf
./install.sh --non-interactive > "$t/log"

# M2-14: Interactive menu displays Claude in Active CLIs for 001 and 111.
set_clis 0 0 1
printf 'q\n' | AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log"
grep -qx 'Active CLIs: claude' "$t/log"
set_clis 1 1 1
printf 'q\n' | AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log"
grep -qx 'Active CLIs: codex, agy, claude' "$t/log"

# Manifest validation rejects orphaned claude-skills without claude agent, or claude records under v3 header.
cp "$HOME/.agentkit/manifest.tsv" "$t/m2-valid"
snap_m2=$(snapshot_state "$HOME")
tail -n +2 "$t/m2-valid" | grep -v '^claude	' > "$t/bad-orphan"
write_manifest "$t/bad-orphan" "$HOME/.agentkit/manifest.tsv"
bad ./install.sh --non-interactive
grep -q 'corrupt manifest' "$t/log"
bad ./uninstall.sh
grep -q 'corrupt manifest' "$t/log"
tail -n +2 "$t/m2-valid" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v3"; print; next} {NF=6; print}' > "$t/bad-v3"
write_manifest "$t/bad-v3" "$HOME/.agentkit/manifest.tsv"
bad ./install.sh --non-interactive
grep -q 'corrupt manifest' "$t/log"
cp "$t/m2-valid" "$HOME/.agentkit/manifest.tsv"
echo "PASS M1 -> M2 upgrade, rollback on failure, and manifest integrity guards"

# ---------------------------------------------------------------------------
# 3. Complete bundles, per-skill invocation policies, publish/remove order & prune across both roots
# ---------------------------------------------------------------------------
mkdir -p skills/bundle-demo/scripts "skills/bundle-demo/references/dir with spaces" skills/bundle-demo/assets
cat > skills/bundle-demo/SKILL.md <<'EOF'
---
name: bundle-demo
description: Synthetic three-agent bundle verification skill.
---
Run this skill to verify cross-agent bundle and policy rendering.
EOF
printf '#!/bin/sh\necho ok\n' > skills/bundle-demo/scripts/run.sh
chmod 755 skills/bundle-demo/scripts/run.sh
printf 'helper text\n' > skills/bundle-demo/scripts/helper.txt
chmod 644 skills/bundle-demo/scripts/helper.txt
printf 'Nested reference guide\n' > "skills/bundle-demo/references/dir with spaces/guide.md"
printf 'bin\0data\0end' > skills/bundle-demo/assets/blob.bin

# Reject hardcoded disable-model-invocation in shared source SKILL.md.
mkdir -p skills/bad-frontmatter
cat > skills/bad-frontmatter/SKILL.md <<'EOF'
---
name: bad-frontmatter
description: Invalid hardcoded policy key.
disable-model-invocation: true
---
Body.
EOF
printf '%s\n' agentkit-handoff agentkit-resume bad-frontmatter > config/skills.conf
bad ./install.sh --non-interactive
grep -q 'Check skills/bad-frontmatter/SKILL.md' "$t/log"
rm -rf skills/bad-frontmatter

# M2-08: Claude-specific conflicts: inline & multiline user-invocable: false + manual policy, and reserved skill name 'synced'.
mkdir -p skills/user-inv-conflict skills/user-inv-multiline skills/synced
cat > skills/user-inv-conflict/SKILL.md <<'EOF'
---
name: user-inv-conflict
description: Synthetic conflict check.
user-invocable: false
allowed-tools: Read
metadata:
  owner: agentkit
---
Body.
EOF
cat > skills/user-inv-multiline/SKILL.md <<'EOF'
---
name: user-inv-multiline
description: Multiline user-invocable check.
user-invocable:
  false
---
Body.
EOF
cat > skills/synced/SKILL.md <<'EOF'
---
name: synced
description: Reserved name in Claude Code.
---
Body.
EOF
printf '%s\n' agentkit-handoff agentkit-resume user-inv-conflict > config/skills.conf
bad ./install.sh --non-interactive
grep -q 'user-invocable: false' "$t/log"
printf '%s\n' agentkit-handoff agentkit-resume user-inv-multiline > config/skills.conf
bad ./install.sh --non-interactive
grep -q 'unsupported or multiline user-invocable' "$t/log"
# Native policy allows single-line user-invocable: false in Claude and preserves extra metadata.
printf '%s\n' agentkit-handoff agentkit-resume user-inv-conflict > config/skills.conf
printf 'user-inv-conflict native\n' >> config/skill-policies.conf
./install.sh --non-interactive > "$t/log"
grep -qx 'allowed-tools: Read' "$HOME/.claude/skills/user-inv-conflict/SKILL.md"
grep -qx '  owner: agentkit' "$HOME/.claude/skills/user-inv-conflict/SKILL.md"
assert_absent 'disable-model-invocation:' "$HOME/.claude/skills/user-inv-conflict/SKILL.md"
# Reserved skill name 'synced' is rejected when Claude is active, but allowed on Codex/agy-only home.
printf '%s\n' agentkit-handoff agentkit-resume synced > config/skills.conf
bad ./install.sh --non-interactive
grep -q "reserved by Claude Code" "$t/log"
synced_home="$t/synced-codex-only"
mkdir "$synced_home"
set_clis 1 0 0
HOME="$synced_home" ./install.sh --non-interactive > "$t/log"
[[ -f "$synced_home/.agents/skills/synced/SKILL.md" ]]
set_clis 1 1 1
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf
./install.sh --non-interactive > "$t/log"
rm -rf skills/user-inv-conflict skills/user-inv-multiline skills/synced
sed -i '' '/^user-inv-conflict /d' config/skill-policies.conf

# Dry-run verifies Claude publish ordering (supporting resources before SKILL.md).
printf '%s\n' agentkit-handoff agentkit-resume bundle-demo > config/skills.conf
./install.sh --dry-run > "$t/log"
awk '/^CREATE .*\/\.claude\/skills\/bundle-demo\/scripts\/run\.sh$/ {res=NR}
     /^CREATE .*\/\.claude\/skills\/bundle-demo\/SKILL\.md$/ {doc=NR}
     END {exit !(res && doc>res)}' "$t/log"

# Install with default manual policy.
./install.sh --non-interactive > "$t/log"
grep -qx '  allow_implicit_invocation: false' "$HOME/.agents/skills/bundle-demo/agents/openai.yaml"
grep -qx 'disable-model-invocation: true' "$HOME/.claude/skills/bundle-demo/SKILL.md"
[[ ! -e "$HOME/.claude/skills/bundle-demo/agents" ]]
for root_dir in "$HOME/.agents/skills/bundle-demo" "$HOME/.claude/skills/bundle-demo"; do
    cmp skills/bundle-demo/scripts/run.sh "$root_dir/scripts/run.sh"
    cmp skills/bundle-demo/scripts/helper.txt "$root_dir/scripts/helper.txt"
    cmp "skills/bundle-demo/references/dir with spaces/guide.md" "$root_dir/references/dir with spaces/guide.md"
    cmp skills/bundle-demo/assets/blob.bin "$root_dir/assets/blob.bin"
    [[ $(stat -f %Lp "$root_dir/scripts/run.sh") = 700 ]]
    [[ $(stat -f %Lp "$root_dir/scripts/helper.txt") = 600 ]]
    [[ $(stat -f %Lp "$root_dir/assets/blob.bin") = 600 ]]
done

# Policy-only update (manual -> native) updates both Codex openai.yaml and Claude SKILL.md.
printf 'bundle-demo native\n' >> config/skill-policies.conf
./install.sh --non-interactive > "$t/log"
grep -qx '  allow_implicit_invocation: true' "$HOME/.agents/skills/bundle-demo/agents/openai.yaml"
cmp skills/bundle-demo/SKILL.md "$HOME/.claude/skills/bundle-demo/SKILL.md"
assert_absent 'disable-model-invocation:' "$HOME/.claude/skills/bundle-demo/SKILL.md"

# Resource removal requires --allow-prune and removes from both ~/.agents/skills and ~/.claude/skills.
rm "skills/bundle-demo/references/dir with spaces/guide.md"
bad ./install.sh --non-interactive
grep -q 'Pruning not authorized' "$t/log"
[[ -f "$HOME/.agents/skills/bundle-demo/references/dir with spaces/guide.md" ]]
[[ -f "$HOME/.claude/skills/bundle-demo/references/dir with spaces/guide.md" ]]
./install.sh --non-interactive --allow-prune > "$t/log"
[[ ! -e "$HOME/.agents/skills/bundle-demo/references/dir with spaces/guide.md" ]]
[[ ! -e "$HOME/.claude/skills/bundle-demo/references/dir with spaces/guide.md" ]]

# Unmanaged nested file inside Claude skill dir is preserved on deselection; SKILL.md removed before resources.
printf 'keep user note\n' > "$HOME/.claude/skills/bundle-demo/local-note.txt"
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf
./install.sh --dry-run > "$t/log"
awk '/^DELETE .*\/\.claude\/skills\/bundle-demo\/SKILL\.md$/ {doc=NR}
     /^DELETE .*\/\.claude\/skills\/bundle-demo\/scripts\/run\.sh$/ {res=NR}
     END {exit !(doc && res>doc)}' "$t/log"
./install.sh --non-interactive > "$t/log"
[[ ! -e "$HOME/.claude/skills/bundle-demo/SKILL.md" ]]
[[ ! -e "$HOME/.claude/skills/bundle-demo/scripts/run.sh" ]]
[[ -f "$HOME/.claude/skills/bundle-demo/local-note.txt" ]]
grep -qx 'keep user note' "$HOME/.claude/skills/bundle-demo/local-note.txt"
rm -rf skills/bundle-demo
sed -i '' '/^bundle-demo /d' config/skill-policies.conf
echo "PASS three-agent complete bundles, policies, publish/remove order, pruning and unmanaged preservation"

# ---------------------------------------------------------------------------
# 4. Unmanaged Claude files, missing CLI resilience, custom CLAUDE_CONFIG_DIR & warnings
# ---------------------------------------------------------------------------
# Temporarily missing Claude CLI preserves existing Claude managed files via SKIP.
set_clis 1 1 0
./install.sh --non-interactive > "$t/log"
grep -q '^SKIP claude$' "$t/log"
grep -q '^SKIP claude-skills/agentkit-handoff/SKILL.md$' "$t/log"
[[ -f "$HOME/.claude/CLAUDE.md" ]]
[[ -f "$HOME/.claude/skills/agentkit-handoff/SKILL.md" ]]

# Uninstall works cleanly even when ALL CLIs are absent from PATH.
set_clis 0 0 0
./uninstall.sh > "$t/log"
[[ ! -e "$HOME/.claude/CLAUDE.md" ]]
[[ ! -e "$HOME/.claude/skills/agentkit-handoff/SKILL.md" ]]
[[ ! -e "$HOME/.codex/AGENTS.md" ]]
[[ ! -e "$HOME/.gemini/AGENTS.md" ]]
[[ -f "$HOME/.claude/skills/bundle-demo/local-note.txt" ]]

# Custom CLAUDE_CONFIG_DIR with existing user content, warnings, and unmanaged skill protection.
set_clis 1 1 1
custom_claude="$t/custom-claude"
mkdir -p "$custom_claude/rules" "$custom_claude/skills/unmanaged-skill"
printf 'My custom Claude top note\n' > "$custom_claude/CLAUDE.md"
cp "$custom_claude/CLAUDE.md" "$t/claude-orig"
printf 'Extra rule\n' > "$custom_claude/rules/extra.md"
printf 'Local override\n' > "$custom_claude/CLAUDE.local.md"
printf 'personal skill\n' > "$custom_claude/skills/unmanaged-skill/SKILL.md"

# M2-04a, M2-04b & M2-05: Collision checks (APFS case/Unicode NFC-NFD aliases, ~/.agentkit* prefix) and control-byte rejection.
for bad_dir in \
    "$HOME/.gemini" "$HOME/.GEMINI" \
    "$HOME/.agents" "$HOME/.AGENTS" \
    "$HOME/.codex" "$HOME/.CODEX" \
    "$HOME/.agentkit" "$HOME/.AGENTKIT" "$HOME/.AGENTKIT/sub" \
    "$HOME/.agentkit-backup" "$HOME/.AGENTKIT-backup" \
    "$HOME/.codex/sub" \
    "$HOME/"$'claude\001'; do
    bad env CLAUDE_CONFIG_DIR="$bad_dir" ./install.sh --dry-run
    grep -q 'Use a separate CLAUDE_CONFIG_DIR' "$t/log"
    bad env CLAUDE_CONFIG_DIR="$bad_dir" ./install.sh --non-interactive
    grep -q 'Use a separate CLAUDE_CONFIG_DIR' "$t/log"
done
for bad_codex in \
    "$HOME/.GEMINI" "$HOME/.AGENTS" "$HOME/.AGENTKIT" \
    "$HOME/.agentkit-backup" "$HOME/.AGENTKIT-backup" \
    "$HOME/.CLAUDE" "$HOME/"$'codex\001'; do
    bad env CODEX_HOME="$bad_codex" ./install.sh --dry-run
    grep -q 'Use a separate CODEX_HOME' "$t/log"
    bad env CODEX_HOME="$bad_codex" ./install.sh --non-interactive
    grep -q 'Use a separate CODEX_HOME' "$t/log"
done
# M2-04a: Unicode NFC vs NFD and Unicode case-folding aliases on APFS must be rejected before creating directories.
bad env CODEX_HOME="$HOME/"$'caf\xc3\xa9' CLAUDE_CONFIG_DIR="$HOME/"$'cafe\xcc\x81' ./install.sh --dry-run
grep -q 'Use a separate CLAUDE_CONFIG_DIR' "$t/log"
bad env CODEX_HOME="$HOME/"$'caf\xc3\xa9' CLAUDE_CONFIG_DIR="$HOME/"$'cafe\xcc\x81' ./install.sh --non-interactive
grep -q 'Use a separate CLAUDE_CONFIG_DIR' "$t/log"
bad env CODEX_HOME="$HOME/"$'\xc3\x84cfg' CLAUDE_CONFIG_DIR="$HOME/"$'\xc3\xa4cfg' ./install.sh --non-interactive
grep -q 'Use a separate CLAUDE_CONFIG_DIR' "$t/log"
# Verify zero files were created in HOME/.agentkit or HOME/.agents by any rejected config path above.
[[ ! -e "$HOME/.agentkit/manifest.tsv" && ! -e "$HOME/.agentkit/CLAUDE.md" && ! -e "$HOME/"$'caf\xc3\xa9' ]]

# Unmanaged skill collision blocks installation without overwriting.
mkdir -p skills/unmanaged-skill
printf '%s\n' --- 'name: unmanaged-skill' 'description: Collision test.' --- 'Body.' > skills/unmanaged-skill/SKILL.md
printf '%s\n' agentkit-handoff agentkit-resume unmanaged-skill > config/skills.conf
bad env CLAUDE_CONFIG_DIR="$custom_claude" ./install.sh --non-interactive
grep -q "Review existing skill directory $custom_claude/skills/unmanaged-skill" "$t/log"
grep -qx 'personal skill' "$custom_claude/skills/unmanaged-skill/SKILL.md"
rm -rf skills/unmanaged-skill
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf

# Clean install with custom CLAUDE_CONFIG_DIR + warnings check.
CLAUDE_CONFIG_DIR="$custom_claude" CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 ./install.sh --non-interactive > "$t/log"
grep -q "Review additional rules $custom_claude/CLAUDE.local.md" "$t/log"
grep -q "Review additional rules $custom_claude/rules/extra.md" "$t/log"
grep -q 'CLAUDE_CODE_DISABLE_CLAUDE_MDS is set' "$t/log"
grep -q 'My custom Claude top note' "$custom_claude/CLAUDE.md"
grep -q '<!-- agentkit:start -->' "$custom_claude/CLAUDE.md"
grep -qx 'disable-model-invocation: true' "$custom_claude/skills/agentkit-handoff/SKILL.md"

# Uninstall restores original user CLAUDE.md bytes exactly and preserves unmanaged skill.
CLAUDE_CONFIG_DIR="$custom_claude" ./uninstall.sh > "$t/log"
cmp "$t/claude-orig" "$custom_claude/CLAUDE.md"
grep -qx 'personal skill' "$custom_claude/skills/unmanaged-skill/SKILL.md"
echo "PASS unmanaged file preservation, missing CLI resilience, custom CLAUDE_CONFIG_DIR and warnings"

# ---------------------------------------------------------------------------
# 5. All 6 directed cross-agent skill-doc + helper handoff/resume round-trips
# ---------------------------------------------------------------------------
set_clis 1 1 1
./install.sh --non-interactive > "$t/log"
helper=$HOME/.agentkit/scripts/handoff.sh

skill_doc_for() {
    local agent=$1 skill=$2
    if [[ $agent = claude ]]; then
        printf '%s/.claude/skills/%s/SKILL.md' "$HOME" "$skill"
    else
        printf '%s/.agents/skills/%s/SKILL.md' "$HOME" "$skill"
    fi
}

work_proj="$t/projects/mondee"
git init -qb develop "$work_proj"
cd "$work_proj"
printf 'base\n' > app.txt
git add app.txt

for pair in \
    "codex:agy" \
    "agy:codex" \
    "codex:claude" \
    "claude:codex" \
    "agy:claude" \
    "claude:agy"; do
    src_agent=${pair%%:*}
    dst_agent=${pair#*:}
    src_doc=$(skill_doc_for "$src_agent" agentkit-handoff)
    dst_doc=$(skill_doc_for "$dst_agent" agentkit-resume)
    grep -Fq '"$HOME/.agentkit/scripts/handoff.sh" save' "$src_doc"
    grep -qi 'acceptance criteria' "$src_doc"
    grep -qi 'rationale' "$src_doc"
    grep -qi 'worktree' "$src_doc"
    grep -Fq '"$HOME/.agentkit/scripts/handoff.sh" show' "$dst_doc"
    grep -qi 'scope mismatch' "$dst_doc"

    printf '# Handoff %s -> %s\n\n- Objective: verify %s to %s transfer.\n- Scope & Acceptance Criteria: keep app.txt unchanged.\n- Decisions & Rationale: preserve minimal helper interface.\n- Pending: confirm live state.\n' \
        "$src_agent" "$dst_agent" "$src_agent" "$dst_agent" > "$t/note-$src_agent-$dst_agent.md"
    "$helper" save < "$t/note-$src_agent-$dst_agent.md" > "$t/save.log"
    expected_note="$HOME/.agentkit/handoffs/mondee/develop/latest.md"
    [[ -f $expected_note ]]
    grep -Fq "$expected_note" "$t/save.log"
    "$helper" show > "$t/resume.out"
    cmp "$t/note-$src_agent-$dst_agent.md" "$t/resume.out"
done

# Verify stale detection, rolling backups (3 kept), recovery, and retention across uninstall.
printf 'changed\n' > app.txt
status=0
"$helper" show > "$t/stale.out" 2> "$t/stale.err" || status=$?
[[ $status = 4 ]]
grep -q 'stale' "$t/stale.err"
printf 'base\n' > app.txt
[[ $(ls "$HOME/.agentkit/handoffs/mondee/develop/backups" | wc -l | tr -d ' ') = 3 ]]
"$helper" backups > "$t/backups.out"
grep -q '^Backups: 3' "$t/backups.out"

cd "$t/repo"
./uninstall.sh > "$t/log"
[[ -f "$HOME/.agentkit/handoffs/mondee/develop/latest.md" ]]
echo "PASS all 6 directed cross-agent skill-doc + helper round-trips, human-readable paths, stale detection, backups and retention"
