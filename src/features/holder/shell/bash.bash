# Term auto shell integration for bash (OSC 133 + OSC 7).
if [ -n "${TERM_SHELL_BASH_LOGIN+x}" ]; then
    unset TERM_SHELL_BASH_LOGIN
    [ -r /etc/profile ] && source /etc/profile
    if [ -r "$HOME/.bash_profile" ]; then
        source "$HOME/.bash_profile"
    elif [ -r "$HOME/.bash_login" ]; then
        source "$HOME/.bash_login"
    elif [ -r "$HOME/.profile" ]; then
        source "$HOME/.profile"
    fi
else
    [ -r /etc/bash.bashrc ] && source /etc/bash.bashrc
    [ -r "$HOME/.bashrc" ] && source "$HOME/.bashrc"
fi

if [[ $- == *i* && -z "${__TERM_SHELL_INTEGRATION_LOADED+x}" ]]; then
    __TERM_SHELL_INTEGRATION_LOADED=1
    __term_cmd_executed=0
    __term_at_prompt=0

    __term_osc7_cwd() {
        local p="$PWD" out="" i c hex
        local LC_ALL=C
        for (( i = 0; i < ${#p}; i++ )); do
            c="${p:i:1}"
            case "$c" in
                [a-zA-Z0-9._~/-]) out+="$c" ;;
                *) printf -v hex '%%%02X' "'$c"; out+="$hex" ;;
            esac
        done
        printf '\e]7;file://%s%s\a' "${HOSTNAME:-$(hostname 2>/dev/null)}" "$out"
    }

    __term_precmd_start() {
        local st=$?
        __term_at_prompt=0
        if [ "${__term_cmd_executed:-0}" = "1" ]; then
            printf '\e]133;D;%d\a' "$st"
            __term_cmd_executed=0
        fi
        return "$st"
    }

    __term_precmd_end() {
        __term_osc7_cwd
        local a b
        if [[ -o emacs || -o vi ]]; then
            a='\['$'\e]133;A\a''\]'
            b='\['$'\e]133;B\a''\]'
        else
            a=$'\e]133;A\a'
            b=$'\e]133;B\a'
        fi
        if [[ "$PS1" != *$'\e]133;A'* ]]; then
            PS1="${a}${PS1}"
        fi
        if [[ "$PS1" != *$'\e]133;B'* ]]; then
            PS1="${PS1}${b}"
        fi
        __term_at_prompt=1
    }

    __term_debug_trap() {
        [ "${__term_at_prompt:-0}" = "1" ] || return
        case "$BASH_COMMAND" in
            __term_precmd_start*|__term_precmd_end*) return ;;
        esac
        __term_at_prompt=0
        __term_cmd_executed=1
        printf '\e]133;C\a'
    }

    if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
        PROMPT_COMMAND=(__term_precmd_start "${PROMPT_COMMAND[@]}" __term_precmd_end)
    elif [ -n "${PROMPT_COMMAND:-}" ]; then
        PROMPT_COMMAND="__term_precmd_start;${PROMPT_COMMAND%;};__term_precmd_end"
    else
        PROMPT_COMMAND="__term_precmd_start;__term_precmd_end"
    fi

    __term_existing_debug="$(trap -p DEBUG)"
    if [ -n "$__term_existing_debug" ]; then
        __term_existing_debug="${__term_existing_debug#trap -- \'}"
        __term_existing_debug="${__term_existing_debug%\' DEBUG}"
        trap "__term_debug_trap; $__term_existing_debug" DEBUG
    else
        trap '__term_debug_trap' DEBUG
    fi
    unset __term_existing_debug
fi
