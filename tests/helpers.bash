# Shared assertions for the disposable Bash 3.2 test environments.
assert_absent() {
    local status=0
    grep -E "$@" >/dev/null || status=$?
    if [[ $status != 1 ]]; then
        printf 'Expected no matches, grep returned %s for %s\n' "$status" "$*" >&2
        exit 1
    fi
}

copy_installer_fixture() {
    local target=$1
    cp -R shared scripts codex agy install.sh uninstall.sh "$target/"
    mkdir "$target/config" "$target/skills"
    cp -R skills/agentkit-handoff skills/agentkit-resume "$target/skills/"
    printf '# One skill directory name per line. No skills enabled by default.\n' > "$target/config/skills.conf"
}

# Rollback can replace files with new inodes. Read-only operations must preserve
# identities as well as paths, modes and bytes. Sort independently of find order.
snapshot_state() {
    local format='%N %Lp' skip=${1:-}
    if [[ $# = 0 ]]; then format='%N %Lp %i %Fm %Fc'; fi
    find "$HOME" "$(dirname "$reg")" -path "$skip" -prune -o -exec stat -f "$format" {} + | LC_ALL=C sort || return 1
    find "$HOME" "$(dirname "$reg")" -path "$skip" -prune -o -type f -exec shasum -a 256 {} + | LC_ALL=C sort || return 1
}

assert_state() {
    local expected=$1 actual
    shift
    actual=$(snapshot_state "$@")
    if [[ $actual != "$expected" ]]; then
        diff -u <(printf '%s\n' "$expected") <(printf '%s\n' "$actual")
        exit 1
    fi
}

# Fail only the rename to the exact requested path. Record that the mock fired.
inject_publish_failure() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    export FAIL_DESTINATION=$1
    cat > "$TMPDIR/bin/mv" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$FAIL_DESTINATION" ]]; then
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/injected"
    exit 1
fi
exec /bin/mv "$@"
MOCK
    chmod +x "$TMPDIR/bin/mv"
}

verify_publish_failure() {
    rm "$TMPDIR/bin/mv"
    [[ $(cat "$TMPDIR/injected") = "$FAIL_DESTINATION" ]]
    rm "$TMPDIR/injected"
    unset FAIL_DESTINATION
    [[ ! -e $HOME/.agentkit/.lock && ! -L $HOME/.agentkit/.lock ]]
}

# Each attempt must retain exactly one new backup with both original files.
verify_backup() {
    local dir=$1 manifest=$2 registry=$3 id path docs=0 selections=0
    [[ $dir = "$HOME/.agentkit/backups/"* && -d $dir && ! -L $dir ]]
    while IFS=$'\t' read -r id path; do
        [[ $id =~ ^[0-9]+$ && -f $dir/$id && ! -L $dir/$id ]]
        case "$path" in
            "$manifest") cmp "$TMPDIR/manifest-before" "$dir/$id"; docs=$((docs+1)) ;;
            "$registry") cmp "$TMPDIR/expected-reg" "$dir/$id"; selections=$((selections+1)) ;;
            *) echo "Unexpected backup path: $path" >&2; exit 1 ;;
        esac
    done < "$dir/index.tsv"
    [[ $docs = 1 && $selections = 1 && $(find "$dir" -mindepth 1 | wc -l) -eq 3 ]]
}
