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

# M2-01: Killed waiter during .resolve-lock retry must NEVER release owner A's lock.
mkdir -m 700 "$HOME/.agentkit/handoffs/.resolve-lock"
stale_lock_repo="$fixture/stale-lock/repo"
git init -qb main "$stale_lock_repo"
(cd "$stale_lock_repo"; "$helper" save < "$fixture/draft" > "$fixture/waiter.out" 2> "$fixture/waiter.err") &
waiter_pid=$!
sleep 0.25
kill -TERM "$waiter_pid" 2>/dev/null || true
waiter_rc=0
wait "$waiter_pid" || waiter_rc=$?
[[ $waiter_rc != 0 ]]
[[ -d "$HOME/.agentkit/handoffs/.resolve-lock" ]]
# Waiter C still sees owner A's lock busy and times out cleanly.
(cd "$stale_lock_repo"; status_is 1 "$helper" save < "$fixture/draft")
grep -q '.resolve-lock' "$fixture/error"
rmdir "$HOME/.agentkit/handoffs/.resolve-lock"

# M2-02: Corrupted branch_id (1 hex digit flipped) fails closed instead of forking history.
m202_repo="$fixture/m202/ticket"
git init -qb main "$m202_repo"
printf 'ticket original\n' > "$fixture/ticket.md"
(cd "$m202_repo"; "$helper" save < "$fixture/ticket.md" > /dev/null)
m202_dir="$HOME/.agentkit/handoffs/ticket/main"
[[ -f "$m202_dir/latest.md" ]]
cp "$m202_dir/branch.meta" "$fixture/m202-branch.meta.orig"
sed -i '' 's/^branch_id: ./branch_id: 0/' "$m202_dir/branch.meta"
if cmp -s "$m202_dir/branch.meta" "$fixture/m202-branch.meta.orig"; then
    sed -i '' 's/^branch_id: ./branch_id: 1/' "$m202_dir/branch.meta"
fi
chmod 600 "$m202_dir/branch.meta"
(cd "$m202_repo"; status_is 1 "$helper" show)
grep -q 'Corrupted handoff metadata' "$fixture/error"
(cd "$m202_repo"; status_is 1 "$helper" save < "$fixture/ticket.md")
[[ $(find "$HOME/.agentkit/handoffs/ticket" -maxdepth 1 -mindepth 1 -type d | wc -l | tr -d ' ') = 1 ]]
cp "$fixture/m202-branch.meta.orig" "$m202_dir/branch.meta"
chmod 600 "$m202_dir/branch.meta"

# M2-02: Missing branch.meta next to an existing v2 latest.md fails closed instead of returning 3.
rm "$m202_dir/branch.meta"
(cd "$m202_repo"; status_is 1 "$helper" show)
grep -q 'Missing branch metadata' "$fixture/error"
cp "$fixture/m202-branch.meta.orig" "$m202_dir/branch.meta"
chmod 600 "$m202_dir/branch.meta"

# M2-02: Deleting branch.meta while save holds .write-lock must fail closed (never report success with show=3).
cd "$m202_repo"
mkfifo "$fixture/m202-pipe"
exec 4<> "$fixture/m202-pipe"
"$helper" save < "$fixture/m202-pipe" 4<&- > "$fixture/m202-save.out" 2> "$fixture/m202-save.err" &
m202_pid=$!
for ((attempt=0; attempt<100; attempt++)); do
    if [[ -d "$m202_dir/.write-lock" ]]; then break; fi
    sleep 0.05
done
[[ -d "$m202_dir/.write-lock" ]]
rm "$m202_dir/branch.meta"
printf 'ticket update while meta removed\n' >&4
exec 4>&-
m202_rc=0
wait "$m202_pid" || m202_rc=$?
[[ $m202_rc = 1 ]]
grep -q 'Missing branch metadata' "$fixture/m202-save.err"
cp "$fixture/m202-branch.meta.orig" "$m202_dir/branch.meta"
chmod 600 "$m202_dir/branch.meta"
(cd "$m202_repo"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/ticket.md"

# M2-06: 7-digit backup & quarantine sequences (999999 -> 1000000) sort cleanly and never overwrite corrupt/.
m206_repo="$fixture/m206/seqrepo"
git init -qb main "$m206_repo"
printf 'seq v1\n' > "$fixture/seq1.md"
printf 'seq v2\n' > "$fixture/seq2.md"
printf 'seq v3\n' > "$fixture/seq3.md"
(cd "$m206_repo"; "$helper" save < "$fixture/seq1.md" > /dev/null)
m206_dir="$HOME/.agentkit/handoffs/seqrepo/main"
mkdir -p -m 700 "$m206_dir/backups" "$m206_dir/corrupt"
cp "$m206_dir/latest.md" "$m206_dir/backups/999999.md"
chmod 600 "$m206_dir/backups/999999.md"
(cd "$m206_repo"; "$helper" save < "$fixture/seq2.md" > /dev/null)
(cd "$m206_repo"; "$helper" save < "$fixture/seq3.md" > /dev/null)
[[ -f "$m206_dir/backups/1000000.md" && -f "$m206_dir/backups/1000001.md" ]]
(cd "$m206_repo"; status_is 0 "$helper" backups)
grep -q '^Backups: 3' "$fixture/output"
printf 'old backup\n' > "$m206_dir/corrupt/999999-backup.md"
printf 'old quarantine\n' > "$m206_dir/corrupt/1000000-latest.md"
chmod 600 "$m206_dir/corrupt/999999-backup.md" "$m206_dir/corrupt/1000000-latest.md"
printf 'damaged' >> "$m206_dir/latest.md"
(cd "$m206_repo"; status_is 5 "$helper" recover 1)
m206_sum=$(sed -n 's/^Backup 1 checksum //p' "$fixture/output")
(cd "$m206_repo"; status_is 0 "$helper" recover 1 --approve "$m206_sum")
grep -qx 'old quarantine' "$m206_dir/corrupt/1000000-latest.md"
[[ -f "$m206_dir/corrupt/1000001-latest.md" ]]

# M2-02a: Removing BOTH worktree.meta and branch.meta while v2 latest.md remains MUST fail closed (no history fork).
hh_repo="$fixture/m202a/hh-repo"
git init -qb main "$hh_repo"
printf 'first\n' > "$fixture/hh-first.md"
printf 'second\n' > "$fixture/hh-second.md"
(cd "$hh_repo"; "$helper" save < "$fixture/hh-first.md" > /dev/null)
mv "$HOME/.agentkit/handoffs/hh-repo/worktree.meta" "$fixture/hh-wt.meta"
mv "$HOME/.agentkit/handoffs/hh-repo/main/branch.meta" "$fixture/hh-br.meta"
(cd "$hh_repo"; status_is 1 "$helper" show)
grep -q 'Missing worktree metadata' "$fixture/error"
(cd "$hh_repo"; status_is 1 "$helper" save < "$fixture/hh-second.md")
hh_hash=$(printf %s "$hh_repo" | shasum -a 256 | cut -d' ' -f1)
[[ ! -e "$HOME/.agentkit/handoffs/hh-repo-${hh_hash:0:8}" ]]
mv "$fixture/hh-wt.meta" "$HOME/.agentkit/handoffs/hh-repo/worktree.meta"
mv "$fixture/hh-br.meta" "$HOME/.agentkit/handoffs/hh-repo/main/branch.meta"

# M2-02b: Deleting branch.meta during add_backup copy MUST abort save and preserve original latest.md.
b2_repo="$fixture/m202b/b2-repo"
git init -qb main "$b2_repo"
printf 'one\n' > "$fixture/b2-one.md"
printf 'two\n' > "$fixture/b2-two.md"
(cd "$b2_repo"; "$helper" save < "$fixture/b2-one.md" > /dev/null)
b2_dir="$HOME/.agentkit/handoffs/b2-repo/main"
cp "$b2_dir/branch.meta" "$fixture/b2-br.meta"
cat > "$fixture/bin/cp" <<MOCK
#!/bin/bash
/bin/cp "\$@" || exit \$?
case "\${!#}" in
    */backups/.new.*) rm -f "$b2_dir/branch.meta" ;;
esac
MOCK
chmod 755 "$fixture/bin/cp"
(cd "$b2_repo"; status_is 1 "$helper" save < "$fixture/b2-two.md")
rm -f "$fixture/bin/cp"
grep -q 'Missing branch metadata' "$fixture/error"
cp "$fixture/b2-br.meta" "$b2_dir/branch.meta"
chmod 600 "$b2_dir/branch.meta"
(cd "$b2_repo"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/b2-one.md"

# M2-09: Non-UTF-8 and YAML-forbidden Unicode refs (C1 U+0080, U+FFFE) fail closed; valid Thai/special YAML parses cleanly.
m209_repo="$fixture/m209/nonutf8"
git init -qb main "$m209_repo"
for bad_ref in $'refs/heads/name\xff' $'refs/heads/a\xc2\x80b' $'refs/heads/a\xef\xbf\xbeb'; do
    git -C "$m209_repo" symbolic-ref HEAD "$bad_ref"
    (cd "$m209_repo"; status_is 1 "$helper" save < "$fixture/draft")
    grep -q 'non-UTF-8/non-YAML' "$fixture/error"
    (cd "$m209_repo"; status_is 1 "$helper" show)
done
[[ ! -e "$HOME/.agentkit/handoffs/nonutf8" ]]
if command -v /usr/bin/ruby >/dev/null 2>&1; then
    thai_repo="$fixture/m209/โปรเจกต์ \"q\": #1"
    git init -qb 'feat/ไทย#1' "$thai_repo"
    printf 'thai yaml body\n' > "$fixture/thai.md"
    (cd "$thai_repo"; "$helper" save < "$fixture/thai.md" > /dev/null)
    thai_note=$(find "$HOME/.agentkit/handoffs" -path '*/feat-1/latest.md' -type f)
    [[ -f $thai_note ]]
    /usr/bin/ruby -E UTF-8 -ryaml -e '
        d = YAML.load_file(ARGV[0])
        raise "bad format" unless d["format"] == "agentkit-handoff-v2"
        raise "bad branch" unless d["branch"] == ARGV[3]
        w = YAML.load_file(ARGV[1])
        b = YAML.load_file(ARGV[2])
        raise "bad meta" unless w["worktree"] == d["worktree"] && b["branch"] == d["branch"]
    ' "$thai_note" "$(dirname "$(dirname "$thai_note")")/worktree.meta" "$(dirname "$thai_note")/branch.meta" 'feat/ไทย#1'
fi

# M2-10: Read-only show returns exit 3 when all 3 candidate slots are occupied by foreign dirs,
# while save fails cleanly; empty-slug 2nd candidate slot (<slug>-<hash8>) is also scanned.
m210_repo="$fixture/m210/slots"
git init -qb main "$m210_repo"
m210_h=$(printf %s "$m210_repo" | shasum -a 256 | cut -d' ' -f1)
mkdir -m 700 "$HOME/.agentkit/handoffs/slots" \
    "$HOME/.agentkit/handoffs/slots-${m210_h:0:8}" \
    "$HOME/.agentkit/handoffs/slots-$m210_h"
(cd "$m210_repo"; status_is 3 "$helper" show)
(cd "$m210_repo"; status_is 0 "$helper" backups)
grep -q '^Latest: missing' "$fixture/output"
(cd "$m210_repo"; status_is 1 "$helper" save < "$fixture/draft")
grep -q 'Cannot allocate' "$fixture/error"

mv "$HOME/.agentkit/handoffs/project-${empty_proj_h:0:8}/branch-${empty_br_h:0:8}" \
   "$HOME/.agentkit/handoffs/project-${empty_proj_h:0:8}/branch-${empty_br_h:0:8}-${empty_br_h:0:8}"
(cd "$empty_slug"; status_is 0 "$helper" show); cmp "$fixture/output" "$fixture/fallback.md"

# Legacy directory remained completely untouched.
[[ -f "$legacy_dir/keep.md" && $(cat "$legacy_dir/keep.md") = legacy-data ]]
echo "PASS installed skills, human-readable handoffs, YAML/UTF-8 metadata, stable collision resolution, concurrency, lock safety, 7-digit quarantine, worktree/branch isolation, stale state, unsafe notes, rolling backups, explicit recovery and uninstall retention"
