#!/bin/sh
# brb.iso: the Void live system with the kit on it. Write it to a stick with dd, or drop it on a Ventoy stick.
# It starts brb's installer by itself and finds the backup on any disk that is plugged in.
#
#   install/iso.sh [KIT] [OUT]        defaults: ~/.cache/brb/kit and ~/.cache/brb/brb.iso
#
# Nothing is unpacked: xorriso takes the Void image as it is (its boot loaders and all), puts the kit under
# /brb/kit, a new boot menu, and /updates, which the live system copies over itself while it starts (the root that
# signs in on tty1 and brb-install).
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
cache=${BRB_CACHE:-$HOME/.cache/brb}
kit=$(cd "${1:-$cache/kit}" && pwd)
out=${2:-$cache/brb.iso}
iso=void-live-x86_64-20250202-base.iso
die() { echo "iso: $*" >&2; exit 1; }

[ -f "$kit/sums" ] || die "no kit in $kit: install/kit.sh first"
[ -f "$kit/$iso" ] || die "the kit has no $iso"
command -v xorriso >/dev/null || die "xorriso is needed"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# the Void image itself does not go in again; the kit's checksums without it
grep -v " \./$iso\$" "$kit/sums" >"$tmp/sums"

set -- -map "$tmp/sums" /brb/kit/sums
for f in "$kit"/* ; do
    case ${f##*/} in "$iso" | sums) continue ;; esac
    set -- "$@" -map "$f" "/brb/kit/${f##*/}"
done

rm -f "$out"
xorriso -report_about WARNING \
    -indev "$kit/$iso" -outdev "$out" \
    -compliance iso_9660_level=3 \
    -boot_image any replay \
    -map "$repo/install/iso/boot/grub_void.cfg" /boot/grub/grub_void.cfg \
    -map "$repo/install/iso/boot/isolinux.cfg" /boot/isolinux/isolinux.cfg \
    -map "$repo/install/iso/updates" /updates \
    "$@" \
    -chown_r 0 /updates /brb /boot -- -chgrp_r 0 /updates /brb /boot -- \
    -chmod_r go-w /updates /brb -- -chmod_r a+r /updates /brb -- \
    -chmod 0755 /updates/usr/local/bin/brb-install -- \
    -end
echo "$out: $(du -h "$out" | cut -f1)"
