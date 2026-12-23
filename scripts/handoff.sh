#!/bin/bash
set -eu

die() { printf '%s\n' "$1" >&2; exit "${2:-1}"; }

[[ $# = 1 && ( $1 = save || $1 = show ) ]] ||
    die "Usage: handoff.sh save < note.md | handoff.sh show" 2
action=$1
script_dir=$(cd "$(dirname "$0")" && pwd -P)
[[ ! -L $script_dir/common.sh && -f $script_dir/common.sh ]] ||
    die "Restore the AgentKit helper scripts"
source "$script_dir/common.sh"
warn() { printf '%s\n' "$*" >&2; }

[[ ${HOME:-} = /* && $HOME != / && -d $HOME ]] || die "Use a physical HOME directory"
# Bind the note to the checkout on disk.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_PREFIX
export GIT_OPTIONAL_LOCKS=0
root=$(git rev-parse --show-toplevel && printf .) || die "Run inside a Git worktree"
root=${root%$'\n.'}
root=$(cd "$root" && pwd -P && printf .) || die "Cannot resolve the Git worktree"
root=${root%$'\n.'}
ref=$(git -C "$root" symbolic-ref -q HEAD) || die "Check out a named branch"
[[ $ref = refs/heads/* ]] || die "Check out a named branch"
project=$(hash "$root") && branch=$(hash "$ref") || die "Cannot identify the worktree and branch"
base=$HOME/.agentkit/handoffs
directory=$base/$project/$branch
note=$directory/latest.md
max_body=65536
max_note=$((max_body+160))

git_state() {
    local current_ref revision fingerprint
    current_ref=$(git -C "$root" symbolic-ref -q HEAD) && [[ $current_ref = "$ref" ]] || return 1
    revision=$(git -C "$root" rev-parse --verify -q HEAD) || revision=unborn
    fingerprint=$(
        {
            printf '%s\0' "$revision"
            git -C "$root" status --porcelain=v1 -z --untracked-files=all &&
                printf '\0' &&
                git -C "$root" diff --no-ext-diff --no-textconv --binary --cached &&
                printf '\0' &&
                git -C "$root" diff --no-ext-diff --no-textconv --binary
        } | shasum -a 256 | cut -d' ' -f1
    ) || return 1
    current_ref=$(git -C "$root" symbolic-ref -q HEAD) && [[ $current_ref = "$ref" ]] || return 1
    [[ $(git -C "$root" rev-parse --verify -q HEAD || printf unborn) = "$revision" ]] || return 1
    [[ $fingerprint =~ ^[a-f0-9]{64}$ ]] || return 1
    printf %s "$fingerprint"
}

private_storage() {
    local dir
    safe "$note" || die "Unsafe handoff path"
    for dir in "$base" "$base/$project" "$directory"; do
        if [[ -e $dir && $(stat -f '%u:%Lp' "$dir") != "$EUID:700" ]]; then
            die "Expected a private handoff directory owned by the current user: $dir"
        fi
    done
}

read_note() {
    local sum stored payload size
    [[ ! -e $note ]] && return 3
    [[ -f $note && $(stat -f '%u:%Lp' "$note") = "$EUID:600" ]] || die "Unsafe handoff file"
    size=$(stat -f %z "$note") && [[ $size -le $max_note ]] || die "Invalid handoff size"
    load "$note" && [[ $present = 1 ]] || die "Cannot read handoff"
    sum=${value%%$'\n'*}
    payload=${value#*$'\n'}
    stored=${payload%%$'\n'*}
    body=${payload#*$'\n'}
    [[ $stored = 'agentkit-handoff-v1 '* && $payload = *$'\n'* && $body = *[![:space:]]* &&
       $sum =~ ^[a-f0-9]{64}$ && $(hash "$payload") = "$sum" ]] ||
        die "Invalid or corrupted handoff"
    saved_state=${stored#* }
    [[ $saved_state =~ ^[a-f0-9]{64}$ ]] || die "Invalid Git state in handoff"
}

private_storage
state=$(git_state) || die "Cannot read a stable Git branch and status"
if [[ $action = show ]]; then
    read_note || die "No handoff for this worktree and branch" 3
    printf %s "$body"
    if [[ $state != "$saved_state" ]]; then
        die "Handoff is stale. Review current Git state before continuing." 4
    fi
    exit
fi

mkdir -p "$directory"
private_storage
lock=$directory/.write-lock
mkdir "$lock" || die "A handoff writer holds the lock. Check for an active writer before removing a stale lock."
tmp=
cleanup() {
    if [[ -n $tmp ]]; then rm -f "$tmp"; fi
    rmdir "$lock"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

original=
if read_note; then original=$(identity "$note"); fi
tmp=$(mktemp "$directory/.latest.XXXXXX")
head -c "$((max_body+1))" > "$tmp"
[[ $(stat -f %z "$tmp") -le $max_body ]] || die "Handoff exceeds 64 KiB"
draft=$(read_text "$tmp") || die "Use a text handoff without NUL bytes"
draft=${draft%.}
[[ $draft = *[![:space:]]* ]] || die "Handoff is empty"
payload="agentkit-handoff-v1 $state"$'\n'"$draft"
sum=$(hash "$payload") || die "Cannot hash handoff"
printf '%s\n%s' "$sum" "$payload" > "$tmp"
[[ $(git_state) = "$state" ]] || die "Git state changed while saving the handoff"
private_storage
if [[ -n $original ]]; then
    [[ $(identity "$note") = "$original" ]] || die "Handoff changed while saving"
    mv "$tmp" "$note"
else
    mv -n "$tmp" "$note"
    [[ ! -e $tmp ]] || die "Handoff appeared while saving"
fi
printf 'Saved handoff for %s\n' "${ref#refs/heads/}"
