#!/bin/bash
set -eu

die() { printf '%s\n' "$1" >&2; exit "${2:-1}"; }

valid_usage() {
    case ${1:-} in
        save|show|backups) [[ $# = 1 ]] ;;
        recover) [[ ( $# = 2 || ( $# = 4 && $3 = --approve ) ) && $2 =~ ^[1-9][0-9]{0,5}$ ]] ;;
        *) return 1 ;;
    esac
}
valid_usage "$@" ||
    die "Usage: handoff.sh save < note.md | show | backups | recover N [--approve CHECKSUM]" 2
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
backups=$directory/backups
corrupt=$directory/corrupt
keep=3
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
    safe "$note" && safe "$backups/000001.md" && safe "$corrupt/000001-latest.md" || die "Unsafe handoff path"
    for dir in "$base" "$base/$project" "$directory" "$backups" "$corrupt"; do
        if [[ -e $dir && $(stat -f '%u:%Lp' "$dir") != "$EUID:700" ]]; then
            die "Expected a private handoff directory owned by the current user: $dir"
        fi
    done
}

# Validate one note without exiting. Returns 3 when absent and 1 with $problem when unusable.
parse_note() {
    local file=$1 sum stored payload size
    problem=; body=; saved_state=; note_sum=
    safe "$file" || { problem="Unsafe handoff path"; return 1; }
    [[ -e $file ]] || return 3
    [[ -f $file && $(stat -f '%u:%Lp' "$file") = "$EUID:600" ]] || { problem="Unsafe handoff file"; return 1; }
    size=$(stat -f %z "$file") && [[ $size -le $max_note ]] || { problem="Invalid handoff size"; return 1; }
    load "$file" && [[ $present = 1 ]] || { problem="Cannot read handoff"; return 1; }
    sum=${value%%$'\n'*}
    payload=${value#*$'\n'}
    stored=${payload%%$'\n'*}
    body=${payload#*$'\n'}
    [[ $stored = 'agentkit-handoff-v1 '* && $payload = *$'\n'* && $body = *[![:space:]]* &&
       $sum =~ ^[a-f0-9]{64}$ && $(hash "$payload") = "$sum" ]] ||
        { problem="Invalid or corrupted handoff"; return 1; }
    saved_state=${stored#* }
    [[ $saved_state =~ ^[a-f0-9]{64}$ ]] || { problem="Invalid Git state in handoff"; return 1; }
    note_sum=$sum
}

read_note() {
    local status=0
    parse_note "$note" || status=$?
    [[ $status = 0 || $status = 3 ]] && return "$status"
    die "$problem. Run handoff.sh backups to review recovery options."
}

list_backups() {
    local f
    backup_list=(); backup_count=0
    [[ -d $backups ]] || return 0
    for f in "$backups"/[0-9][0-9][0-9][0-9][0-9][0-9].md; do
        if [[ -e $f || -L $f ]]; then
            backup_list[backup_count]=$f
            backup_count=$((backup_count+1))
        fi
    done
}

corrupt_name() {
    local f n=0 b
    for f in "$corrupt"/[0-9][0-9][0-9][0-9][0-9][0-9]-*; do
        [[ -e $f || -L $f ]] || continue
        b=${f##*/}; b=$((10#${b%%-*}))
        if [[ $b -gt $n ]]; then n=$b; fi
    done
    printf '%s/%06d-%s.md' "$corrupt" "$((n+1))" "$1"
}

acquire_lock() {
    lock=$directory/.write-lock
    mkdir "$lock" || die "A handoff writer holds the lock. Check for an active writer before removing a stale lock."
    tmp=; tmp2=
    cleanup() {
        if [[ -n $tmp ]]; then rm -f "$tmp"; fi
        if [[ -n $tmp2 ]]; then rm -f "$tmp2"; fi
        rmdir "$lock"
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
}

# Move unusable backups aside so that they never count as one of the kept versions.
quarantine_backups() {
    local f dest
    list_backups
    for f in ${backup_list[@]+"${backup_list[@]}"}; do
        if ! parse_note "$f"; then
            dest=$(corrupt_name backup) && mv -n "$f" "$dest" && [[ ! -e $f && -e $dest ]] ||
                die "Cannot preserve unusable backup $f"
        fi
    done
}

# Copy the validated latest note into the next backup slot.
add_backup() {
    local last seq
    mkdir -p "$backups" "$corrupt"
    private_storage
    quarantine_backups
    list_backups
    seq=1
    if [[ $backup_count -gt 0 ]]; then
        last=${backup_list[backup_count-1]##*/}
        seq=$((10#${last%.md}+1))
    fi
    seq=$(printf '%06d' "$seq")
    tmp2=$(mktemp "$backups/.new.XXXXXX") || die "Cannot create backup"
    cp "$note" "$tmp2" && cmp -s "$note" "$tmp2" && chmod 600 "$tmp2" || die "Cannot copy handoff to backup"
    parse_note "$tmp2" || die "Backup verification failed"
    mv -n "$tmp2" "$backups/$seq.md"
    [[ ! -e $tmp2 ]] || die "Backup appeared while saving"
    tmp2=
}

prune_backups() {
    local i
    list_backups
    for ((i=0; backup_count-i>keep; i++)); do
        rm -f "${backup_list[i]}" || warn "Cannot remove old backup ${backup_list[i]}"
    done
}

do_show() {
    read_note || die "No handoff for this worktree and branch" 3
    printf %s "$body"
    if [[ $state != "$saved_state" ]]; then
        die "Handoff is stale. Review current Git state before continuing." 4
    fi
    exit
}

do_backups() {
    local status=0 i f size when
    printf 'Branch: %s\n' "${ref#refs/heads/}"
    parse_note "$note" || status=$?
    case $status in
        0) printf 'Latest: valid, checksum %s\n' "$note_sum" ;;
        3) printf 'Latest: missing\n' ;;
        *) printf 'Latest: UNUSABLE (%s)\n' "$problem" ;;
    esac
    list_backups
    printf 'Backups: %s (1 is newest)\n' "$backup_count"
    for ((i=1; i<=backup_count; i++)); do
        f=${backup_list[backup_count-i]}
        if parse_note "$f"; then
            size=$(stat -f %z "$f"); when=$(stat -f '%Sm' -t '%Y-%m-%dT%H:%M:%S' "$f")
            printf '%s. %s %s bytes valid checksum %s\n' "$i" "$when" "$size" "$note_sum"
        else
            printf '%s. %s UNUSABLE (%s)\n' "$i" "${f##*/}" "$problem"
        fi
    done
    exit
}

do_recover() {
    local n=$2 approve=${4:-} src status=0 original=
    list_backups
    [[ $n -le $backup_count ]] || die "No backup $n for this worktree and branch"
    src=${backup_list[backup_count-n]}
    parse_note "$src" || die "Backup $n is unusable: $problem"
    if [[ -z $approve ]]; then
        status=0; local current=
        parse_note "$note" || status=$?
        case $status in
            0) current="valid; it will be kept as a new backup" ;;
            3) current="missing" ;;
            *) current="UNUSABLE ($problem); it will be preserved under corrupt/" ;;
        esac
        parse_note "$src"
        printf 'Recovery preview for branch %s\nBackup %s checksum %s\nCurrent latest: %s\nReview the note below, then run: handoff.sh recover %s --approve %s\n--- backup %s ---\n%s\n--- end ---\n' \
            "${ref#refs/heads/}" "$n" "$note_sum" "$current" "$n" "$note_sum" "$n" "$body"
        exit 5
    fi
    [[ $approve =~ ^[a-f0-9]{64}$ && $approve = "$note_sum" ]] || die "Approval does not match backup $n"

    mkdir -p "$directory" "$backups" "$corrupt"
    private_storage
    acquire_lock
    list_backups
    [[ $n -le $backup_count ]] || die "Backup $n disappeared"
    src=${backup_list[backup_count-n]}
    tmp=$(mktemp "$directory/.latest.XXXXXX") || die "Cannot stage recovery"
    cp "$src" "$tmp" && cmp -s "$src" "$tmp" && chmod 600 "$tmp" || die "Cannot stage backup $n"
    parse_note "$tmp" && [[ $note_sum = "$approve" ]] || die "Backup $n changed after approval"
    local recovered=$saved_state
    status=0
    parse_note "$note" || status=$?
    case $status in
        0) original=$(identity "$note"); add_backup ;;
        3) ;;
        *)
            [[ -f $note && ! -L $note ]] || die "Unsafe handoff path. Inspect it manually."
            original=$(identity "$note")
            mkdir -p "$corrupt"
            local dest
            dest=$(corrupt_name latest)
            cp "$note" "$dest" && cmp -s "$note" "$dest" || die "Cannot preserve the damaged handoff"
            echo "Preserved damaged handoff at $dest" >&2
            ;;
    esac
    [[ $(git_state) = "$state" ]] || die "Git state changed while recovering the handoff"
    private_storage
    if [[ -n $original ]]; then
        [[ $(identity "$note") = "$original" ]] || die "Handoff changed while recovering"
        mv "$tmp" "$note"
    else
        mv -n "$tmp" "$note"
        [[ ! -e $tmp ]] || die "Handoff appeared while recovering"
    fi
    tmp=
    parse_note "$note" && [[ $note_sum = "$approve" ]] || die "Recovered handoff failed verification"
    prune_backups
    printf 'Recovered backup %s for %s\n' "$n" "${ref#refs/heads/}"
    state=$(git_state) || die "Cannot read a stable Git branch and status"
    if [[ $state != "$recovered" ]]; then
        warn "Recovered handoff is stale. Review current Git state before continuing."
        exit 4
    fi
    exit
}

do_save() {
    mkdir -p "$directory"
    private_storage
    acquire_lock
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
        add_backup
        [[ $(identity "$note") = "$original" ]] || die "Handoff changed while saving"
        mv "$tmp" "$note"
        tmp=
        prune_backups
    else
        mv -n "$tmp" "$note"
        [[ ! -e $tmp ]] || die "Handoff appeared while saving"
        tmp=
    fi
    printf 'Saved handoff for %s\n' "${ref#refs/heads/}"
}

private_storage
state=$(git_state) || die "Cannot read a stable Git branch and status"
case $action in
    show) do_show ;;
    backups) do_backups ;;
    recover) do_recover "$@" ;;
    save) do_save ;;
esac
