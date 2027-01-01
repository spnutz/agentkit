#!/bin/bash
set -euo pipefail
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
