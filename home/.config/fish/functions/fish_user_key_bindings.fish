function fish_user_key_bindings
    if functions -q __prompt_spacing_enter
        for key in enter ctrl-j ctrl-m
            bind $key __prompt_spacing_enter
        end
    end

    # Ctrl+Backspace to delete previous word
    bind ctrl-backspace backward-kill-word
    bind \ch backward-kill-word

    # Ctrl+Delete to delete next word
    bind ctrl-delete kill-word

    # Ctrl+Z to foreground paused job
    bind ctrl-z 'fg 2>/dev/null; commandline -f repaint'
end
