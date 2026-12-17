# your own programs and what flatpak installed
export GOPATH="$HOME/.go"
PATH="$HOME/.local/bin:$GOPATH/bin:$PATH"
export XDG_DATA_DIRS="$HOME/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
