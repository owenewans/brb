#!/bin/bash
# restores the backup into the new system. install.sh calls it, but it can be run by hand:
#
#   install/restore.sh BRB_FOLDER ROOT USER
set -euo pipefail
src=$(realpath "$1") root=$(realpath "$2") user=$3
home=$root/home/$user
data=$src/data
die() { echo "restore: $*" >&2; exit 1; }
[ -f "$src/ok" ] || die "The backup in $src has not been verified."
[ -d "$home" ] || die "$home does not exist."

echo "== home"
# unpack what moves even if its folder was left behind with the old desktop
grep -v '^#' "$data/leave" | grep . >/tmp/brb-leave
tar -C "$home" --numeric-owner --anchored --exclude-from=/tmp/brb-leave -I zstd -xpf "$data/home.tar.zst"
while IFS=$'\t' read -r from to; do
    case $from in '' | '#'*) continue ;; esac
    if [ ! -e "$home/$from" ]; then
        # the folder is in leave, so extract just that folder
        tar -C "$home" --numeric-owner -I zstd -xpf "$data/home.tar.zst" "./$from" 2>/dev/null || { echo "   $from is missing, skipping it."; continue; }
    fi
    rm -rf "${home:?}/$to"
    mkdir -p "$(dirname "$home/$to")"
    mv "$home/$from" "$home/$to"
    # remove empty folders left at the old place
    (cd "$home" && rmdir -p --ignore-fail-on-non-empty "$(dirname "$from")" 2>/dev/null || :)
    echo "   $from -> $to"
done <"$data/move"
rm -f "$home"/.mozilla/firefox/brb/{lock,.parentlock}

# folders that root created along the way
own=$(awk -F: -v u="$user" '$1 == u { print $3 ":" $4 }' "$root/etc/passwd")
[ -n "$own" ] || die "There is no user $user in $root."
find "$home" -xdev -uid 0 -exec chown -h "$own" {} +

echo "== system"
tar -C "$root" --numeric-owner -I zstd -xpf "$data/system.tar.zst" etc/ssh etc/NetworkManager/system-connections var/lib/bluetooth 2>/dev/null ||
    echo "   Some of the networks, bluetooth pairings or sshd keys were not in the backup."
# programs: /opt as is, the rest into /usr/local so it does not clash with xbps
tar -C "$root" --numeric-owner -I zstd --exclude='etc/*' --exclude='var/*' \
    --transform='s,^usr/share/man/,usr/local/share/man/,;s,^usr/,usr/local/,' -xpf "$data/system.tar.zst"
