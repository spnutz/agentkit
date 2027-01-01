#!/bin/bash
set -euo pipefail
set -E
if [[ ${1:-} != isolated ]]; then
    t=$(mktemp -d /private/tmp/agentkit-safety.XXXXXX)
    trap 'rm -rf "$t"' EXIT
    env -i TMPDIR="$t" HOME="$t/home" PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        AGENTKIT_DISABLE_BUNDLED=1 /bin/bash "$0" isolated "$t"
    exit
fi
t=$2
[[ $t = /private/tmp/agentkit-safety.* && $HOME = "$t/home" && ! -e $HOME ]]
trap 'echo "Failure at $LINENO"; tail "$t/log"' ERR
: > "$t/log"
mkdir "$HOME" "$t/bin" "$t/machine" "$t/clean"
cd "$(dirname "$0")/.."
source tests/helpers.bash

# Simulate a machine branch with a private selection and an extra menu item.
copy_installer_fixture "$t/machine"
cd "$t/machine"
git init -qb machine/example
printf '# machine selection\naaa-local\n' > config/skills.conf
mkdir skills/aaa-local
printf '%s\n' --- 'name: aaa-local' 'description: Local fixture' --- body > skills/aaa-local/SKILL.md
before=$(snapshot_state "$HOME" "$PWD/config")
copy_installer_fixture "$t/clean"
assert_state "$before" "$HOME" "$PWD/config"
[[ ! -e $t/clean/skills/aaa-local ]]
printf '# One skill directory name per line. No skills enabled by default.\n' | cmp - "$t/clean/config/skills.conf"

cd "$t/clean"
git init -qb main
ln -s /usr/bin/true "$t/bin/codex"
before=$(snapshot_state "$HOME" "$PWD/config")
printf 'q\n' | env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log" 2>&1
grep -Fq '[ ] 1. agentkit-handoff' "$t/log"
grep -Fq '[ ] 2. agentkit-resume' "$t/log"
grep -q 'Installation cancelled' "$t/log"
assert_absent 'aaa-local' "$t/log"
assert_state "$before" "$HOME" "$PWD/config"
echo "PASS machine registry and discovery isolation"

printf 'agentkit-resume\n' > config/skills.conf
before=$(snapshot_state "$HOME" "$PWD/config")
./install.sh --dry-run > "$t/log"
grep -Fqx "CREATE $HOME/.agents/skills/agentkit-resume/SKILL.md" "$t/log"
assert_absent 'aaa-local|agentkit-handoff/SKILL.md' "$t/log"
assert_state "$before" "$HOME" "$PWD/config"
echo "PASS selected skill preview without registry or runtime writes"

reject_install() {
    local state status=0
    state=$(snapshot_state "$HOME" config)
    ./install.sh "$@" > "$t/log" 2>&1 || status=$?
    [[ $status = 1 ]]
    assert_state "$state" "$HOME" config
}
reject_source() {
    reject_install "$@"
    assert_absent '^(CREATE|UPDATE|DELETE) ' "$t/log"
    grep -q '^\[FAIL\].*skills' "$t/log"
}

./install.sh --non-interactive > "$t/log"
dest=$HOME/.agents/skills/agentkit-resume
doc=$dest/SKILL.md
policy=$dest/agents/openai.yaml
reg=config/skills.conf
allow=(--non-interactive --allow-prune)
mv skills "$t/sources"
reject_source --dry-run
printf '# machine selection\n' > "$reg"
reject_source --non-interactive
reject_source "${allow[@]}"
AGENTKIT_FORCE_INTERACTIVE=1 reject_source < /dev/null
ln -s "$t/sources" skills
reject_source "${allow[@]}"
rm skills
touch skills
reject_source "${allow[@]}"
rm skills
mv "$t/sources" skills
for mode in 100 400; do
    chmod "$mode" skills
    reject_source "${allow[@]}"
    chmod 700 skills
done
cat > "$t/bin/ls" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$PWD/skills" ]]; then exit 1; fi
exec /bin/ls "$@"
MOCK
chmod +x "$t/bin/ls"
reject_source "${allow[@]}"
rm "$t/bin/ls"
echo "PASS missing, unsafe, inaccessible and unlistable roots"

src=skills/agentkit-resume
# Removing a valid skill from the registry needs no prune authorization.
./install.sh --non-interactive > "$t/log"
assert_absent 'Prune candidates:' "$t/log"
[[ ! -e $doc && ! -e $policy ]]
grep -Fxq '# machine selection' "$reg"
printf 'agentkit-resume\n' > "$reg"
./install.sh --non-interactive > "$t/log"
cmp "$src/SKILL.md" "$doc"
[[ -f $policy ]]
echo "PASS explicit registry deselection without prune authorization"

mv "$src/SKILL.md" "$t/original"
for header in 'description: >' 'description: "unfinished' $'description: Test\nname: agentkit-resume'; do
    printf '%s\n' --- 'name: agentkit-resume' "$header" --- body > "$src/SKILL.md"
    reject_source "${allow[@]}"
done
echo "PASS malformed selected metadata prevents planning even with prune authorization"
rm "$src/SKILL.md"
printf '# machine selection\n' > "$reg"
# An invalid installed source is not an orphan, even after registry removal.
reject_source "${allow[@]}"
printf 'agentkit-handoff\nagentkit-resume\n' > "$reg"
reject_source "${allow[@]}"
AGENTKIT_FORCE_INTERACTIVE=1 reject_source < /dev/null
ln -s "$t/original" "$src/SKILL.md"
reject_source "${allow[@]}"
rm "$src/SKILL.md"
mv "$t/original" "$src/SKILL.md"
chmod 000 "$src/SKILL.md"
reject_source "${allow[@]}"
chmod 600 "$src/SKILL.md"
chmod 100 "$src"
reject_source "${allow[@]}"
chmod 700 "$src"
mv skills "$t/sources"
mkdir skills
reject_source "${allow[@]}"
printf '# local selection\n' > "$reg"
before=$(snapshot_state "$HOME" config)
printf '\n' | env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log"
grep -Fq 'Prune these managed skills? [y/N]' "$t/log"
assert_state "$before" "$HOME" config
assert_read_only ./install.sh --dry-run > "$t/log"
grep -q 'Prune candidates: agentkit-resume' "$t/log"
reject_install --non-interactive
grep -q -- '--allow-prune' "$t/log"
assert_read_only ./scripts/doctor.sh > "$t/log"
echo "PASS invalid selections and empty discovery with installed skills"

manifest=$HOME/.agentkit/manifest.tsv
cp "$manifest" "$t/valid"
echo corrupt >> "$manifest"
reject_install "${allow[@]}"
grep -q 'corrupt manifest' "$t/log"
# Even a correctly checksummed manifest needs valid snapshot ownership.
tail -n +2 "$t/valid" | awk -F '\t' 'BEGIN {OFS=FS}
    $1=="skills/agentkit-resume/SKILL.md" {$4=0} {print}' > "$t/payload"
write_manifest "$t/payload" "$manifest"
reject_install "${allow[@]}"
grep -q 'Restore snapshot ownership' "$t/log"
cp "$t/valid" "$manifest"
for file in "$doc" "$policy"; do
    cp "$file" "$t/saved"
    echo edited >> "$file"
    reject_install "${allow[@]}"
    grep -q 'Review modified snapshot' "$t/log"
    cp "$t/saved" "$file"
done
echo private > "$dest/agents/.personal"
cp "$policy" "$t/policy"
./install.sh "${allow[@]}" > "$t/log"
backup=$(sed -n 's/^Backup //p' "$t/log")
for file in "$doc" "$policy"; do
    id=$(awk -F '\t' -v p="$file" '$2==p {print $1}' "$backup/index.tsv")
    [[ $id =~ ^[0-9]+$ && ! -e $file ]]
    if [[ $file = "$doc" ]]; then cmp "$backup/$id" "$t/sources/agentkit-resume/SKILL.md"
    else cmp "$backup/$id" "$t/policy"; fi
done
grep -Fxq private "$dest/agents/.personal"
grep -Fxq '# local selection' "$reg"
assert_read_only ./install.sh --non-interactive > "$t/log"
rmdir skills
assert_read_only "$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
./uninstall.sh > "$t/log"
grep -Fxq private "$dest/agents/.personal"
mkdir skills
./install.sh --non-interactive > "$t/log"
grep -Fq '[PASS] install completed' "$t/log"
echo "PASS authorized prune, drift protection, backup bytes and unmanaged content"

# PR 3: Close rollback transaction gaps (post-rename stat, post-rename error,
# post-delete error, concurrent edit and recreation conflict preservation).
rm "$dest/agents/.personal"
cp -R "$t/sources/agentkit-handoff" "$t/sources/agentkit-resume" skills/
printf 'agentkit-handoff\n' > "$reg"
./install.sh --non-interactive > "$t/log"
handoff_dest=$HOME/.agents/skills/agentkit-handoff
resume_dest=$HOME/.agents/skills/agentkit-resume

# 1. Post-rename stat failure on updating an existing skill doc (H2).
cp skills/agentkit-handoff/SKILL.md "$t/handoff-orig"
echo "updated line" >> skills/agentkit-handoff/SKILL.md
before=$(snapshot_state --rollback "$HOME" config)
inject_post_rename_stat_failure "$handoff_dest/SKILL.md"
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
[[ $status != 0 ]]
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$handoff_dest/SKILL.md" "$manifest"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" config
cmp "$t/handoff-orig" "$handoff_dest/SKILL.md"
cp "$t/handoff-orig" skills/agentkit-handoff/SKILL.md

# 2. Post-rename error on newly created skill file (existed=0) rolls back creation.
printf 'agentkit-handoff\nagentkit-resume\n' > "$reg"
mkdir -p "$resume_dest/agents"
before=$(snapshot_state --rollback "$HOME" config)
inject_post_rename_error "$resume_dest/SKILL.md"
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
[[ $status != 0 ]]
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$manifest"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" config
[[ ! -e $resume_dest/SKILL.md && ! -e $resume_dest/agents/openai.yaml ]]
./install.sh --non-interactive > "$t/log"

# 3. Post-delete failure during skill removal restores deleted file and prior deletes.
printf 'agentkit-handoff\n' > "$reg"
before=$(snapshot_state --rollback "$HOME" config)
inject_post_delete_failure "$resume_dest/agents/openai.yaml"
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
[[ $status != 0 ]]
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$resume_dest/SKILL.md" "$resume_dest/agents/openai.yaml" "$manifest"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" config
cmp skills/agentkit-resume/SKILL.md "$resume_dest/SKILL.md"
[[ -f $resume_dest/agents/openai.yaml ]]

# 4. Post-delete concurrent recreation preserves recreated file, restores earlier deletes, warns.
inject_post_delete_recreate "$resume_dest/agents/openai.yaml" "concurrent policy"
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
[[ $status != 0 ]]
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
grep -Fq "Rollback stopped for $resume_dest/agents/openai.yaml" "$t/log"
grep -Fq "$backup" "$t/log"
[[ $(cat "$resume_dest/agents/openai.yaml") = "concurrent policy" ]]
cmp skills/agentkit-resume/SKILL.md "$resume_dest/SKILL.md"
# Restore policy from backup to verify clean recovery.
pol_id=$(awk -F '\t' -v p="$resume_dest/agents/openai.yaml" '$2==p {print $1}' "$backup/index.tsv")
cp -p "$backup/$pol_id" "$resume_dest/agents/openai.yaml"

# 5. Post-rename concurrent edit preserves edit, warns with recovery path, rolls back prior writes.
printf 'agentkit-handoff\nagentkit-resume\n' > "$reg"
echo "v2 body" >> skills/agentkit-handoff/SKILL.md
echo "v2 body" >> skills/agentkit-resume/SKILL.md
inject_post_rename_concurrent_edit "$resume_dest/SKILL.md" "external writer edit"
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
[[ $status != 0 ]]
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
grep -Fq "Rollback stopped for $resume_dest/SKILL.md" "$t/log"
grep -Fq "$backup" "$t/log"
[[ $(cat "$resume_dest/SKILL.md") = "external writer edit" ]]
cmp "$t/handoff-orig" "$handoff_dest/SKILL.md"
echo "PASS pending rollback transactions, post-rename/post-delete recovery and conflict preservation"

# PR 4: Protect installation plans from stale inputs, Git errors and branch authorization.
# Reset clean fixture with real Git commits for branch/revision/detached tests.
cat "$t/handoff-orig" > skills/agentkit-handoff/SKILL.md
cat "$t/sources/agentkit-resume/SKILL.md" > skills/agentkit-resume/SKILL.md
cat "$t/sources/agentkit-resume/SKILL.md" > "$resume_dest/SKILL.md"
./uninstall.sh > "$t/log"
printf 'agentkit-handoff\n' > "$reg"
git config user.name "Test"
git config user.email "test@example.com"
git add -A
git commit -q -m "initial"

# Fresh install on a named branch needs no --allow-branch-switch.
git checkout -qb machine/fresh
./install.sh --non-interactive > "$t/log"
grep -Fq '[PASS] install completed' "$t/log"

# Branch switch requires authorization in non-interactive mode; dry-run needs none.
git checkout -qb machine/next
assert_read_only ./install.sh --dry-run > "$t/log"
grep -Fq 'Branch transition: machine/fresh -> machine/next' "$t/log"
reject_install --non-interactive
grep -Fq 'Branch switch not authorized' "$t/log"
./install.sh --non-interactive --allow-branch-switch > "$t/log"
grep -Fq '[PASS] install completed' "$t/log"

# Combined branch switch and prune candidate require BOTH flags.
git checkout -qb machine/pruned
rm -rf skills/agentkit-handoff
printf '# none\n' > "$reg"
assert_read_only ./install.sh --dry-run > "$t/log"
grep -Fq 'Branch transition: machine/next -> machine/pruned' "$t/log"
grep -Fq 'Prune candidates: agentkit-handoff' "$t/log"
reject_install --non-interactive
grep -Fq 'Branch switch not authorized' "$t/log"
grep -Fq 'Pruning not authorized' "$t/log"
reject_install --non-interactive --allow-branch-switch
grep -Fq 'Pruning not authorized' "$t/log"
reject_install --non-interactive --allow-prune
grep -Fq 'Branch switch not authorized' "$t/log"
./install.sh --non-interactive --allow-branch-switch --allow-prune > "$t/log"
[[ ! -e $handoff_dest/SKILL.md ]]
echo "PASS branch transition preview, authorization and combined flags"

# Detached HEAD and Git command errors must fail closed without writes.
git checkout -q --detach HEAD
reject_install --non-interactive --allow-branch-switch
grep -Fq 'Check out a named branch' "$t/log"
git checkout -q machine/pruned

# Restore handoff skill and commit so we have a committed branch.
cp -R "$t/sources/agentkit-handoff" skills/
printf 'agentkit-handoff\n' > "$reg"
git add -A
git commit --allow-empty -q -m "restore handoff"
./install.sh --non-interactive > "$t/log"

# Git status error must not be treated as clean working tree.
cat > "$t/bin/git" <<'MOCK'
#!/bin/bash
for arg in "$@"; do
    if [[ $arg = status ]]; then exit 128; fi
done
exec /usr/bin/git "$@"
MOCK
chmod +x "$t/bin/git"
reject_install --non-interactive
grep -Fq 'Cannot read Git status' "$t/log"

# Git rev-parse --verify error (128 or 1 on committed ref) must not masquerade as unborn.
cat > "$t/bin/git" <<'MOCK'
#!/bin/bash
for arg in "$@"; do
    if [[ $arg = --verify ]]; then exit 128; fi
done
exec /usr/bin/git "$@"
MOCK
chmod +x "$t/bin/git"
reject_install --non-interactive
grep -Fq 'Cannot determine Git revision' "$t/log"

cat > "$t/bin/git" <<'MOCK'
#!/bin/bash
prev=
for arg in "$@"; do
    if [[ $prev = --verify && $arg = -q ]]; then
        for a2 in "$@"; do
            if [[ $a2 = HEAD ]]; then exit 1; fi
        done
    fi
    prev=$arg
done
exec /usr/bin/git "$@"
MOCK
chmod +x "$t/bin/git"
reject_install --non-interactive
grep -Fq 'Cannot determine Git revision' "$t/log"
rm "$t/bin/git"
echo "PASS detached HEAD and Git error detection"

# Stale plan revalidation under lock: trigger each drift right after lock acquisition.
# Make sure an actual update is queued so apply_changes runs.
printf 'agentkit-handoff\nagentkit-resume\n' > "$reg"
run_stale_case() {
    local expected_msg=$1 hook_code=$2 restore_code=$3
    local pre_home pre_cfg status=0
    inject_lock_hook "$hook_code"
    ./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
    [[ $status = 1 ]]
    verify_lock_hook
    grep -Fq "$expected_msg" "$t/log"
    [[ ! -e $resume_dest/SKILL.md && ! -e $resume_dest/agents/openai.yaml ]]
    eval "$restore_code"
}

# 1. Stale registry
cp "$reg" "$t/reg-save"
run_stale_case 'Stale plan: config/skills.conf changed' \
    "printf '# edited under lock\nagentkit-handoff\n' > \"$PWD/$reg\"" \
    "cp \"$t/reg-save\" \"$reg\""

# 1b. Stale invocation policy file
cp config/skill-policies.conf "$t/pol-save"
run_stale_case 'Stale plan: config/skill-policies.conf changed' \
    "printf 'agentkit-handoff manual\nagentkit-resume manual\n# drifted\n' > \"$PWD/config/skill-policies.conf\"" \
    "cp \"$t/pol-save\" config/skill-policies.conf"

# 2. Stale source file
cp shared/rules/git.md "$t/git-rule-save"
run_stale_case 'Stale plan: source changed' \
    "printf '\n# drifted\n' >> \"$PWD/shared/rules/git.md\"" \
    "cp \"$t/git-rule-save\" shared/rules/git.md"

# 3. Stale skills directory inventory
run_stale_case 'Stale plan: skills directory changed' \
    "mkdir -p \"$PWD/skills/extra-skill\"" \
    "rmdir skills/extra-skill"

# 3b. Stale nested skill bundle inventory
run_stale_case 'Stale plan: skill bundle inventory changed' \
    "mkdir -p \"$PWD/skills/agentkit-handoff/assets\" && printf 'bin\0' > \"$PWD/skills/agentkit-handoff/assets/new.bin\"" \
    "rm -rf skills/agentkit-handoff/assets"

# 4. Stale manifest
cp "$manifest" "$t/manifest-save"
run_stale_case 'Stale plan: manifest changed' \
    "printf '# drift\n' >> \"$manifest\"" \
    "cp \"$t/manifest-save\" \"$manifest\""

# 5. Stale Git revision (new commit before apply)
orig_head=$(git rev-parse HEAD)
run_stale_case 'Stale plan: Git provenance changed' \
    "git -C \"$PWD\" commit --allow-empty -q -m 'concurrent commit'" \
    "git reset -q --soft \"$orig_head\""

# 6. Stale Git branch (branch switch before apply)
run_stale_case 'Stale plan: Git provenance changed' \
    "git -C \"$PWD\" symbolic-ref HEAD refs/heads/machine/other" \
    "git symbolic-ref HEAD refs/heads/machine/pruned"

# 7. Stale destination (new file dropped in target skill dir before apply)
run_stale_case 'Stale plan: destination changed for skill agentkit-resume' \
    "mkdir -p \"$resume_dest\" && printf 'mine\n' > \"$resume_dest/.personal\"" \
    "rm -f \"$resume_dest/.personal\""

# 8. Stale unchanged destination (existing managed file mutated before apply)
cp "$handoff_dest/SKILL.md" "$t/hdoc-save"
run_stale_case "Stale plan: destination changed $handoff_dest/SKILL.md" \
    "printf 'concurrent\n' >> \"$handoff_dest/SKILL.md\"" \
    "cp \"$t/hdoc-save\" \"$handoff_dest/SKILL.md\""

echo "PASS stale plan revalidation under lock for registry, source, inventory, manifest, Git and destination"

# PR 5: Helper execute bits check/repair and source + installed doctor branch/revision drift.
./install.sh --non-interactive > "$t/log"
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -Fq 'Installed branch and revision match checkout' "$t/log"
assert_absent 'Missing execute|Branch drift|Revision drift|review drift' "$t/log"
assert_read_only "$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
assert_absent 'Missing execute|review drift' "$t/log"

# Strip execute bit from installed handoff.sh and verify both doctors report it read-only.
chmod 600 "$HOME/.agentkit/scripts/handoff.sh"
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -Fq "Missing execute permission or wrong mode on $HOME/.agentkit/scripts/handoff.sh" "$t/log"
grep -Fq 'review drift' "$t/log"
assert_read_only "$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
grep -Fq "Missing execute permission or wrong mode on $HOME/.agentkit/scripts/handoff.sh" "$t/log"
grep -Fq 'review drift' "$t/log"
assert_read_only ./install.sh --dry-run > "$t/log"
grep -Fqx "UPDATE $HOME/.agentkit/scripts/handoff.sh" "$t/log"
./install.sh --non-interactive > "$t/log"
[[ $(stat -f %Lp "$HOME/.agentkit/scripts/handoff.sh") = 700 ]]

# Strip execute bit from installed doctor.sh as well.
chmod 600 "$HOME/.agentkit/scripts/doctor.sh"
assert_read_only /bin/bash "$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
grep -Fq "Missing execute permission or wrong mode on $HOME/.agentkit/scripts/doctor.sh" "$t/log"
./install.sh --non-interactive > "$t/log"
[[ $(stat -f %Lp "$HOME/.agentkit/scripts/doctor.sh") = 700 ]]

# Branch and revision drift reported by source doctor; installed doctor remains source-independent.
git commit --allow-empty -q -m "advance revision"
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -Fq 'Revision drift:' "$t/log"
assert_absent 'Branch drift:' "$t/log"
grep -Fq 'review drift' "$t/log"
git checkout -qb machine/drifted
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -Fq 'Branch drift: installed machine/pruned, checkout machine/drifted' "$t/log"
grep -Fq 'Revision drift:' "$t/log"
grep -Fq 'review drift' "$t/log"
assert_read_only "$HOME/.agentkit/scripts/doctor.sh" > "$t/log"
assert_absent 'Branch drift|Revision drift|review drift' "$t/log"
echo "PASS helper mode diagnostics/repair and source/installed doctor drift reporting"
