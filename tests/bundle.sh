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

cp "$t/v4-valid" "$m"
echo "PASS v4 rejection of v1, unknown versions, bad columns, duplicates, invalid modes and paths"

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
