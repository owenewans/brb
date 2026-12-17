if not status is-interactive; or not isatty stdin; or not isatty stdout; or test "$TERM" = dumb
    return
end

function __prompt_spacing_enter
    if not commandline --paging-mode; and not commandline --search-mode; and test -z "$(commandline -b)"
        set -g __prompt_spacing_empty
    end
    commandline -f execute
end

function __prompt_spacing_empty_line --on-event fish_prompt
    if set -q __prompt_spacing_empty
        set -e __prompt_spacing_empty
        printf '\n'
    end
end

if type -q python3
    set -g __prompt_spacing_helper (status dirname)/../prompt-spacing.py

    function __prompt_spacing_start --on-event fish_preexec
        set -g __prompt_spacing_position (command python3 -I $__prompt_spacing_helper)
    end

    function __prompt_spacing_finish --on-event fish_postexec
        if set -q __prompt_spacing_position[1]
            command python3 -I $__prompt_spacing_helper $__prompt_spacing_position
            set -e __prompt_spacing_position
        end
    end
end
