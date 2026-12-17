# Your shell habits. The shell's own config.fish starts the prompt and loads its colours; this adds to it.

set -gx GOPATH "$HOME/.go"
fish_add_path -gP --path "$GOPATH/bin"
for p in ~/.local/bin ~/.bun/bin ~/.cargo/bin
    test -d $p; and fish_add_path -g $p
end
set -gx EDITOR vim
set -gx VISUAL vim
set -gx PAGER "less -FRX"

# Colours by name, so they follow the terminal's palette, which follows the wallpaper
set -gx LESS_TERMCAP_mb (printf '\e[1;35m')
set -gx LESS_TERMCAP_md (printf '\e[1;34m')
set -gx LESS_TERMCAP_me (printf '\e[0m')
set -gx LESS_TERMCAP_se (printf '\e[0m')
set -gx LESS_TERMCAP_so (printf '\e[1;30;45m')
set -gx LESS_TERMCAP_ue (printf '\e[0m')
set -gx LESS_TERMCAP_us (printf '\e[4;36m')
set -gx GROFF_NO_SGR 1
set -gx GREP_COLORS 'ms=01;35:mc=01;35:sl=:cx=:fn=34:ln=36:bn=32:se=90'
set -gx GCC_COLORS 'error=01;31:warning=01;33:note=01;36:caret=01;32:locus=01:quote=01'
set -gx FZF_DEFAULT_OPTS '--color=16,bg+:8,hl:6,hl+:6,pointer:4,marker:2,prompt:4,info:8,border:8'

if status is-interactive
    set -g fish_greeting

    set -g fish_color_normal normal
    set -g fish_color_command blue --bold
    set -g fish_color_keyword magenta --bold
    set -g fish_color_quote green
    set -g fish_color_redirection cyan
    set -g fish_color_end blue
    set -g fish_color_error red
    set -g fish_color_param normal
    set -g fish_color_option yellow
    set -g fish_color_valid_path --underline
    set -g fish_color_comment brblack
    set -g fish_color_operator blue
    set -g fish_color_escape yellow
    set -g fish_color_autosuggestion brblack
    set -g fish_color_cancel red
    set -g fish_pager_color_progress blue
    set -g fish_pager_color_prefix blue --bold --underline
    set -g fish_pager_color_completion normal
    set -g fish_pager_color_description brblack
    set -g fish_pager_color_selected_background --background=brblack
    set -g fish_pager_color_selected_prefix cyan --bold

    if type -q eza
        alias ls='eza --icons=always --group-directories-first'
        alias ll='eza -lh --icons=always --group-directories-first --git'
        alias la='eza -lah --icons=always --group-directories-first --git'
        alias lt='eza --tree --level=2 --icons=always --group-directories-first'
    else
        alias ls='ls --color=auto --group-directories-first'
        alias ll='ls -lh --color=auto --group-directories-first'
        alias la='ls -lah --color=auto --group-directories-first'
    end
    alias grep='grep --color=auto'
    alias diff='diff --color=auto'
    alias ip='ip -c'
    alias df='df -h'
    alias free='free -h'
    alias md='mkdir -p'
    alias c='clear'
    alias v='vim'

    abbr -a .. 'cd ..'
    abbr -a ... 'cd ../..'
    abbr -a .... 'cd ../../..'

    abbr -a g git
    abbr -a gs 'git status -sb'
    abbr -a gst 'git status'
    abbr -a ga 'git add'
    abbr -a gc 'git commit'
    abbr -a gd 'git diff'
    abbr -a gl 'git log --oneline --graph --decorate -n 20'
    abbr -a gp 'git push'
    abbr -a gpl 'git pull'
    abbr -a gsw 'git switch'
    abbr -a gco 'git checkout'

    alias doas='doas '
    abbr -a xi 'doas xbps-install -S'
    abbr -a xr 'doas xbps-remove -Ro'
    abbr -a xu 'brb up'
    abbr -a xq 'xbps-query -Rs'
end
