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
cp -R config skills scripts shared codex agy install.sh uninstall.sh "$fixture/installer/"
cd "$fixture/installer"
git init -qb fixture
ln -s /usr/bin/true "$fixture/bin/codex"
ln -s /usr/bin/true "$fixture/bin/agy"
printf '%s\n' agentkit-handoff agentkit-resume > config/skills.conf
./install.sh > "$fixture/install-log"
helper=$HOME/.agentkit/scripts/handoff.sh
[[ -x $helper ]]
for skill in agentkit-handoff agentkit-resume; do
    cmp "skills/$skill/SKILL.md" "$HOME/.agents/skills/$skill/SKILL.md"
    grep -qx '  allow_implicit_invocation: false' "$HOME/.agents/skills/$skill/agents/openai.yaml"
done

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
[[ $(stat -f %Lp "$note") = 600 ]]
[[ $(stat -f %Lp "$(dirname "$note")") = 700 ]]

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

cd "$fixture/installer"
"$HOME/.agentkit/scripts/doctor.sh" > "$fixture/doctor-log"
./uninstall.sh > "$fixture/uninstall-log"
[[ ! -e $helper && -f $note ]]
./install.sh > "$fixture/install-log"
(cd "$project"; status_is 0 "$helper" show)
cmp "$fixture/output" "$fixture/replacement"
echo "PASS installed skills, worktree and branch isolation, stale state, unsafe notes, competing saves and uninstall retention"
