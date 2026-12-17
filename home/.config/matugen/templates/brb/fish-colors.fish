# Terminal and fish colours from the wallpaper. Made by matugen; edit the template.
# Applied once on the first prompt so it runs after inir's config.fish (which cats sequences.txt).
if status is-interactive
    function __brb_apply_term_colors --on-event fish_prompt
        functions -e __brb_apply_term_colors
        if isatty stdout; and test "$TERM" != dumb
            printf '\033]4;0;{{colors.surface_container_low.default.hex}}\007\033]4;1;{{colors.error.default.hex}}\007\033]4;2;{{colors.secondary.default.hex}}\007\033]4;3;{{colors.on_surface_variant.default.hex}}\007\033]4;4;{{colors.primary.default.hex}}\007\033]4;5;{{colors.tertiary.default.hex}}\007\033]4;6;{{colors.secondary.default.hex}}\007\033]4;7;{{colors.on_surface_variant.default.hex}}\007\033]4;8;{{colors.outline.default.hex}}\007\033]4;9;{{colors.error.default.hex}}\007\033]4;10;{{colors.on_surface.default.hex}}\007\033]4;11;{{colors.tertiary.default.hex}}\007\033]4;12;{{colors.primary.default.hex}}\007\033]4;13;{{colors.primary_container.default.hex}}\007\033]4;14;{{colors.on_surface.default.hex}}\007\033]4;15;{{colors.on_surface.default.hex}}\007\033]10;{{colors.on_surface.default.hex}}\007\033]11;{{colors.app_window_bg.default.hex}}\007\033]12;{{colors.on_surface.default.hex}}\007'
        end
        if type -q eza
            alias ls='eza --icons=always --group-directories-first'
        end
    end

    set -g fish_color_normal normal
    set -g fish_color_command '{{colors.primary.default.hex}}' --bold
    set -g fish_color_keyword '{{colors.tertiary.default.hex}}' --bold
    set -g fish_color_quote '{{colors.secondary.default.hex}}'
    set -g fish_color_redirection '{{colors.on_surface_variant.default.hex}}'
    set -g fish_color_end '{{colors.outline.default.hex}}'
    set -g fish_color_error '{{colors.error.default.hex}}'
    set -g fish_color_param '{{colors.on_surface.default.hex}}'
    set -g fish_color_option '{{colors.secondary.default.hex}}'
    set -g fish_color_valid_path --underline
    set -g fish_color_comment '{{colors.outline.default.hex}}'
    set -g fish_color_operator '{{colors.secondary.default.hex}}'
    set -g fish_color_escape '{{colors.tertiary.default.hex}}'
    set -g fish_color_autosuggestion '{{colors.outline.default.hex}}'
    set -g fish_color_cancel '{{colors.error.default.hex}}'
    set -g fish_pager_color_progress '{{colors.outline.default.hex}}'
    set -g fish_pager_color_prefix '{{colors.primary.default.hex}}' --bold --underline
    set -g fish_pager_color_completion '{{colors.on_surface.default.hex}}'
    set -g fish_pager_color_description '{{colors.outline.default.hex}}'
    set -g fish_pager_color_selected_background --background='{{colors.surface_container_highest.default.hex}}'
    set -g fish_pager_color_selected_prefix '{{colors.primary.default.hex}}' --bold
end
