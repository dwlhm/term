# Term auto shell integration for bash (OSC 133 + OSC 7).
# Term runs this file through --init-file, or on Linux through --posix and
# ENV so that bash itself reads no startup file (holder_shell.odin
# Bash_Start). Then it reads the files bash would have read.
__term_posix_start=
if [ -n "${TERM_BASH_POSIX_START+x}" ]; then
    __term_posix_start=1
    if [ -n "${TERM_ORIG_ENV_SET+x}" ]; then
        export ENV="$TERM_ORIG_ENV"
    else
        unset ENV
    fi
    unset TERM_BASH_POSIX_START TERM_ORIG_ENV TERM_ORIG_ENV_SET
    set +o posix
    # Leaving posix mode keeps inherit_errexit on (bash-5.2 general.c
    # posix_initialize); bash before 4.4 has no such option.
    shopt -u inherit_errexit 2>/dev/null
    for __term_v in ${TERM_BASH_RESET-}; do
        case "$__term_v" in
            HISTFILE) HISTFILE=~/.bash_history ;;
            MAILCHECK) MAILCHECK=60 ;;
        esac
    done
    unset __term_v TERM_BASH_RESET
fi
# A block of its own: bash parses a whole compound command before running
# it, and this one must be parsed outside posix mode.
if [ -n "$__term_posix_start" ]; then
    # Exported functions whose names are not identifiers, which posix mode
    # would not import (holder_shell.odin shell_finish_env). A bash outside
    # posix mode imports each one, so only a function definition is
    # accepted, and prints it back for this shell.
    __term_i=0
    while [ "$__term_i" -lt "${TERM_BASH_FN_COUNT:-0}" ]; do
        __term_n="TERM_BASH_FN_$__term_i"
        __term_b="TERM_BASH_FB_$__term_i"
        __term_def="$(env BASH_ENV= "BASH_FUNC_${!__term_n}%%=${!__term_b}" \
            "$BASH" --norc --noprofile -c 'declare -f -- "$1"' _ "${!__term_n}" 2>/dev/null)"
        if [ -n "$__term_def" ]; then
            eval "$__term_def" && export -f -- "${!__term_n}"
        else
            printf "bash: error importing function definition for \`%s'\n" "${!__term_n}" >&2
        fi
        unset "$__term_n" "$__term_b"
        __term_i=$((__term_i + 1))
    done
    unset __term_i __term_n __term_b __term_def TERM_BASH_FN_COUNT
fi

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
    # Under --init-file bash already read its SYS_BASHRC, if it has one.
    # Posix mode skipped it: stand in for it, as distributions that ship
    # /etc/bash.bashrc build bash with it (Debian deb-bash-config.diff).
    if [ -n "$__term_posix_start" ] && [ -r /etc/bash.bashrc ]; then
        source /etc/bash.bashrc
    fi
    [ -r "$HOME/.bashrc" ] && source "$HOME/.bashrc"
fi
unset __term_posix_start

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
    else
        # Drop trailing blanks and separators: "cmd; " + ";" would leave an
        # empty command between two separators, which bash rejects.
        __term_pc="${PROMPT_COMMAND:-}"
        while [[ "$__term_pc" == *[[:space:]] || "$__term_pc" == *';' ]]; do
            __term_pc="${__term_pc%?}"
        done
        if [ -n "$__term_pc" ]; then
            PROMPT_COMMAND="__term_precmd_start;${__term_pc};__term_precmd_end"
        else
            PROMPT_COMMAND="__term_precmd_start;__term_precmd_end"
        fi
        unset __term_pc
        # The wrapped value names functions that only this shell defines;
        # a child bash that inherits it fails on every prompt.
        export -n PROMPT_COMMAND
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
