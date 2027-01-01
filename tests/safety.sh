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
mkdir "$HOME" "$t/bin" "$t/machine" "$t/clean"
cd "$(dirname "$0")/.."
source tests/helpers.bash

# Simulate a machine branch with a private selection and an extra menu item.
copy_installer_fixture "$t/machine"
cd "$t/machine"
git init -qb machine/example
reg=config/skills.conf
printf '# machine selection\naaa-local\n' > "$reg"
mkdir skills/aaa-local
printf '%s\n' --- 'name: aaa-local' 'description: Local fixture' --- body > skills/aaa-local/SKILL.md
before=$(snapshot_state)
copy_installer_fixture "$t/clean"
assert_state "$before"
[[ ! -e $t/clean/skills/aaa-local ]]
printf '# One skill directory name per line. No skills enabled by default.\n' | cmp - "$t/clean/config/skills.conf"
echo "PASS machine registry and discovery isolation"

cd "$t/clean"
git init -qb main
ln -s /usr/bin/true "$t/bin/codex"
printf 'agentkit-resume\n' > "$reg"
before=$(snapshot_state)
./install.sh --dry-run > "$t/log"
grep -Fqx "CREATE $HOME/.agents/skills/agentkit-resume/SKILL.md" "$t/log"
assert_absent 'aaa-local|agentkit-handoff/SKILL.md' "$t/log"
assert_state "$before"
echo "PASS selected skill preview without registry or runtime writes"
