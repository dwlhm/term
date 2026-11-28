# Term auto shell integration for zsh (OSC 133 + OSC 7).
if [[ -n ${TERM_ORIG_ZDOTDIR_SET+x} ]]; then
    export ZDOTDIR="$TERM_ORIG_ZDOTDIR"
    unset TERM_ORIG_ZDOTDIR TERM_ORIG_ZDOTDIR_SET
else
    unset ZDOTDIR TERM_ORIG_ZDOTDIR TERM_ORIG_ZDOTDIR_SET
fi

if [[ -r "${ZDOTDIR:-$HOME}/.zshenv" ]]; then
    builtin source "${ZDOTDIR:-$HOME}/.zshenv"
fi

if [[ -o interactive && -z ${__TERM_SHELL_INTEGRATION_LOADED+x} ]]; then
    __TERM_SHELL_INTEGRATION_LOADED=1
    __term_cmd_executed=0

    __term_osc7_cwd() {
        emulate -L zsh
        local p="$PWD" out="" i c hex
        local LC_ALL=C
        for (( i = 1; i <= ${#p}; i++ )); do
            c="${p[i]}"
            case "$c" in
                [a-zA-Z0-9._~/-]) out+="$c" ;;
                *) builtin printf -v hex '%%%02X' "'$c"; out+="$hex" ;;
            esac
        done
        builtin printf '\e]7;file://%s%s\a' "${HOST:-$(hostname 2>/dev/null)}" "$out"
    }

    __term_precmd() {
        local st=$?
        emulate -L zsh
        if (( __term_cmd_executed )); then
            builtin printf '\e]133;D;%d\a' "$st"
            __term_cmd_executed=0
        fi
        __term_osc7_cwd
        local a=$'%{\e]133;A\a%}'
        local b=$'%{\e]133;B\a%}'
        if [[ "$PS1" != *$'\e]133;A'* ]]; then
            PS1="${a}${PS1}"
        fi
        if [[ "$PS1" != *$'\e]133;B'* ]]; then
            PS1="${PS1}${b}"
        fi
    }

    __term_preexec() {
        emulate -L zsh
        __term_cmd_executed=1
        builtin printf '\e]133;C\a'
    }

    precmd_functions+=(__term_precmd)
    preexec_functions+=(__term_preexec)
fi
