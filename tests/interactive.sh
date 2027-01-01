#!/bin/bash
set -eu
set -o pipefail
if [[ ${1:-} != isolated ]]; then
    t=$(mktemp -d /private/tmp/agentkit-interactive.XXXXXX)
    trap 'rm -rf "$t"' EXIT
    env -i TMPDIR="$t" HOME="$t/home" PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        AGENTKIT_DISABLE_BUNDLED=1 /bin/bash "$0" isolated "$t"
    exit
fi
t=$2
[[ $t = /private/tmp/agentkit-interactive.* && $HOME = "$t/home" && ! -e $HOME ]]
set -E
trap 'echo "Failure at line $LINENO"; cat "$t/log" 2>/dev/null || true' ERR
mkdir "$HOME" "$t/bin"
: > "$t/log"

cd "$(dirname "$0")/.."
r="$t/source repo"
mkdir "$r"
source tests/helpers.bash
copy_installer_fixture "$r"
cd "$r"
git init -qb main
for cli in codex agy; do ln -s /usr/bin/true "$t/bin/$cli"; done

reg=$r/config/skills.conf
b=$HOME/.agentkit
m=$b/manifest.tsv
dest=$HOME/.agents/skills

status_is() {
    local expected=$1 status=0
    shift
    "$@" > "$t/log" 2>&1 || status=$?
    if [[ $status != "$expected" ]]; then
        printf 'Expected exit %s, got %s\n' "$expected" "$status" >&2
        cat "$t/log" >&2
        exit 1
    fi
}

run_interactive() {
    local input=$1
    printf '%s' "$input" | env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log" 2>&1
}

# 17. CLI Help & Invalid Arguments
status_is 0 ./install.sh --help
grep -q -- '--non-interactive' "$t/log"
grep -q -- '--dry-run' "$t/log"
grep -q -- '--allow-branch-switch' "$t/log"
grep -q -- '--allow-prune' "$t/log"
status_is 2 ./install.sh --allow-prune
status_is 2 ./install.sh --allow-branch-switch
status_is 2 ./install.sh --non-interactive --allow-prune --allow-prune
status_is 2 ./install.sh --non-interactive --allow-branch-switch --allow-branch-switch
status_is 2 ./install.sh --non-interactive --allow-prune --help
status_is 2 ./install.sh --non-interactive --allow-branch-switch --help
status_is 0 ./install.sh -h
status_is 2 ./install.sh --unknown
status_is 2 ./install.sh extra
status_is 2 ./install.sh --dry-run --unknown
status_is 2 ./install.sh --dry-run --dry-run
status_is 2 ./install.sh --non-interactive --non-interactive
status_is 2 ./install.sh --help --dry-run
status_is 2 ./uninstall.sh --non-interactive
status_is 2 ./scripts/doctor.sh --help
echo "PASS help and invalid CLI arguments"

# 12. Non-TTY Behavior (fail-closed, no hang, no mutation)
s=$(snapshot_state "$HOME" "$r/config")
status_is 1 ./install.sh < /dev/null
grep -q 'Interactive terminal required' "$t/log"
assert_state "$s" "$HOME" "$r/config"
echo "PASS non-TTY fail-closed"

# 11. Dry-run without TTY or file mutation
status_is 0 ./install.sh --dry-run < /dev/null
grep -q "^CREATE $HOME/.codex/AGENTS.md" "$t/log"
assert_state "$s" "$HOME" "$r/config"
status_is 0 ./install.sh --non-interactive --dry-run < /dev/null
assert_state "$s" "$HOME" "$r/config"
status_is 0 ./install.sh --dry-run --non-interactive < /dev/null
assert_state "$s" "$HOME" "$r/config"
echo "PASS dry-run without mutation"

# 1, 5, 6. Interactive Discovery (including invalid skill warning), Invalid Input, Cancel (q and EOF)
mkdir -p "$r/skills/BadDir" "$r/skills/broken-skill"
printf 'not valid front matter\n' > "$r/skills/broken-skill/SKILL.md"
s=$(snapshot_state "$HOME" "$r/config")
run_interactive $'0\n99\nabc\n1 bad\n\nq\n'
grep -q 'Skipping invalid skill directory skills/BadDir' "$t/log"
grep -q 'Skipping invalid skill skills/broken-skill' "$t/log"
grep -q '1\. agentkit-handoff' "$t/log"
grep -q 'Save a local worktree handoff' "$t/log"
grep -q '2\. agentkit-resume' "$t/log"
grep -q 'Read the latest AgentKit handoff' "$t/log"
grep -q 'Invalid selection' "$t/log"
grep -q 'Installation cancelled' "$t/log"
assert_state "$s" "$HOME" "$r/config"
for num in 01 9223372036854775808 18446744073709551617 "$(printf '%0300d' 1 | tr 0 9)"; do
    run_interactive "2 $num"$'\nc\nn\n'
    grep -q 'Invalid selection' "$t/log"
    assert_absent 'Skills to install:' "$t/log"
    assert_state "$s" "$HOME" "$r/config"
done
# EOF at selection prompt cancels without mutation
run_interactive ''
grep -q 'Installation cancelled' "$t/log"
assert_state "$s" "$HOME" "$r/config"
rm -rf "$r/skills/BadDir" "$r/skills/broken-skill"
echo "PASS discovery, invalid input and cancel"

# 7. Confirmation Declined (default Enter = No, and explicit n)
s=$(snapshot_state "$HOME" "$r/config")
run_interactive $'1\nc\n\n'
grep -q 'Apply these changes? \[y/N\]:' "$t/log"
grep -q 'Skills to install: agentkit-handoff' "$t/log"
grep -q 'Installation cancelled' "$t/log"
assert_state "$s" "$HOME" "$r/config"
run_interactive $'1\nc\nn\n'
grep -q 'Installation cancelled' "$t/log"
assert_state "$s" "$HOME" "$r/config"
echo "PASS confirmation declined (default No and n)"

# 15. Unowned skill preservation setup (personal skill outside AgentKit ownership)
mkdir -p "$dest/personal"
printf 'my personal skill\n' > "$dest/personal/SKILL.md"

# 3, 4, 8. Select / Deselect, Select All / Deselect All, Registry Persistence
# Sequence: select all (a), deselect all (n), toggle 1 and 2 (1 2), toggle 2 off (2), continue (c), confirm (y)
run_interactive $'a\nn\n1 2\n2\nc\ny\n'
grep -q '\[PASS\] install completed' "$t/log"
grep -q 'Updated config/skills.conf (not committed)' "$t/log"
cmp "$r/skills/agentkit-handoff/SKILL.md" "$dest/agentkit-handoff/SKILL.md"
[[ -f $dest/agentkit-handoff/agents/openai.yaml ]]
[[ ! -e $dest/agentkit-resume/SKILL.md ]]
printf '# One skill directory name per line. No skills enabled by default.\nagentkit-handoff\n' > "$t/expected-reg"
cmp "$t/expected-reg" "$reg"
grep -q 'my personal skill' "$dest/personal/SKILL.md"
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"
grep -q 'Registry validated (1 skills)' "$t/log"
echo "PASS select/deselect, select all/deselect all, persistence and doctor"

# 2, 16. Existing Selection Defaults & Repeated Installation (preserves comments when unchanged)
printf '# Custom user comment\nagentkit-handoff\n' > "$reg"
cp "$reg" "$t/reg-with-comment"
s=$(snapshot_state "$HOME" "$r/config")
run_interactive $'c\n'
assert_state "$s" "$HOME" "$r/config"
grep -q '\[x\] 1\. agentkit-handoff (installed)' "$t/log"
grep -q '\[ \] 2\. agentkit-resume' "$t/log"
grep -q 'No changes to apply.' "$t/log"
cmp "$t/reg-with-comment" "$reg"
echo "PASS defaults and repeated install preserves registry comments"

# 10. Non-interactive Installation
printf 'agentkit-handoff\nagentkit-resume\n' > "$reg"
status_is 0 ./install.sh --non-interactive < /dev/null
cmp "$r/skills/agentkit-resume/SKILL.md" "$dest/agentkit-resume/SKILL.md"
grep -q 'my personal skill' "$dest/personal/SKILL.md"
echo "PASS non-interactive installation"

# 14. Existing v3 Installation: remove a skill (clear removal warning before confirm) & add another
mkdir -p "$r/skills/zeta"
printf '%s\n' --- 'name: zeta' 'description: "Synthetic zeta skill"' 'allowed-tools: Read' 'metadata:' '  owner: example' --- 'Zeta body.' > "$r/skills/zeta/SKILL.md"
# Currently selected: 1=agentkit-handoff, 2=agentkit-resume, 3=zeta (unselected)
# Toggle 2 off and 3 on via comma-separated input: 2,3
run_interactive $'2,3\nc\ny\n'
grep -q 'Skills to install: zeta' "$t/log"
grep -q 'Skills to remove: agentkit-resume' "$t/log"
awk '/^DELETE .*\/agentkit-resume\/SKILL\.md$/ {doc=NR}
     /^DELETE .*\/agentkit-resume\/agents\/openai\.yaml$/ {policy=NR}
     END {exit !(doc && policy>doc)}' "$t/log"
[[ ! -e $dest/agentkit-resume/SKILL.md && ! -e $dest/agentkit-resume/agents/openai.yaml ]]
cmp "$r/skills/zeta/SKILL.md" "$dest/zeta/SKILL.md"
printf 'agentkit-handoff\nzeta\n' > "$t/expected-reg"
cmp "$t/expected-reg" "$reg"
grep -q 'my personal skill' "$dest/personal/SKILL.md"
echo "PASS existing v3 add and remove skills"

# 15 (cont). Unowned destination conflict blocks interactive install without modifying registry
mkdir -p "$dest/agentkit-resume"
printf 'unowned user draft\n' > "$dest/agentkit-resume/SKILL.md"
s=$(snapshot_state "$HOME" "$r/config")
status=0
run_interactive $'2\nc\ny\n' || status=$?
[[ $status = 1 ]]
grep -q 'Review existing skill directory' "$t/log"
assert_state "$s" "$HOME" "$r/config"
grep -q 'unowned user draft' "$dest/agentkit-resume/SKILL.md"
rm "$dest/agentkit-resume/SKILL.md"
echo "PASS unowned skill conflict protection"

# 9. Pre-existing empty skill directories make leftover staging paths visible.
cp "$m" "$t/manifest-before"
for target in "$m" "$reg"; do
    before=$(snapshot_state --rollback "$HOME" "$r/config")
    inject_publish_failure "$target"
    status=0
    run_interactive $'2\nc\ny\n' || status=$?
    [[ $status != 0 ]]
    verify_publish_failure
    cmp "$t/manifest-before" "$m"
    cmp "$t/expected-reg" "$reg"
    [[ ! -e $dest/agentkit-resume/SKILL.md && ! -e $dest/agentkit-resume/agents/openai.yaml ]]
    backup=$(sed -n 's/^.*Backup //p' "$t/log")
    verify_backup "$backup" "$m" "$reg"
    assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
done
# Post-rename stat failure on manifest and registry must revert the published write too.
for target in "$m" "$reg"; do
    before=$(snapshot_state --rollback "$HOME" "$r/config")
    inject_post_rename_stat_failure "$target"
    status=0
    run_interactive $'2\nc\ny\n' || status=$?
    [[ $status != 0 ]]
    verify_publish_failure
    cmp "$t/manifest-before" "$m"
    cmp "$t/expected-reg" "$reg"
    [[ ! -e $dest/agentkit-resume/SKILL.md && ! -e $dest/agentkit-resume/agents/openai.yaml ]]
    backup=$(sed -n 's/^.*Backup //p' "$t/log")
    verify_backup "$backup" "$m" "$reg"
    assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
done
# Concurrent edit to registry after rename must be preserved while manifest and skills roll back.
inject_post_rename_concurrent_edit "$reg" $'# concurrent registry edit\nagentkit-handoff\nzeta\n'
status=0
run_interactive $'2\nc\ny\n' || status=$?
[[ $status != 0 ]]
verify_publish_failure
grep -Fq "Rollback stopped for $reg" "$t/log"
grep -Fq '# concurrent registry edit' "$reg"
cmp "$t/manifest-before" "$m"
[[ ! -e $dest/agentkit-resume/SKILL.md && ! -e $dest/agentkit-resume/agents/openai.yaml ]]
cp "$t/expected-reg" "$reg"
echo "PASS manifest and registry rollback, backup integrity and transaction cleanup"

# Machine branch switching: installed skill missing from another branch is clearly listed for removal
git symbolic-ref HEAD refs/heads/machine/test
printf '# One skill directory name per line.\nagentkit-handoff\n' > "$reg"
s=$(snapshot_state "$HOME" "$r/config")
# Damaged installed sources must fail before the menu can accept q or EOF.
mv skills/zeta/SKILL.md "$t/zeta"
status_is 1 env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh < /dev/null
assert_absent 'Selection:|^(CREATE|UPDATE|DELETE) ' "$t/log"
assert_state "$s" "$HOME" "$r/config"
printf '%s\n' --- 'name: zeta' 'description: first' 'description: second' --- body > skills/zeta/SKILL.md
status_is 1 env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh <<< q
grep -q 'Check skills/zeta/SKILL.md' "$t/log"
assert_absent 'Selection:|^(CREATE|UPDATE|DELETE) ' "$t/log"
assert_state "$s" "$HOME" "$r/config"
echo "PASS damaged unregistered installed skills block discovery before selection"
rm -rf "$r/skills/zeta"
# Declining branch switch cancels before prune prompt.
for answer in '' $'\n' $'n\n' $'maybe\n'; do
    run_interactive $'1 2\nc\n'"$answer"
    grep -Fq 'Switch installed branch from main to machine/test? [y/N]' "$t/log"
    assert_absent 'Prune these managed skills\?' "$t/log"
    grep -q 'Installation cancelled' "$t/log"
    assert_state "$s" "$HOME" "$r/config"
done
# Confirming branch switch then declining prune or final confirmation cancels cleanly.
for answer in '' $'\n' $'n\n' $'maybe\n' $'y\nn\n' $'y\n'; do
    run_interactive $'1 2\nc\ny\n'"$answer"
    grep -Fq 'Switch installed branch from main to machine/test? [y/N]' "$t/log"
    grep -Fq 'Prune these managed skills? [y/N]' "$t/log"
    grep -q 'Skills to remove: agentkit-handoff' "$t/log"
    grep -q 'Skills to install: agentkit-resume' "$t/log"
    grep -q 'Prune candidates: zeta' "$t/log"
    grep -q 'Installation cancelled' "$t/log"
    assert_state "$s" "$HOME" "$r/config"
done
run_interactive $'c\ny\nyes\ny\n'
grep -q 'Changing installed branch' "$t/log"
grep -q 'Branch transition: main -> machine/test' "$t/log"
grep -q 'Prune candidates: zeta' "$t/log"
[[ ! -e $dest/zeta/SKILL.md && ! -e $dest/zeta/agents/openai.yaml ]]
git symbolic-ref HEAD refs/heads/main
echo "PASS machine branch switching removes orphaned skill after explicit confirmation"

# H3: Editing config/skills.conf while the interactive menu is open must abort and preserve the edit.
./install.sh --non-interactive --allow-branch-switch > "$t/log"
mkfifo "$t/menu-in"
exec 3<> "$t/menu-in"
: > "$t/log"
env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh < "$t/menu-in" 3<&- > "$t/log" 2>&1 &
menu_pid=$!
for ((attempt=0; attempt<100; attempt++)); do
    if grep -q 'Selection:' "$t/log"; then break; fi
    sleep 0.05
done
grep -q 'Selection:' "$t/log"
printf '# intervening manual edit\nagentkit-handoff\n' > "$reg"
after_edit=$(snapshot_state "$HOME" "$r/config")
printf '2\nc\ny\n' >&3
exec 3>&-
menu_rc=0
wait "$menu_pid" || menu_rc=$?
[[ $menu_rc = 1 ]]
grep -q 'Stale plan: config/skills.conf changed' "$t/log"
assert_state "$after_edit" "$HOME" "$r/config"
grep -Fq '# intervening manual edit' "$reg"
rm -f "$t/menu-in"
echo "PASS interactive stale registry edit rejected without clobbering intervening edit"

# 13. Upgrade from Manifest v2 and v3 via Interactive Mode
./uninstall.sh > "$t/log"
printf '# One skill directory name per line. No skills enabled by default.\n' > "$reg"
./install.sh --non-interactive > "$t/log"
# Convert installed v4 (0 skills) to legacy v2 manifest (without scripts/handoff.sh)
rm "$b/scripts/handoff.sh"
tail -n +2 "$m" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v2"; NF=4; print; next} $1!="scripts/handoff.sh" {NF=6; print}' > "$t/payload"
write_manifest "$t/payload" "$m"
run_interactive $'1 2\nc\ny\n'
grep -q 'Installed manifest: v2 (upgrade to v4)' "$t/log"
grep -q '^v4' "$m"
[[ -x $b/scripts/handoff.sh ]]
cmp "$r/skills/agentkit-handoff/SKILL.md" "$dest/agentkit-handoff/SKILL.md"
cmp "$r/skills/agentkit-resume/SKILL.md" "$dest/agentkit-resume/SKILL.md"
printf '# One skill directory name per line. No skills enabled by default.\nagentkit-handoff\nagentkit-resume\n' > "$t/expected-reg"
cmp "$t/expected-reg" "$reg"
grep -q 'my personal skill' "$dest/personal/SKILL.md"
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"
grep -q 'Registry validated (2 skills)' "$t/log"
echo "PASS interactive upgrade from manifest v2 to v4"

# Also verify interactive upgrade reporting from historical v3 to v4 (and rollback on failure).
tail -n +2 "$m" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v3"; print; next} {NF=6; print}' > "$t/v3-payload"
write_manifest "$t/v3-payload" "$m"
cp "$m" "$t/v3-before"
before=$(snapshot_state --rollback "$HOME" "$r/config")
inject_post_rename_stat_failure "$m"
status=0
run_interactive $'c\ny\n' || status=$?
[[ $status != 0 ]]
verify_publish_failure
cmp "$t/v3-before" "$m"
backup=$(sed -n 's/^.*Backup //p' "$t/log")
verify_backup "$backup" "$m"
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" "$r/config"
run_interactive $'c\ny\n'
grep -q 'Installed manifest: v3 (2 installed skills; upgrade to v4)' "$t/log"
grep -q '^v4' "$m"
echo "PASS interactive upgrade and rollback from manifest v3 to v4"

# PR 5: Deterministic canonical order, historical order normalization,
# zero subsequent writes across modes, and registry comments/blank lines/CRLF/order preservation.
printf '# top comment\r\n\r\nagentkit-resume\r\n# mid comment\r\nagentkit-handoff\r\n' > "$reg"
cp "$reg" "$t/crlf-reg"
./install.sh --non-interactive > "$t/log"
# Manifest skill records must be in C-locale canonical order (agentkit-handoff before agentkit-resume).
awk -F '\t' '/^skills\/agentkit-handoff\/SKILL.md\t/ {h=NR}
             /^skills\/agentkit-resume\/SKILL.md\t/ {r=NR}
             END {exit !(h && r && h<r)}' "$m"
steady=$(snapshot_state "$HOME" "$r/config")
./install.sh --non-interactive > "$t/log"
grep -q 'install changes: 0' "$t/log"
assert_state "$steady" "$HOME" "$r/config"
run_interactive $'c\n'
grep -q 'No changes to apply.' "$t/log"
assert_state "$steady" "$HOME" "$r/config"
cmp "$t/crlf-reg" "$reg"

# Historical non-canonical manifest ordering: allow one normalization, then zero writes across modes.
tail -n +2 "$m" | awk '
    /^skills\/agentkit-handoff\// {h[++hc]=$0; next}
    /^skills\/agentkit-resume\// {r[++rc]=$0; next}
    {print}
    END {for (i=1;i<=rc;i++) print r[i]; for (i=1;i<=hc;i++) print h[i]}
' > "$t/noncanon-payload"
write_manifest "$t/noncanon-payload" "$m"
./install.sh --non-interactive > "$t/log"
grep -q "^UPDATE $m" "$t/log"
awk -F '\t' '/^skills\/agentkit-handoff\/SKILL.md\t/ {h=NR}
             /^skills\/agentkit-resume\/SKILL.md\t/ {r=NR}
             END {exit !(h && r && h<r)}' "$m"
steady=$(snapshot_state "$HOME" "$r/config")
./install.sh --non-interactive > "$t/log"
grep -q 'install changes: 0' "$t/log"
assert_state "$steady" "$HOME" "$r/config"
run_interactive $'c\n'
grep -q 'No changes to apply.' "$t/log"
assert_state "$steady" "$HOME" "$r/config"

# Interactive edit preserves comments, blank lines, CRLF and retained selection order.
mkdir -p "$r/skills/alpha-extra"
printf '%s\n' --- 'name: alpha-extra' 'description: Synthetic extra skill' --- 'Extra body.' > "$r/skills/alpha-extra/SKILL.md"
# Available: 1=agentkit-handoff (x), 2=agentkit-resume (x), 3=alpha-extra ( )
# Toggle 3 on (adds alpha-extra while keeping resume before handoff and CRLF/comments).
run_interactive $'3\nc\ny\n'
printf '# top comment\r\n\r\nagentkit-resume\r\n# mid comment\r\nagentkit-handoff\r\nalpha-extra\r\n' > "$t/expected-crlf"
cmp "$t/expected-crlf" "$reg"
# Toggle 1 off (removes handoff, keeps comments, blank lines, CRLF, resume then alpha-extra).
run_interactive $'1\nc\ny\n'
printf '# top comment\r\n\r\nagentkit-resume\r\n# mid comment\r\nalpha-extra\r\n' > "$t/expected-crlf2"
cmp "$t/expected-crlf2" "$reg"
rm -rf "$r/skills/alpha-extra"
printf '# One skill directory name per line.\nagentkit-handoff\nagentkit-resume\n' > "$reg"
./install.sh --non-interactive --allow-prune > "$t/log"
echo "PASS deterministic canonical order, normalization and registry formatting preservation"

# Review P2-02: Registry rendering failure (e.g., sort failing on newly added skill)
# must fail the entire transaction before queuing/mutating any file.
printf 'agentkit-handoff\n' > "$reg"
./install.sh --non-interactive > "$t/log"
rm -f "$t/sort-hooked" "$t/sort-in"
cat > "$t/bin/sort" <<'MOCK'
#!/bin/bash
cat > "$TMPDIR/sort-in"
if [[ ! -f $TMPDIR/sort-hooked && $(cat "$TMPDIR/sort-in") = agentkit-resume ]]; then
    : > "$TMPDIR/sort-hooked"
    exit 1
fi
exec /usr/bin/sort "$@" < "$TMPDIR/sort-in"
MOCK
chmod +x "$t/bin/sort"
s=$(snapshot_state "$HOME" "$r/config")
status=0
run_interactive $'2\nc\ny\n' || status=$?
rm -f "$t/bin/sort" "$t/sort-in"
[[ $status = 1 && -f $t/sort-hooked ]]
grep -Fq 'Cannot render updated config/skills.conf' "$t/log"
assert_state "$s" "$HOME" "$r/config"
[[ ! -e $dest/agentkit-resume/SKILL.md ]]
echo "PASS P2-02 registry rendering sort failure aborts transaction without mutations"

# Verify uninstall preserves unowned personal skill
./uninstall.sh > "$t/log"
[[ ! -e $dest/agentkit-handoff/SKILL.md && ! -e $dest/agentkit-resume/SKILL.md ]]
grep -q 'my personal skill' "$dest/personal/SKILL.md"
echo "PASS all interactive skill selection regression tests"
