#!/bin/bash
# ERASES A WHOLE DISK and installs brb on it. This is the part that does the work; the screens that ask the questions
# are `brb install` (install/install starts them). It asks nothing itself:
#
#   BRB_DISK=/dev/nvme0n1 BRB_ERASE=/dev/nvme0n1 [BRB_BACKUP=/mnt/d/brb] [BRB_CHECKED=1] install/install.sh <password
#
# BRB_ERASE must repeat the disk, BRB_BACKUP is the folder backup.sh made (none: a clean home), BRB_CHECKED=1 says
# the kit and the backup were already checked against their sums. Lines starting with @ are for the screens:
#   @step ID TEXT   @packages N   @heavy N   @unpacked NAME   @package NAME   @written BYTES   @building 1|0   @check ok|bad TEXT   @fail TEXT   @done
set -euo pipefail
export LC_ALL=C.UTF-8
here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
kit=$(dirname "$repo")
src=${BRB_BACKUP:-}
disk=${BRB_DISK:-}
log=/tmp/brb-install.log
mnt=/mnt/brb
fail() { trap - ERR; echo "@fail $*"; exit 1; } # the ERR trap would add a vaguer second one
step() { echo "@step $1 ${*:2}"; }

# ---------------------------------------------------------------- before touching anything

[ "$(id -u)" = 0 ] || fail "Run it as root."
[ -d /sys/firmware/efi/efivars ] || fail "This computer was not started in UEFI mode, so there is nowhere to put the boot loader."
case $(findmnt -no FSTYPE /) in
overlay | tmpfs | squashfs) ;;
*) fail "This is not the live system. Start the computer from the Void USB stick." ;;
esac
for f in sums repo/system/host.toml tools/brb void/x86_64-repodata brb/x86_64-repodata shell/home.tar.zst speech/encoder.onnx; do
    [ -e "$kit/$f" ] || fail "The kit has no $f. Build it again with install/kit.sh."
done
if [ "${BRB_CHECKED:-}" != 1 ]; then
    step check "Checking the kit"
    (cd "$kit" && sha256sum -c --quiet sums) || fail "The kit is damaged."
    if [ -n "$src" ]; then
        [ -f "$src/ok" ] || fail "$src is not a finished backup."
        (cd "$src/data" && sha256sum -c --quiet sums) || fail "The backup is damaged. The disk was not touched."
    fi
fi
for c in sfdisk wipefs mkfs.xfs mkfs.vfat efibootmgr blkid tar findmnt; do
    command -v $c >/dev/null || fail "The live system has no $c. Use the image from the kit."
done
# our own static xbps: the one on the image is old and wants to update itself first
xbps=$kit/tools/usr/bin/xbps-install.static
"$xbps" --version >/dev/null || fail "$xbps does not run."

user=$(sed -n 's/^user *= *"\(.*\)".*/\1/p' "$repo/system/host.toml")
[ -n "$user" ] || fail "system/host.toml has no user."

# the disk we read the kit from, the stick, and any swap in use must not be erased
busy=$({ findmnt -rno SOURCE; awk 'NR > 1 { print $1 }' /proc/swaps; } | sed 's/\[.*//' | grep '^/dev/' | sort -u |
    while read -r m; do lsblk -nspro NAME,TYPE "$m" 2>/dev/null | awk '$2 == "disk" { print $1 }'; done | sort -u)
[ -n "$disk" ] || fail "No disk given (BRB_DISK)."
[ "${BRB_ERASE:-}" = "$disk" ] || fail "BRB_ERASE does not repeat $disk, nothing was touched."
[ "$(lsblk -dnro TYPE "$disk" 2>/dev/null)" = disk ] || fail "$disk is not a disk."
case $'\n'$busy$'\n' in *$'\n'$disk$'\n'*) fail "$disk is in use (the kit or the stick is on it)." ;; esac
[ "$(blockdev --getro "$disk")" = 0 ] || fail "$disk is read-only."
size=$(blockdev --getsize64 "$disk")
[ "$size" -ge 64000000000 ] || fail "$disk is smaller than 64 GB."
if [ -n "$src" ]; then
    used=$(stat -c %s "$src"/data/home.tar.zst)
    [ $((used * 2 + 40000000000)) -lt "$size" ] || fail "The home from the backup may not fit on $disk."
fi
IFS= read -r pass || :
[ -n "$pass" ] || fail "No password given."

# ---------------------------------------------------------------- from here on it does not stop to ask

set -E
keep=
trap 'echo "@fail Stopped at line $LINENO: $BASH_COMMAND. The log is $log; the backup is intact, so you can run it again."' ERR
trap '[ -n "$keep" ] || umount -R "$mnt" 2>/dev/null || :' EXIT
exec > >(tee -a "$log") 2>&1
# how much is written, for the screens; it ends with this script
# (its own rules: nothing mounted yet is not an error, and its failures are not the install's)
(trap - ERR EXIT; set +e +o pipefail; while sleep 2; do
    findmnt -bno USED "$mnt" 2>/dev/null | sed 's/^/@written /'
    # dkms building nvidia's driver for the kernel: minutes in which xbps says nothing (what it does say comes
    # through the pipe in blocks, so its own 'configuring' line arrives only after the build)
    if grep -qsx dkms /proc/[0-9]*/comm; then echo "@building 1"; else echo "@building 0"; fi
done) &
watcher=$!
trap 'kill $watcher 2>/dev/null; [ -n "$keep" ] || umount -R "$mnt" 2>/dev/null || :' EXIT

step disk "Preparing $disk"
umount -R "$mnt" 2>/dev/null || :
lsblk -nrpo NAME "$disk" | sort -r | while read -r d; do wipefs -aq "$d"; done
sfdisk -q --wipe always "$disk" <<S
label: gpt
size=512MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=boot
type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=brb
S
udevadm settle
case $disk in *[0-9]) p=${disk}p ;; *) p=$disk ;; esac
boot=${p}1 rootdev=${p}2
mkfs.vfat -F 32 -n BOOT "$boot" >/dev/null
mkfs.xfs -qf -L brb "$rootdev"
udevadm settle
mkdir -p "$mnt"
mount -o noatime "$rootdev" "$mnt"
mkdir -p "$mnt"/{boot,etc/xbps.d,var/db/xbps/keys,dev,proc,sys,run}
mount -o umask=0077 "$boot" "$mnt/boot"
for d in dev proc sys run; do mount --rbind "/$d" "$mnt/$d"; mount --make-rslave "$mnt/$d"; done

fstab() { cat >"$mnt/etc/fstab" <<F
UUID=$(blkid -s UUID -o value "$rootdev")	/	xfs	defaults,noatime	0 0
UUID=$(blkid -s UUID -o value "$boot")	/boot	vfat	umask=0077	0 2
tmpfs	/tmp	tmpfs	defaults,nosuid,nodev	0 0
F
}
fstab

step packages "Installing the system"
cp "$kit"/tools/var/db/xbps/keys/* "$mnt/var/db/xbps/keys/"
cp "$repo/system/files/etc/xbps.d/brb.conf" "$mnt/etc/xbps.d/"
mapfile -t want < <(sed 's/#.*//' "$repo/system/packages" | awk 'NF { print $1 }')
mapfile -t own < <(awk -F'"' '/^name *=/ { print $2; nextfile }' "$repo"/pkgs/*.toml)
repos=(-R "$kit/brb" -R "$kit/void")
# the triggers first: on an empty disk xbps would run the other packages' scripts before they are there
# ("kernel-hooks: not found")
XBPS_ARCH=x86_64 "$xbps" -r "$mnt" -i "${repos[@]}" -y xbps-triggers >/dev/null
plan=$(XBPS_ARCH=x86_64 "$xbps" -r "$mnt" -i "${repos[@]}" -n "${want[@]}" "${own[@]}")
echo "@packages $(printf '%s\n' "$plan" | wc -l)"
# a driver built for the kernel (nvidia's) takes minutes of its own; the screen says so
echo "@heavy $(printf '%s\n' "$plan" | grep -c -- '-dkms-')"
# xbps unpacks everything first and sets it up after, so the screens count both rounds
XBPS_ARCH=x86_64 "$xbps" -r "$mnt" -i "${repos[@]}" -y "${want[@]}" "${own[@]}" |
    sed -u -n -e 's/^\(.*\): unpacking \.\.\.$/@unpacked \1/p' \
        -e 's/^\(.*\): installed successfully\.$/@package \1/p'
fstab # base-files may have put its own
in_new() { chroot "$mnt" /usr/bin/env -i PATH=/usr/bin:/usr/sbin HOME=/root LANG=C.UTF-8 TERM="${TERM:-linux}" "$@"; }

# the image has no zstd and the backup is packed with it: borrow it from the new system
mkdir -p /tmp/brb-bin
printf '#!/bin/sh\nexec chroot %s /usr/bin/zstd "$@"\n' "$mnt" >/tmp/brb-bin/zstd
chmod +x /tmp/brb-bin/zstd
command -v zstd >/dev/null || PATH=$PATH:/tmp/brb-bin

step account "Making your account, $user"
groups=
for g in wheel audio video input kvm storage network bluetooth _pipewire gamemode socklog usbmon plugdev dialout; do
    ! grep -q "^$g:" "$mnt/etc/group" || groups=$groups,$g
done
uid=1000
[ -z "$src" ] || uid=$(sed -n 's/^uid=//p' "$src/ok")
in_new useradd -m -u "$uid" -G "${groups#,}" -s /usr/bin/fish "$user"
# -c: write the hashes itself. Without it Void's chpasswd hands them to PAM, which in a chroot
# drops them and still says it worked
printf '%s:%s\n' "$user" "$pass" root "$pass" | in_new chpasswd -c SHA512
unset pass
uid=$(in_new id -u "$user") gid=$(in_new id -g "$user")
home=$mnt/home/$user

if [ -n "$src" ]; then
    step files "Bringing back your files"
    bash "$here/restore.sh" "$src" "$mnt" "$user"
fi

step desktop "Setting up the desktop"
# the shell, as iNiR's own installer left it in the kit; over the old desktop's files of the same names
tar -C "$home" --no-same-owner -I zstd -xpf "$kit/shell/home.tar.zst"
# the repo and our packages go in after the backup: the kit's are newer
rm -rf "$home/.brb"
cp -a "$repo" "$home/.brb"
mkdir -p "$home/.cache/brb/repo"
cp "$kit"/brb/* "$home/.cache/brb/repo/"
install -Dm755 "$kit/tools/brb" "$home/.local/bin/brb"
install -d "$mnt/usr/share/brb/speech"
install -m644 "$kit"/speech/* "$mnt/usr/share/brb/speech/"
chown -R "$uid:$gid" "$home"
# as the user, without pam: there is no session yet
in_home() { chroot --userspec="$uid:$gid" "$mnt" /usr/bin/env -i PATH="/home/$user/.local/bin:/usr/bin" HOME="/home/$user" USER="$user" LANG=C.UTF-8 BRB_ROOT="/home/$user/.brb" /bin/sh -c "cd; $1"; }
in_new env BRB_ROOT="/home/$user/.brb" "/home/$user/.local/bin/brb" system
# brb's grey wallpaper with a grey palette to match; a colourful one wants Palette: Auto in the settings
in_home 'f=.config/inir/config.json; jq --arg w "$HOME/Pictures/Wallpapers/monochrome-dark.png" ".background.wallpaperPath = \$w | .appearance.palette.type = \"scheme-monochrome\"" $f >$f.new && mv $f.new $f'
in_home "dbus-run-session -- brb apply"
in_home "mkdir -p Documents Downloads Music Pictures Videos"

step boot "Setting up the boot"
# dracut.conf.d, fstab and the console colours are in place now
for k in $(in_new xbps-query -l | awk '{ print $2 }' | sed -n 's/^\(linux[0-9][0-9.]*\)-[0-9].*/\1/p'); do
    in_new xbps-reconfigure -f "$k"
done
num=$(lsblk -nro PARTN "$boot" 2>/dev/null || echo 1)
efibootmgr -q -c -d "$disk" -p "${num:-1}" -L brb -l '\EFI\BOOT\BOOTX64.EFI' ||
    echo "The UEFI entry was not added. That is fine: the loader is where computers look by default."

# ---------------------------------------------------------------- a last look before restarting

step verify "Checking the new system"
bad=0
check() { if eval "$2"; then echo "@check ok $1"; else echo "@check bad $1"; bad=1; fi; }
check "The boot loader is in place" '[ -s "$mnt/boot/EFI/BOOT/BOOTX64.EFI" ]'
check "The boot menu has the system" 'grep -q "^    path: boot():/vmlinuz-" "$mnt/boot/limine.conf"'
check "The menu starts this disk" 'grep -q "root=UUID=$(blkid -s UUID -o value "$rootdev") " "$mnt/boot/limine.conf"'
check "Every file the menu names is there" 'for f in $(sed -n "s,.*boot():/,,p" "$mnt/boot/limine.conf"); do [ -s "$mnt/boot/$f" ] || false; done'
check "The video driver is built for the kernel" 'k=$(sed -n "s,.*vmlinuz-,,p" "$mnt/boot/limine.conf" | head -n 1); [ -n "$(find "$mnt/usr/lib/modules/$k" -name "nvidia.ko*")" ]'
check "It signs you in without a password" 'grep -q "^user = \"$user\"" "$mnt/etc/greetd/config.toml" && [ -L "$mnt/etc/runit/runsvdir/default/brb-login" ]'
check "The window manager accepts its config" 'in_home "niri validate" >/dev/null 2>&1'
check "The desktop shell is in place" '[ -f "$home/.config/quickshell/inir/modules/brb/qmldir" ] && [ -x "$home/.local/share/inir/runtime/current/bin/qs" ]'
check "The shell has its fonts" '[ -s "$home/.local/share/fonts/MaterialSymbolsRounded.ttf" ] && [ -f "$home/.config/fontconfig/conf.d/60-inir-font-aliases.conf" ]'
check "The shell starts with the session" 'grep -q "session-handoff\" \"turnstile\"" "$home/.config/niri/config.d/50-startup.kdl" && ! grep -q "inir-runsvdir-fallback" "$home/.config/niri/config.d/50-startup.kdl" && grep -q TURNSTILE_ENV_DIR "$home/.config/service/inir/run"'
check "The VPN is ready to turn on" '[ -x "$mnt/usr/bin/brb-vpn" ] && [ -x "$mnt/usr/bin/sing-box" ] && [ -x "$mnt/usr/bin/hysteria" ] && [ -L "$mnt/etc/runit/runsvdir/default/brb-vpn" ]'
check "Your password is set" 'grep -q "^$user:[\$]6[\$]" "$mnt/etc/shadow" && grep -q "^root:[\$]6[\$]" "$mnt/etc/shadow"'
check "Your home belongs to you" '[ "$(stat -c %u:%g "$home/.brb")" = "$uid:$gid" ]' # by number: this live system has its own names for them
cp "$log" "$mnt/var/log/brb-install.log"
if [ -n "$src" ] && [ -s "$src/data/flatpak" ]; then
    install -o "$uid" -g "$gid" -m 644 "$src/data/flatpak" "$home/flatpak.txt"
fi
[ $bad = 0 ] || { keep=1; fail "Something is not in place, so do not restart yet. The new system is mounted at $mnt; the log is $log."; }
echo "@done"
