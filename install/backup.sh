#!/bin/bash
# copies everything needed for the move to an external disk: the package kit,
# home and parts of /etc. then reads the archives back from the disk and checks
# them. does not change the system.
#
#   install/backup.sh /run/media/you/disk        -f: don't check what is running
#
# what we skip: install/skip. what we back up but don't restore: install/leave.
set -euo pipefail
force=
[ "${1:-}" != -f ] || { force=1; shift; }
repo=$(cd "$(dirname "$0")/.." && pwd)
target=${1:?where to? install/backup.sh FOLDER_ON_EXTERNAL_DISK}
kit=${KIT:-$HOME/.cache/brb/kit}
die() { echo "backup: $*" >&2; exit 1; }

[ -d "$target" ] || die "There is no folder $target."
[ -f "$kit/sums" ] || die "Run install/kit.sh first, or there will be nothing to install."
[ "$(stat -c %d "$target")" != "$(stat -c %d /)" ] || die "$target is on the system disk, and the install will wipe it."
[ "$(stat -c %d "$target")" != "$(stat -c %d "$HOME")" ] || die "$target is on the same disk as your home."
case $(stat -f -c %T "$target") in
msdos | vfat) die "The disk is fat32, which cannot hold files over 4 GB. Use exfat, ext4, xfs, btrfs or ntfs." ;;
esac

# the databases of firefox, telegram and the rest must be copied while closed
if [ -z "$force" ]; then
    busy=$(for p in firefox vesktop freshgram Telegram zed zed-editor steam obs prismlauncher obsidian afkd bb-server; do
        pgrep -u "$(id -u)" -x "$p" >/dev/null && echo "$p"; done || :)
    [ -z "$busy" ] || die "Close these first: $(echo $busy). A copy of an open database may be corrupt. Use -f to go ahead anyway."
fi

need=$(cd "$HOME" && du -sk --exclude-from="$repo/install/skip" . 2>/dev/null | cut -f1 || :)
need=$((need + $(du -sk "$kit" | cut -f1) + 2000000))
free=$(df -k --output=avail "$target" | tail -n 1)
[ "$free" -gt "$need" ] || die "This needs up to $((need / 1048576)) GB, but only $((free / 1048576)) GB is free."

out=$target/brb
rm -f "$out/ok"     # until it is checked, the installer will not accept it
mkdir -p "$out/data"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "== package kit"
rsync -rt --delete --info=progress2 "$kit/" "$out/kit/"

# pack NAME tar-args: writes the archive and a hash of what went to the disk
pack() {
    local name=$1; shift
    echo "== $name"
    set +e
    "$@" 2>"$tmp/$name.err" | tee >(sha256sum | sed "s/-/$name.tar.zst/" >"$tmp/$name.sum") >"$out/data/$name.tar.zst.part"
    local code=("${PIPESTATUS[@]}")
    set -e
    while [ ! -s "$tmp/$name.sum" ]; do sleep 0.1; done   # sha256sum finishes writing after tee
    grep -v 'socket ignored' "$tmp/$name.err" >"$tmp/$name.bad" || :
    # tar exit 1: a file changed while being read or went away. 2: something couldn't be read
    if [ "${code[0]}" -gt 1 ] || [ "${code[1]}" != 0 ]; then
        cat "$tmp/$name.bad" >&2
        die "Could not write $name."
    fi
    [ ! -s "$tmp/$name.bad" ] || { echo "   changed while being copied:"; head -n 20 "$tmp/$name.bad"; }
    mv "$out/data/$name.tar.zst.part" "$out/data/$name.tar.zst"
}

cp "$repo"/install/{leave,move} "$out/data/"
pack home tar -C "$HOME" --numeric-owner --sparse -I 'zstd -3 -T0' --anchored --exclude-from="$repo/install/skip" -cf - .

# from the system: networks, sshd keys, bluetooth pairings and the programs in install/carry
{
    for f in /etc/NetworkManager/system-connections /var/lib/bluetooth /var/spool/cron; do
        ! doas test -e "$f" || echo "$f"
    done
    ls /etc/ssh/ssh_host_*
    while read -r p; do
        case $p in '' | '#'*) continue ;; esac
        pacman -Qlq "$p" | grep -v '/$' || echo "backup: $p is not installed, skipping it." >&2
    done <"$repo/install/carry"
} | sed 's,^/,,' >"$tmp/files"
pack system doas tar -C / --numeric-owner -I 'zstd -3 -T0' -T "$tmp/files" -cf -

flatpak list --app --columns=application 2>/dev/null | sort -u >"$out/data/flatpak" || :

echo "== checking against the disk"
sync
for name in home system; do
    # bypass the cache, or we would check memory instead of the disk
    dd if="$out/data/$name.tar.zst" iflag=nocache bs=4M status=none of=/dev/null count=0
    (cd "$out/data" && sha256sum -c --quiet "$tmp/$name.sum") || die "$name read back differently from how it was written. This disk cannot be trusted."
done
(cd "$out/kit" && sha256sum -c --quiet sums) || die "The package kit read back with errors."

# did every file from home make it into the archive
tar -C "$HOME" --anchored --exclude-from="$repo/install/skip" -cvf /dev/null . 2>/dev/null | sort >"$tmp/want" || :
zstd -dc "$out/data/home.tar.zst" | tar -tf - | sort >"$tmp/have"
lost=$(comm -23 "$tmp/want" "$tmp/have" | wc -l)
if [ "$lost" -gt 0 ]; then
    comm -23 "$tmp/want" "$tmp/have" | head -n 20
    echo "   The files above are not in the archive ($lost). That is fine if they were only just created."
fi

cat "$tmp"/{home,system}.sum >"$out/data/sums"
printf 'host=%s\nuser=%s\nuid=%s\ndate=%s\nfiles=%s\n' "$(cat /etc/hostname)" "$USER" "$(id -u)" "$(date +%F_%T)" "$(wc -l <"$tmp/have")" >"$out/ok.new"
mv "$out/ok.new" "$out/ok"
sync
echo "Done: $out, $(du -sh "$out" | cut -f1), $(wc -l <"$tmp/have") files from home."
