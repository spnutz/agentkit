#!/bin/bash
set -eu
set -o pipefail
if [[ ${1:-} != isolated ]]; then
    t=$(mktemp -d /private/tmp/agentkit.XXXXXX)
    trap 'rm -rf "$t"' EXIT
    env -i TMPDIR="$t" HOME="$t/home" PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" AGENTKIT_DISABLE_BUNDLED=1 /bin/bash "$0" isolated "$t"
    exit
fi
t=$2
[[ $t = /private/tmp/agentkit.* && $HOME = "$t/home" && ! -e $HOME ]]
trap 'echo "Failure at $LINENO"; tail "$t/log"' ERR
mkdir "$HOME" "$t/bin"
cd "$(dirname "$0")/.."
r="$t/source repo"
mkdir "$r"
source tests/helpers.bash
cp -R shared scripts codex agy claude *.sh "$r/"
cd "$r"
# A machine branch can have real skills enabled, including the fixture names.
reg=config/skills.conf
mkdir config skills
: > "$reg"
git init -qb main
for cli in codex agy; do ln -s /usr/bin/true "$t/bin/$cli"; done
i() { if [[ $# = 0 ]]; then ./install.sh --non-interactive > "$t/log"; else ./install.sh "$@" > "$t/log"; fi; }
u() { ./uninstall.sh "$@" > "$t/log"; }
bad() { if "$@" > "$t/log" 2>&1; then echo "Expected failure"; exit 1; fi; }
fail_manifest_write() {
    local before backup
    before=$(snapshot_state --rollback "$HOME" "$r/config")
    inject_publish_failure "$m"
    bad ./install.sh --non-interactive
    verify_publish_failure
    backup=$(sed -n 's/^.*Backup //p' "$t/log")
    verify_backup "$backup" "$@"
    assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
}
c=$HOME/.codex/AGENTS.md
a=$HOME/.gemini/AGENTS.md
b=$HOME/.agentkit
m=$b/manifest.tsv
assert_read_only i --dry-run
grep -q "^CREATE $c" "$t/log"
[[ -z $(ls -A "$HOME") ]]
i
grep -q 'Communicate in Thai' "$c"
grep -q 'Communicate in Thai' "$a"
s=$(snapshot_state "$HOME" config)
i
grep -q "^UNCHANGED $c" "$t/log"
assert_state "$s" "$HOME" config
u --dry-run
grep -q "^DELETE $a" "$t/log"
assert_state "$s" "$HOME" config
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent '^(WRITE|CREATE|UPDATE|DELETE) ' "$t/log"
echo "PASS fresh, spaces, repeat, dry runs, doctor"
# Build a v2 fixture from before the handoff helper was managed.
rm "$b/scripts/handoff.sh"
tail -n +2 "$m" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v2"; NF=4; print; next} $1!="scripts/handoff.sh" {NF=6; print}' > "$t/payload"
write_manifest "$t/payload" "$m"
cp "$m" "$t/v2"
dest=$HOME/.agents/skills
mkdir -p "$dest/personal" "$b/handoffs"
echo personal > "$dest/personal/SKILL.md"
echo task > "$b/handoffs/keep"
for name in alpha beta; do
    mkdir "skills/$name"
    printf '%s\n' --- "name: $name" 'description: Synthetic test' --- 'Test only.' > "skills/$name/SKILL.md"
done
printf ' # test\r\n\nalpha\r\nbeta' > "$reg"
s=$(snapshot_state "$HOME" config)
i --dry-run
assert_absent 'Changing installed branch' "$t/log"
awk '/^CREATE .*\/alpha\/agents\/openai.yaml$/ {policy=NR}
     /^CREATE .*\/alpha\/SKILL.md$/ {doc=NR}
     END {exit !(policy && doc>policy)}' "$t/log"
assert_state "$s" "$HOME" config
cat > "$t/bin/shasum" <<'MOCK'
#!/bin/bash
cat > "$TMPDIR/hash-input"
if grep -q "^$FAIL_HASH" "$TMPDIR/hash-input"; then exit 1; fi
exec /usr/bin/shasum "$@" < "$TMPDIR/hash-input"
MOCK
chmod +x "$t/bin/shasum"
for stage in policy: v4; do
    bad env FAIL_HASH="$stage" ./install.sh --non-interactive
    grep -q 'Cannot hash' "$t/log"
done
rm "$t/bin/shasum"
ln -s /usr/bin/false "$t/bin/date"
bad ./install.sh --non-interactive
grep -q 'Cannot date manifest' "$t/log"
rm "$t/bin/date"
assert_state "$s" "$HOME" config
# Empty directories may remain after rollback. Seed only the expected parents
# so the snapshot detects unexpected temporary files and staging directories.
mkdir -p "$b/backups" "$dest/alpha/agents" "$dest/beta/agents"
fail_manifest_write "$m"
cmp "$m" "$t/v2"
[[ ! -e $dest/alpha/SKILL.md && ! -e $dest/beta/agents/openai.yaml ]]
i
grep -q '^v4' "$m"
printf 'policy:\n  allow_implicit_invocation: false\n' > "$t/expected-policy"
cmp "$t/expected-policy" "$dest/alpha/agents/openai.yaml"
cmp skills/alpha/SKILL.md "$dest/alpha/SKILL.md"
steady=$(snapshot_state "$HOME" config)
i
assert_state "$steady" "$HOME" config
grep -q 'install changes: 0' "$t/log"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
cp "$m" "$t/v4"
for mutation in '$d' 's|^skills/beta/agents/|skills/gamma/agents/|' '2s/2$/1/'; do
    sed "1d;$mutation" "$t/v4" > "$t/payload"
    write_manifest "$t/payload" "$m"
    bad ./uninstall.sh
    grep -q 'corrupt manifest' "$t/log"
    [[ -f $dest/beta/SKILL.md ]]
done
cp "$t/v4" "$m"
# Also test historical v3 -> v4 transactional upgrade and rollback on failure.
tail -n +2 "$t/v4" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v3"; print; next} {NF=6; print}' > "$t/v3-payload"
write_manifest "$t/v3-payload" "$m"
cp "$m" "$t/v3"
fail_manifest_write "$m"
cmp "$m" "$t/v3"
i
grep -q '^v4' "$m"
cp "$m" "$t/v4"
echo "PASS skill upgrade (v2/v3 -> v4), rollback, repeat and installed doctor"
runtime=$(snapshot_state "$HOME")
for invalid in '../escape' '$(touch BAD)' 'alpha alpha' $'alpha\nalpha' 'a--b' 'Alpha' missing; do
    echo "$invalid" > "$reg"
    s=$(snapshot_state "$HOME" config)
    bad ./install.sh --non-interactive
    [[ ! -e BAD ]]
    assert_state "$s" "$HOME" config
done
echo alpha > "$reg"
mv skills/alpha/SKILL.md "$t/doc"
ln -s "$t/doc" skills/alpha/SKILL.md
bad ./install.sh --non-interactive
rm skills/alpha/SKILL.md
mv "$t/doc" skills/alpha/SKILL.md
cp skills/alpha/SKILL.md "$t/doc"
for header in 'description: "unfinished' "description: 'unfinished" 'description: |-' 'description: >' \
    'description: "text" junk' 'description: []' 'description: null' $'description: Test\n  name: alpha' \
    $'description: Test\n  description: duplicate' $'description: Test\n"namespace": invalid' \
    $'description: Test\nextra: true\nextra: false' $'description: Test\nbad key' \
    $'description: \t' 'description: # empty' 'description: ""' "description: '  '" \
    $'description: Test\ndescription:' $'description: Test\nname: alpha'; do
    printf '%s\n' --- 'name: alpha' "$header" --- body > skills/alpha/SKILL.md
    bad ./install.sh --non-interactive
    grep -q 'Check skills/alpha/SKILL.md' "$t/log"
done
sed 's/name: alpha/name: beta/' "$t/doc" > skills/alpha/SKILL.md
bad ./install.sh --non-interactive
sed '$d' "$t/doc" > skills/alpha/SKILL.md
bad ./install.sh --non-interactive
printf '%s\n' --- 'name: alpha' 'description: "Valid text"' 'metadata:' '  owner: example' 'allowed-tools: Read' --- body > skills/alpha/SKILL.md
assert_read_only i --dry-run
mv "$t/doc" skills/alpha/SKILL.md
assert_state "$runtime" "$HOME"
s=$(snapshot_state "$HOME" config)
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q 'review drift' "$t/log"
rm "$t/bin/codex" "$t/bin/agy"
# With no CLIs and no explicit deselection, install skips writes (M2-07 tests 000 explicit deselection separately).
cp "$reg" "$t/reg-deselect"
printf '%s\n' alpha beta > "$reg"
s_nod=$(snapshot_state "$HOME" config)
i
grep -q 'skipping installation' "$t/log"
assert_absent '^(CREATE|UPDATE|DELETE) ' "$t/log"
assert_state "$s_nod" "$HOME" config
mv "$t/reg-deselect" "$reg"
for cli in codex agy; do ln -s /usr/bin/true "$t/bin/$cli"; done
policy=$dest/beta/agents/openai.yaml
mv "$policy" "$t/policy"
ln -s "$t/policy" "$policy"
bad ./install.sh --non-interactive
assert_read_only bad "$b/scripts/doctor.sh"
bad ./uninstall.sh
rm "$policy"
cp "$t/policy" "$policy"
echo edited >> "$policy"
bad ./install.sh --non-interactive
assert_read_only bad "$b/scripts/doctor.sh"
bad ./uninstall.sh
mv "$t/policy" "$policy"
echo "PASS skill metadata, source drift, missing CLIs and policy conflicts"
echo edited >> "$dest/beta/SKILL.md"
bad ./install.sh --non-interactive
bad ./uninstall.sh
assert_read_only bad ./scripts/doctor.sh
cp skills/beta/SKILL.md "$dest/beta/SKILL.md"
echo changed >> skills/alpha/SKILL.md
assert_read_only i --dry-run
awk '/^DELETE .*\/beta\/agents\/openai.yaml$/ {policy=NR}
     /^DELETE .*\/beta\/SKILL.md$/ {doc=NR}
     END {exit !(doc && policy>doc)}' "$t/log"
grep -q "^UPDATE $dest/alpha/SKILL.md" "$t/log"
fail_manifest_write "$dest/alpha/SKILL.md" "$dest/beta/SKILL.md" "$dest/beta/agents/openai.yaml" "$m"
cmp "$m" "$t/v4"
cmp "$dest/beta/SKILL.md" skills/beta/SKILL.md
cmp "$dest/beta/agents/openai.yaml" "$t/expected-policy"
# Also inject post-rename stat failure on manifest and post-delete failure on beta doc.
before=$(snapshot_state --rollback "$HOME" "$r/config")
inject_post_rename_stat_failure "$m"
bad ./install.sh --non-interactive
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$dest/alpha/SKILL.md" "$dest/beta/SKILL.md" "$dest/beta/agents/openai.yaml" "$m"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
before=$(snapshot_state --rollback "$HOME" "$r/config")
inject_post_delete_failure "$dest/beta/SKILL.md"
bad ./install.sh --non-interactive
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$dest/alpha/SKILL.md" "$dest/beta/SKILL.md" "$dest/beta/agents/openai.yaml" "$m"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
i
[[ ! -e $dest/beta/SKILL.md && ! -e $dest/beta/agents/openai.yaml ]]
grep -q "$dest/beta/SKILL.md" "$b"/backups/*/index.tsv
echo user > "$dest/beta/SKILL.md"
echo beta >> "$reg"
bad ./install.sh --non-interactive
grep -q user "$dest/beta/SKILL.md"
rm "$dest/beta/SKILL.md"
touch "$dest/beta/.personal"
bad ./install.sh --non-interactive
chmod 300 "$dest/beta"
bad ./install.sh --non-interactive
chmod 700 "$dest/beta"
rm "$dest/beta/.personal"
ln -s "$t/missing" "$dest/beta/agents/.personal"
bad ./install.sh --non-interactive
rm "$dest/beta/agents/.personal"
i
cmp skills/beta/SKILL.md "$dest/beta/SKILL.md"
# PR 6: Per-skill invocation policies (defaults, mixed, policy-only update,
# rollback, no-op, duplicates, invalid values, protected skills, conflicts).
pol_conf=config/skill-policies.conf
printf 'policy:\n  allow_implicit_invocation: false\n' > "$t/manual-policy"
printf 'policy:\n  allow_implicit_invocation: true\n' > "$t/native-policy"
# Absent policy file defaults all skills to manual.
cmp "$t/manual-policy" "$dest/alpha/agents/openai.yaml"
cmp "$t/manual-policy" "$dest/beta/agents/openai.yaml"
# Mixed policies: alpha manual (explicit), beta native.
printf '# mixed policies\r\nalpha manual\r\nbeta native\r\n' > "$pol_conf"
assert_read_only i --dry-run
grep -Fqx "UNCHANGED $dest/alpha/agents/openai.yaml" "$t/log"
grep -Fqx "UNCHANGED $dest/beta/SKILL.md" "$t/log"
grep -Fqx "UPDATE $dest/beta/agents/openai.yaml" "$t/log"
i
cmp "$t/manual-policy" "$dest/alpha/agents/openai.yaml"
cmp "$t/native-policy" "$dest/beta/agents/openai.yaml"
# Repeat install with unchanged mixed policies is a strict no-op.
pol_steady=$(snapshot_state "$HOME" config)
i
grep -q 'install changes: 0' "$t/log"
assert_state "$pol_steady" "$HOME" config
# Policy-only update (native -> manual) rollback restores native policy.
printf 'alpha manual\nbeta manual\n' > "$pol_conf"
before=$(snapshot_state --rollback "$HOME" "$r/config")
inject_publish_failure "$m"
bad ./install.sh --non-interactive
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$dest/beta/agents/openai.yaml" "$m"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
cmp "$t/native-policy" "$dest/beta/agents/openai.yaml"
# Conflict on installed native policy blocks install, doctor and uninstall.
cp "$dest/beta/agents/openai.yaml" "$t/beta-pol-save"
echo "edited: true" >> "$dest/beta/agents/openai.yaml"
bad ./install.sh --non-interactive
assert_read_only bad "$b/scripts/doctor.sh"
bad ./uninstall.sh
cp "$t/beta-pol-save" "$dest/beta/agents/openai.yaml"
# Apply policy-only update cleanly (beta -> manual).
i
grep -Fqx "UNCHANGED $dest/beta/SKILL.md" "$t/log"
grep -Fqx "UPDATE $dest/beta/agents/openai.yaml" "$t/log"
cmp "$t/manual-policy" "$dest/beta/agents/openai.yaml"
# Invalid entries, duplicates, protected skills and symlinks fail closed.
pol_guard=$(snapshot_state "$HOME")
for bad_pol in \
    $'alpha manual\nalpha native' \
    $'alpha auto' \
    $'alpha' \
    $'alpha manual extra' \
    $'BadName manual' \
    $'agentkit-handoff native' \
    $'agentkit-resume native'; do
    printf '%s\n' "$bad_pol" > "$pol_conf"
    bad ./install.sh --non-interactive
    assert_state "$pol_guard" "$HOME"
done
mv "$pol_conf" "$t/pol-save"
ln -s "$t/pol-save" "$pol_conf"
bad ./install.sh --non-interactive
assert_state "$pol_guard" "$HOME"
rm "$pol_conf"
echo "PASS per-skill invocation policies, updates, validation, conflicts, rollback and no-op"
rm "$reg"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
assert_read_only bad ./scripts/doctor.sh
assert_read_only u --dry-run
[[ -f $dest/alpha/SKILL.md ]]
u
u
[[ ! -e $dest/alpha/SKILL.md && ! -e $dest/beta/agents/openai.yaml ]]
grep -q personal "$dest/personal/SKILL.md"
grep -q task "$b/handoffs/keep"
: > "$reg"
i
echo "PASS skill registry validation, conflicts, backup, sync and uninstall"
mkdir "$b/.lock"
bad ./install.sh --non-interactive
rmdir "$b/.lock"
cp "$m" "$t/meta"
for mutation in '$d' '3d' '/^codex/s/	1	0	/	0	0	/' '/^agy/s/	1	0	/	1	2	/'; do
    sed "$mutation" "$t/meta" > "$m"
    if cmp -s "$m" "$t/meta"; then exit 1; fi
    bad ./uninstall.sh
    grep -q 'corrupt manifest' "$t/log"
    bad ./install.sh --non-interactive
    [[ -f $c && -f $a && -f $m ]]
done
assert_read_only bad ./scripts/doctor.sh
grep -q 'Summary: .*1 failures' "$t/log"
rm "$m"
bad ./uninstall.sh
echo junk > "$m"
bad ./uninstall.sh
cp "$t/meta" "$m"
for f in "$c" "$b/shared/AGENTS.md"; do
    cp "$f" "$t/save"
    echo 'changed' > "$f"
    bad ./uninstall.sh
    bad ./install.sh --non-interactive
    cp "$t/save" "$f"
done
cp "$c" "$t/save"
cat "$t/save" >> "$c"
bad ./install.sh --non-interactive
cp "$t/save" "$c"
echo "PASS lock, ownership, corruption, drift, duplicate blocks"
mkdir "$b/memory"
echo keep > "$b/memory/data"
u; u
[[ ! -e $c && ! -e $a && -f $b/memory/data ]]
printf 'existing\r\nno newline' > "$c"
cp "$c" "$t/original"
i
find "$b/backups" -type f -exec cmp -s "$t/original" {} \; -print | grep . >/dev/null
echo after >> "$c"
echo updated >> shared/rules/git.md
assert_read_only i --dry-run
grep -q "^UPDATE $c" "$t/log"
i
grep -q updated "$c"
# Model a linked worktree with an unborn HEAD. No branch refs or commits.
wt="$r/.git/worktrees/other"
mkdir -p "$wt" "$t/other"
printf 'gitdir: %s\n' "$wt" > "$t/other/.git"
printf '%s\n' "$t/other/.git" > "$wt/gitdir"
echo ../.. > "$wt/commondir"
echo 'ref: refs/heads/machine/test' > "$wt/HEAD"
git -C "$t/other" worktree list --porcelain | grep -F "$t/other"
cp -R config skills shared scripts codex agy claude *.sh "$t/other/"
check=$(snapshot_state "$HOME" "$t/other/config")
(cd "$t/other"; ./install.sh --dry-run > "$t/log")
assert_state "$check" "$HOME" "$t/other/config"
grep -q updated "$c"
grep -q 'Changing installed branch' "$t/log"
u
printf '\r\nafter\n' >> "$t/original"
cmp "$c" "$t/original"
echo "PASS backup, preservation, update, branch isolation, worktree, uninstall"
echo override > "$HOME/.codex/AGENTS.override.md"
bad ./install.sh --non-interactive
rm "$HOME/.codex/AGENTS.override.md"
echo '<!-- agentkit:start -->' > "$c"
bad ./install.sh --non-interactive
rm "$c"
ln -s "$t/original" "$c"
bad ./install.sh --non-interactive
[[ -L $c ]]
rm "$t/original"
bad ./install.sh --non-interactive
grep -q Broken "$t/log"
rm "$c"
touch "$b/shared/AGENTS.md"
bad ./install.sh --non-interactive
rm "$b/shared/AGENTS.md"
for f in codex/AGENTS.md agy/AGENTS.md; do
    mv "$f" "$t/adapter"
    ln -s "$t/adapter" "$f"
    bad ./install.sh --non-interactive
    rm "$f"
    ln -s "$t/missing" "$f"
    bad ./install.sh --non-interactive
    rm "$f"
    mkfifo "$f"
    bad ./install.sh --non-interactive
    rm "$f"
    echo '<!-- agentkit:end -->' > "$f"
    bad ./install.sh --non-interactive
    mv "$t/adapter" "$f"
done
mv scripts/common.sh "$t/common"
ln -s "$t/common" scripts/common.sh
bad ./install.sh --non-interactive
rm scripts/common.sh
mv "$t/common" scripts/common.sh
echo "PASS adapter links, special files, invalid markers"
for original in '' $'ไทย\nEnglish\n' $'ไทย\r\nEnglish\r\n' 'ไทย🙂'; do
    printf %s "$original" > "$c"
    cp "$c" "$t/expected"
    i
    u
    cmp "$c" "$t/expected"
done
printf 'ก่อน\n' > "$c"
i
{ printf 'prefix\n'; cat "$c"; printf 'หลัง\r\n'; } > "$t/edits"
cp "$t/edits" "$c"
u
printf 'prefix\nก่อน\nหลัง\r\n' > "$t/expected"
cmp "$c" "$t/expected"
printf 'first' > "$c"
i
sed -i '' '1s/first/edited/' "$c"
u
printf 'edited\n' > "$t/expected"
cmp "$c" "$t/expected"
echo "PASS exact LF, CRLF, empty, Unicode, edits around block"
xattr -w org.agentkit.test test "$c"
bad ./install.sh --non-interactive
grep -q 'extended attributes' "$t/log"
[[ $(xattr -p org.agentkit.test "$c") = test ]]
rm "$c"
echo "PASS metadata conflict"
ln -s "$t/missing" "$a"
rm "$t/bin/agy"
export CODEX_HOME="$HOME/custom path"
i
[[ -f $CODEX_HOME/AGENTS.md && -L $a ]]
u
rm "$a"
rm "$t/bin/codex"
i
[[ ! -e $m ]]
echo "PASS conflicts, links, missing tools, custom HOME"
ln -s /usr/bin/true "$t/bin/codex"
touch "$CODEX_HOME/AGENTS.md"
chmod 400 "$CODEX_HOME/AGENTS.md"
bad ./install.sh --non-interactive
chmod 600 "$CODEX_HOME/AGENTS.md"
fail_manifest_write "$CODEX_HOME/AGENTS.md"
[[ ! -s $CODEX_HOME/AGENTS.md && ! -e $m && ! -e $b/shared/AGENTS.md ]]
echo "PASS permissions and rollback"
printf 'personal' > "$CODEX_HOME/AGENTS.md"
i
cat > "$t/bin/rm" <<'MOCK'
#!/bin/bash
case "$1" in
    */manifest.tsv)
        # Recreate a removed snapshot, then edit a rewritten global file.
        : > "$HOME/.agentkit/shared/AGENTS.md"
        printf external > "$CODEX_HOME/AGENTS.md"
        exit 1 ;;
esac
exec /bin/rm "$@"
MOCK
chmod +x "$t/bin/rm"
bad ./uninstall.sh
[[ -f $m && -f $b/shared/AGENTS.md && ! -s $b/shared/AGENTS.md ]]
[[ $(cat "$CODEX_HOME/AGENTS.md") = external ]]
cmp "$b/shared/rules/git.md" shared/rules/git.md
grep -q 'Rollback stopped' "$t/log"
echo "PASS rollback retains recreated and modified files, restores untouched files"
