# Term auto shell integration for fish (OSC 133 + OSC 7).
if set -q TERM_ORIG_XDG_DATA_DIRS_SET
    set -gx XDG_DATA_DIRS "$TERM_ORIG_XDG_DATA_DIRS"
    set -e TERM_ORIG_XDG_DATA_DIRS TERM_ORIG_XDG_DATA_DIRS_SET
else
    set -e XDG_DATA_DIRS TERM_ORIG_XDG_DATA_DIRS TERM_ORIG_XDG_DATA_DIRS_SET
end

if status is-interactive; and not set -q __TERM_SHELL_INTEGRATION_LOADED
    set -g __TERM_SHELL_INTEGRATION_LOADED 1
    set -g __term_cmd_executed 0

    function __term_set_status
        return $argv[1]
    end

    function __term_osc7_cwd
        set -l host (hostname 2>/dev/null)
        set -l encoded (string escape --style=url -- "$PWD" | string replace -a '%2F' '/')
        printf '\e]7;file://%s%s\a' "$host" "$encoded"
    end

    function __term_postexec --on-event fish_postexec
        set -l st $status
        if test "$__term_cmd_executed" = 1
            printf '\e]133;D;%d\a' "$st"
            set -g __term_cmd_executed 0
        end
    end

    function __term_preexec --on-event fish_preexec
        set -g __term_cmd_executed 1
        printf '\e]133;C\a'
    end

    function __term_on_pwd --on-variable PWD
        __term_osc7_cwd
    end

    function __term_prompt --on-event fish_prompt
        __term_osc7_cwd
        if not functions -q __term_orig_fish_prompt; and functions -q fish_prompt
            functions --copy fish_prompt __term_orig_fish_prompt
            function fish_prompt
                set -l __term_st $status
                printf '\e]133;A\a'
                __term_set_status $__term_st
                __term_orig_fish_prompt
                printf '\e]133;B\a'
            end
        end
    end
end
