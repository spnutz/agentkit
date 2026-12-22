#!/bin/bash
set -eu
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
cp -R shared scripts codex agy *.sh "$r/"
cd "$r"
git init -qb main
for cli in codex agy; do ln -s /usr/bin/true "$t/bin/$cli"; done
i() { ./install.sh "$@" > "$t/log"; }
u() { ./uninstall.sh "$@" > "$t/log"; }
bad() { if "$@" > "$t/log" 2>&1; then echo "Expected failure"; exit 1; fi; }
snapshot() { (cd "$HOME"; find . -print; find . -type f -exec shasum {} +); }
c=$HOME/.codex/AGENTS.md
a=$HOME/.gemini/AGENTS.md
b=$HOME/.agentkit
m=$b/manifest.tsv
i --dry-run
grep -q "^CREATE $c" "$t/log"
[[ -z $(ls -A "$HOME") ]]
i
grep -q 'Communicate in Thai' "$c"
grep -q 'Communicate in Thai' "$a"
s=$(snapshot)
i
grep -q "^UNCHANGED $c" "$t/log"
u --dry-run
grep -q "^DELETE $a" "$t/log"
[[ $s = "$(snapshot)" ]]
"$b/scripts/doctor.sh" > "$t/log"
./scripts/doctor.sh > "$t/log"
grep -q '^Summary: .*0 failures' "$t/log"
if grep -Eq '^(WRITE|CREATE|UPDATE|DELETE) ' "$t/log"; then exit 1; fi
[[ $s = "$(snapshot)" ]]
echo "PASS fresh, spaces, repeat, dry runs, doctor"
mkdir "$b/.lock"
bad ./install.sh
rmdir "$b/.lock"
cp "$m" "$t/meta"
for mutation in '$d' '3d' '/^codex/s/	1	0	/	0	0	/' '/^agy/s/	1	0	/	1	2	/'; do
    sed "$mutation" "$t/meta" > "$m"
    if cmp -s "$m" "$t/meta"; then exit 1; fi
    bad ./uninstall.sh
    grep -q 'corrupt manifest' "$t/log"
    bad ./install.sh
    [[ -f $c && -f $a && -f $m ]]
done
bad ./scripts/doctor.sh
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
    bad ./install.sh
    cp "$t/save" "$f"
done
cp "$c" "$t/save"
cat "$t/save" >> "$c"
bad ./install.sh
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
i --dry-run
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
cp -R shared scripts codex agy *.sh "$t/other/"
(cd "$t/other"; ./install.sh --dry-run > "$t/log")
grep -q updated "$c"
grep -q 'Changing installed branch' "$t/log"
u
printf '\r\nafter\n' >> "$t/original"
cmp "$c" "$t/original"
echo "PASS backup, preservation, update, branch isolation, worktree, uninstall"
echo override > "$HOME/.codex/AGENTS.override.md"
bad ./install.sh
rm "$HOME/.codex/AGENTS.override.md"
echo '<!-- agentkit:start -->' > "$c"
bad ./install.sh
rm "$c"
ln -s "$t/original" "$c"
bad ./install.sh
[[ -L $c ]]
rm "$t/original"
bad ./install.sh
grep -q Broken "$t/log"
rm "$c"
touch "$b/shared/AGENTS.md"
bad ./install.sh
rm "$b/shared/AGENTS.md"
for f in codex/AGENTS.md agy/AGENTS.md; do
    mv "$f" "$t/adapter"
    ln -s "$t/adapter" "$f"
    bad ./install.sh
    rm "$f"
    ln -s "$t/missing" "$f"
    bad ./install.sh
    rm "$f"
    mkfifo "$f"
    bad ./install.sh
    rm "$f"
    echo '<!-- agentkit:end -->' > "$f"
    bad ./install.sh
    mv "$t/adapter" "$f"
done
mv scripts/common.sh "$t/common"
ln -s "$t/common" scripts/common.sh
bad ./install.sh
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
bad ./install.sh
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
bad ./install.sh
chmod 600 "$CODEX_HOME/AGENTS.md"
cat > "$t/bin/mv" <<'MOCK'
#!/bin/bash
case "$*" in */manifest.tsv) exit 1;; esac
exec /bin/mv "$@"
MOCK
chmod +x "$t/bin/mv"
bad ./install.sh
[[ ! -s $CODEX_HOME/AGENTS.md && ! -e $m && ! -e $b/shared/AGENTS.md ]]
echo "PASS permissions and rollback"
rm "$t/bin/mv"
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
