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

has_no_cntrl() {
    [[ $1 != *[[:cntrl:]]* ]]
}

valid_yaml_utf8() {
    has_no_cntrl "$1" || return 1
    printf %s "$1" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 || return 1
    printf %s "$1" | LC_ALL=C od -An -v -tx1 | LC_ALL=C awk '
        {
            for (i=1; i<=NF; i++) b[++n] = tolower($i)
        }
        END {
            for (i=1; i<=n; i++) {
                x = b[i]
                if (x ~ /^(0[0-9a-f]|1[0-9a-f]|7f)$/) exit 1
                if (x == "c2" && i < n && b[i+1] ~ /^[89][0-9a-f]$/) exit 1
                if (x == "e2" && i + 1 < n && b[i+1] == "80" && (b[i+2] == "a8" || b[i+2] == "a9")) exit 1
                if (x == "ef" && i + 1 < n && b[i+1] == "bf" && (b[i+2] == "be" || b[i+2] == "bf")) exit 1
            }
            exit 0
        }'
}

valid_yaml_quoted() {
    printf %s "$1" | LC_ALL=C awk '$0 !~ /^"([^"\\]|\\["\\])*"$/ {bad=1} END {exit (NR!=1 || bad)}'
}

yaml_quote() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    printf '"%s"' "$s"
}

yaml_unquote() {
    printf %s "$1" | LC_ALL=C awk '{
        s = substr($0, 2, length($0) - 2)
        out = ""
        i = 1
        n = length(s)
        while (i <= n) {
            c = substr(s, i, 1)
            if (c == "\\" && i < n) {
                out = out substr(s, i + 1, 1)
                i += 2
            } else {
                out = out c
                i += 1
            }
        }
        printf "%s.", out
    }'
}

slugify() {
    printf %s "$1" | LC_ALL=C awk '{
        s = tolower($0)
        gsub(/[^a-z0-9]+/, "-", s)
        sub(/^-+/, "", s)
        sub(/-+$/, "", s)
        if (length(s) > 48) {
            s = substr(s, 1, 48)
            sub(/-+$/, "", s)
        }
        printf "%s", s
    }'
}

[[ ${HOME:-} = /* && $HOME != / && -d $HOME ]] || die "Use a physical HOME directory"
# Bind the note to the checkout on disk.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_PREFIX
export GIT_OPTIONAL_LOCKS=0
root=$(git rev-parse --show-toplevel && printf .) || die "Run inside a Git worktree"
root=${root%$'\n.'}
root=$(cd "$root" && pwd -P && printf .) || die "Cannot resolve the Git worktree"
root=${root%$'\n.'}
safe "$root" && valid_yaml_utf8 "$root" || die "Unsafe or non-UTF-8/non-YAML Git worktree path"
ref=$(git -C "$root" symbolic-ref -q HEAD) || die "Check out a named branch"
[[ $ref = refs/heads/* ]] || die "Check out a named branch"
branch_name=${ref#refs/heads/}
[[ -n $branch_name ]] && valid_yaml_utf8 "$branch_name" ||
    die "Unsafe or non-UTF-8/non-YAML Git branch name"

project_name=$(basename "$root")
[[ -n $project_name && $project_name != / ]] && valid_yaml_utf8 "$project_name" ||
    die "Cannot determine valid UTF-8/YAML project name"
project_hash=$(hash "$root") && branch_hash=$(hash "$ref") || die "Cannot identify the worktree and branch"
project_short=${project_hash:0:8}
branch_short=${branch_hash:0:8}
project_slug=$(slugify "$project_name")
if [[ -z $project_slug ]]; then project_slug="project-$project_short"; fi
branch_slug=$(slugify "$branch_name")
if [[ -z $branch_slug ]]; then branch_slug="branch-$branch_short"; fi

project_quoted=$(yaml_quote "$project_name")
branch_quoted=$(yaml_quote "$branch_name")
root_quoted=$(yaml_quote "$root")

worktree_meta_content="format: agentkit-worktree-v1"$'\n'"worktree_id: $project_hash"$'\n'"worktree: $root_quoted"$'\n'
branch_meta_content="format: agentkit-branch-v1"$'\n'"branch_id: $branch_hash"$'\n'"branch: $branch_quoted"$'\n'

base=$HOME/.agentkit/handoffs
keep=3
max_body=65536
max_note=$((max_body+4096))
max_seq=999999999

project_dir=
directory=
note=
backups=
corrupt=
storage_exists=0
resolve_lock=
resolve_lock_id=
claim_tmp=
lock=
lock_id=
tmp=
tmp2=
quarantined_path=

cleanup_handoff() {
    if [[ -n $tmp ]]; then rm -f "$tmp"; fi
    if [[ -n $tmp2 ]]; then rm -f "$tmp2"; fi
    if [[ -n $claim_tmp ]]; then rm -rf "$claim_tmp"; fi
    if [[ -n $lock ]]; then
        if [[ -z $lock_id || $(stat -f '%d:%i' "$lock" 2>/dev/null || :) = "$lock_id" ]]; then
            rmdir "$lock" 2>/dev/null || :
        fi
    fi
    if [[ -n $resolve_lock ]]; then
        if [[ -z $resolve_lock_id || $(stat -f '%d:%i' "$resolve_lock" 2>/dev/null || :) = "$resolve_lock_id" ]]; then
            rmdir "$resolve_lock" 2>/dev/null || :
        fi
    fi
}

is_v2_note_header() {
    local f=$1 hdr
    [[ -f $f && ! -L $f && -r $f ]] || return 1
    hdr=$(head -n 2 "$f" 2>/dev/null) || return 1
    [[ $hdr = ---$'\n'"format: agentkit-handoff-v2" ]]
}

has_v2_branch_evidence() {
    local bdir=$1 bf
    [[ -d $bdir && ! -L $bdir ]] || return 1
    if is_v2_note_header "$bdir/latest.md"; then return 0; fi
    if [[ -d $bdir/backups && ! -L $bdir/backups ]]; then
        for bf in "$bdir"/backups/*.md; do
            [[ -f $bf && ! -L $bf ]] || continue
            if is_v2_note_header "$bf"; then return 0; fi
        done
    fi
    return 1
}

# Validate a candidate slot directory and its identity metadata file.
# Returns:
#   0  - directory exists and belongs to our exact identity
#   10 - directory does not exist (free slot)
#   11 - directory exists and belongs to a different valid identity or is an unmanaged/legacy directory
#   1  - unsafe path, wrong permissions, symlink, missing metadata for v2 handoff, or corrupt metadata
check_meta_slot() {
    local dir=$1 meta_name=$2 fmt=$3 id_key=$4 val_key=$5 want_id=$6 want_val=$7
    local mf="$dir/$meta_name" l1 l2 l3 rest id_val val_val decoded computed_id child
    meta_problem=
    safe "$dir" || { meta_problem="Unsafe handoff directory path: $dir"; return 1; }
    if [[ ! -e $dir && ! -L $dir ]]; then
        return 10
    fi
    if [[ -L $dir || ! -d $dir ]]; then
        meta_problem="Unsafe non-directory entry in handoff storage: $dir"
        return 1
    fi
    if [[ $(stat -f '%u:%Lp' "$dir") != "$EUID:700" ]]; then
        meta_problem="Expected a private handoff directory owned by the current user: $dir"
        return 1
    fi
    safe "$mf" || { meta_problem="Unsafe handoff metadata path: $mf"; return 1; }
    if [[ ! -e $mf && ! -L $mf ]]; then
        # Detect v2 handoff directories whose metadata was removed instead of silently forking.
        if [[ $meta_name = branch.meta ]] && has_v2_branch_evidence "$dir"; then
            meta_problem="Missing branch metadata for existing v2 handoff: $dir"
            return 1
        fi
        if [[ $meta_name = worktree.meta ]]; then
            for child in "$dir"/*; do
                [[ -d $child && ! -L $child ]] || continue
                if [[ -e $child/branch.meta || -L $child/branch.meta ]] || has_v2_branch_evidence "$child"; then
                    meta_problem="Missing worktree metadata for existing v2 handoff directory: $dir"
                    return 1
                fi
            done
        fi
        # Existing directory without v2 AgentKit metadata (e.g. legacy or foreign). Never claim or overwrite it.
        return 11
    fi
    if [[ -L $mf || ! -f $mf || $(stat -f '%u:%Lp' "$mf") != "$EUID:600" ]]; then
        meta_problem="Unsafe handoff metadata file: $mf"
        return 1
    fi
    load "$mf" && [[ $present = 1 ]] || { meta_problem="Cannot read handoff metadata: $mf"; return 1; }
    rest=$value
    [[ $rest = *$'\n'* ]] || { meta_problem="Invalid handoff metadata: $mf"; return 1; }
    l1=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { meta_problem="Invalid handoff metadata: $mf"; return 1; }
    l2=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n' ]] || { meta_problem="Invalid handoff metadata: $mf"; return 1; }
    l3=${rest%$'\n'}
    [[ $l3 != *$'\n'* ]] || { meta_problem="Invalid handoff metadata: $mf"; return 1; }
    if [[ $l1 != "format: $fmt" || $l2 != "$id_key: "* || $l3 != "$val_key: "* ]]; then
        meta_problem="Invalid handoff metadata format: $mf"
        return 1
    fi
    id_val=${l2#"$id_key: "}
    val_val=${l3#"$val_key: "}
    if [[ ! $id_val =~ ^[a-f0-9]{64}$ ]] || ! valid_yaml_quoted "$val_val"; then
        meta_problem="Invalid handoff metadata values: $mf"
        return 1
    fi
    decoded=$(yaml_unquote "$val_val") || { meta_problem="Cannot decode handoff metadata value: $mf"; return 1; }
    decoded=${decoded%.}
    if ! valid_yaml_utf8 "$decoded"; then
        meta_problem="Invalid or non-UTF-8/non-YAML handoff metadata value: $mf"
        return 1
    fi
    if [[ $id_key = worktree_id ]]; then
        [[ $decoded = /* && $decoded != */ ]] || { meta_problem="Invalid worktree path in metadata: $mf"; return 1; }
        computed_id=$(hash "$decoded") || { meta_problem="Cannot hash worktree metadata: $mf"; return 1; }
    else
        [[ -n $decoded ]] || { meta_problem="Invalid branch name in metadata: $mf"; return 1; }
        computed_id=$(hash "refs/heads/$decoded") || { meta_problem="Cannot hash branch metadata: $mf"; return 1; }
    fi
    if [[ $id_val != "$computed_id" ]]; then
        meta_problem="Corrupted handoff metadata identity in $mf"
        return 1
    fi
    if [[ $id_val = "$want_id" ]]; then
        if [[ $val_val = "$want_val" ]]; then
            return 0
        fi
        meta_problem="Conflicting handoff metadata identity in $mf"
        return 1
    fi
    return 11
}

# Two-pass deterministic resolution across <slug>, <slug>-<hash8>, <slug>-<hash64>.
# Pass 1 scans all three candidate slots to preserve existing ownership even if an earlier slot was moved/removed,
# and fails closed if duplicate owners or corrupt metadata exist.
resolve_slot() {
    local parent=$1 slug=$2 short_h=$3 full_h=$4 meta_name=$5 fmt=$6 id_key=$7 val_key=$8 want_id=$9 want_val=${10} label=${11} require_free=${12}
    local candidates=() cand rc match_count=0 matched_dir= first_free=
    candidates[0]="$parent/$slug"
    candidates[1]="$parent/$slug-$short_h"
    candidates[2]="$parent/$slug-$full_h"
    for cand in "${candidates[@]}"; do
        rc=0
        check_meta_slot "$cand" "$meta_name" "$fmt" "$id_key" "$val_key" "$want_id" "$want_val" || rc=$?
        case $rc in
            0)
                match_count=$((match_count+1))
                matched_dir=$cand
                ;;
            10)
                if [[ -z $first_free ]]; then
                    first_free=$cand
                fi
                ;;
            11)
                ;;
            *)
                die "$meta_problem"
                ;;
        esac
    done
    if (( match_count > 1 )); then
        die "Duplicate handoff directories detected for $label under $parent. Inspect manually before continuing."
    fi
    if (( match_count == 1 )); then
        resolved_dir=$matched_dir
        resolved_exists=1
        return 0
    fi
    if [[ $require_free = 1 && -z $first_free ]]; then
        die "Cannot allocate a handoff directory for $label under $parent"
    fi
    resolved_dir=$first_free
    resolved_exists=0
    return 0
}

set_storage_paths() {
    project_dir=$1
    directory=$2
    if [[ -n $directory ]]; then
        note=$directory/latest.md
        backups=$directory/backups
        corrupt=$directory/corrupt
    else
        note=
        backups=
        corrupt=
    fi
}

resolve_storage() {
    local p_dir p_exists b_dir b_exists
    safe "$base" || die "Unsafe handoff base path: $base"
    if [[ -e $base || -L $base ]]; then
        [[ ! -L $base && -d $base && $(stat -f '%u:%Lp' "$base") = "$EUID:700" ]] ||
            die "Expected a private handoff directory owned by the current user: $base"
    else
        set_storage_paths "$base/$project_slug" "$base/$project_slug/$branch_slug"
        storage_exists=0
        return 0
    fi
    resolve_slot "$base" "$project_slug" "$project_short" "$project_hash" \
        worktree.meta agentkit-worktree-v1 worktree_id worktree "$project_hash" "$root_quoted" "worktree $root" 0
    p_dir=$resolved_dir
    p_exists=$resolved_exists
    if [[ $p_exists = 0 ]]; then
        if [[ -n $p_dir ]]; then
            set_storage_paths "$p_dir" "$p_dir/$branch_slug"
        else
            set_storage_paths "" ""
        fi
        storage_exists=0
        return 0
    fi
    resolve_slot "$p_dir" "$branch_slug" "$branch_short" "$branch_hash" \
        branch.meta agentkit-branch-v1 branch_id branch "$branch_hash" "$branch_quoted" "branch $branch_name" 0
    b_dir=$resolved_dir
    b_exists=$resolved_exists
    set_storage_paths "$p_dir" "$b_dir"
    storage_exists=$b_exists
    return 0
}

atomic_claim_dir() {
    local parent=$1 target=$2 meta_name=$3 meta_content=$4 fmt=$5 id_key=$6 val_key=$7 want_id=$8 want_val=$9
    local rc=0
    claim_tmp=$(mktemp -d "$parent/.claim.XXXXXX") || die "Cannot stage handoff directory under $parent"
    chmod 700 "$claim_tmp" || die "Cannot secure staged handoff directory"
    printf '%s' "$meta_content" > "$claim_tmp/$meta_name" || die "Cannot write handoff metadata"
    chmod 600 "$claim_tmp/$meta_name" || die "Cannot secure handoff metadata"
    check_meta_slot "$claim_tmp" "$meta_name" "$fmt" "$id_key" "$val_key" "$want_id" "$want_val" || rc=$?
    [[ $rc = 0 ]] || die "Staged handoff metadata failed verification: $meta_problem"
    [[ ! -e $target && ! -L $target ]] || die "Handoff directory appeared concurrently: $target"
    mv "$claim_tmp" "$target" || die "Cannot publish handoff directory $target"
    claim_tmp=
}

claim_storage() {
    local attempt=0 p_dir p_exists b_dir b_exists rlock
    safe "$base" || die "Unsafe handoff base path: $base"
    mkdir -p "$base"
    [[ ! -L $base && -d $base && $(stat -f '%u:%Lp' "$base") = "$EUID:700" ]] ||
        die "Expected a private handoff directory owned by the current user: $base"
    trap cleanup_handoff EXIT
    trap 'exit 1' HUP INT TERM
    rlock=$base/.resolve-lock
    while ! mkdir "$rlock" 2>/dev/null; do
        attempt=$((attempt+1))
        if (( attempt >= 60 )); then
            die "Handoff storage initialization lock is busy ($rlock). Check for an active writer before removing a stale lock."
        fi
        sleep 0.05
    done
    resolve_lock=$rlock
    resolve_lock_id=$(stat -f '%d:%i' "$resolve_lock") || die "Cannot identify handoff initialization lock"

    resolve_slot "$base" "$project_slug" "$project_short" "$project_hash" \
        worktree.meta agentkit-worktree-v1 worktree_id worktree "$project_hash" "$root_quoted" "worktree $root" 1
    p_dir=$resolved_dir
    p_exists=$resolved_exists
    if [[ $p_exists = 0 ]]; then
        atomic_claim_dir "$base" "$p_dir" worktree.meta "$worktree_meta_content" \
            agentkit-worktree-v1 worktree_id worktree "$project_hash" "$root_quoted"
    fi

    resolve_slot "$p_dir" "$branch_slug" "$branch_short" "$branch_hash" \
        branch.meta agentkit-branch-v1 branch_id branch "$branch_hash" "$branch_quoted" "branch $branch_name" 1
    b_dir=$resolved_dir
    b_exists=$resolved_exists
    if [[ $b_exists = 0 ]]; then
        atomic_claim_dir "$p_dir" "$b_dir" branch.meta "$branch_meta_content" \
            agentkit-branch-v1 branch_id branch "$branch_hash" "$branch_quoted"
    fi

    set_storage_paths "$p_dir" "$b_dir"
    storage_exists=1
    [[ $(stat -f '%d:%i' "$resolve_lock" 2>/dev/null || :) = "$resolve_lock_id" ]] ||
        die "Handoff initialization lock changed unexpectedly"
    rmdir "$resolve_lock" || die "Cannot release handoff initialization lock"
    resolve_lock=
    resolve_lock_id=
}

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

verify_owned_metadata() {
    local rc=0
    check_meta_slot "$project_dir" worktree.meta agentkit-worktree-v1 worktree_id worktree "$project_hash" "$root_quoted" || rc=$?
    [[ $rc = 0 ]] || die "${meta_problem:-Worktree metadata missing or changed: $project_dir/worktree.meta}"
    rc=0
    check_meta_slot "$directory" branch.meta agentkit-branch-v1 branch_id branch "$branch_hash" "$branch_quoted" || rc=$?
    [[ $rc = 0 ]] || die "${meta_problem:-Branch metadata missing or changed: $directory/branch.meta}"
}

private_storage() {
    local dir
    if [[ -z $directory ]]; then
        safe "$base" || die "Unsafe handoff path"
        if [[ -e $base && $(stat -f '%u:%Lp' "$base") != "$EUID:700" ]]; then
            die "Expected a private handoff directory owned by the current user: $base"
        fi
        return 0
    fi
    safe "$note" && safe "$backups/000001.md" && safe "$corrupt/000001-latest.md" || die "Unsafe handoff path"
    for dir in "$base" "$project_dir" "$directory" "$backups" "$corrupt"; do
        if [[ -e $dir && $(stat -f '%u:%Lp' "$dir") != "$EUID:700" ]]; then
            die "Expected a private handoff directory owned by the current user: $dir"
        fi
    done
    if [[ $storage_exists = 1 ]]; then
        verify_owned_metadata
    fi
}

# Validate one note without exiting. Returns 3 when absent and 1 with $problem when unusable.
parse_note() {
    local file=$1 sum payload size rest l1 l2 l3 m1 m2 m3 m4 m5 m6 m7 m8
    problem=; body=; saved_state=; note_sum=
    safe "$file" || { problem="Unsafe handoff path"; return 1; }
    [[ -e $file ]] || return 3
    [[ -f $file && $(stat -f '%u:%Lp' "$file") = "$EUID:600" ]] || { problem="Unsafe handoff file"; return 1; }
    size=$(stat -f %z "$file") && [[ $size -le $max_note ]] || { problem="Invalid handoff size"; return 1; }
    load "$file" && [[ $present = 1 ]] || { problem="Cannot read handoff"; return 1; }

    rest=$value
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    l1=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    l2=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    l3=${rest%%$'\n'*}; payload=${rest#*$'\n'}

    if [[ $l1 != '---' || $l2 != 'format: agentkit-handoff-v2' || $l3 != 'checksum: '* ]]; then
        problem="Invalid or corrupted handoff"
        return 1
    fi
    sum=${l3#checksum: }
    if [[ ! $sum =~ ^[a-f0-9]{64}$ || $(hash "$payload") != "$sum" ]]; then
        problem="Invalid or corrupted handoff"
        return 1
    fi

    rest=$payload
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m1=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m2=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m3=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m4=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m5=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m6=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m7=${rest%%$'\n'*}; rest=${rest#*$'\n'}
    [[ $rest = *$'\n'* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    m8=${rest%%$'\n'*}; body=${rest#*$'\n'}

    if [[ $m1 != "worktree_id: $project_hash" || $m2 != "branch_id: $branch_hash" ]]; then
        problem="Handoff worktree or branch identity mismatch"
        return 1
    fi
    if [[ $m3 != 'git_state: '* ]]; then
        problem="Invalid Git state in handoff"
        return 1
    fi
    saved_state=${m3#git_state: }
    [[ $saved_state =~ ^[a-f0-9]{64}$ ]] || { problem="Invalid Git state in handoff"; return 1; }
    if [[ ! $m4 =~ ^saved_at:\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
        problem="Invalid timestamp in handoff"
        return 1
    fi
    if [[ $m5 != "project: $project_quoted" || $m6 != "branch: $branch_quoted" ||
          $m7 != "worktree: $root_quoted" || $m8 != '---' ]]; then
        problem="Invalid handoff metadata"
        return 1
    fi
    [[ $body = *[![:space:]]* ]] || { problem="Invalid or corrupted handoff"; return 1; }
    note_sum=$sum
}

read_note() {
    local status=0
    parse_note "$note" || status=$?
    [[ $status = 0 || $status = 3 ]] && return "$status"
    die "$problem. Run handoff.sh backups to review recovery options."
}

list_backups() {
    local f b entries= sorted=
    backup_list=(); backup_count=0
    [[ -d $backups ]] || return 0
    for f in "$backups"/*.md; do
        [[ -e $f || -L $f ]] || continue
        b=${f##*/}
        if [[ $b =~ ^[0-9]{10,}\.md$ ]]; then
            die "Backup sequence limit exceeded in $backups"
        fi
        [[ $b =~ ^[0-9]{6,9}\.md$ ]] || continue
        entries+="$((10#${b%.md}))"$'\t'"$f"$'\n'
    done
    [[ -n $entries ]] || return 0
    sorted=$(printf %s "$entries" | LC_ALL=C sort -t $'\t' -k1,1n) || die "Cannot sort backups"
    while IFS=$'\t' read -r _ f; do
        [[ -n $f ]] || continue
        backup_list[backup_count]=$f
        backup_count=$((backup_count+1))
    done <<< "$sorted"
}

corrupt_name() {
    local f n=0 b num
    for f in "$corrupt"/*-*; do
        [[ -e $f || -L $f ]] || continue
        b=${f##*/}
        if [[ $b =~ ^[0-9]{10,}- ]]; then
            die "Quarantine sequence limit exceeded in $corrupt"
        fi
        [[ $b =~ ^[0-9]{6,9}- ]] || continue
        num=$((10#${b%%-*}))
        if (( num > n )); then n=$num; fi
    done
    (( n < max_seq )) || die "Quarantine sequence limit reached in $corrupt"
    printf '%s/%06d-%s.md' "$corrupt" "$((n+1))" "$1"
}

acquire_lock() {
    local wlock=$directory/.write-lock
    trap cleanup_handoff EXIT
    trap 'exit 1' HUP INT TERM
    mkdir "$wlock" || die "A handoff writer holds the lock. Check for an active writer before removing a stale lock."
    lock=$wlock
    lock_id=$(stat -f '%d:%i' "$lock") || die "Cannot identify handoff write lock"
    tmp=; tmp2=
}

quarantine_copy() {
    local src=$1 label=$2 dest
    mkdir -p "$corrupt"
    private_storage
    dest=$(corrupt_name "$label")
    safe "$dest" && [[ ! -e $dest && ! -L $dest ]] || die "Unsafe or existing quarantine destination: $dest"
    tmp2=$(mktemp "$corrupt/.quarantine.XXXXXX") || die "Cannot stage damaged handoff"
    cp "$src" "$tmp2" && cmp -s "$src" "$tmp2" && chmod 600 "$tmp2" || die "Cannot preserve the damaged handoff"
    mv -n "$tmp2" "$dest"
    [[ ! -e $tmp2 && -f $dest && ! -L $dest ]] || die "Quarantine destination appeared concurrently: $dest"
    tmp2=
    quarantined_path=$dest
}

# Move unusable backups aside so that they never count as one of the kept versions.
quarantine_backups() {
    local f dest
    list_backups
    for f in ${backup_list[@]+"${backup_list[@]}"}; do
        if ! parse_note "$f"; then
            dest=$(corrupt_name backup)
            safe "$dest" && [[ ! -e $dest && ! -L $dest ]] || die "Unsafe or existing quarantine destination: $dest"
            mv -n "$f" "$dest" && [[ ! -e $f && ! -L $f && -e $dest ]] ||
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
    (( seq <= max_seq )) || die "Backup sequence limit reached in $backups"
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
    if [[ $storage_exists = 0 ]]; then
        die "No handoff for this worktree and branch" 3
    fi
    read_note || die "No handoff for this worktree and branch" 3
    printf %s "$body"
    if [[ $state != "$saved_state" ]]; then
        die "Handoff is stale. Review current Git state before continuing." 4
    fi
    exit
}

do_backups() {
    local status=0 i f size when
    printf 'Branch: %s\n' "$branch_name"
    if [[ -n $note ]]; then
        printf 'Path: %s\n' "$note"
    else
        printf 'Path: (unallocated)\n'
    fi
    if [[ $storage_exists = 0 ]]; then
        printf 'Latest: missing\n'
        printf 'Backups: 0 (1 is newest)\n'
        exit
    fi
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
    if [[ $storage_exists = 0 ]]; then
        die "No backup $n for this worktree and branch"
    fi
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
        printf 'Recovery preview for branch %s\nPath: %s\nBackup %s checksum %s\nCurrent latest: %s\nReview the note below, then run: handoff.sh recover %s --approve %s\n--- backup %s ---\n%s\n--- end ---\n' \
            "$branch_name" "$note" "$n" "$note_sum" "$current" "$n" "$note_sum" "$n" "$body"
        exit 5
    fi
    [[ $approve =~ ^[a-f0-9]{64}$ && $approve = "$note_sum" ]] || die "Approval does not match backup $n"

    mkdir -p "$backups" "$corrupt"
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
            quarantine_copy "$note" latest
            echo "Preserved damaged handoff at $quarantined_path" >&2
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
    printf 'Recovered backup %s for %s\n' "$n" "$branch_name"
    state=$(git_state) || die "Cannot read a stable Git branch and status"
    if [[ $state != "$recovered" ]]; then
        warn "Recovered handoff is stale. Review current Git state before continuing."
        exit 4
    fi
    exit
}

do_save() {
    local saved_at payload sum
    claim_storage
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
    saved_at=$(date -u +%FT%TZ) && [[ -n $saved_at ]] || die "Cannot determine UTC timestamp"
    payload="worktree_id: $project_hash"$'\n'"branch_id: $branch_hash"$'\n'"git_state: $state"$'\n'"saved_at: $saved_at"$'\n'"project: $project_quoted"$'\n'"branch: $branch_quoted"$'\n'"worktree: $root_quoted"$'\n'"---"$'\n'"$draft"
    sum=$(hash "$payload") || die "Cannot hash handoff"
    printf -- '---\nformat: agentkit-handoff-v2\nchecksum: %s\n%s' "$sum" "$payload" > "$tmp"
    chmod 600 "$tmp" || die "Cannot secure staged handoff"
    parse_note "$tmp" && [[ $note_sum = "$sum" ]] || die "Staged handoff failed verification"
    [[ $(git_state) = "$state" ]] || die "Git state changed while saving the handoff"
    private_storage
    if [[ -n $original ]]; then
        [[ $(identity "$note") = "$original" ]] || die "Handoff changed while saving"
        add_backup
        [[ $(git_state) = "$state" ]] || die "Git state changed while saving the handoff"
        private_storage
        [[ $(identity "$note") = "$original" ]] || die "Handoff changed while saving"
        mv "$tmp" "$note"
        tmp=
        parse_note "$note" && [[ $note_sum = "$sum" ]] || die "Saved handoff failed verification"
        prune_backups
    else
        mv -n "$tmp" "$note"
        [[ ! -e $tmp ]] || die "Handoff appeared while saving"
        tmp=
        parse_note "$note" && [[ $note_sum = "$sum" ]] || die "Saved handoff failed verification"
    fi
    printf 'Saved handoff for %s (%s)\n' "$branch_name" "$note"
}

resolve_storage
private_storage
state=$(git_state) || die "Cannot read a stable Git branch and status"
case $action in
    show) do_show ;;
    backups) do_backups ;;
    recover) do_recover "$@" ;;
    save) do_save ;;
esac
