# Shared assertions for the disposable Bash 3.2 test environments.
assert_absent() {
    local status=0
    grep -E "$@" >/dev/null || status=$?
    if [[ $status != 1 ]]; then
        printf 'Expected no matches, grep returned %s for %s\n' "$status" "$*" >&2
        exit 1
    fi
}

write_manifest() {
    local payload=$1 destination=$2
    { shasum -a 256 < "$payload" | cut -d' ' -f1; cat "$payload"; } > "$destination"
}

copy_installer_fixture() {
    local target=$1
    cp -R shared scripts codex agy claude install.sh uninstall.sh "$target/"
    mkdir "$target/config" "$target/skills"
    cp -R skills/agentkit-handoff skills/agentkit-resume "$target/skills/"
    printf '# One skill directory name per line. No skills enabled by default.\n' > "$target/config/skills.conf"
    if [[ -f config/skill-policies.conf ]]; then
        cp config/skill-policies.conf "$target/config/skill-policies.conf"
    fi
}

# Rollback can replace files with new inodes. Read-only operations must preserve
# identities as well as paths, modes and bytes. Sort independently of find order.
snapshot_state() {
    local format='%N %Lp %i %Fm %Fc' skip=
    if [[ $1 = --rollback ]]; then
        format='%N %Lp'
        shift
    fi
    if [[ $1 = --exclude-backup ]]; then
        skip=$2
        shift 2
    fi
    find "$@" -path "$skip" -prune -o -exec stat -f "$format" {} + | LC_ALL=C sort || return 1
    find "$@" -path "$skip" -prune -o -type f -exec shasum -a 256 {} + | LC_ALL=C sort || return 1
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

# Run from the fixture root so this also covers registry staging files.
assert_read_only() {
    local initial
    initial=$(snapshot_state "$HOME" "$PWD/config")
    "$@"
    assert_state "$initial" "$HOME" "$PWD/config"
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
    rm -f "$TMPDIR/bin/mv" "$TMPDIR/bin/stat" "$TMPDIR/bin/rm" "$TMPDIR/bin/mkdir" "$TMPDIR/renamed" "$TMPDIR/hooked"
    [[ $(cat "$TMPDIR/injected") = "$FAIL_DESTINATION" ]]
    rm "$TMPDIR/injected"
    unset FAIL_DESTINATION CONCURRENT_CONTENT LOCK_HOOK_SCRIPT
    [[ ! -e $HOME/.agentkit/.lock && ! -L $HOME/.agentkit/.lock ]]
}

# Run a one-shot hook right after .lock is acquired (before revalidate_plan_inputs).
inject_lock_hook() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    printf '%s\n' "$1" > "$TMPDIR/lock-hook.sh"
    rm -f "$TMPDIR/hooked"
    cat > "$TMPDIR/bin/mkdir" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$HOME/.agentkit/.lock" && ! -f $TMPDIR/hooked ]]; then
    /bin/mkdir "$@" || exit $?
    : > "$TMPDIR/hooked"
    /bin/bash "$TMPDIR/lock-hook.sh" || exit $?
    exit 0
fi
exec /bin/mkdir "$@"
MOCK
    chmod +x "$TMPDIR/bin/mkdir"
}

verify_lock_hook() {
    rm -f "$TMPDIR/bin/mkdir" "$TMPDIR/lock-hook.sh"
    [[ -f $TMPDIR/hooked ]]
    rm -f "$TMPDIR/hooked"
    [[ ! -e $HOME/.agentkit/.lock && ! -L $HOME/.agentkit/.lock ]]
}

# Succeed in renaming to FAIL_DESTINATION, then fail the very next stat on it.
inject_post_rename_stat_failure() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    export FAIL_DESTINATION=$1
    rm -f "$TMPDIR/renamed" "$TMPDIR/injected"
    cat > "$TMPDIR/bin/mv" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$FAIL_DESTINATION" && ! -f $TMPDIR/renamed ]]; then
    /bin/mv "$@" || exit $?
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/renamed"
    exit 0
fi
exec /bin/mv "$@"
MOCK
    cat > "$TMPDIR/bin/stat" <<'MOCK'
#!/bin/bash
if [[ -f $TMPDIR/renamed && ! -f $TMPDIR/injected && ${!#} = "$FAIL_DESTINATION" ]]; then
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/injected"
    exit 1
fi
exec /usr/bin/stat "$@"
MOCK
    chmod +x "$TMPDIR/bin/mv" "$TMPDIR/bin/stat"
}

# Rename to FAIL_DESTINATION on disk, then exit non-zero (post-rename error).
inject_post_rename_error() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    export FAIL_DESTINATION=$1
    rm -f "$TMPDIR/injected"
    cat > "$TMPDIR/bin/mv" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$FAIL_DESTINATION" && ! -f $TMPDIR/injected ]]; then
    /bin/mv "$@" || exit $?
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/injected"
    exit 1
fi
exec /bin/mv "$@"
MOCK
    chmod +x "$TMPDIR/bin/mv"
}

# Rename to FAIL_DESTINATION, then mutate it as a concurrent writer before failing.
inject_post_rename_concurrent_edit() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    export FAIL_DESTINATION=$1
    export CONCURRENT_CONTENT=$2
    rm -f "$TMPDIR/injected"
    cat > "$TMPDIR/bin/mv" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$FAIL_DESTINATION" && ! -f $TMPDIR/injected ]]; then
    /bin/mv "$@" || exit $?
    printf '%s' "$CONCURRENT_CONTENT" > "$FAIL_DESTINATION"
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/injected"
    exit 1
fi
exec /bin/mv "$@"
MOCK
    chmod +x "$TMPDIR/bin/mv"
}

# Unlink FAIL_DESTINATION on disk, then exit non-zero (post-delete error).
inject_post_delete_failure() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    export FAIL_DESTINATION=$1
    rm -f "$TMPDIR/injected"
    cat > "$TMPDIR/bin/rm" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$FAIL_DESTINATION" && ! -f $TMPDIR/injected ]]; then
    /bin/rm "$@" || exit $?
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/injected"
    exit 1
fi
exec /bin/rm "$@"
MOCK
    chmod +x "$TMPDIR/bin/rm"
}

# Unlink FAIL_DESTINATION, then recreate it as a concurrent writer.
inject_post_delete_recreate() {
    [[ $TMPDIR = /private/tmp/agentkit* && $HOME = "$TMPDIR/home" ]]
    export FAIL_DESTINATION=$1
    export CONCURRENT_CONTENT=$2
    rm -f "$TMPDIR/injected"
    cat > "$TMPDIR/bin/rm" <<'MOCK'
#!/bin/bash
if [[ ${!#} = "$FAIL_DESTINATION" && ! -f $TMPDIR/injected ]]; then
    /bin/rm "$@" || exit $?
    printf '%s' "$CONCURRENT_CONTENT" > "$FAIL_DESTINATION"
    printf '%s\n' "$FAIL_DESTINATION" > "$TMPDIR/injected"
    exit 0
fi
exec /bin/rm "$@"
MOCK
    chmod +x "$TMPDIR/bin/rm"
}

# Compare each indexed copy with its restored file. The rollback snapshot
# independently verifies those files against the pre-transaction digests.
verify_backup() {
    local dir=$1 id path
    shift
    [[ $dir = "$HOME/.agentkit/backups/"* && -d $dir && ! -L $dir ]]
    [[ -f $dir/index.tsv && ! -L $dir/index.tsv ]]
    : > "$TMPDIR/backup-paths"
    while IFS=$'\t' read -r id path; do
        [[ $id =~ ^[0-9]+$ && -f $dir/$id && ! -L $dir/$id ]]
        printf '%s\n' "$path" >> "$TMPDIR/backup-paths"
        cmp "$path" "$dir/$id"
    done < "$dir/index.tsv"
    printf '%s\n' "$@" | LC_ALL=C sort > "$TMPDIR/expected-paths"
    LC_ALL=C sort "$TMPDIR/backup-paths" | cmp "$TMPDIR/expected-paths" -
    [[ $(find "$dir" -mindepth 1 | wc -l) -eq $(($#+1)) ]]
}
