function extract --description 'extract archive by extension'
    if test (count $argv) -lt 1
        echo "usage: extract <file>"
        return 1
    end
    set -l f $argv[1]
    if not test -f "$f"
        echo "file not found: $f"
        return 1
    end
    switch $f
        case '*.tar.bz2' '*.tbz2'
            tar xjf "$f"
        case '*.tar.gz' '*.tgz'
            tar xzf "$f"
        case '*.tar.xz' '*.txz'
            tar xJf "$f"
        case '*.tar.zst' '*.tzst'
            tar --zstd -xf "$f"
        case '*.tar'
            tar xf "$f"
        case '*.bz2'
            bunzip2 "$f"
        case '*.gz'
            gunzip "$f"
        case '*.xz'
            unxz "$f"
        case '*.zst'
            unzstd "$f"
        case '*.zip'
            unzip "$f"
        case '*.rar'
            unrar x "$f"
        case '*.7z'
            7z x "$f"
        case '*'
            echo "unsupported archive: $f"
            return 1
    end
end
