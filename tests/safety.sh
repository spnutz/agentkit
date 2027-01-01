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
