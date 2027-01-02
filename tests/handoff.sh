#!/bin/bash
set -euo pipefail
if [[ ${1:-} != isolated ]]; then
    fixture=$(mktemp -d /private/tmp/agentkit-handoff.XXXXXX)
    trap 'rm -rf "$fixture"' EXIT
    env -i HOME="$fixture/home" TMPDIR="$fixture" PATH="$fixture/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        AGENTKIT_DISABLE_BUNDLED=1 /bin/bash "$0" isolated "$fixture"
    exit
fi
fixture=$2
[[ $fixture = /private/tmp/agentkit-handoff.* && $HOME = "$fixture/home" && ! -e $HOME ]]
trap 'echo "Failure at line $LINENO"; cat "$fixture/error"' ERR
mkdir "$HOME" "$fixture/bin" "$fixture/installer"
: > "$fixture/error"
cd "$(dirname "$0")/.."
source tests/helpers.bash
copy_installer_fixture "$fixture/installer"
cd "$fixture/installer"
git init -qb fixture
ln -s /usr/bin/true "$fixture/bin/codex"
ln -s /usr/bin/true "$fixture/bin/agy"
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf
./install.sh --non-interactive > "$fixture/install-log"
helper=$HOME/.agentkit/scripts/handoff.sh
[[ -x $helper ]]
for skill in agentkit-handoff agentkit-resume; do
    cmp "skills/$skill/SKILL.md" "$HOME/.agents/skills/$skill/SKILL.md"
    grep -qx '  allow_implicit_invocation: false' "$HOME/.agents/skills/$skill/agents/openai.yaml"
    grep -qi 'explicit invocation' "$HOME/.agents/skills/$skill/SKILL.md"
done
# Protected handoff and resume skills cannot opt into native invocation.
cp config/skill-policies.conf "$fixture/pol-orig"
for protected in agentkit-handoff agentkit-resume; do
    printf '%s native\n' "$protected" > config/skill-policies.conf
    if ./install.sh --non-interactive > "$fixture/pol-log" 2>&1; then
        echo "Expected protected skill policy rejection for $protected" >&2
        exit 1
    fi
    grep -Fq "Protected skill $protected must use manual invocation policy" "$fixture/pol-log"
    grep -qx '  allow_implicit_invocation: false' "$HOME/.agents/skills/$protected/agents/openai.yaml"
done
cp "$fixture/pol-orig" config/skill-policies.conf

status_is() {
    local expected=$1 status=0
    shift
    "$@" > "$fixture/output" 2> "$fixture/error" || status=$?
    if [[ $status != "$expected" ]]; then
        printf 'Expected status %s, got %s\n' "$expected" "$status" >&2
        cat "$fixture/error" >&2
        exit 1
    fi
}

project="$fixture/project with spaces"
git init -qb topic/first "$project"
git init -qb topic/first "$fixture/other"
cd "$project"
status_is 3 "$helper" show
[[ ! -e $HOME/.agentkit/handoffs ]]
printf '# Synthetic work\n\n- Next step: review a synthetic example.\n\n' > "$fixture/draft"
printf 'initial tracked content\n' > tracked
git add -- tracked
"$helper" save < "$fixture/draft"
cd "$project"
status_is 0 "$helper" show
cmp "$fixture/output" "$fixture/draft"
note=$(find "$HOME/.agentkit/handoffs" -name latest.md -type f)
[[ $note = "$HOME/.agentkit/handoffs/project-with-spaces/topic-first/latest.md" ]]
[[ $(stat -f %Lp "$note") = 600 ]]
[[ $(stat -f %Lp "$(dirname "$note")") = 700 ]]
[[ $(stat -f %Lp "$(dirname "$note")/branch.meta") = 600 ]]
[[ $(stat -f %Lp "$(dirname "$(dirname "$note")")/worktree.meta") = 600 ]]
grep -qx 'format: agentkit-handoff-v2' "$note"
grep -qx 'project: "project with spaces"' "$note"
grep -qx 'branch: "topic/first"' "$note"

mkdir subdir
(cd subdir; "$helper" show) > "$fixture/output"
cmp "$fixture/output" "$fixture/draft"
printf 'modified tracked content\n' > tracked
status_is 4 "$helper" show
cmp "$fixture/output" "$fixture/draft"
grep -q 'stale' "$fixture/error"
printf 'initial tracked content\n' > tracked
git symbolic-ref HEAD refs/heads/topic/second
status_is 3 "$helper" show
git symbolic-ref HEAD refs/heads/topic/first
(cd "$fixture/other"; status_is 3 "$helper" show)

# Model a linked worktree with its own index and the same branch name.
linked="$fixture/linked"
worktree_git="$project/.git/worktrees/linked"
mkdir -p "$linked" "$worktree_git"
printf 'gitdir: %s\n' "$worktree_git" > "$linked/.git"
printf '%s\n' "$linked/.git" > "$worktree_git/gitdir"
printf '../..\n' > "$worktree_git/commondir"
printf 'ref: refs/heads/topic/first\n' > "$worktree_git/HEAD"
(cd "$linked"; status_is 3 "$helper" show)

cp "$note" "$fixture/original"
printf '%s\0' test > "$fixture/nul"
status_is 1 "$helper" save < "$fixture/nul"
dd if=/dev/zero of="$fixture/large" bs=65537 count=1 2>/dev/null
status_is 1 "$helper" save < "$fixture/large"
status_is 1 "$helper" save < /dev/null
cmp "$note" "$fixture/original"
printf 'bad' >> "$note"
status_is 1 "$helper" show
grep -q 'corrupted' "$fixture/error"
status_is 1 "$helper" save < "$fixture/draft"
cp "$fixture/original" "$note"
mv "$note" "$fixture/outside"
ln -s "$fixture/outside" "$note"
status_is 1 "$helper" show
status_is 1 "$helper" save < "$fixture/draft"
cmp "$fixture/original" "$fixture/outside"
rm "$note"
mv "$fixture/outside" "$note"
chmod 755 "$(dirname "$note")"
status_is 1 "$helper" show
chmod 700 "$(dirname "$note")"

# Hold the first writer's stdin open while a second writer attempts a save.
mkfifo "$fixture/pipe"
exec 3<> "$fixture/pipe"
"$helper" save < "$fixture/pipe" 3<&- > "$fixture/first-writer" &
writer=$!
for ((attempt=0; attempt<100; attempt++)); do
    if [[ -d $(dirname "$note")/.write-lock ]]; then break; fi
    sleep 0.05
done
status_is 1 "$helper" save < "$fixture/draft"
grep -q 'holds the lock' "$fixture/error"
cmp "$note" "$fixture/original"
printf 'Replacement handoff without final newline' > "$fixture/replacement"
cat "$fixture/replacement" >&3
exec 3>&-
wait "$writer"
status_is 0 "$helper" show
cmp "$fixture/output" "$fixture/replacement"

# Rolling backups, explicit recovery and failure handling.
cd "$project"
git symbolic-ref HEAD refs/heads/topic/rotation
touch "$fixture/marker"; sleep 1
for v in 1 2 3 4 5; do
    printf 'version %s\n' "$v" > "$fixture/v$v"
    "$helper" save < "$fixture/v$v" > /dev/null
done
rot_note=$(find "$HOME/.agentkit/handoffs" -name latest.md -type f -newer "$fixture/marker")
rot=$(dirname "$rot_note")
[[ $(ls "$rot/backups" | wc -l | tr -d ' ') = 3 ]]
[[ $(ls "$rot/backups" | tr '\n' ' ') = '000002.md 000003.md 000004.md ' ]]
grep -q 'version 2' "$rot/backups/000002.md"
grep -q 'version 4' "$rot/backups/000004.md"
assert_absent 'version 1' "$rot/backups"/*.md
[[ $(stat -f %Lp "$rot/backups") = 700 && $(stat -f %Lp "$rot/backups/000004.md") = 600 ]]
status_is 0 "$helper" backups
grep -q '^Latest: valid' "$fixture/output"
grep -q '^Backups: 3' "$fixture/output"
status_is 0 "$helper" show
cmp "$fixture/output" "$fixture/v5"

# A damaged latest note is never replaced silently.
cp "$rot_note" "$fixture/rot-good"
printf 'bad' >> "$rot_note"
cp "$rot_note" "$fixture/rot-bad"
backups_before=$(cat "$rot/backups"/*.md | shasum -a 256)
status_is 1 "$helper" show
grep -q 'backups' "$fixture/error"
status_is 1 "$helper" save < "$fixture/draft"
cmp "$rot_note" "$fixture/rot-bad"
[[ $(cat "$rot/backups"/*.md | shasum -a 256) = "$backups_before" ]]
status_is 0 "$helper" backups
grep -q '^Latest: UNUSABLE' "$fixture/output"

# Recovery needs a preview, an exact approval and a usable backup.
status_is 5 "$helper" recover 1
grep -q 'version 4' "$fixture/output"
approve=$(sed -n 's/^Backup 1 checksum //p' "$fixture/output")
[[ $approve =~ ^[a-f0-9]{64}$ ]]
cmp "$rot_note" "$fixture/rot-bad"
status_is 2 "$helper" recover 0
status_is 2 "$helper" recover 1 --approve
status_is 1 "$helper" recover 4 --approve "$approve"
status_is 1 "$helper" recover 1 --approve "$(printf '%064d' 0)"
grep -q 'does not match' "$fixture/error"
cmp "$rot_note" "$fixture/rot-bad"

# Failures leave the damaged note and backups untouched.
mkdir "$rot/.write-lock"
status_is 1 "$helper" recover 1 --approve "$approve"
grep -q 'holds the lock' "$fixture/error"
rmdir "$rot/.write-lock"
printf '#!/bin/sh\nexit 1\n' > "$fixture/bin/cp"; chmod 755 "$fixture/bin/cp"
status_is 1 "$helper" recover 1 --approve "$approve"
rm "$fixture/bin/cp"
cmp "$rot_note" "$fixture/rot-bad"
[[ ! -e $rot/.write-lock && -z $(find "$rot" -name '.latest.*' -o -name '.new.*') ]]
[[ $(cat "$rot/backups"/*.md | shasum -a 256) = "$backups_before" ]]

status_is 0 "$helper" recover 1 --approve "$approve"
cmp "$rot/corrupt/000001-latest.md" "$fixture/rot-bad"
[[ $(stat -f %Lp "$rot/corrupt") = 700 && $(stat -f %Lp "$rot_note") = 600 ]]
status_is 0 "$helper" show
printf 'version 4\n' | cmp - "$fixture/output"

# Recovering a valid latest keeps it as a backup and reports a stale result.
printf 'modified tracked content\n' > tracked
status_is 5 "$helper" recover 2
approve=$(sed -n 's/^Backup 2 checksum //p' "$fixture/output")
status_is 4 "$helper" recover 2 --approve "$approve"
grep -q 'Recovered backup 2' "$fixture/output"
grep -q 'stale' "$fixture/error"
printf 'initial tracked content\n' > tracked
[[ $(ls "$rot/backups" | wc -l | tr -d ' ') = 3 ]]
status_is 0 "$helper" show
printf 'version 3\n' | cmp - "$fixture/output"

# Unusable backups are listed, refused and moved aside by the next save.
newest=$(ls "$rot/backups" | tail -n 1)
printf 'bad' >> "$rot/backups/$newest"
status_is 0 "$helper" backups
grep -q 'UNUSABLE' "$fixture/output"
status_is 5 "$helper" recover 2
status_is 1 "$helper" recover 1
grep -q 'unusable' "$fixture/error"
printf 'version 6\n' > "$fixture/v6"
"$helper" save < "$fixture/v6" > /dev/null
[[ ! -e $rot/backups/$newest && -f $rot/corrupt/000002-backup.md ]]
[[ $(ls "$rot/backups" | wc -l | tr -d ' ') = 3 ]]
status_is 0 "$helper" show
cmp "$fixture/output" "$fixture/v6"
git symbolic-ref HEAD refs/heads/topic/first

cd "$fixture/installer"
"$HOME/.agentkit/scripts/doctor.sh" > "$fixture/doctor-log"
./uninstall.sh > "$fixture/uninstall-log"
[[ ! -e $helper && -f $note ]]
./install.sh --non-interactive > "$fixture/install-log"
(cd "$project"; status_is 0 "$helper" show)
cmp "$fixture/output" "$fixture/replacement"

# M2.1: Legacy hash-only directory is never deleted or modified.
legacy_dir="$HOME/.agentkit/handoffs/$(printf '%064d' 9)"
mkdir -m 700 "$legacy_dir"
printf 'legacy-data\n' > "$legacy_dir/keep.md"

# M2.1: Duplicate project names, linked worktree with same basename, case-insensitive collision,
# punctuation-colliding branches, and unusual YAML-sensitive names.
dup_a="$fixture/dup-a/agentkit"
dup_b="$fixture/dup-b/agentkit"
dup_wt="$fixture/dup-wt/agentkit"
git init -qb feat/m2-claude "$dup_a"
git init -qb feat/m2-claude "$dup_b"
wt_git="$dup_a/.git/worktrees/dup-wt"
mkdir -p "$dup_wt" "$wt_git"
printf 'gitdir: %s\n' "$wt_git" > "$dup_wt/.git"
printf '%s\n' "$dup_wt/.git" > "$wt_git/gitdir"
printf '../..\n' > "$wt_git/commondir"
printf 'ref: refs/heads/feat/m2-claude\n' > "$wt_git/HEAD"

printf 'dup A handoff\n' > "$fixture/dup-a.md"
printf 'dup B handoff\n' > "$fixture/dup-b.md"
printf 'dup WT handoff\n' > "$fixture/dup-wt.md"
(cd "$dup_a"; "$helper" save < "$fixture/dup-a.md" > "$fixture/out-a")
(cd "$dup_b"; "$helper" save < "$fixture/dup-b.md" > "$fixture/out-b")
(cd "$dup_wt"; "$helper" save < "$fixture/dup-wt.md" > "$fixture/out-wt")
[[ -f "$HOME/.agentkit/handoffs/agentkit/feat-m2-claude/latest.md" ]]
dup_b_hash=$(printf %s "$dup_b" | shasum -a 256 | cut -d' ' -f1)
dup_wt_hash=$(printf %s "$dup_wt" | shasum -a 256 | cut -d' ' -f1)
dup_b_dir="$HOME/.agentkit/handoffs/agentkit-${dup_b_hash:0:8}"
dup_wt_dir="$HOME/.agentkit/handoffs/agentkit-${dup_wt_hash:0:8}"
[[ -f "$dup_b_dir/feat-m2-claude/latest.md" ]]
[[ -f "$dup_wt_dir/feat-m2-claude/latest.md" ]]
(cd "$dup_a"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/dup-a.md"
(cd "$dup_b"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/dup-b.md"
(cd "$dup_wt"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/dup-wt.md"

# Stable resolution: moving or removing an earlier occupied directory must not relocate or duplicate dup_b.
mv "$HOME/.agentkit/handoffs/agentkit" "$fixture/archived-agentkit"
(cd "$dup_b"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/dup-b.md"
printf 'dup B updated\n' > "$fixture/dup-b2.md"
(cd "$dup_b"; "$helper" save < "$fixture/dup-b2.md" > /dev/null)
[[ ! -e "$HOME/.agentkit/handoffs/agentkit" ]]
[[ -f "$dup_b_dir/feat-m2-claude/latest.md" ]]
(cd "$dup_b"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/dup-b2.md"

# Duplicate owners for the same identity must fail closed without altering either directory.
cp -Rp "$dup_b_dir" "$HOME/.agentkit/handoffs/agentkit"
(cd "$dup_b"; status_is 1 "$helper" show)
grep -q 'Duplicate handoff directories' "$fixture/error"
(cd "$dup_b"; status_is 1 "$helper" save < "$fixture/dup-b.md")
rm -rf "$HOME/.agentkit/handoffs/agentkit"
mv "$fixture/archived-agentkit" "$HOME/.agentkit/handoffs/agentkit"

# Punctuation-colliding branches (feat/m2-claude vs feat-m2-claude) and stable branch resolution.
cd "$dup_a"
git symbolic-ref HEAD refs/heads/feat-m2-claude
printf 'hyphen branch handoff\n' > "$fixture/hyphen.md"
"$helper" save < "$fixture/hyphen.md" > /dev/null
hyphen_hash=$(printf %s 'refs/heads/feat-m2-claude' | shasum -a 256 | cut -d' ' -f1)
hyphen_dir="$HOME/.agentkit/handoffs/agentkit/feat-m2-claude-${hyphen_hash:0:8}"
[[ -f "$hyphen_dir/latest.md" ]]
status_is 0 "$helper" show; cmp "$fixture/output" "$fixture/hyphen.md"
# Removing earlier branch directory keeps hyphen branch anchored at its disambiguated directory.
rm -rf "$HOME/.agentkit/handoffs/agentkit/feat-m2-claude"
status_is 0 "$helper" show; cmp "$fixture/output" "$fixture/hyphen.md"
printf 'hyphen branch updated\n' > "$fixture/hyphen2.md"
"$helper" save < "$fixture/hyphen2.md" > /dev/null
[[ ! -e "$HOME/.agentkit/handoffs/agentkit/feat-m2-claude" ]]
status_is 0 "$helper" show; cmp "$fixture/output" "$fixture/hyphen2.md"

# Cross-branch copied latest.md is rejected on identity mismatch.
cp "$dup_b_dir/feat-m2-claude/latest.md" "$hyphen_dir/latest.md"
chmod 600 "$hyphen_dir/latest.md"
status_is 1 "$helper" show
grep -q 'identity mismatch' "$fixture/error"

# Corrupt worktree.meta / branch.meta fails closed.
printf 'format: agentkit-worktree-v1\nworktree_id: %s\nworktree: "bad"quote"\n' "$dup_b_hash" > "$dup_b_dir/worktree.meta"
chmod 600 "$dup_b_dir/worktree.meta"
(cd "$dup_b"; status_is 1 "$helper" show)
grep -q 'Invalid handoff metadata' "$fixture/error"

# Case-insensitive project name collision (MyApp vs myapp) on APFS.
case_a="$fixture/case-a/MyApp"
case_b="$fixture/case-b/myapp"
git init -qb main "$case_a"
git init -qb main "$case_b"
printf 'case A\n' > "$fixture/case-a.md"
printf 'case B\n' > "$fixture/case-b.md"
(cd "$case_a"; "$helper" save < "$fixture/case-a.md" > /dev/null)
(cd "$case_b"; "$helper" save < "$fixture/case-b.md" > /dev/null)
(cd "$case_a"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/case-a.md"
(cd "$case_b"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/case-b.md"

# Unusual project/branch names with quotes, colons, hashes, backslashes, and empty-slug fallback.
weird="$fixture/weird/proj \"q\": #1 \\ end"
git init -qb 'feat/"q"#1' "$weird"
printf 'weird yaml handoff\n' > "$fixture/weird.md"
(cd "$weird"; "$helper" save < "$fixture/weird.md" > "$fixture/weird-out")
(cd "$weird"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/weird.md"
weird_note="$HOME/.agentkit/handoffs/proj-q-1-end/feat-q-1/latest.md"
[[ -f "$weird_note" ]]
grep -Fq 'project: "proj \"q\": #1 \\ end"' "$weird_note"
grep -Fq 'branch: "feat/\"q\"#1"' "$weird_note"

empty_slug="$fixture/empty/---"
git init -qb '---' "$empty_slug"
printf 'fallback slug handoff\n' > "$fixture/fallback.md"
(cd "$empty_slug"; "$helper" save < "$fixture/fallback.md" > /dev/null)
empty_proj_h=$(printf %s "$empty_slug" | shasum -a 256 | cut -d' ' -f1)
empty_br_h=$(printf %s 'refs/heads/---' | shasum -a 256 | cut -d' ' -f1)
[[ -f "$HOME/.agentkit/handoffs/project-${empty_proj_h:0:8}/branch-${empty_br_h:0:8}/latest.md" ]]
(cd "$empty_slug"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/fallback.md"

# Concurrent first-time storage creation for colliding projects must both succeed cleanly.
conc_a="$fixture/conc-a/shared-repo"
conc_b="$fixture/conc-b/shared-repo"
git init -qb main "$conc_a"
git init -qb main "$conc_b"
printf 'concurrent A\n' > "$fixture/conc-a.md"
printf 'concurrent B\n' > "$fixture/conc-b.md"
(cd "$conc_a"; "$helper" save < "$fixture/conc-a.md" > "$fixture/conc-a.out" 2> "$fixture/conc-a.err") &
pid_a=$!
(cd "$conc_b"; "$helper" save < "$fixture/conc-b.md" > "$fixture/conc-b.out" 2> "$fixture/conc-b.err") &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
(cd "$conc_a"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/conc-a.md"
(cd "$conc_b"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/conc-b.md"
[[ ! -e "$HOME/.agentkit/handoffs/.resolve-lock" ]]
[[ -z $(find "$HOME/.agentkit/handoffs" -name '.claim.*') ]]

# Simultaneous first-time saves in the same new worktree/branch: never corrupt, no leftover locks.
conc_same="$fixture/conc-same/same-repo"
git init -qb main "$conc_same"
printf 'same writer 1\n' > "$fixture/same-1.md"
printf 'same writer 2\n' > "$fixture/same-2.md"
rc1=0; rc2=0
(cd "$conc_same"; "$helper" save < "$fixture/same-1.md" > "$fixture/same-1.out" 2> "$fixture/same-1.err") &
p1=$!
(cd "$conc_same"; "$helper" save < "$fixture/same-2.md" > "$fixture/same-2.out" 2> "$fixture/same-2.err") &
p2=$!
wait "$p1" || rc1=$?
wait "$p2" || rc2=$?
[[ $rc1 = 0 || $rc2 = 0 ]]
(cd "$conc_same"; status_is 0 "$helper" show)
if ! cmp -s "$fixture/output" "$fixture/same-1.md" && ! cmp -s "$fixture/output" "$fixture/same-2.md"; then
    echo "Unexpected content after concurrent same-branch first-time save" >&2
    exit 1
fi
[[ ! -e "$HOME/.agentkit/handoffs/.resolve-lock" ]]
[[ ! -e "$HOME/.agentkit/handoffs/same-repo/main/.write-lock" ]]

# Stale .resolve-lock blocks initialization cleanly with guidance.
mkdir -m 700 "$HOME/.agentkit/handoffs/.resolve-lock"
stale_lock_repo="$fixture/stale-lock/repo"
git init -qb main "$stale_lock_repo"
(cd "$stale_lock_repo"; status_is 1 "$helper" save < "$fixture/draft")
grep -q '.resolve-lock' "$fixture/error"
rmdir "$HOME/.agentkit/handoffs/.resolve-lock"

# Legacy directory remained completely untouched.
[[ -f "$legacy_dir/keep.md" && $(cat "$legacy_dir/keep.md") = legacy-data ]]
echo "PASS installed skills, human-readable handoffs, YAML metadata, stable collision resolution, concurrency, worktree/branch isolation, stale state, unsafe notes, rolling backups, explicit recovery and uninstall retention"
