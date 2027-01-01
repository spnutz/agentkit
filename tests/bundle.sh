#!/bin/bash
set -euo pipefail
set -E
if [[ ${1:-} != isolated ]]; then
    t=$(mktemp -d /private/tmp/agentkit-bundle.XXXXXX)
    trap 'rm -rf "$t"' EXIT
    env -i TMPDIR="$t" HOME="$t/home" PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        AGENTKIT_DISABLE_BUNDLED=1 /bin/bash "$0" isolated "$t"
    exit
fi
t=$2
[[ $t = /private/tmp/agentkit-bundle.* && $HOME = "$t/home" && ! -e $HOME ]]
trap 'echo "Failure at line $LINENO"; cat "$t/log" 2>/dev/null || true' ERR
: > "$t/log"
mkdir "$HOME" "$t/bin" "$t/repo"
cd "$(dirname "$0")/.."
source tests/helpers.bash
copy_installer_fixture "$t/repo"
cd "$t/repo"
git init -qb main
for cli in codex agy; do ln -s /usr/bin/true "$t/bin/$cli"; done

b=$HOME/.agentkit
m=$b/manifest.tsv
dest=$HOME/.agents/skills
reg=config/skills.conf

bad() { if "$@" > "$t/log" 2>&1; then echo "Expected failure: $*" >&2; exit 1; fi; }

# 1. Fresh install writes Manifest v4 with expected 7 columns and modes.
printf 'agentkit-handoff\n' > "$reg"
./install.sh --non-interactive > "$t/log"
grep -q '^v4	' "$m"
awk -F '\t' '
    NR==1 {next}
    NR==2 {if ($1!="v4" || NF!=5 || $5!="1") exit 1; next}
    {if (NF!=7) exit 1}
    $1=="codex" || $1=="agy" {if ($7!="-") exit 1; next}
    $1=="scripts/doctor.sh" || $1=="scripts/handoff.sh" {if ($7!="700") exit 1; next}
    {if ($7!="600") exit 1}
' "$m"
cp "$m" "$t/v4-valid"
echo "PASS v4 manifest format, column count and expected modes"

# 2. Reject legacy v1, unknown v5, corrupt column counts, duplicates, invalid modes and invalid paths.
reject_manifest_payload() {
    local payload_file=$1
    write_manifest "$payload_file" "$m"
    local snap
    snap=$(snapshot_state "$HOME")
    bad ./install.sh --non-interactive
    grep -q 'corrupt manifest' "$t/log"
    assert_state "$snap" "$HOME"
    bad ./uninstall.sh
    grep -q 'corrupt manifest' "$t/log"
    assert_state "$snap" "$HOME"
    bad "$b/scripts/doctor.sh"
    grep -q 'corrupt manifest' "$t/log"
    assert_state "$snap" "$HOME"
}

# Legacy v1 header
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v1"; NF=4; print; next} {NF=6; print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Unknown v5 header
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v5"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Wrong column count in v4 (6 cols on body row)
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} NR==3 {NF=6} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Wrong column count in v3 (7 cols on body row)
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v3"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Duplicate key record
{ tail -n +2 "$t/v4-valid"; tail -n 1 "$t/v4-valid"; } > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Duplicate destination path across two distinct keys
{
    tail -n +2 "$t/v4-valid"
    printf 'skills/agentkit-handoff/assets/dup.bin\t%s\t%s\t1\t0\t-\t600\n' \
        "$dest/agentkit-handoff/SKILL.md" \
        "$(shasum -a 256 < "$dest/agentkit-handoff/SKILL.md" | cut -d' ' -f1)"
} > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Invalid modes (755, 600 on doctor.sh, 700 on SKILL.md, 600 on codex)
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} $1=="scripts/doctor.sh" {$7="600"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} $1=="skills/agentkit-handoff/SKILL.md" {$7="700"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} $1=="codex" {$7="600"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} $1=="shared/AGENTS.md" {$7="755"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Invalid paths (relative path, .. traversal, unsupported subdir)
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} $1=="shared/AGENTS.md" {$2="relative/AGENTS.md"} {print}' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"
{
    tail -n +2 "$t/v4-valid"
    printf 'skills/agentkit-handoff/assets/../escape.bin\t%s\t%s\t1\t0\t-\t600\n' \
        "$dest/agentkit-handoff/escape.bin" "$(printf x | shasum -a 256 | cut -d' ' -f1)"
} > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"
{
    tail -n +2 "$t/v4-valid"
    printf 'skills/agentkit-handoff/unknown/file.txt\t%s\t%s\t1\t0\t-\t600\n' \
        "$dest/agentkit-handoff/unknown/file.txt" "$(printf x | shasum -a 256 | cut -d' ' -f1)"
} > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"

# Review P2-03: Checksummed v4 manifest omitting scripts/handoff.sh must be rejected by all entry points.
tail -n +2 "$t/v4-valid" | awk -F '\t' '$1!="scripts/handoff.sh"' > "$t/bad-payload"
reject_manifest_payload "$t/bad-payload"
snap=$(snapshot_state "$HOME")
bad ./scripts/doctor.sh
grep -q 'corrupt manifest' "$t/log"
assert_state "$snap" "$HOME"

# Compatibility: early v3 manifest genuinely lacking scripts/handoff.sh remains valid for doctor/uninstall/upgrade.
mv "$b/scripts/handoff.sh" "$t/handoff-saved"
tail -n +2 "$t/v4-valid" | awk 'BEGIN {FS=OFS="\t"} NR==1 {$1="v3"; print; next} $1!="scripts/handoff.sh" {NF=6; print}' > "$t/v3-no-helper"
write_manifest "$t/v3-no-helper" "$m"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_read_only ./uninstall.sh --dry-run > "$t/log"
mv "$t/handoff-saved" "$b/scripts/handoff.sh"

cp "$t/v4-valid" "$m"
echo "PASS v4 rejection of v1, unknown versions, bad columns, duplicates, missing helper, invalid modes and paths"

# 3. Binary-safe NUL-byte files, mode checks, installed doctor, manifest-only uninstall and rollback.
mkdir -p "$dest/agentkit-handoff/assets" "$dest/agentkit-handoff/scripts"
# Create binary payload containing embedded NUL bytes and high bytes.
printf 'BIN\x00\x01\x02\x00\xffEND' > "$t/expected-bin"
cp "$t/expected-bin" "$dest/agentkit-handoff/assets/blob.bin"
chmod 600 "$dest/agentkit-handoff/assets/blob.bin"
printf '#!/bin/sh\necho ok\n' > "$t/expected-script"
cp "$t/expected-script" "$dest/agentkit-handoff/scripts/run.sh"
chmod 700 "$dest/agentkit-handoff/scripts/run.sh"
bin_hash=$(shasum -a 256 < "$dest/agentkit-handoff/assets/blob.bin" | cut -d' ' -f1)
scr_hash=$(shasum -a 256 < "$dest/agentkit-handoff/scripts/run.sh" | cut -d' ' -f1)
{
    tail -n +2 "$t/v4-valid"
    printf 'skills/agentkit-handoff/assets/blob.bin\t%s\t%s\t1\t0\t-\t600\n' "$dest/agentkit-handoff/assets/blob.bin" "$bin_hash"
    printf 'skills/agentkit-handoff/scripts/run.sh\t%s\t%s\t1\t0\t-\t700\n' "$dest/agentkit-handoff/scripts/run.sh" "$scr_hash"
} > "$t/v4-bin-payload"
write_manifest "$t/v4-bin-payload" "$m"
cp "$m" "$t/v4-bin"

# Installed doctor verifies binary NUL-byte asset and executable script read-only.
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -Fq "[PASS] Current $dest/agentkit-handoff/assets/blob.bin" "$t/log"
grep -Fq "[PASS] Current $dest/agentkit-handoff/scripts/run.sh" "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"

# Installed doctor catches mode drift on both executable script (700 -> 600) and binary asset (600 -> 700).
chmod 600 "$dest/agentkit-handoff/scripts/run.sh"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -Fq "Missing execute permission or wrong mode on $dest/agentkit-handoff/scripts/run.sh (expected 700)" "$t/log"
chmod 700 "$dest/agentkit-handoff/scripts/run.sh"

chmod 700 "$dest/agentkit-handoff/assets/blob.bin"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -Fq "Missing execute permission or wrong mode on $dest/agentkit-handoff/assets/blob.bin (expected 600)" "$t/log"
chmod 600 "$dest/agentkit-handoff/assets/blob.bin"

# Installed doctor catches 1-byte mutation inside binary NUL-byte file.
printf 'BIN\x00\x01\x03\x00\xffEND' > "$dest/agentkit-handoff/assets/blob.bin"
bad "$b/scripts/doctor.sh"
grep -Fq "Review modified snapshot $dest/agentkit-handoff/assets/blob.bin" "$t/log"
cp "$t/expected-bin" "$dest/agentkit-handoff/assets/blob.bin"
chmod 600 "$dest/agentkit-handoff/assets/blob.bin"

# Remove checkout skills/ and config/skills.conf to verify manifest-only uninstall + rollback with binary files!
mv skills "$t/skills-backup"
mv "$reg" "$t/reg-backup"
mkdir -p "$b/backups"
chmod 700 "$b/backups"
before=$(snapshot_state --rollback "$HOME")
inject_post_delete_failure "$dest/agentkit-handoff/assets/blob.bin"
bad ./uninstall.sh
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
cmp "$t/expected-bin" "$dest/agentkit-handoff/assets/blob.bin"
cmp "$t/expected-script" "$dest/agentkit-handoff/scripts/run.sh"
[[ $(stat -f %Lp "$dest/agentkit-handoff/assets/blob.bin") = 600 ]]
[[ $(stat -f %Lp "$dest/agentkit-handoff/scripts/run.sh") = 700 ]]
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME"

# Manifest-only uninstall removes SKILL.md first, binary/supporting files next, policy last, and preserves binary bytes in backup.
./uninstall.sh > "$t/log"
awk '/^DELETE .*\/agentkit-handoff\/SKILL.md$/ {doc=NR}
     /^DELETE .*\/agentkit-handoff\/assets\/blob.bin$/ {bin=NR}
     /^DELETE .*\/agentkit-handoff\/scripts\/run.sh$/ {scr=NR}
     /^DELETE .*\/agentkit-handoff\/agents\/openai.yaml$/ {pol=NR}
     END {exit !(doc && bin>doc && scr>doc && pol>bin && pol>scr)}' "$t/log"
[[ ! -e $dest/agentkit-handoff/assets/blob.bin && ! -e $dest/agentkit-handoff/scripts/run.sh ]]
backup=$(sed -n 's/^Backup //p' "$t/log")
bin_id=$(awk -F '\t' -v p="$dest/agentkit-handoff/assets/blob.bin" '$2==p {print $1}' "$backup/index.tsv")
scr_id=$(awk -F '\t' -v p="$dest/agentkit-handoff/scripts/run.sh" '$2==p {print $1}' "$backup/index.tsv")
cmp "$t/expected-bin" "$backup/$bin_id"
cmp "$t/expected-script" "$backup/$scr_id"
[[ $(stat -f %Lp "$backup/$bin_id") = 600 && $(stat -f %Lp "$backup/$scr_id") = 700 ]]
mv "$t/skills-backup" skills
mv "$t/reg-backup" "$reg"
echo "PASS binary NUL-byte files, mode verification, installed doctor, rollback and manifest-only uninstall"

# 4. PR 8: Full skill bundle discovery, ordering, spaces, binary assets, modes,
# reconciliation (add/update/rename/remove with prune authorization), conflicts,
# case collisions, special files, rollback, unmanaged nested files and reinstall.
bdir=skills/full-bundle
mkdir -p "$bdir/scripts/sub tools" "$bdir/references/nested dir" "$bdir/assets/my dir"
printf '%s\n' --- 'name: full-bundle' 'description: Complete synthetic bundle' --- 'Bundle body.' > "$bdir/SKILL.md"
printf '#!/bin/sh\ntouch "%s/MUST_NOT_RUN"\n' "$t" > "$bdir/scripts/sub tools/run helper.sh"
chmod 755 "$bdir/scripts/sub tools/run helper.sh"
printf 'helper data\n' > "$bdir/scripts/sub tools/data.txt"
chmod 644 "$bdir/scripts/sub tools/data.txt"
printf '# Nested Reference\nSee details.\n' > "$bdir/references/nested dir/Guide.md"
printf 'PNG\x00\x01\x02\x00\xffDATA' > "$bdir/assets/my dir/icon file.bin"
printf 'full-bundle\n' > "$reg"
printf 'agentkit-handoff manual\nagentkit-resume manual\nfull-bundle native\n' > config/skill-policies.conf

# Dry-run verifies ordering: policy and supporting resources BEFORE fresh SKILL.md.
assert_read_only ./install.sh --dry-run > "$t/log"
awk '/^CREATE .*\/full-bundle\/agents\/openai\.yaml$/ {pol=NR}
     /^CREATE .*\/full-bundle\/assets\/my dir\/icon file\.bin$/ {bin=NR}
     /^CREATE .*\/full-bundle\/references\/nested dir\/Guide\.md$/ {ref=NR}
     /^CREATE .*\/full-bundle\/scripts\/sub tools\/run helper\.sh$/ {scr=NR}
     /^CREATE .*\/full-bundle\/SKILL\.md$/ {doc=NR}
     END {exit !(pol && bin>pol && ref>pol && scr>pol && doc>bin && doc>ref && doc>scr)}' "$t/log"

# Fresh install of complete bundle.
./install.sh --non-interactive > "$t/log"
bdest=$dest/full-bundle
[[ ! -e $t/MUST_NOT_RUN ]]
cmp "$bdir/SKILL.md" "$bdest/SKILL.md"
cmp "$bdir/assets/my dir/icon file.bin" "$bdest/assets/my dir/icon file.bin"
cmp "$bdir/references/nested dir/Guide.md" "$bdest/references/nested dir/Guide.md"
cmp "$bdir/scripts/sub tools/run helper.sh" "$bdest/scripts/sub tools/run helper.sh"
cmp "$bdir/scripts/sub tools/data.txt" "$bdest/scripts/sub tools/data.txt"
[[ $(stat -f %Lp "$bdest/SKILL.md") = 600 ]]
[[ $(stat -f %Lp "$bdest/agents/openai.yaml") = 600 ]]
[[ $(stat -f %Lp "$bdest/assets/my dir/icon file.bin") = 600 ]]
[[ $(stat -f %Lp "$bdest/references/nested dir/Guide.md") = 600 ]]
[[ $(stat -f %Lp "$bdest/scripts/sub tools/run helper.sh") = 700 ]]
[[ $(stat -f %Lp "$bdest/scripts/sub tools/data.txt") = 600 ]]
grep -qx '  allow_implicit_invocation: true' "$bdest/agents/openai.yaml"

# Repeatable installation (strict no-op) + source and installed doctor (never executes scripts).
steady=$(snapshot_state "$HOME" config)
./install.sh --non-interactive > "$t/log"
grep -q 'install changes: 0' "$t/log"
assert_state "$steady" "$HOME" config
printf 'c\n' | env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log" 2>&1
grep -q 'No changes to apply.' "$t/log"
assert_state "$steady" "$HOME" config
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"
[[ ! -e $t/MUST_NOT_RUN ]]
echo "PASS complete bundle install, ordering, spaces, binary bytes, modes, no-op and doctor"

# Reject unsupported entries, metadata collisions, symlinks, special files, hard links, unsafe names, case collisions.
reject_bundle_change() {
    local expected=$1 snap status=0
    snap=$(snapshot_state "$HOME" config)
    ./install.sh --non-interactive --allow-prune > "$t/log" 2>&1 || status=$?
    [[ $status = 1 ]]
    grep -Fq "$expected" "$t/log"
    assert_state "$snap" "$HOME" config
}

# Metadata collision (agents/ in source bundle)
mkdir -p "$bdir/agents"
printf 'policy:\n  allow_implicit_invocation: true\n' > "$bdir/agents/openai.yaml"
reject_bundle_change 'Metadata collision'
rm -rf "$bdir/agents"

# Unsupported top-level file and wrong-cased top-level dir
printf 'extra\n' > "$bdir/README.md"
reject_bundle_change 'Unsupported bundle entry'
rm "$bdir/README.md"
mkdir "$bdir/ExtraDir"
reject_bundle_change 'Unsupported bundle entry'
rmdir "$bdir/ExtraDir"

# Symlink (valid and broken) inside bundle
ln -s "$t/expected-bin" "$bdir/assets/link.bin"
reject_bundle_change 'Symlink in bundle'
rm "$bdir/assets/link.bin"
ln -s "$t/does-not-exist" "$bdir/references/broken.md"
reject_bundle_change 'Symlink in bundle'
rm "$bdir/references/broken.md"

# Special file (FIFO) inside bundle
mkfifo "$bdir/scripts/pipe.sh"
reject_bundle_change 'Special file in bundle'
rm "$bdir/scripts/pipe.sh"

# Hard link inside bundle
ln "$bdir/assets/my dir/icon file.bin" "$bdir/assets/hardlink.bin"
reject_bundle_change 'Unreadable or hard-linked file'
rm "$bdir/assets/hardlink.bin"

# Unsafe path containing tab character
printf 'bad\n' > "$bdir/references/bad	name.md"
reject_bundle_change 'Unsafe path'
rm "$bdir/references/bad	name.md"

# Case collision against installed path (Guide.md -> guide.md)
mv "$bdir/references/nested dir/Guide.md" "$t/guide-save"
cp "$t/guide-save" "$bdir/references/nested dir/guide.md"
reject_bundle_change 'Case collision'
rm "$bdir/references/nested dir/guide.md"
mv "$t/guide-save" "$bdir/references/nested dir/Guide.md"
echo "PASS bundle validation rejects metadata collisions, unsupported entries, links, special files, unsafe paths and case collisions"

# Add, update, mode change, and preserve unmanaged nested file.
printf 'personal nested note\n' > "$bdest/references/nested dir/local-notes.md"
printf 'new ref\n' > "$bdir/references/added.md"
printf 'PNG\x00\x09\x08\x00\xfeUPDATED' > "$bdir/assets/my dir/icon file.bin"
chmod 644 "$bdir/scripts/sub tools/run helper.sh"
chmod 755 "$bdir/scripts/sub tools/data.txt"
./install.sh --non-interactive > "$t/log"
cmp "$bdir/references/added.md" "$bdest/references/added.md"
cmp "$bdir/assets/my dir/icon file.bin" "$bdest/assets/my dir/icon file.bin"
[[ $(stat -f %Lp "$bdest/scripts/sub tools/run helper.sh") = 600 ]]
[[ $(stat -f %Lp "$bdest/scripts/sub tools/data.txt") = 700 ]]
grep -Fxq 'personal nested note' "$bdest/references/nested dir/local-notes.md"

# Destination conflict: new source file colliding with unmanaged nested file blocks cleanly.
printf 'source clash\n' > "$bdir/references/nested dir/local-notes.md"
reject_bundle_change 'Unowned file'
grep -Fxq 'personal nested note' "$bdest/references/nested dir/local-notes.md"
rm "$bdir/references/nested dir/local-notes.md"

# Rename and removal of bundle resources require prune authorization + verify rollback!
mv "$bdir/assets/my dir/icon file.bin" "$bdir/assets/my dir/icon v2.bin"
rm "$bdir/references/added.md"
assert_read_only ./install.sh --dry-run > "$t/log"
grep -Fq 'Prune resource candidates:' "$t/log"
grep -Fq 'skills/full-bundle/assets/my dir/icon file.bin' "$t/log"
grep -Fq 'skills/full-bundle/references/added.md' "$t/log"
# Non-interactive without --allow-prune fails closed.
snap=$(snapshot_state "$HOME" config)
bad ./install.sh --non-interactive
grep -Fq 'Pruning not authorized' "$t/log"
assert_state "$snap" "$HOME" config
# Interactive prompt asks separately and declining cancels cleanly.
printf 'c\nn\n' | env AGENTKIT_FORCE_INTERACTIVE=1 ./install.sh > "$t/log" 2>&1
grep -Fq 'Prune these managed resources? [y/N]' "$t/log"
grep -Fq 'Installation cancelled' "$t/log"
assert_state "$snap" "$HOME" config
# Rollback during bundle rename/prune restores old binary asset and added.md cleanly.
before=$(snapshot_state --rollback "$HOME" config)
inject_post_rename_stat_failure "$m"
bad ./install.sh --non-interactive --allow-prune
verify_publish_failure
backup=$(sed -n 's/^.*Backup //p' "$t/log")
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" config
[[ -f $bdest/assets/my\ dir/icon\ file.bin && ! -e $bdest/assets/my\ dir/icon\ v2.bin && -f $bdest/references/added.md ]]
# Apply rename/prune cleanly with --allow-prune.
./install.sh --non-interactive --allow-prune > "$t/log"
[[ ! -e $bdest/assets/my\ dir/icon\ file.bin && -f $bdest/assets/my\ dir/icon\ v2.bin && ! -e $bdest/references/added.md ]]
cmp "$bdir/assets/my dir/icon v2.bin" "$bdest/assets/my dir/icon v2.bin"
grep -Fxq 'personal nested note' "$bdest/references/nested dir/local-notes.md"
echo "PASS bundle add, update, mode flip, rename/removal prune authorization, rollback and unmanaged file preservation"

# Uninstall preserves unmanaged nested file; reinstall blocks until removed, then reuses safe empty nested dirs!
./uninstall.sh > "$t/log"
awk '/^DELETE .*\/full-bundle\/SKILL\.md$/ {doc=NR}
     /^DELETE .*\/full-bundle\/assets\/my dir\/icon v2\.bin$/ {bin=NR}
     /^DELETE .*\/full-bundle\/agents\/openai\.yaml$/ {pol=NR}
     END {exit !(doc && bin>doc && pol>bin)}' "$t/log"
[[ ! -e $bdest/SKILL.md && ! -e $bdest/assets/my\ dir/icon\ v2.bin && ! -e $bdest/agents/openai.yaml ]]
grep -Fxq 'personal nested note' "$bdest/references/nested dir/local-notes.md"
# Reinstall blocked while unmanaged nested file remains.
bad ./install.sh --non-interactive
grep -Fq 'Review existing skill directory' "$t/log"
grep -Fxq 'personal nested note' "$bdest/references/nested dir/local-notes.md"
# Remove unmanaged nested file, keeping empty nested directories; reinstall reuses them cleanly!
rm "$bdest/references/nested dir/local-notes.md"
[[ -d $bdest/references/nested\ dir && -d $bdest/assets/my\ dir && -d $bdest/scripts/sub\ tools ]]
./install.sh --non-interactive > "$t/log"
cmp "$bdir/assets/my dir/icon v2.bin" "$bdest/assets/my dir/icon v2.bin"
cmp "$bdir/references/nested dir/Guide.md" "$bdest/references/nested dir/Guide.md"
[[ ! -e $t/MUST_NOT_RUN ]]
echo "PASS bundle uninstall ordering, unmanaged nested protection and safe empty directory reuse on reinstall"

# Single-CLI (agy-only, no codex) full lifecycle: fresh install, no-op, dry-run, doctor, uninstall, reinstall.
./uninstall.sh > "$t/log"
rm "$t/bin/codex"
./install.sh --non-interactive > "$t/log"
[[ -f $HOME/.gemini/AGENTS.md && ! -e $HOME/.codex/AGENTS.md ]]
cmp "$bdir/assets/my dir/icon v2.bin" "$bdest/assets/my dir/icon v2.bin"
steady=$(snapshot_state "$HOME" config)
./install.sh --non-interactive > "$t/log"
grep -q 'install changes: 0' "$t/log"
assert_state "$steady" "$HOME" config
assert_read_only ./install.sh --dry-run > "$t/log"
assert_read_only ./scripts/doctor.sh > "$t/log"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
./uninstall.sh > "$t/log"
[[ ! -e $HOME/.gemini/AGENTS.md && ! -e $bdest/SKILL.md ]]
./install.sh --non-interactive > "$t/log"
[[ -f $HOME/.gemini/AGENTS.md && -f $bdest/SKILL.md ]]
echo "PASS single-CLI agy-only lifecycle (fresh install, no-op, dry-run, doctor, uninstall, reinstall)"

# Restore codex mock for remaining review regression tests.
ln -s /usr/bin/true "$t/bin/codex"
./install.sh --non-interactive > "$t/log"

# Review P1-01: Concurrent edit made during final staged cmp must survive and abort publication.
p101_src=$PWD/$bdir/assets/my\ dir/icon\ v2.bin
p101_dst=$bdest/assets/my\ dir/icon\ v2.bin
cp "$p101_src" "$t/p101-old"
printf 'PNG\x00NEW-STAGED-ASSET' > "$p101_src"
rm -f "$t/p101-hooked"
export P101_SRC=$p101_src P101_DST=$p101_dst
cat > "$t/bin/cmp" <<'MOCK'
#!/bin/bash
if [[ ! -f $TMPDIR/p101-hooked && ${2:-} = "$P101_SRC" && ${3:-} = *"/.agentkit.tmp."* ]]; then
    printf 'personal' > "$P101_DST"
    : > "$TMPDIR/p101-hooked"
fi
exec /usr/bin/cmp "$@"
MOCK
chmod +x "$t/bin/cmp"
cp "$m" "$t/p101-manifest"
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
rm -f "$t/bin/cmp"
unset P101_SRC P101_DST
[[ $status = 1 && -f $t/p101-hooked ]]
grep -Fq "Destination changed $p101_dst" "$t/log"
[[ $(cat "$p101_dst") = personal ]]
cmp "$t/p101-manifest" "$m"
[[ ! -e $b/.lock && ! -L $b/.lock ]]
cp "$t/p101-old" "$p101_src"
cp "$t/p101-old" "$p101_dst"
echo "PASS P1-01 edit during final staged cmp survives and aborts publication"

# Review P1-03: Failed inventory read inside manifest_skill_extra_keys must not bypass prune authorization.
printf 'old-to-prune\n' > "$bdir/assets/old"
./install.sh --non-interactive > "$t/log"
rm "$bdir/assets/old"
rm -f "$t/p103-hooked"
cat > "$t/bin/awk" <<'MOCK'
#!/bin/bash
if [[ ! -f $TMPDIR/p103-hooked && -n ${MANIFEST_SKILL_PREFIX:-} ]]; then
    : > "$TMPDIR/p103-hooked"
    exit 1
fi
exec /usr/bin/awk "$@"
MOCK
chmod +x "$t/bin/awk"
snap=$(snapshot_state "$HOME" config)
status=0
./install.sh --non-interactive > "$t/log" 2>&1 || status=$?
rm -f "$t/bin/awk"
[[ $status = 1 && -f $t/p103-hooked ]]
grep -Fq 'Cannot read manifest entries' "$t/log"
assert_state "$snap" "$HOME" config
[[ -f $bdest/assets/old ]]
./install.sh --non-interactive --allow-prune > "$t/log"
[[ ! -e $bdest/assets/old ]]
echo "PASS P1-03 failed manifest inventory read fails closed without bypassing prune authorization"

# Review P1-04: 240-character ASCII asset filename must stage and roll back cleanly on update and prune.
long240=$(printf '%0240d' 0 | tr 0 a)
long_src=$bdir/assets/$long240
long_dst=$bdest/assets/$long240
printf 'LONG240\x00ORIGINAL' > "$long_src"
cp "$long_src" "$t/long240-orig"
./install.sh --non-interactive > "$t/log"
cmp "$t/long240-orig" "$long_dst"
[[ $(stat -f %Lp "$long_dst") = 600 ]]
# Rollback on update failure
printf 'LONG240\x00UPDATED' > "$long_src"
before=$(snapshot_state --rollback "$HOME" config)
inject_publish_failure "$m"
bad ./install.sh --non-interactive
verify_publish_failure
assert_absent 'File name too long|Rollback stopped' "$t/log"
backup=$(sed -n 's/^.*Backup //p' "$t/log")
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" config
cmp "$t/long240-orig" "$long_dst"
[[ $(stat -f %Lp "$long_dst") = 600 ]]
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
# Rollback on authorized prune failure
rm "$long_src"
before=$(snapshot_state --rollback "$HOME" config)
inject_publish_failure "$m"
bad ./install.sh --non-interactive --allow-prune
verify_publish_failure
assert_absent 'File name too long|Rollback stopped' "$t/log"
backup=$(sed -n 's/^.*Backup //p' "$t/log")
assert_state "$before" --rollback --exclude-backup "$backup" "$HOME" config
cmp "$t/long240-orig" "$long_dst"
[[ $(stat -f %Lp "$long_dst") = 600 ]]
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
./install.sh --non-interactive --allow-prune > "$t/log"
[[ ! -e $long_dst ]]
echo "PASS P1-04 240-character asset filename stages and rolls back cleanly with original bytes, mode and manifest"

# Review P2-01: Literal backslash in asset filename (a\tb) across full lifecycle.
bs_name='a\tb'
bs_src=$bdir/assets/$bs_name
bs_dst=$bdest/assets/$bs_name
printf 'BACKSLASH\x00V1' > "$bs_src"
./install.sh --non-interactive > "$t/log"
cmp "$bs_src" "$bs_dst"
[[ $(stat -f %Lp "$bs_dst") = 600 ]]
steady=$(snapshot_state "$HOME" config)
./install.sh --non-interactive > "$t/log"
grep -q 'install changes: 0' "$t/log"
assert_state "$steady" "$HOME" config
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift' "$t/log"
printf 'BACKSLASH\x00V2' > "$bs_src"
./install.sh --non-interactive > "$t/log"
cmp "$bs_src" "$bs_dst"
./uninstall.sh > "$t/log"
[[ ! -e $bs_dst ]]
./install.sh --non-interactive > "$t/log"
cmp "$bs_src" "$bs_dst"
rm "$bs_src"
bad ./install.sh --non-interactive
grep -Fq 'Pruning not authorized' "$t/log"
./install.sh --non-interactive --allow-prune > "$t/log"
[[ ! -e $bs_dst ]]
echo "PASS P2-01 literal backslash filename full lifecycle (install, no-op, doctors, update, uninstall, prune)"

# Review P1-05: Large inventory (110 assets under four nested 190-character directories, >150 KB manifest)
# covering fresh install, no-op reinstall, both doctors, uninstall dry-run and full uninstall without SIGPIPE.
./uninstall.sh > "$t/log"
ldir=skills/large-bundle
d1=$(printf '%0190d' 1 | tr 0 d)
d2=$(printf '%0190d' 2 | tr 0 d)
d3=$(printf '%0190d' 3 | tr 0 d)
d4=$(printf '%0190d' 4 | tr 0 d)
deep=$ldir/assets/$d1/$d2/$d3/$d4
mkdir -p "$deep"
printf '%s\n' --- 'name: large-bundle' 'description: Large inventory bundle' --- 'Large bundle body.' > "$ldir/SKILL.md"
for idx in $(seq -w 1 110); do
    printf 'payload-%s\n' "$idx" > "$deep/asset-$idx"
done
printf 'large-bundle\n' > "$reg"
./install.sh --non-interactive > "$t/log"
manifest_bytes=$(stat -f %z "$m")
[[ $manifest_bytes -gt 150000 ]]
steady=$(snapshot_state "$HOME" config)
./install.sh --non-interactive > "$t/log"
grep -q 'install changes: 0' "$t/log"
assert_absent 'Case collision|Broken pipe' "$t/log"
assert_state "$steady" "$HOME" config
assert_read_only ./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift|Broken pipe' "$t/log"
assert_read_only "$b/scripts/doctor.sh" > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
assert_absent 'review drift|Broken pipe' "$t/log"
assert_read_only ./uninstall.sh --dry-run > "$t/log"
grep -Fq "DELETE $dest/large-bundle/assets/$d1/$d2/$d3/$d4/asset-110" "$t/log"
./uninstall.sh > "$t/log"
[[ ! -e $dest/large-bundle/assets/$d1/$d2/$d3/$d4/asset-001 && ! -e $dest/large-bundle/assets/$d1/$d2/$d3/$d4/asset-110 ]]
[[ ! -e $m ]]
echo "PASS P1-05 large inventory (110 assets, $manifest_bytes-byte manifest): no-op, both doctors and uninstall"
