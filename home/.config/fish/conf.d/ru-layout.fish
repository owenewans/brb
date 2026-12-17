# for commands typed in the russian layout: сдуфк -> clear, св .. -> cd ..
# goes in ~/.config/fish/conf.d/
status is-interactive; or exit

function __ru2en
    set -l ru (string split '' 'йцукенгшщзхъфывапролджэячсмитьбюЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ')
    set -l en (string split '' 'qwertyuiop[]asdfghjkl;\'zxcvbnm,.QWERTYUIOP{}ASDFGHJKL:"ZXCVBNM<>')
    for word in $argv
        set -l out
        for ch in (string split '' -- $word)
            if set -l i (contains -i -- $ch $ru)
                set -a out $en[$i]
            else
                set -a out $ch
            end
        end
        string join '' -- $out
    end
end

function fish_command_not_found
    set -l cmd (__ru2en $argv[1])
    if test "$cmd" = "$argv[1]"; or not type -q -- $cmd
        echo "fish: Unknown command: $argv[1]" >&2
        return 127
    end
    set -l args
    for a in $argv[2..]
        # leave a real file with a russian name alone
        if test -e "$a"
            set -a args $a
        else
            set -a args (__ru2en $a)
        end
    end
    set_color 666666 >&2
    echo "→ $cmd $args" >&2
    set_color normal >&2
    # anything that deletes or runs as root is not run automatically
    if contains -- $cmd rm mv dd doas sudo kill pkill
        return 127
    end
    $cmd $args
end
