# Bash 3.2 interactive installer helpers. Used only from a source checkout.

install_usage() {
    cat <<'EOF'
Usage: ./install.sh [OPTIONS]

Install or update AgentKit instructions, helper scripts, and shared skills.

Options:
  --dry-run              Preview planned changes using current config/skills.conf without modifying files.
  --non-interactive      Apply changes using current config/skills.conf without prompting.
  --allow-branch-switch  With --non-interactive, authorize changing the installed branch.
  --allow-prune          With --non-interactive, authorize removal of verified skills absent from both registry and checkout.
  --help, -h             Show this help message and exit.

Default behavior:
  When run in an interactive terminal without --dry-run or --non-interactive,
  ./install.sh discovers skills in skills/, lets you select or deselect them,
  shows the installation plan, asks for confirmation (default: No), applies
  changes, and persists any selection updates back to config/skills.conf.

  Without an interactive terminal, ./install.sh exits with status 1 unless
  --non-interactive or --dry-run is provided.
EOF
}

skill_description() {
    printf %s "$1" | awk '
        NR==1 {next}
        done {next}
        /^---$/ {done=1; next}
        /^description: +/ {
            sub(/^description: +/, "")
            sub(/[[:space:]]+$/, "")
            if ((substr($0, 1, 1)=="\"" && substr($0, length($0), 1)=="\"") ||
                (substr($0, 1, 1)=="\047" && substr($0, length($0), 1)=="\047")) {
                $0 = substr($0, 2, length($0)-2)
            }
            print
            done=1
        }'
}

same_skill_set() {
    local a=$1 b=$2 item
    for item in $a; do
        [[ " $b " = *" $item "* ]] || return 1
    done
    for item in $b; do
        [[ " $a " = *" $item "* ]] || return 1
    done
    return 0
}

validate_rendered_registry() {
    local rendered=$1 expected=$2 name parsed=
    while IFS= read -r name; do
        name=${name%$'\r'}
        [[ $name =~ ^[[:space:]]*(#.*)?$ ]] && continue
        if [[ ! $name =~ $skill_pattern || ${#name} -gt $skill_limit || " $parsed " = *" $name "* ]]; then
            return 1
        fi
        parsed="${parsed:+$parsed }$name"
    done <<< "$rendered"
    same_skill_set "$parsed" "$expected"
}

render_registry() {
    local skills=$1 original=${2-} eol=$'\n' line trimmed emitted= out= item added= rest has_nl
    if [[ $original = *$'\r\n'* ]]; then
        eol=$'\r\n'
    fi
    if [[ -n $original ]]; then
        rest=$original
        while [[ -n $rest ]]; do
            if [[ $rest = *$'\n'* ]]; then
                line=${rest%%$'\n'*}
                rest=${rest#*$'\n'}
                has_nl=1
            else
                line=$rest
                rest=
                has_nl=0
            fi
            trimmed=${line%$'\r'}
            if [[ $trimmed =~ ^[[:space:]]*(#.*)?$ ]]; then
                out+="$line"
                if [[ $has_nl = 1 ]]; then out+=$'\n'; fi
            elif [[ " $skills " = *" $trimmed "* ]]; then
                out+="$line"
                if [[ $has_nl = 1 ]]; then out+=$'\n'; fi
                emitted="${emitted:+$emitted }$trimmed"
            fi
        done
    fi
    for item in $skills; do
        if [[ " $emitted " != *" $item "* ]]; then
            added="${added:+$added }$item"
        fi
    done
    if [[ -n $added ]]; then
        added=$(sort_words "$added") || return 1
        if [[ -n $out && $out != *$'\n' ]]; then
            out+="$eol"
        fi
        for item in $added; do
            out+="$item$eol"
        done
    elif [[ -z $out ]]; then
        out="# One skill directory name per line. No skills enabled by default.$eol"
    fi
    validate_rendered_registry "$out" "$skills" || return 1
    printf '%s.' "$out"
}

discover_skills() {
    local entry name desc
    avail_names=()
    avail_descs=()
    avail_selected=()
    avail_count=0
    for entry in "$root"/skills/*; do
        [[ -e $entry || -L $entry ]] || continue
        if [[ -L $entry ]]; then
            warn "Skipping symlinked skill entry $entry"
            continue
        fi
        [[ -d $entry ]] || continue
        name=${entry##*/}
        if [[ ! $name =~ $skill_pattern || ${#name} -gt $skill_limit ]]; then
            warn "Skipping invalid skill directory skills/$name"
            continue
        fi
        if ! load_skill_source "$name"; then
            warn "Skipping invalid skill skills/$name"
            continue
        fi
        desc=$(skill_description "$value")
        avail_names[avail_count]=$name
        avail_descs[avail_count]=$desc
        if [[ " $registry_skills " = *" $name "* ]]; then
            avail_selected[avail_count]=1
        else
            avail_selected[avail_count]=0
        fi
        avail_count=$((avail_count+1))
    done
    # Only an absent, unregistered installed skill can proceed to prune review.
    for name in $registry_skills $installed_skills; do
        if [[ " $registry_skills " != *" $name "* &&
              ! -e $root/skills/$name && ! -L $root/skills/$name ]]; then
            continue
        fi
        local found=0 idx
        for ((idx=0; idx<avail_count; idx++)); do
            if [[ ${avail_names[idx]} = "$name" ]]; then
                found=1
                break
            fi
        done
        if [[ $found = 0 ]]; then
            fail "Check skills/$name/SKILL.md name, description and body"
            return 1
        fi
    done
    return 0
}

print_skill_menu() {
    local manifest_summary cli_summary unavailable= idx name mark tag
    if [[ $had = 0 ]]; then
        manifest_summary="none (fresh install)"
    else
        local header=${previous%%$'\n'*}
        local ver=${header%%$'\t'*}
        local count_installed=0
        for name in $installed_skills; do count_installed=$((count_installed+1)); done
        if [[ $ver = v2 ]]; then
            manifest_summary="v2 (upgrade to v4)"
        elif [[ $ver = v3 ]]; then
            manifest_summary="v3 ($count_installed installed skills; upgrade to v4)"
        else
            manifest_summary="$ver ($count_installed installed skills)"
        fi
    fi
    cli_summary=
    if [[ $c = 1 ]]; then cli_summary=codex; fi
    if [[ $a = 1 ]]; then
        if [[ -n $cli_summary ]]; then cli_summary+=", agy"; else cli_summary=agy; fi
    fi
    if [[ ${l:-0} = 1 ]]; then
        if [[ -n $cli_summary ]]; then cli_summary+=", claude"; else cli_summary=claude; fi
    fi
    if [[ -z $cli_summary ]]; then cli_summary=none; fi

    printf '\nAgentKit Installer\n'
    printf -- '-----------------------------\n\n'
    printf 'Branch: %s\n' "$branch"
    if [[ ${branch_switched:-0} = 1 ]]; then
        printf 'Installed branch: %s -> proposed: %s\n' "$installed_branch" "$branch"
    fi
    printf 'Installed manifest: %s\n' "$manifest_summary"
    printf 'Active CLIs: %s\n\n' "$cli_summary"

    for name in $installed_skills; do
        local in_avail=0
        for ((idx=0; idx<avail_count; idx++)); do
            if [[ ${avail_names[idx]} = "$name" ]]; then
                in_avail=1
                break
            fi
        done
        if [[ $in_avail = 0 ]]; then
            unavailable="${unavailable:+$unavailable }$name"
        fi
    done
    if [[ -n $unavailable ]]; then
        printf 'Installed skills unavailable for selection (review required): %s\n\n' "$unavailable"
    fi

    printf 'Available Skills:\n\n'
    for ((idx=0; idx<avail_count; idx++)); do
        name=${avail_names[idx]}
        if [[ ${avail_selected[idx]} = 1 ]]; then mark=x; else mark=' '; fi
        tag=
        if [[ " $installed_skills " = *" $name "* ]]; then
            if [[ ${avail_selected[idx]} = 1 ]]; then tag=' (installed)'
            else tag=' (installed -> will remove)'; fi
        elif [[ ${avail_selected[idx]} = 1 ]]; then
            tag=' (will install)'
        fi
        printf '  [%s] %d. %s%s\n' "$mark" "$((idx+1))" "$name" "$tag"
        printf '         %s\n\n' "${avail_descs[idx]}"
    done

    printf 'Enter numbers to toggle (e.g. 1 or 1 2):\n'
    printf '  [a] Select all\n'
    printf '  [n] Deselect all\n'
    printf '  [c] Continue\n'
    printf '  [q] Cancel\n\n'
}

prompt_skill_selection() {
    local input normalized token idx valid_tokens=()
    selected_skills=
    selection_cancelled=0
    registry_changed=0

    discover_skills || return 1

    if [[ $avail_count = 0 ]]; then
        printf '\nAgentKit Installer\n'
        printf -- '-----------------------------\n\n'
        printf 'Branch: %s\n' "$branch"
        printf 'No selectable skills found in skills/.\n\n'
        selection_override=1
        if ! same_skill_set "$selected_skills" "$registry_skills"; then
            registry_changed=1
        fi
        return 0
    fi

    while :; do
        print_skill_menu
        printf 'Selection: '
        if ! IFS= read -r input; then
            printf '\n'
            selection_cancelled=1
            return 0
        fi
        input=${input%$'\r'}
        # Trim leading and trailing whitespace.
        input=$(printf %s "$input" | awk '{gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print}')
        case $input in
            [aA])
                for ((idx=0; idx<avail_count; idx++)); do avail_selected[idx]=1; done
                continue
                ;;
            [nN])
                for ((idx=0; idx<avail_count; idx++)); do avail_selected[idx]=0; done
                continue
                ;;
            [cC])
                break
                ;;
            [qQ])
                selection_cancelled=1
                return 0
                ;;
            '')
                printf 'Invalid selection. Enter numbers 1..%d, a, n, c, or q.\n' "$avail_count"
                continue
                ;;
        esac

        normalized=${input//,/ }
        if [[ $normalized = *[!0-9[:blank:]]* ]]; then
            printf 'Invalid selection. Enter numbers 1..%d, a, n, c, or q.\n' "$avail_count"
            continue
        fi
        valid_tokens=()
        local bad_input=0
        for token in $normalized; do
            # Bound the digit count before Bash interprets user input as an integer.
            if [[ ! $token =~ ^[1-9][0-9]*$ || ${#token} -gt ${#avail_count} ]] ||
                (( token > avail_count )); then
                bad_input=1
                break
            fi
            valid_tokens[${#valid_tokens[@]}]=$token
        done
        if [[ $bad_input = 1 || ${#valid_tokens[@]} = 0 ]]; then
            printf 'Invalid selection "%s". Enter numbers 1..%d, a, n, c, or q.\n' "$input" "$avail_count"
            continue
        fi
        for token in "${valid_tokens[@]}"; do
            idx=$((token-1))
            if [[ ${avail_selected[idx]} = 1 ]]; then
                avail_selected[idx]=0
            else
                avail_selected[idx]=1
            fi
        done
    done

    for ((idx=0; idx<avail_count; idx++)); do
        if [[ ${avail_selected[idx]} = 1 ]]; then
            selected_skills="${selected_skills:+$selected_skills }${avail_names[idx]}"
        fi
    done
    selection_override=1
    if ! same_skill_set "$selected_skills" "$registry_skills"; then
        registry_changed=1
    fi
    return 0
}

confirm_install_plan() {
    printf '\nInstallation Plan Summary\n'
    printf -- '-----------------------------\n'
    printf 'Planned file changes: %d\n' "$n"
    if [[ ${branch_switched:-0} = 1 ]]; then
        printf 'Installed branch: %s\n' "$installed_branch"
        printf 'Proposed branch: %s\n' "$branch"
    fi
    if [[ -n ${skills_to_install:-} ]]; then
        printf 'Skills to install: %s\n' "$skills_to_install"
    fi
    if [[ -n ${skills_to_remove:-} ]]; then
        printf 'Skills to remove: %s\n' "$skills_to_remove"
    fi
    if [[ ${registry_changed:-0} = 1 ]]; then
        printf 'Skill registry: config/skills.conf will be updated\n'
    fi
    if [[ ${branch_switched:-0} = 1 ]]; then
        confirm_yes "Switch installed branch from $installed_branch to $branch?" || return 1
    fi
    if [[ -n ${prune_candidates:-} || ${prune_resource_count:-0} -gt 0 ]]; then
        if [[ -n ${prune_candidates:-} ]]; then
            printf 'Installed skills absent from this checkout: %s\n' "$prune_candidates"
        fi
        if (( ${prune_resource_count:-0} > 0 )); then
            printf 'Previously managed bundle resources missing from checkout:\n'
            local pr_idx
            for ((pr_idx=0; pr_idx<prune_resource_count; pr_idx++)); do
                printf '  %s\n' "${prune_resources[pr_idx]}"
            done
        fi
        if [[ -n ${prune_candidates:-} && ${prune_resource_count:-0} -gt 0 ]]; then
            confirm_yes 'Prune these managed skills and resources?' || return 1
        elif [[ -n ${prune_candidates:-} ]]; then
            confirm_yes 'Prune these managed skills?' || return 1
        else
            confirm_yes 'Prune these managed resources?' || return 1
        fi
    fi
    confirm_yes 'Apply these changes?'
}

confirm_yes() {
    local answer
    printf '\n%s [y/N]: ' "$1"
    if ! IFS= read -r answer; then
        printf '\n'
        return 1
    fi
    answer=${answer%$'\r'}
    answer=$(printf %s "$answer" | awk '{gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print}')
    case $answer in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}
