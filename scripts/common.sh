# Bash 3.2. Text files are held in memory so planning needs no staging directory.
set -o pipefail
export LC_ALL=C
unset CDPATH
umask 077
start='<!-- agentkit:start -->'
end='<!-- agentkit:end -->'
files=(shared/AGENTS.md shared/rules/{general,coding,git,security}.md scripts/common.sh scripts/doctor.sh)
handoff_helper=scripts/handoff.sh
skill_pattern='^[a-z0-9]+(-[a-z0-9]+)*$'
skill_limit=64
fail() { echo "[FAIL] $*"; errors=$((errors+1)); }
warn() { warnings=$((warnings+1)); echo "[WARNING] $*"; }
pass() { passes=$((passes+1)); echo "[PASS] $*"; }
hash() {
    local result
    result=$(printf %s "$1" | shasum -a 256 | cut -d' ' -f1) || return 1
    [[ $result =~ ^[a-f0-9]{64}$ ]] || return 1
    printf %s "$result"
}
file_hash() {
    local result
    result=$(shasum -a 256 < "$1" | cut -d' ' -f1) || return 1
    [[ $result =~ ^[a-f0-9]{64}$ ]] || return 1
    printf %s "$result"
}
read_text() {
    local s
    s=$(cat "$1" && printf .) || return 1
    s=${s%.}
    [[ ${#s} = "$(stat -f %z "$1")" ]] || return 1
    printf '%s.' "$s"
}
safe() {
    local p=$1
    [[ $p = /* && $p != */ && $p != *$'\t'* && $p != *$'\n'* && $p != *$'\r'* &&
        $p != */../* && $p != */./* && $p != */.. && $p != */. && $p != *//* ]] || return 1
    while [[ $p != / ]]; do
        if [[ -L $p ]]; then
            if [[ -e $p ]]; then warn "Unexpected link $p"; else warn "Broken link $p"; fi
            return 1
        fi
        if [[ $p != "$1" && -e $p && ! -d $p ]]; then return 1; fi
        p=${p%/*}; p=${p:-/}
    done
}
inspect_file() {
    present=0; f_digest=; f_mode=; f_id=
    safe "$1" || return 1
    if [[ -e $1 ]]; then
        [[ -f $1 && -r $1 && $(stat -f %l "$1") = 1 ]] || return 1
        f_digest=$(file_hash "$1") || return 1
        f_mode=$(stat -f %Lp "$1") || return 1
        f_id=$(identity "$1") || return 1
        present=1
    fi
}
load() {
    value=; present=0
    safe "$1" || return 1
    if [[ -e $1 ]]; then
        [[ -f $1 && -r $1 && $(stat -f %l "$1") = 1 ]] || return 1
        value=$(read_text "$1") || return 1
        value=${value%.}; present=1
    fi
}
# Reject metadata that a plain sibling replacement would discard.
metadata_ok() {
    local listing mode
    [[ $(stat -f '%u:%f' "$1") = "$EUID:0" ]] || return 1
    mode=$(stat -f %Lp "$1") || return 1
    [[ ${#mode} -le 3 ]] || return 1
    listing=$(ls -lde@ "$1") || return 1
    # macOS assigns provenance itself. Reject ACL entries and other attributes.
    printf '%s\n' "$listing" | awk 'NR>1 && $1!="com.apple.provenance" {exit 1}'
}
identity() { stat -f '%d:%i:%Fm:%Fc:%Lp:%g' "$1"; }
sort_words() {
    local words=$1 item sorted
    [[ -n $words ]] || return 0
    sorted=$(for item in $words; do printf '%s\n' "$item"; done | LC_ALL=C sort) || return 1
    printf %s "$sorted" | tr '\n' ' ' | sed 's/ $//'
}
is_executable_snapshot() {
    [[ $1 = "$base/scripts/doctor.sh" || $1 = "$base/$handoff_helper" ]]
}
record_plan_source() {
    local p=$1 h id
    h=$(file_hash "$p") || { fail "Cannot hash $p"; return 1; }
    id=$(identity "$p") || { fail "Cannot inspect $p"; return 1; }
    plan_src_paths[plan_src_count]=$p
    plan_src_hashes[plan_src_count]=$h
    plan_src_identities[plan_src_count]=$id
    plan_src_count=$((plan_src_count+1))
}
read_git_provenance() {
    local check_status=${1:-} top ref rc=0 ref_rc=0 status_out
    git_branch=; git_rev=
    top=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null) || { fail "Initialize Git in $root"; return 1; }
    [[ $top = "$root" ]] || { fail "Initialize Git in $root"; return 1; }
    ref=$(git -C "$root" symbolic-ref -q HEAD 2>/dev/null) || rc=$?
    if [[ $rc != 0 || $ref != refs/heads/* ]]; then
        fail "Check out a named branch"
        return 1
    fi
    git_branch=${ref#refs/heads/}
    rc=0
    git_rev=$(git -C "$root" rev-parse --verify -q HEAD 2>/dev/null) || rc=$?
    if [[ $rc = 0 ]]; then
        [[ $git_rev =~ ^[0-9a-f]{40,64}$ ]] || { fail "Cannot determine Git revision"; return 1; }
    elif [[ $rc = 1 ]]; then
        # Confirm a genuinely unborn branch rather than a broken ref or Git error.
        git -C "$root" show-ref --verify -q "$ref" 2>/dev/null || ref_rc=$?
        if [[ $ref_rc != 1 ]]; then
            fail "Cannot determine Git revision"
            return 1
        fi
        git_rev=unborn
    else
        fail "Cannot determine Git revision"
        return 1
    fi
    status_out=$(git --no-optional-locks -C "$root" status --porcelain) || { fail "Cannot read Git status"; return 1; }
    if [[ $check_status = --check-status && -n $status_out ]]; then
        warn "Using working tree changes"
    fi
    return 0
}
queue() {
    local path=$1 action=$2 data=$3 expected_mode=${4:--} src_file=${5-}
    local parent cur_digest= cur_mode= target_digest= mode_mismatch=0 bytes_match=0
    if [[ $present = 1 ]]; then
        cur_digest=$(file_hash "$path") || { fail "Cannot hash $path"; return; }
        cur_mode=$(stat -f %Lp "$path") || { fail "Cannot inspect $path"; return; }
    fi
    if [[ $action = WRITE ]]; then
        if [[ -n $src_file ]]; then
            target_digest=$(file_hash "$src_file") || { fail "Cannot hash $src_file"; return; }
        else
            target_digest=$(hash "$data") || { fail "Cannot hash $path"; return; }
        fi
        if [[ $present = 1 && $expected_mode != - && $cur_mode != "$expected_mode" ]]; then
            mode_mismatch=1
        fi
        if [[ $present = 1 && $cur_digest = "$target_digest" ]]; then
            if [[ -n $src_file ]]; then
                cmp -s "$src_file" "$path" && bytes_match=1 || bytes_match=0
            elif [[ $value = "$data" ]]; then
                bytes_match=1
            fi
        fi
    fi
    if [[ $action = WRITE && $present = 1 && $bytes_match = 1 && $mode_mismatch = 0 ]]; then
        if [[ $op = doctor ]]; then pass "Current $path"
        else
            echo "UNCHANGED $path"
            if [[ $op = install ]]; then
                local uid
                uid=$(identity "$path") || { fail "Cannot inspect $path"; return; }
                unchanged_paths[unchanged_count]=$path
                unchanged_hashes[unchanged_count]=$cur_digest
                unchanged_identities[unchanged_count]=$uid
                unchanged_count=$((unchanged_count+1))
            fi
        fi
        return
    fi
    parent=$(dirname "$path")
    while [[ ! -e $parent ]]; do parent=$(dirname "$parent"); done
    [[ -w $parent && -x $parent && ( $present = 0 || -w $path ) ]] || fail "Check write permissions for $path"
    identities[n]=
    old_digests[n]=
    if [[ $present = 1 ]]; then
        metadata_ok "$path" || fail "Review owner, flags, ACL or extended attributes before changing $path"
        identities[n]=$(identity "$path")
        old_digests[n]=$cur_digest
    fi
    if [[ $op = doctor ]]; then
        if [[ $mode_mismatch = 1 && $bytes_match = 1 ]]; then
            warn "Missing execute permission or wrong mode on $path (expected $expected_mode)"
        else
            warn "Missing or outdated $path"
        fi
    elif [[ $action = DELETE ]]; then echo "DELETE $path"
    elif [[ $present = 1 ]]; then echo "UPDATE $path"
    else echo "CREATE $path"; fi
    paths[n]=$path; existed[n]=$present; new[n]=$data; src_files[n]=$src_file
    new_digests[n]=$target_digest; target_modes[n]=$expected_mode; actions[n]=$action
    n=$((n+1))
}
record() {
    local rec_digest=$1 rec_mode=${2:--}
    manifest+="$key"$'\t'"$path"$'\t'"$rec_digest"$'\t'"$created"$'\t'"$sep"$'\t'"$prefix_hash"$'\t'"$rec_mode"$'\n'
}
default_mode_for_key() {
    case $1 in
        codex|agy) printf '-' ;;
        scripts/doctor.sh|"$handoff_helper") printf '700' ;;
        *) printf '600' ;;
    esac
}
plan_file() {
    local key=$1 path=$2 enabled=$3 data=${4-} desired_mode=${5-} src_file=${6-}
    local line stored digest created=0 sep=0 prefix_hash=- rec_mode= before= after= block part
    if [[ -z $desired_mode ]]; then
        desired_mode=$(default_mode_for_key "$key")
    fi
    line=$(printf %s "$previous" | awk -F '\t' -v k="$key" 'NR>1 && $1==k {print; exit}')
    if [[ -n $line ]]; then
        seen=$((seen+1))
        if [[ $installed_ver = v4 ]]; then
            IFS=$'\t' read -r _ stored digest created sep prefix_hash rec_mode <<< "$line"
        else
            IFS=$'\t' read -r _ stored digest created sep prefix_hash <<< "$line"
            rec_mode=$(default_mode_for_key "$key")
        fi
        [[ $stored = "$path" && $digest =~ ^[a-f0-9]{64}$ && $created =~ ^[01]$ && $sep =~ ^[012]$ ]] ||
            { fail "Check manifest or HOME for $key"; return; }
        if [[ $key = codex || $key = agy ]]; then
            [[ $rec_mode = - ]] || { fail "Invalid mode for $key"; return; }
        else
            [[ $rec_mode = 600 || $rec_mode = 700 ]] || { fail "Invalid mode for $key"; return; }
        fi
    elif [[ $enabled = 0 ]]; then echo "SKIP $key"; return
    elif [[ $op = uninstall ]]; then
        if [[ $key = codex || $key = agy ]]; then
            load "$path" && [[ $value != *agentkit:* ]] || fail "Cannot verify unmanaged $path. Review ownership before removal"
        fi
        return
    fi
    if [[ $key = codex || $key = agy ]]; then
        [[ ( $created = 0 || $sep = 0 ) && ( -z $line || $prefix_hash =~ ^[a-f0-9]{64}$ ) ]] || { fail "Invalid ownership for $key"; return; }
    elif [[ -n $line && ( $created != 1 || $sep != 0 || $prefix_hash != - ) ]]; then
        fail "Restore snapshot ownership for $key"; return
    fi
    if [[ $key = shared/* || $key = scripts/* || $key = skills/* ]]; then
        inspect_file "$path" || { fail "Inspect unsafe or unreadable destination $path"; return; }
        if [[ -n $line && $present = 0 ]]; then fail "Restore missing managed file $path"; return; fi
        if [[ -n $line ]]; then
            [[ $f_digest = "$digest" ]] || { fail "Review modified snapshot $path"; return; }
        elif [[ $present = 1 ]]; then fail "Unowned file $path"; return
        fi
        if [[ $op = uninstall || $enabled = 0 ]]; then
            queue "$path" DELETE "" "$rec_mode" ""
            return
        fi
        if [[ $source_ok = 0 ]]; then
            if [[ $op = doctor && $present = 1 ]]; then
                if [[ $rec_mode != - && $f_mode != "$rec_mode" ]]; then
                    warn "Missing execute permission or wrong mode on $path (expected $rec_mode)"
                    doctor_drift=1
                else
                    pass "Current $path"
                fi
            fi
            return
        fi
        created=1; sep=0; prefix_hash=-
        if [[ -n $src_file ]]; then
            digest=$(file_hash "$src_file") || { fail "Cannot hash $key"; return; }
        else
            digest=$(hash "$data") || { fail "Cannot hash $key"; return; }
            # When comparing inline text snapshots, load text only if non-binary.
            value=
            if [[ $present = 1 ]]; then
                if value=$(read_text "$path" 2>/dev/null); then value=${value%.}; else value=; fi
            fi
        fi
        record "$digest" "$desired_mode"
        queue "$path" WRITE "$data" "$desired_mode" "$src_file"
        return
    fi
    load "$path" || { fail "Inspect unsafe or unreadable destination $path"; return; }
    if [[ -n $line && $present = 0 ]]; then fail "Restore missing managed file $path"; return; fi
    before=$value
    if [[ -n $line ]]; then
        before=${value%%"$start"*}; after=${value#*"$end"}
        block=${value#*"$start"}; block="$start${block%%"$end"*}$end"
        if [[ ( -n $before && $before != *$'\n' ) ||
              ( -n $after && $after != $'\n'* && $after != $'\r\n'* ) ||
              $value != "$before$block$after" || $before$after = *agentkit:* || $(hash "$block") != "$digest" ]]; then
            fail "Review markers or modified block in $path"; return
        fi
        pass "Managed block $key"
    elif [[ $value = *agentkit:* ]]; then fail "Unowned markers in $path"; return
    fi
    if [[ $op = uninstall ]]; then
        # Remove only our suffix. Retain the separator between two user regions.
        if [[ $after = $'\r\n'* ]]; then after=${after#$'\r\n'}
        else after=${after#$'\n'}; fi
        if [[ -z $after && $(hash "$before") = "$prefix_hash" ]]; then
            case $sep in
                1) before=${before%$'\n'} ;;
                2) before=${before%$'\r\n'} ;;
            esac
        fi
        if [[ $created = 1 && -z $before$after ]]; then queue "$path" DELETE "" "-" ""
        else queue "$path" WRITE "$before$after" "-" ""; fi
        return
    fi
    if [[ $enabled = 0 || $source_ok = 0 ]]; then
        echo "SKIP $key"
        if [[ -n $line ]]; then record "$digest" "-"; fi
        return
    fi
    if [[ -z $line ]]; then
        created=$((1-present)); after=$'\n'
        if [[ -n $before && $before != *$'\n' ]]; then
            if [[ $before = *$'\r\n'* ]]; then before+=$'\r\n'; sep=2
            else before+=$'\n'; sep=1; fi
        fi
    fi
    if [[ -z $line ]]; then prefix_hash=$(hash "$before"); fi
    if [[ $key = codex ]]; then part=$codex_part; else part=$agy_part; fi
    data="$start"$'\n'"$shared$part"$'\n'"$end"
    [[ $shared$part != *agentkit:* ]] || { fail "Remove reserved markers from source"; return; }
    if (( ${#data} > 4096 )); then warn "Long instructions for $key"; fi
    if (( ${#before}+${#data}+${#after} > 24000 )); then warn "Review instruction size for $key"; fi
    digest=$(hash "$data") || { fail "Cannot hash $key"; return; }
    record "$digest" "-"
    queue "$path" WRITE "$before$data$after" "-" ""
}
unchanged() {
    inspect_file "$p" || return 1
    [[ $present = "${existed[i]}" ]] &&
        [[ $present = 0 || ( $f_id = "${identities[i]}" && $f_digest = "${old_digests[i]}" ) ]]
}
rollback_warn() {
    local p=$1
    if [[ -n ${backup:-} ]]; then
        warn "Rollback stopped for $p. Review concurrent edits, sibling rollback directories and $backup"
    else
        warn "Rollback stopped for $p. Review concurrent edits and sibling rollback directories"
    fi
}
rollback_restore_staged() {
    local i=$1 p=$2 expected_staged=$3 expected_digest=$4 expected_identity=${5-} stage
    stage=$(mktemp -d "$p.rollback.XXXXXX") || return 1
    if [[ ${existed[i]} = 1 ]]; then
        if ! cp -p "$backup/$i" "$stage/original" ||
            ! cmp -s "$backup/$i" "$stage/original" ||
            [[ $(file_hash "$stage/original") != "${old_digests[i]}" ||
               $(stat -f %Lp "$stage/original") != "$(stat -f %Lp "$backup/$i")" ]]; then
            rm -f "$stage/original"
            rmdir "$stage" 2>/dev/null || :
            return 1
        fi
    fi
    if [[ ${actions[i]} != DELETE ]]; then
        if [[ -n $expected_identity ]]; then
            [[ $(identity "$p") = "$expected_identity" ]] && mv "$p" "$stage/output" || {
                rm -f "$stage/original"
                rmdir "$stage" 2>/dev/null || :
                return 1
            }
        else
            [[ $(stat -f '%d:%i:%Fm' "$p") = "$expected_staged" ]] && mv "$p" "$stage/output" || {
                rm -f "$stage/original"
                rmdir "$stage" 2>/dev/null || :
                return 1
            }
        fi
        if ! inspect_file "$stage/output" || [[ $present != 1 || $f_digest != "${new_digests[i]}" ||
            $(stat -f '%d:%i:%Fm' "$stage/output") != "$expected_staged" ]] ||
            [[ -n $expected_digest && $f_digest != "$expected_digest" ]]; then
            mv -n "$stage/output" "$p"
            warn "Inspect $stage and $p"
            return 1
        fi
    fi
    if [[ ${existed[i]} = 1 ]]; then
        safe "$p" && [[ ! -e $p && ! -L $p ]] && mv -n "$stage/original" "$p" && [[ ! -e $stage/original ]] || return 1
    fi
    rm -f "$stage/output" && rmdir "$stage"
}
# Never replace a file which appeared after a deletion. Stage the original
# beside its destination and publish without clobbering a concurrent writer.
rollback_one() {
    local i=$1 p=${paths[$1]}
    inspect_file "$p" || return 1
    if [[ ${actions[i]} = DELETE ]]; then
        [[ $present = 0 ]] || return 1
        rollback_restore_staged "$i" "$p" "" "" ""
    else
        [[ $present = 1 && $f_digest = "${new_digests[i]}" && $f_id = "${written[i]}" ]] || return 1
        rollback_restore_staged "$i" "$p" "${written[i]%:*:*:*}" "${new_digests[i]}" "${written[i]}"
    fi
}
# Revert an in-flight rename or deletion only if its staged identity and digest
# prove it is our published file, or confirm the destination remained untouched.
rollback_pending() {
    local i=$1 p=${paths[$1]}
    inspect_file "$p" || return 1
    if [[ ${actions[i]} = DELETE ]]; then
        if [[ $present = 1 && $f_digest = "${old_digests[i]}" && $f_id = "${identities[i]}" ]]; then
            return 0
        fi
        [[ $present = 0 ]] || return 1
        rollback_restore_staged "$i" "$p" "" "" ""
    else
        if [[ ${existed[i]} = 0 && $present = 0 ]]; then
            return 0
        fi
        if [[ ${existed[i]} = 1 && $present = 1 && $f_digest = "${old_digests[i]}" && $f_id = "${identities[i]}" ]]; then
            return 0
        fi
        [[ $present = 1 && -n $pending_staged && -n $pending_digest &&
            $f_digest = "${new_digests[i]}" &&
            $f_digest = "$pending_digest" &&
            $(stat -f '%d:%i:%Fm' "$p") = "$pending_staged" ]] || return 1
        rollback_restore_staged "$i" "$p" "$pending_staged" "$pending_digest" ""
    fi
}
cleanup() {
    local i
    trap - EXIT HUP INT TERM
    set +e
    [[ -z $tmp ]] || rm -f "$tmp"
    if (( pending_i >= 0 )); then
        rollback_pending "$pending_i" || rollback_warn "${paths[pending_i]}"
    fi
    for ((i=done_count-1;i>=0;i--)); do
        rollback_one "$i" || rollback_warn "${paths[i]}"
    done
    rmdir "$lock"
}
revalidate_plan_inputs() {
    local idx p cur_listing name
    load "$meta" || { fail "Stale plan: inspect $meta"; return 1; }
    if [[ $present != "$orig_meta_present" ]] ||
        [[ $orig_meta_present = 1 && ( $value != "$orig_meta_bytes" || $(identity "$meta") != "$orig_meta_identity" ) ]]; then
        fail "Stale plan: manifest changed before apply"
        return 1
    fi
    if [[ $source_ok = 1 ]]; then
        load "$root/config/skills.conf" || { fail "Stale plan: inspect config/skills.conf"; return 1; }
        if [[ $present != 1 || $value != "$orig_registry_bytes" ||
            $(identity "$root/config/skills.conf") != "$orig_registry_identity" ]]; then
            fail "Stale plan: config/skills.conf changed before apply"
            return 1
        fi
        load "$root/config/skill-policies.conf" || { fail "Stale plan: inspect config/skill-policies.conf"; return 1; }
        if [[ $present != "$orig_policies_present" ]] ||
            [[ $orig_policies_present = 1 && ( $value != "$orig_policies_bytes" ||
                $(identity "$root/config/skill-policies.conf") != "$orig_policies_identity" ) ]]; then
            fail "Stale plan: config/skill-policies.conf changed before apply"
            return 1
        fi
        read_git_provenance || return 1
        if [[ $git_branch != "$branch" || $git_rev != "$rev" ]]; then
            fail "Stale plan: Git provenance changed ($branch $rev -> $git_branch $git_rev)"
            return 1
        fi
        validate_skill_root || return 1
        cur_listing=$(ls -A "$root/skills" | LC_ALL=C sort) || { fail "Stale plan: inspect skills directory"; return 1; }
        if [[ $cur_listing != "$orig_skills_listing" ]]; then
            fail "Stale plan: skills directory changed before apply"
            return 1
        fi
        for name in $prune_candidates; do
            if [[ -e $root/skills/$name || -L $root/skills/$name ]]; then
                fail "Stale plan: prune candidate skills/$name reappeared"
                return 1
            fi
        done
        for ((idx=0; idx<plan_src_count; idx++)); do
            p=${plan_src_paths[idx]}
            if ! inspect_file "$p" || [[ $present != 1 || $f_id != "${plan_src_identities[idx]}" ||
                $f_digest != "${plan_src_hashes[idx]}" ]]; then
                fail "Stale plan: source changed $p"
                return 1
            fi
        done
        local cur_bundle_inv= b_name
        for b_name in $chosen; do
            if ! scan_skill_bundle "$b_name"; then
                fail "Stale plan: bundle changed for skills/$b_name"
                return 1
            fi
            cur_bundle_inv+="$b_name"$'\n'"$scanned_bundle_entries"$'\n'
        done
        if [[ $cur_bundle_inv != "$orig_bundle_inventory" ]]; then
            fail "Stale plan: skill bundle inventory changed before apply"
            return 1
        fi
    fi
    if [[ $op = install && $c = 1 && -s $codex_dir/AGENTS.override.md ]]; then
        fail "Stale plan: review Codex global override"
        return 1
    fi
    for name in $skills_to_install; do
        if ! available_skill_dir "$HOME/.agents/skills/$name"; then
            fail "Stale plan: destination changed for skill $name"
            return 1
        fi
    done
    for ((idx=0; idx<unchanged_count; idx++)); do
        p=${unchanged_paths[idx]}
        if ! inspect_file "$p" || [[ $present != 1 || $f_id != "${unchanged_identities[idx]}" ||
            $f_digest != "${unchanged_hashes[idx]}" ]]; then
            fail "Stale plan: destination changed $p"
            return 1
        fi
    done
    return 0
}
apply_changes() {
    local i p mode staged staged_digest
    tmp=; done_count=0; pending_i=-1; pending_staged=; pending_digest=; backup=
    mkdir -p "$base"
    mkdir "$lock" || { fail "Check active or stale lock $lock"; exit 1; }
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
    revalidate_plan_inputs || exit 1
    for ((i=0;i<n;i++)); do
        p=${paths[i]}
        unchanged || { fail "Destination changed $p. Review before retrying"; exit 1; }
        if [[ $present = 1 ]]; then
            if [[ -z $backup ]]; then
                mkdir -p "$base/backups"
                backup=$(mktemp -d "$base/backups/$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")
                echo "Backup $backup"
            fi
            cp -p "$p" "$backup/$i"
            cmp -s "$p" "$backup/$i" &&
                [[ $(file_hash "$backup/$i") = "${old_digests[i]}" && $(stat -f %Lp "$backup/$i") = "$(stat -f %Lp "$p")" ]] ||
                { fail "Check backup $backup/$i"; exit 1; }
            printf '%s\t%s\n' "$i" "$p" >> "$backup/index.tsv"
        fi
    done
    for ((i=0;i<n;i++)); do
        p=${paths[i]}
        if [[ ${actions[i]} = WRITE ]]; then
            mkdir -p "$(dirname "$p")"
            tmp=$(mktemp "$p.XXXXXX")
            if [[ ${existed[i]} = 1 ]]; then
                cp -p "$backup/$i" "$tmp"
                [[ $(stat -f %g "$tmp") = "$(stat -f %g "$p")" ]] || { fail "Cannot preserve group for $p"; exit 1; }
            fi
            if [[ -n ${src_files[i]} ]]; then
                cat "${src_files[i]}" > "$tmp"
            else
                printf %s "${new[i]}" > "$tmp"
            fi
            if [[ ${target_modes[i]} != - ]]; then
                mode=${target_modes[i]}
            elif [[ ${existed[i]} = 1 ]]; then
                mode=$(stat -f %Lp "$p")
            else
                mode=600
            fi
            chmod "$mode" "$tmp"
        fi
        unchanged || { fail "Destination changed $p"; exit 1; }
        if [[ ${actions[i]} = DELETE ]]; then
            pending_i=$i
            rm "$p"
            [[ ! -e $p && ! -L $p ]] || { fail "File recreated. Review $p and $backup"; exit 1; }
            done_count=$((i+1))
            pending_i=-1
            inspect_file "$p" && [[ $present = 0 ]] || { fail "Check $p and $backup"; exit 1; }
        else
            staged=$(stat -f '%d:%i:%Fm' "$tmp")
            staged_digest=$(file_hash "$tmp")
            [[ -n $staged && $staged_digest = "${new_digests[i]}" ]] || { fail "Check staged file for $p"; exit 1; }
            if [[ -n ${src_files[i]} ]]; then
                cmp -s "${src_files[i]}" "$tmp" || { fail "Check staged file for $p"; exit 1; }
            fi
            pending_i=$i
            pending_staged=$staged
            pending_digest=$staged_digest
            if [[ $present = 0 ]]; then mv -n "$tmp" "$p"; else mv "$tmp" "$p"; fi
            [[ ! -e $tmp ]] || { fail "Concurrent creation at $p"; exit 1; }
            tmp=
            written[i]=$(identity "$p")
            [[ ${written[i]%:*:*:*} = "$staged" ]] || { fail "Concurrent change at $p. Check $backup"; exit 1; }
            done_count=$((i+1))
            pending_i=-1
            pending_staged=
            pending_digest=
            inspect_file "$p" && [[ $present = 1 && $f_digest = "${new_digests[i]}" && $f_mode = "$mode" ]] ||
                { fail "Check $p and $backup"; exit 1; }
        fi
    done
    done_count=0
    pending_i=-1
    pending_staged=
    pending_digest=
    pass "$op completed"
}
# Empty directories may remain after rollback or uninstall.
available_skill_dir_walk() {
    local dir=$1 item
    [[ ! -L $dir && -d $dir && -r $dir && -x $dir ]] || return 1
    for item in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [[ -e $item || -L $item ]] || continue
        if [[ -L $item || ! -d $item ]]; then
            return 1
        fi
        available_skill_dir_walk "$item" || return 1
    done
    return 0
}
available_skill_dir() {
    local dir=$1
    safe "$dir/agents/openai.yaml" || return 1
    if [[ ! -e $dir && ! -L $dir ]]; then return 0; fi
    available_skill_dir_walk "$dir"
}
validate_skill_root() {
    local dir=$root/skills
    # A failed glob can look identical to an empty directory in Bash 3.2.
    if ! safe "$dir" || [[ ! -d $dir || ! -r $dir || ! -x $dir ]] ||
        ! ls -A "$dir" >/dev/null; then
        fail "Inspect skills directory $dir"
        return 1
    fi
}
scan_bundle_subdir() {
    local top=$1 cur=$2 prefix=$3 entry name rel mode
    [[ ! -L $cur && -d $cur && -r $cur && -x $cur ]] || { bundle_err="Inaccessible directory $prefix"; return 1; }
    for entry in "$cur"/* "$cur"/.[!.]* "$cur"/..?*; do
        [[ -e $entry || -L $entry ]] || continue
        name=${entry##*/}
        if [[ $name = *$'\t'* || $name = *$'\n'* || $name = *$'\r'* ]]; then
            bundle_err="Unsafe path in $prefix/$name"
            return 1
        fi
        rel=$prefix/$name
        if [[ -L $entry ]]; then
            bundle_err="Symlink in bundle $rel"
            return 1
        fi
        if [[ -d $entry ]]; then
            scanned_bundle_dirs+="$rel"$'\n'
            scan_bundle_subdir "$top" "$entry" "$rel" || return 1
        elif [[ -f $entry ]]; then
            if [[ ! -r $entry || $(stat -f %l "$entry") != 1 ]]; then
                bundle_err="Unreadable or hard-linked file $rel"
                return 1
            fi
            if [[ $top = scripts && -x $entry ]]; then
                mode=700
            else
                mode=600
            fi
            scanned_bundle_raw+="$rel"$'\t'"$mode"$'\n'
        else
            bundle_err="Special file in bundle $rel"
            return 1
        fi
    done
    return 0
}
scan_skill_bundle() {
    local name=$1 dir=$root/skills/$1 entry base_name
    bundle_err=; scanned_bundle_raw=; scanned_bundle_dirs=; scanned_bundle_entries=
    safe "$dir" && [[ -d $dir && ! -L $dir && -r $dir && -x $dir ]] || { bundle_err="Invalid skill directory skills/$name"; return 1; }
    for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [[ -e $entry || -L $entry ]] || continue
        base_name=${entry##*/}
        if [[ $base_name = *$'\t'* || $base_name = *$'\n'* || $base_name = *$'\r'* ]]; then
            bundle_err="Unsafe path in skills/$name/$base_name"
            return 1
        fi
        if [[ -L $entry ]]; then
            bundle_err="Symlink in bundle skills/$name/$base_name"
            return 1
        fi
        case $base_name in
            SKILL.md)
                [[ -f $entry && -r $entry && $(stat -f %l "$entry") = 1 ]] || { bundle_err="Invalid SKILL.md in skills/$name"; return 1; }
                ;;
            scripts|references|assets)
                if [[ ! -d $entry || ! -r $entry || ! -x $entry ]]; then
                    bundle_err="Unsupported or inaccessible $base_name in skills/$name"
                    return 1
                fi
                scanned_bundle_dirs+="$base_name"$'\n'
                scan_bundle_subdir "$base_name" "$entry" "$base_name" || return 1
                ;;
            agents)
                bundle_err="Metadata collision in skills/$name: agents/ is generated by AgentKit"
                return 1
                ;;
            *)
                bundle_err="Unsupported bundle entry in skills/$name: $base_name"
                return 1
                ;;
        esac
    done
    if [[ -n $scanned_bundle_raw ]]; then
        scanned_bundle_entries=$(printf %s "$scanned_bundle_raw" | LC_ALL=C sort) || { bundle_err="Cannot sort bundle entries"; return 1; }
    fi
    # Reject control characters and case-insensitive collisions across all files and directories.
    if ! {
        printf 'SKILL.md\nagents\nagents/openai.yaml\n'
        printf %s "$scanned_bundle_dirs"
        printf %s "$scanned_bundle_entries" | awk -F '\t' '{print $1}'
    } | awk '
        $0 == "" {next}
        /[[:cntrl:]]/ {exit 1}
        {
            low = tolower($0)
            if (seen[low]++) exit 1
        }'; then
        bundle_err="Unsafe path or case collision in skills/$name"
        return 1
    fi
    return 0
}
load_skill_source() {
    local dir=$root/skills/$1
    bundle_err=
    [[ -d $dir && ! -L $dir && -r $dir && -x $dir ]] &&
        scan_skill_bundle "$1" &&
        load "$dir/SKILL.md" && [[ $present = 1 ]] && valid_skill_doc "$1"
}
valid_skill_doc() {
    # Validate the curated header shape. Agent-specific values remain opaque.
    printf %s "$value" | awk -v name="$1" '
        function valid_description(text) {
            if (text ~ /[[:cntrl:]]/) return 0
            sub(/[[:space:]]+$/, "", text)
            if (text ~ /^"/) return text ~ /^"([^"\\]|\\.)+"$/ && text !~ /^"[[:space:]]*"$/
            if (text ~ /^\047/) return text ~ /^\047([^\047]|\047\047)+\047$/ && text !~ /^\047[[:space:]]*\047$/
            return text != "" && text !~ /^[#|>!&*{}\[\],%@`]/ && text !~ /^[-?]( |$)/ &&
                text !~ /:[[:space:]]|:$/ &&
                text !~ /[[:space:]]#/ && tolower(text) !~ /^(null|~|true|false)$/
        }
        /\r/ {exit 1}
        NR==1 {if ($0!="---") exit 1; next}
        closed {if (/[^[:space:]]/) body=1; next}
        /^---$/ {closed=1; next}
        /^[[:space:]]*(#.*)?$/ {next}
        /^ / {if (!extra) exit 1; next}
        {
            if ($0 !~ /^[A-Za-z_][A-Za-z0-9_.-]*:( |$)/) exit 1
            key=$0
            sub(/:.*/, "", key)
            if (seen[key]++) exit 1
            extra=(key!="name" && key!="description")
            if (key=="name" && $0!="name: " name) exit 1
            if (key=="description") {
                sub(/^description: */, "")
                if (!valid_description($0)) exit 1
            }
        }
        END {if(!seen["name"] || !seen["description"] || !closed || !body) exit 1}'
}
load_registry() {
    local name registry
    registry_skills=
    registry_count=0
    orig_registry_bytes=
    orig_registry_identity=
    load "$root/config/skills.conf" && [[ $present = 1 ]] || { fail "Restore regular config/skills.conf"; return 1; }
    registry=$value
    orig_registry_bytes=$registry
    orig_registry_identity=$(identity "$root/config/skills.conf") || { fail "Inspect config/skills.conf"; return 1; }
    while IFS= read -r name; do
        name=${name%$'\r'}
        [[ $name =~ ^[[:space:]]*(#.*)?$ ]] && continue
        if [[ ! $name =~ $skill_pattern || ${#name} -gt $skill_limit || " $registry_skills " = *" $name "* ]]; then
            fail "Invalid or duplicate skill in config/skills.conf"; return 1
        fi
        registry_skills="${registry_skills:+$registry_skills }$name"
        registry_count=$((registry_count+1))
    done <<< "$registry"
    return 0
}
load_skill_policies() {
    local raw line name pol extra idx
    policy_names=(); policy_values=(); policy_count=0
    orig_policies_present=0; orig_policies_bytes=; orig_policies_identity=
    load "$root/config/skill-policies.conf" || { fail "Restore regular config/skill-policies.conf"; return 1; }
    if [[ $present = 0 ]]; then return 0; fi
    raw=$value
    orig_policies_present=1
    orig_policies_bytes=$raw
    orig_policies_identity=$(identity "$root/config/skill-policies.conf") || { fail "Inspect config/skill-policies.conf"; return 1; }
    while IFS= read -r line; do
        line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
        name=; pol=; extra=
        read -r name pol extra <<< "$line"
        if [[ -z $name || -z $pol || -n $extra ||
            ! $name =~ $skill_pattern || ${#name} -gt $skill_limit ||
            ( $pol != manual && $pol != native ) ]]; then
            fail "Invalid entry in config/skill-policies.conf: $line"
            return 1
        fi
        for ((idx=0; idx<policy_count; idx++)); do
            if [[ ${policy_names[idx]} = "$name" ]]; then
                fail "Duplicate skill in config/skill-policies.conf: $name"
                return 1
            fi
        done
        if [[ ( $name = agentkit-handoff || $name = agentkit-resume ) && $pol != manual ]]; then
            fail "Protected skill $name must use manual invocation policy"
            return 1
        fi
        policy_names[policy_count]=$name
        policy_values[policy_count]=$pol
        policy_count=$((policy_count+1))
    done <<< "$raw"
    return 0
}
skill_policy_for() {
    local target=$1 idx
    for ((idx=0; idx<policy_count; idx++)); do
        if [[ ${policy_names[idx]} = "$target" ]]; then
            printf %s "${policy_values[idx]}"
            return 0
        fi
    done
    printf 'manual'
}
render_openai_policy() {
    case $1 in
        manual) printf 'policy:\n  allow_implicit_invocation: false\n.' ;;
        native) printf 'policy:\n  allow_implicit_invocation: true\n.' ;;
        *) return 1 ;;
    esac
}
prepare_skills() {
    local name dir installed_sorted rel mode ek active_rels
    chosen=; skill_count=0; skill_docs=(); skill_bundle_entries=()
    skills_to_install=; skills_to_remove=; prune_candidates=
    prune_resources=(); prune_resource_count=0; orig_bundle_inventory=
    if [[ $source_ok = 0 ]]; then return 0; fi
    if [[ $selection_override = 1 ]]; then
        # Discovery may have preceded a long menu interaction.
        validate_skill_root || return 1
        chosen=$selected_skills
    else
        chosen=$registry_skills
    fi
    chosen=$(sort_words "$chosen") || { fail "Cannot sort skill list"; return 1; }
    installed_sorted=$(sort_words "$installed_skills") || { fail "Cannot sort installed skills"; return 1; }
    # Registry and menu names are unique, validated slugs. Keep the exact
    # validated bytes and recursive bundle entries before queuing changes.
    for name in $chosen; do
        if ! load_skill_source "$name"; then
            if [[ -n $bundle_err ]]; then
                fail "Check skills/$name: $bundle_err"
            else
                fail "Check skills/$name/SKILL.md name, description and body"
            fi
            return 1
        fi
        record_plan_source "$root/skills/$name/SKILL.md" || return 1
        skill_docs[skill_count]=$value
        skill_bundle_entries[skill_count]=$scanned_bundle_entries
        orig_bundle_inventory+="$name"$'\n'"$scanned_bundle_entries"$'\n'
        active_rels=
        if [[ -n $scanned_bundle_entries ]]; then
            while IFS=$'\t' read -r rel mode; do
                [[ -n $rel ]] || continue
                record_plan_source "$root/skills/$name/$rel" || return 1
                active_rels+="$rel"$'\n'
            done <<< "$scanned_bundle_entries"
        fi
        # Reconcile previously managed resources for an already-installed skill.
        if [[ " $installed_skills " = *" $name "* ]]; then
            while IFS= read -r ek; do
                [[ -n $ek ]] || continue
                rel=${ek#skills/"$name"/}
                if printf %s "$active_rels" | grep -Fxq -- "$rel"; then
                    continue
                fi
                # Reject case-insensitive collision with an active source path (unsafe on APFS).
                if [[ -n $active_rels ]] && printf %s "$active_rels" | awk -v target="$rel" '
                    BEGIN {t = tolower(target)}
                    tolower($0) == t {found=1; exit}
                    END {exit !found}'; then
                    fail "Case collision in skills/$name between installed $rel and source bundle"
                    return 1
                fi
                prune_resources[prune_resource_count]=$ek
                prune_resource_count=$((prune_resource_count+1))
            done < <(manifest_skill_extra_keys "$name")
        fi
        skill_count=$((skill_count+1))
    done
    if [[ $selection_override = 1 ]]; then pass "Selection validated ($skill_count skills)"
    else pass "Registry validated ($skill_count skills)"; fi
    for name in $installed_sorted; do
        [[ " $chosen " = *" $name "* ]] && continue
        dir=$root/skills/$name
        if [[ ! -e $dir && ! -L $dir && " $registry_skills " != *" $name "* ]]; then
            prune_candidates="${prune_candidates:+$prune_candidates }$name"
        elif load_skill_source "$name"; then
            record_plan_source "$root/skills/$name/SKILL.md" || return 1
            skills_to_remove="${skills_to_remove:+$skills_to_remove }$name"
        else
            if [[ -n $bundle_err ]]; then
                fail "Inspect invalid installed skill source skills/$name: $bundle_err"
            else
                fail "Inspect invalid installed skill source skills/$name/SKILL.md"
            fi
            return 1
        fi
    done
    return 0
}
manifest_skill_extra_keys() {
    local name=$1
    printf %s "$previous" | awk -F '\t' -v pfx="skills/$name/" '
        NR>1 && index($1, pfx)==1 && $1 != pfx "SKILL.md" && $1 != pfx "agents/openai.yaml" {print $1}
    ' | LC_ALL=C sort
}
plan_skills() {
    local name key path doc entries rel mode pol_mode policy enabled idx=0 installed_sorted extra_key active_keys
    for name in $chosen; do
        key=skills/$name
        path=$HOME/.agents/$key
        if [[ " $installed_skills " != *" $name "* ]]; then
            skills_to_install="${skills_to_install:+$skills_to_install }$name"
            if ! available_skill_dir "$path"; then
                fail "Review existing skill directory $path before installing"; return
            fi
        fi
        doc=${skill_docs[idx]}
        entries=${skill_bundle_entries[idx]}
        idx=$((idx+1))
        pol_mode=$(skill_policy_for "$name")
        policy=$(render_openai_policy "$pol_mode") || { fail "Invalid invocation policy for $name"; return; }
        policy=${policy%.}
        # Publish policy and supporting resources before SKILL.md.
        plan_file "$key/agents/openai.yaml" "$path/agents/openai.yaml" 1 "$policy" 600 ""
        active_keys=
        if [[ -n $entries ]]; then
            while IFS=$'\t' read -r rel mode; do
                [[ -n $rel ]] || continue
                active_keys+="$key/$rel"$'\n'
                plan_file "$key/$rel" "$path/$rel" 1 "" "$mode" "$root/$key/$rel"
            done <<< "$entries"
        fi
        plan_file "$key/SKILL.md" "$path/SKILL.md" 1 "$doc" 600 ""
        # Remove previously managed resources missing from the selected bundle (prune-gated).
        while IFS= read -r extra_key; do
            [[ -n $extra_key ]] || continue
            if [[ -n $active_keys ]] && printf %s "$active_keys" | grep -Fxq -- "$extra_key"; then
                continue
            fi
            plan_file "$extra_key" "$HOME/.agents/$extra_key" 0 "" "" ""
        done < <(manifest_skill_extra_keys "$name")
    done
    enabled=0
    if [[ $source_ok = 0 ]]; then enabled=1; fi
    installed_sorted=$(sort_words "$installed_skills") || { fail "Cannot sort installed skills"; return; }
    for name in $installed_sorted; do
        [[ " $chosen " = *" $name "* ]] && continue
        key=skills/$name
        path=$HOME/.agents/$key
        # Remove SKILL.md first, supporting resources next, and policy last.
        plan_file "$key/SKILL.md" "$path/SKILL.md" "$enabled"
        while IFS= read -r extra_key; do
            [[ -n $extra_key ]] || continue
            plan_file "$extra_key" "$HOME/.agents/$extra_key" "$enabled"
        done < <(manifest_skill_extra_keys "$name")
        plan_file "$key/agents/openai.yaml" "$path/agents/openai.yaml" "$enabled"
    done
}
manifest_skills() {
    # Validate v2, v3, or v4 manifest records and return installed skill names.
    local core_list
    core_list=$(IFS='|'; printf '%s' "${files[*]}")
    printf %s "$previous" | awk -F '\t' \
        -v count="${#files[@]}" \
        -v helper="$handoff_helper" \
        -v slug="$skill_pattern" \
        -v limit="$skill_limit" \
        -v cores="$core_list" '
        function valid_abs_path(p) {
            if (p !~ /^\// || p ~ /\/$/ || p ~ /\/\// || p ~ /\/\.(\/|$)/ || p ~ /\/\.\.(\/|$)/ || p ~ /[[:cntrl:]]/) return 0
            return 1
        }
        function valid_rel_segments(rel,    a, n, k) {
            if (rel == "" || rel ~ /^\// || rel ~ /\/$/ || rel ~ /\/\// || rel ~ /[[:cntrl:]]/) return 0
            n = split(rel, a, "/")
            for (k=1; k<=n; k++) {
                if (a[k] == "" || a[k] == "." || a[k] == "..") return 0
            }
            return 1
        }
        BEGIN {
            n_core = split(cores, c_arr, "|")
            for (k=1; k<=n_core; k++) if (c_arr[k] != "") is_core[c_arr[k]] = 1
        }
        NR==1 {
            if ($2=="" || $3=="" || $4=="") exit 1
            if ($1=="v4" && NF==5 && $5 ~ /^(0|[1-9][0-9]*)$/) {version=4; expected=$5; req_nf=7}
            else if ($1=="v3" && NF==5 && $5 ~ /^(0|[1-9][0-9]*)$/) {version=3; expected=$5; req_nf=6}
            else if ($1=="v2" && NF==4) {version=2; expected=0; req_nf=6}
            else exit 1
            next
        }
        NF!=req_nf || seen[$1]++ || seen_path[$2]++ {exit 1}
        $1=="" || !valid_abs_path($2) || $3 !~ /^[a-f0-9]{64}$/ || $4 !~ /^[01]$/ || $5 !~ /^[012]$/ || $6=="" {exit 1}
        $1=="codex" || $1=="agy" {
            if (version==4 && $7!="-") exit 1
            agents++
            next
        }
        $1==helper {
            if (version<3) exit 1
            if (version==4 && $7!="700") exit 1
            next
        }
        /^skills\// {
            if (version<3) exit 1
            nparts = split($1, p, "/")
            if (nparts < 3) exit 1
            name = p[2]
            if (name !~ slug || length(name)>limit) exit 1
            rel = substr($1, length("skills/" name "/") + 1)
            if (!valid_rel_segments(rel)) exit 1
            skill_seen[name] = 1
            if (rel == "SKILL.md") {
                if (version==4 && $7!="600") exit 1
                has_doc[name]++
                docs++
                printf "%s ", name
            } else if (rel == "agents/openai.yaml") {
                if (version==4 && $7!="600") exit 1
                has_policy[name]++
            } else if (version==4 && rel ~ /^scripts\/.+/) {
                if ($7!="600" && $7!="700") exit 1
            } else if (version==4 && rel ~ /^(references|assets)\/.+/) {
                if ($7!="600") exit 1
            } else {
                exit 1
            }
            next
        }
        {
            if (!is_core[$1]) exit 1
            if (version==4) {
                if ($1=="scripts/doctor.sh") { if ($7!="700") exit 1 }
                else { if ($7!="600") exit 1 }
            }
            snapshots++
        }
        END {
            if (!agents || snapshots!=count || docs!=expected) exit 1
            for (name in skill_seen) if (has_doc[name]!=1 || has_policy[name]!=1) exit 1
        }'
}
load_interactive_helper() {
    if [[ -L $root/scripts || -L $root/scripts/interactive.sh || ! -f $root/scripts/interactive.sh ]]; then
        fail "Restore scripts/interactive.sh as a regular file in a physical scripts directory"
        exit 1
    fi
    source "$root/scripts/interactive.sh"
}
run() {
    op=$1; shift
    dry=; non_interactive=0; allow_prune=0; allow_branch_switch=0; interactive=0; show_help=0
    selection_override=0; selected_skills=; registry_changed=0; selection_cancelled=0
    branch_switched=0; installed_ver=; installed_branch=; installed_rev=; doctor_drift=0
    plan_src_paths=(); plan_src_hashes=(); plan_src_identities=(); plan_src_count=0
    unchanged_paths=(); unchanged_hashes=(); unchanged_identities=(); unchanged_count=0
    orig_meta_present=0; orig_meta_bytes=; orig_meta_identity=; orig_skills_listing=
    if [[ $op = install ]]; then
        while [[ $# -gt 0 ]]; do
            case $1 in
                --dry-run)
                    [[ -z $dry ]] || exit 2
                    dry=--dry-run ;;
                --non-interactive)
                    [[ $non_interactive = 0 ]] || exit 2
                    non_interactive=1 ;;
                --allow-prune)
                    [[ $allow_prune = 0 ]] || exit 2
                    allow_prune=1 ;;
                --allow-branch-switch)
                    [[ $allow_branch_switch = 0 ]] || exit 2
                    allow_branch_switch=1 ;;
                --help|-h)
                    [[ $show_help = 0 ]] || exit 2
                    show_help=1 ;;
                *)
                    exit 2 ;;
            esac
            shift
        done
        [[ $allow_prune = 0 || $non_interactive = 1 ]] || exit 2
        [[ $allow_branch_switch = 0 || $non_interactive = 1 ]] || exit 2
        if [[ $show_help = 1 ]]; then
            if [[ -n $dry || $non_interactive = 1 ]]; then exit 2; fi
            errors=0
            load_interactive_helper
            install_usage
            return 0
        fi
    elif [[ $# -gt 1 || ( $# = 1 && ( $1 != --dry-run || $op = doctor ) ) ]]; then
        exit 2
    else
        dry=${1:-}
    fi
    errors=0; warnings=0; passes=0
    if [[ $op = install && -z $dry && $non_interactive = 0 ]]; then
        if [[ ${AGENTKIT_FORCE_INTERACTIVE:-0} = 1 || ( -t 0 && -t 1 ) ]]; then
            interactive=1
            load_interactive_helper
        else
            fail "Interactive terminal required. Run with --non-interactive to apply config/skills.conf or --dry-run to preview"
            exit 1
        fi
    fi
    if [[ $op = doctor ]]; then
        trap 'echo "Summary: $passes passed, $warnings warnings, $errors failures"' EXIT
    fi
    n=0; seen=0; source_ok=1
    [[ ${HOME:-} = /* && $HOME != / && -d $HOME ]] || { fail "Use a non-root HOME directory"; exit 1; }
    base=$HOME/.agentkit; meta=$base/manifest.tsv; lock=$base/.lock
    codex_dir=${CODEX_HOME:-$HOME/.codex}
    [[ $codex_dir != "$HOME/.gemini" && $codex_dir != "$base"* ]] || { fail "Use a separate CODEX_HOME"; exit 1; }
    for tool in git awk shasum stat cat cmp cp mv mkdir rm rmdir mktemp chmod date cut dirname uname ls; do
        command -v "$tool" >/dev/null || fail "Install missing $tool"
    done
    [[ $(uname) = Darwin ]] || fail "Use macOS"
    [[ $errors = 0 ]] || exit 1
    pass "macOS $(uname -m), Bash $BASH_VERSION and required utilities"
    safe "$base/backups/example" && safe "$lock" && [[ ! -e $lock ]] || { fail "Inspect runtime paths and lock"; exit 1; }
    c=0; a=0
    if command -v codex >/dev/null; then c=1; pass "Codex available"; else warn "Codex missing from PATH"; fi
    if command -v agy >/dev/null; then a=1; pass "agy available"
    elif [[ ${AGENTKIT_DISABLE_BUNDLED:-0} != 1 && -x /Applications/Gemini.app/Contents/Helpers/agy ]]; then a=1; warn "Bundled agy outside PATH"
    else warn "agy unavailable"; fi
    if [[ $op != uninstall ]]; then
        if [[ -s $codex_dir/AGENTS.override.md && $c = 1 ]]; then fail "Review Codex global override"; fi
        for f in "$HOME"/.gemini/{GEMINI.md,config/{AGENTS.md,GEMINI.md,rules.json,rules/*.md,plugins/*/rules/*.md}}; do
            if [[ -f $f ]]; then warn "Review additional rules $f"; fi
        done
    fi
    load "$meta" || { fail "Inspect $meta"; exit 1; }
    raw_meta=$value; previous=$value; had=$present; installed_skills=
    orig_meta_present=$had; orig_meta_bytes=$raw_meta
    if [[ $had = 1 ]]; then
        orig_meta_identity=$(identity "$meta") || { fail "Inspect $meta"; exit 1; }
        checksum=${raw_meta%%$'\n'*}
        previous=${raw_meta#*$'\n'}
        if [[ ! $checksum =~ ^[a-f0-9]{64}$ || $checksum != "$(hash "$previous")" || $previous != *$'\n' ]] ||
            ! installed_skills=$(manifest_skills); then
            fail "Incomplete, legacy or corrupt manifest. Preserve files and recover matching manifest and originals from $base/backups"
            exit 1
        fi
        IFS=$'\t' read -r installed_ver installed_branch installed_rev _ <<< "${previous%%$'\n'*}"
        pass "Installed ${previous%%$'\n'*}"
    elif [[ $op = uninstall ]]; then
        for f in "${files[@]}" "$handoff_helper"; do
            [[ ! -e $base/$f && ! -L $base/$f ]] || { fail "Missing manifest. Recover matching state from $base/backups"; exit 1; }
        done
        for f in "$codex_dir/AGENTS.md" "$HOME/.gemini/AGENTS.md"; do
            load "$f" && [[ $value != *agentkit:* ]] || { fail "Check missing ownership manifest"; exit 1; }
        done
        echo "Nothing installed"; return
    elif [[ $op = doctor ]]; then warn "No installation manifest"; fi
    if [[ $op = install && $c$a = 00 && $had = 0 ]]; then warn "No CLI available, skipping installation"; return; fi
    if [[ $op = uninstall || $root = "$base" || ( $op = install && $c$a = 00 ) ]]; then source_ok=0
    else
        read_git_provenance --check-status || exit 1
        branch=$git_branch; rev=$git_rev
        pass "Source $branch $rev"
        if [[ $op = install && $had = 1 && $installed_branch != "$branch" ]]; then
            branch_switched=1
        fi
        for f in codex agy; do
            load "$root/$f/AGENTS.md" && [[ -n $value && $value != *agentkit:* ]] ||
                { fail "Check $f adapter. Use nonempty regular text without reserved markers"; exit 1; }
            record_plan_source "$root/$f/AGENTS.md" || exit 1
            if [[ $f = codex ]]; then codex_part=$value; else agy_part=$value; fi
        done
        shared=; index=0
        for f in "${files[@]}"; do
            load "$root/$f" && [[ -n $value ]] || { fail "Check source $f"; exit 1; }
            record_plan_source "$root/$f" || exit 1
            sources[index]=$value; index=$((index+1))
            if [[ $f = shared/* && $value = *agentkit:* ]]; then fail "Remove reserved markers from $f"; exit 1; fi
            if [[ $f = shared/* ]]; then shared+="$value"$'\n'; fi
        done
    fi
    if [[ $source_ok = 1 ]]; then
        validate_skill_root || exit 1
        orig_skills_listing=$(ls -A "$root/skills" | LC_ALL=C sort) || { fail "Inspect skills directory $root/skills"; exit 1; }
        load_registry || exit 1
        load_skill_policies || exit 1
    fi
    if [[ $interactive = 1 && $source_ok = 1 ]]; then
        prompt_skill_selection || exit 1
        if [[ $selection_cancelled = 1 ]]; then
            echo "Installation cancelled. No changes were made."
            return 0
        fi
    fi
    prepare_skills || exit 1
    manifest=; index=0
    for f in "${files[@]}"; do
        plan_file "$f" "$base/$f" 1 "${sources[index]-}"
        index=$((index+1))
    done
    helper_source=
    if [[ $source_ok = 1 ]]; then
        load "$root/$handoff_helper" && [[ $present = 1 && -n $value ]] ||
            { fail "Check source $handoff_helper"; exit 1; }
        record_plan_source "$root/$handoff_helper" || exit 1
        helper_source=$value
    fi
    plan_file "$handoff_helper" "$base/$handoff_helper" 1 "$helper_source"
    plan_file codex "$codex_dir/AGENTS.md" "$c"
    plan_file agy "$HOME/.gemini/AGENTS.md" "$a"
    plan_skills
    [[ $seen = $(printf %s "$previous" | awk 'END {print NR ? NR-1 : 0}') ]] || fail "Unknown manifest entries"
    [[ $errors = 0 ]] || exit 1
    local auth_failed=0
    if [[ $branch_switched = 1 ]]; then
        warn "Changing installed branch: $installed_branch -> $branch"
        echo "Branch transition: $installed_branch -> $branch"
        if [[ $op = install && -z $dry && $interactive = 0 && $allow_branch_switch = 0 ]]; then
            fail "Branch switch not authorized. Pass --non-interactive --allow-branch-switch to switch from $installed_branch to $branch."
            auth_failed=1
        fi
    fi
    if [[ -n $prune_candidates || $prune_resource_count -gt 0 ]]; then
        if [[ -n $prune_candidates ]]; then
            echo "Prune candidates: $prune_candidates"
        fi
        if (( prune_resource_count > 0 )); then
            echo "Prune resource candidates:"
            local pr_idx
            for ((pr_idx=0; pr_idx<prune_resource_count; pr_idx++)); do
                echo "  ${prune_resources[pr_idx]}"
            done
        fi
        echo "Pruning requires separate confirmation or --non-interactive --allow-prune."
        if [[ $op = install && -z $dry && $interactive = 0 && $allow_prune = 0 ]]; then
            fail "Pruning not authorized. No changes were made."
            auth_failed=1
        fi
    fi
    [[ $auth_failed = 0 ]] || exit 1
    if [[ $op = doctor ]]; then
        if [[ $had = 1 ]]; then pass "Manifest and managed files checked"; fi
        if [[ $had = 1 && $source_ok = 1 ]]; then
            if [[ $installed_branch != "$branch" ]]; then
                warn "Branch drift: installed $installed_branch, checkout $branch"
                doctor_drift=1
            fi
            if [[ $installed_rev != "$rev" ]]; then
                warn "Revision drift: installed $installed_rev, checkout $rev"
                doctor_drift=1
            fi
            if [[ $installed_branch = "$branch" && $installed_rev = "$rev" ]]; then
                pass "Installed branch and revision match checkout ($branch $rev)"
            fi
        fi
        if [[ $source_ok = 1 ]]; then
            for f in scripts/doctor.sh "$handoff_helper"; do
                if [[ ! -x $root/$f ]]; then
                    warn "Missing execute permission on source $root/$f"
                fi
            done
        fi
        if (( n || doctor_drift )); then warn "Run install --dry-run to review drift"; fi
        echo "Verify instruction loading manually in new sessions"; return
    fi
    if [[ $op = install && $c$a = 00 ]]; then warn "No CLI available, skipping installation"; return; fi
    value=$raw_meta; present=$had
    if [[ $op = uninstall ]]; then queue "$meta" DELETE "" "600" ""
    else
        prefix="v4"$'\t'"$branch"$'\t'"$rev"$'\t'
        if [[ $n != 0 || $previous != "$prefix"* || ${previous#*$'\n'} != "$manifest" ]]; then
            timestamp=$(date -u +%FT%TZ) && [[ -n $timestamp ]] || { fail "Cannot date manifest"; exit 1; }
            payload="$prefix$timestamp"$'\t'"$skill_count"$'\n'"$manifest"
            checksum=$(hash "$payload") || { fail "Cannot hash manifest"; exit 1; }
            queue "$meta" WRITE "$checksum"$'\n'"$payload" "600" ""
        else
            echo "UNCHANGED $meta"
        fi
        if [[ $interactive = 1 && $registry_changed = 1 ]]; then
            new_registry=$(render_registry "$selected_skills" "$orig_registry_bytes")
            new_registry=${new_registry%.}
            load "$root/config/skills.conf" && [[ $present = 1 && $value = "$orig_registry_bytes" &&
                $(identity "$root/config/skills.conf") = "$orig_registry_identity" ]] ||
                { fail "Stale plan: config/skills.conf changed during selection"; exit 1; }
            queue "$root/config/skills.conf" WRITE "$new_registry" "-" ""
        fi
    fi
    [[ $errors = 0 ]] || exit 1
    echo "$op changes: $n $dry"
    if [[ $interactive = 1 ]]; then
        if [[ $n = 0 ]]; then
            echo "No changes to apply."
            return 0
        fi
        if ! confirm_install_plan; then
            echo "Installation cancelled. No changes were made."
            return 0
        fi
        apply_changes
        if [[ $registry_changed = 1 ]]; then
            echo "Updated config/skills.conf (not committed). Review with git diff."
        fi
        return 0
    fi
    if [[ -z $dry && $n != 0 ]]; then apply_changes; fi
}
