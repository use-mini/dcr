# bash completion for dcr

# Reads "name<TAB>description" lines from stdin and fills COMPREPLY with the
# ones whose name starts with $1. Bash has no notion of descriptions, so when
# several candidates are listed each one is rendered as "name  -- description"
# and padded to the terminal width, which forces one candidate per line. Names
# never share a prefix that reaches into the description, so what bash inserts
# on the command line is still only the name.
_dcr_reply() {
    local cur=$1 name desc line i width=0
    local -a names=() descs=()
    while IFS=$'\t' read -r name desc; do
        [[ $name == "$cur"* ]] || continue
        names+=("$name")
        descs+=("$desc")
        (( ${#name} > width )) && width=${#name}
    done

    # A single match is inserted as is; menu-complete (COMP_TYPE 37) inserts
    # each candidate in turn, so it must get bare names as well.
    if (( ${#names[@]} <= 1 || ${COMP_TYPE:-9} == 37 )); then
        COMPREPLY=("${names[@]}")
        return
    fi

    local cols=$(( ${COLUMNS:-80} - 1 ))
    for i in "${!names[@]}"; do
        printf -v line '%-*s  -- %s' "$width" "${names[i]}" "${descs[i]}"
        printf -v line '%-*s' "$cols" "$line"
        COMPREPLY+=("$line")
    done
}

# Prints the commands reachable from the current directory as
# "name<TAB>command" lines. Extra arguments (the --config override, if any)
# are passed through to dcr.
_dcr_commands() {
    "$@" list 2>/dev/null
}

_dcr() {
    local cur=${COMP_WORDS[COMP_CWORD]}
    local -a dcr=("${COMP_WORDS[0]}")
    local i=1 flag='' sub=''
    COMPREPLY=()

    # Skip the global flags to find the subcommand.
    while (( i < COMP_CWORD )); do
        case ${COMP_WORDS[i]} in
            --config)
                flag=--config
                (( i + 1 < COMP_CWORD )) && dcr+=(--config "${COMP_WORDS[i + 1]/#\~/$HOME}")
                (( i += 2 ))
                ;;
            *)
                sub=${COMP_WORDS[i]}
                break
                ;;
        esac
    done

    # The current word is the value of a global flag.
    if (( i > COMP_CWORD )); then
        compopt -o filenames
        COMPREPLY=($(compgen -f -- "$cur"))
        return
    fi

    case $sub in
        '')
            if [[ $cur == -* ]]; then
                _dcr_reply "$cur" <<'EOF'
--config	use another config file
EOF
                return
            fi
            _dcr_reply "$cur" < <(
                printf '%s\t%s\n' \
                    add 'add a command' \
                    list 'list commands' \
                    rm 'remove a command'
                _dcr_commands "${dcr[@]}"
            )
            ;;
        rm)
            (( COMP_CWORD == i + 1 )) && _dcr_reply "$cur" < <(_dcr_commands "${dcr[@]}")
            ;;
        list)
            (( COMP_CWORD == i + 1 )) && COMPREPLY=($(compgen -W '-a' -- "$cur"))
            ;;
        add)
            # Words after "add": an optional leading -r, the name, then the command.
            local name_at=$(( i + 1 ))
            [[ ${COMP_WORDS[name_at]} == -r ]] && (( name_at++ ))
            if (( COMP_CWORD == i + 1 )); then
                [[ $cur == -* ]] && COMPREPLY=($(compgen -W '-r' -- "$cur"))
            elif (( COMP_CWORD == name_at + 1 )); then
                COMPREPLY=($(compgen -c -- "$cur"))
            elif (( COMP_CWORD > name_at + 1 )); then
                compopt -o default
            fi
            ;;
        completions)
            (( COMP_CWORD == i + 1 )) && COMPREPLY=($(compgen -W 'bash' -- "$cur"))
            ;;
        *)
            # Extra arguments for a registered command.
            compopt -o default
            ;;
    esac
}
