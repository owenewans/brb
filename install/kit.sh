#!/bin/bash
# Puts everything the installer needs into one folder, so it installs without the internet.
#
#   install/kit.sh [folder]     ~/.cache/brb/kit by default
#
# No root needed, and it changes nothing on this system. A second run only fetches what is new.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
kit=$(realpath -m "${1:-$HOME/.cache/brb/kit}")
cache=${BRB_CACHE:-$HOME/.cache/brb}
void=https://repo-default.voidlinux.org
iso=void-live-x86_64-20250202-base.iso
iso_sum=0f7439f500740f62dd18972cae448cec7d8a85032c7eb8f1bf946100d9a92161
# the desktop shell and its Material family, at the versions shell/*.patch are made for
inir_commit=b0f97e4d744cab89ca1be4244d8e125082c2fca9
hub_commit=1c38f0d803016833e197d0c8b1555ef2e7de7252
# the dictation model: made once by speech/export.py, 780 MB
speech=${BRB_SPEECH:-$cache/speech}

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
die() { echo "kit: $*" >&2; exit 1; }
for c in bwrap curl git tar xz zstd go sha256sum; do
    command -v $c >/dev/null || die "$c is missing on this system"
done
user=$(sed -n 's/^user *= *"\(.*\)".*/\1/p' "$repo/system/host.toml")
[ -n "$user" ] || die "system/host.toml has no user"
mkdir -p "$kit"/{void,brb,tools,shell,speech} "$cache"
tmp=$(mktemp -d "$cache/kit.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

say "xbps"
if [ ! -x "$kit/tools/usr/bin/xbps-install.static" ]; then
    curl -fL --retry 3 -sS -o "$tmp/xbps.tar.xz" $void/static/xbps-static-latest.x86_64-musl.tar.xz
    tar -C "$kit/tools" --no-same-owner -xf "$tmp/xbps.tar.xz"
fi
# xbps wants to be root: it gets a pretend root that sees only the kit and the work folders
box() {
    bwrap --unshare-user --uid 0 --gid 0 --cap-add ALL --ro-bind / / --dev /dev --proc /proc --tmpfs /run \
        --ro-bind /etc/resolv.conf /etc/resolv.conf \
        --bind "$kit" "$kit" --bind "$tmp" "$tmp" --bind "$cache" "$cache" --setenv XBPS_ARCH x86_64 "$@"
}
xbps() { local tool=$1; shift; box "$kit/tools/usr/bin/$tool.static" "$@"; }

say "brb and its own packages"
CGO_ENABLED=0 go build -C "$repo" -trimpath -o "$kit/tools/brb" ./cmd/brb
need=()
while read -r name version; do
    if [ -e "$cache/repo/$name-$version.x86_64.xbps" ]; then
        cp -u "$cache/repo/$name-$version.x86_64.xbps" "$kit/brb/"
    else
        need+=("$name-$version")
    fi
done < <(awk -F'"' 'FNR==1 { rev=1 } /^name *=/ { n=$2 } /^version *=/ { v=$2 } /^rev *=/ { split($0,a,"="); rev=a[2]+0 } /^build *=/ { print n, v "_" rev }' "$repo"/pkgs/*.toml)
if [ ${#need[@]} -gt 0 ]; then
    echo "kit: not built yet: ${need[*]}" >&2
    die "they are built on Void: brb pkg build NAME (see readme, Building)"
fi
rm -f "$kit"/brb/*-repodata
xbps xbps-rindex -a "$kit"/brb/*.xbps >/dev/null

say "Void packages"
# an empty root, so every dependency is fetched too
root=$tmp/root
mkdir -p "$root/var/db/xbps/keys" "$root/etc/xbps.d"
cp "$kit"/tools/var/db/xbps/keys/* "$root/var/db/xbps/keys/"
cp "$repo/system/files/etc/xbps.d/brb.conf" "$root/etc/xbps.d/"
mapfile -t want < <(sed 's/#.*//' "$repo/system/packages" | awk 'NF { print $1 }')
mapfile -t own < <(awk -F'"' '/^name *=/ { print $2; nextfile }' "$repo"/pkgs/*.toml)
urls=(-R "$kit/brb" -R $void/current -R $void/current/nonfree -R $void/current/multilib -R $void/current/multilib/nonfree)
# -D only downloads; it checks Void's signatures itself
xbps xbps-install -r "$root" -c "$kit/void" "${urls[@]}" -SyD "${want[@]}" "${own[@]}" >"$tmp/log" 2>&1 ||
    { tail -n 20 "$tmp/log" >&2; exit 1; }
rm -f "$kit"/void/*-repodata
xbps xbps-rindex -a "$kit"/void/*.xbps >"$tmp/log" 2>&1 || { tail -n 20 "$tmp/log" >&2; exit 1; }
xbps xbps-rindex -r "$kit/void" >/dev/null # older versions

# the installer's console font: the live system has only small ones
ter=$(ls "$kit"/void/terminus-font-*.xbps | tail -n 1)
tar -I zstd -xOf "$ter" ./usr/share/kbd/consolefonts/ter-v32n.psf.gz >"$kit/tools/ter-v32n.psf.gz"
tar -I zstd -xOf "$ter" ./usr/share/kbd/consolefonts/ter-v24n.psf.gz >"$kit/tools/ter-v24n.psf.gz"

say "Does it all install without the network?"
xbps xbps-install -r "$root" -i -R "$kit/brb" -R "$kit/void" -n "${want[@]}" "${own[@]}" >"$tmp/plan" ||
    { tail -n 20 "$tmp/plan" >&2; exit 1; }
echo "   $(wc -l <"$tmp/plan") packages"
# what is left from older lists stays out of the kit
awk '{ print $1 }' "$tmp/plan" | sort >"$tmp/keep"
for f in "$kit"/void/*.xbps; do
    name=${f##*/} name=${name%.xbps}
    grep -qxF "${name%.*}" "$tmp/keep" || rm -f "$f" "$f.sig2"
done
xbps xbps-rindex -c "$kit/void" >/dev/null

say "The desktop shell"
# iNiR installs itself into the home: its runtime, fonts and the Material family. Its own installer does that best,
# so it runs here, with the network, in a Void made of the kit's packages, for a user of the same name; the result
# goes into the kit and the installer unpacks it into the new home.
stamp="$inir_commit $hub_commit $user turnstile fonts $(sha256sum <"$tmp/keep" | cut -c1-16)"
if [ "$(cat "$kit/shell/stamp" 2>/dev/null)" != "$stamp" ]; then
    for r in "iNiR $inir_commit" "inir-hub $hub_commit"; do
        set -- $r
        dir=$cache/src/$1
        [ -d "$dir/.git" ] || git clone -q "https://github.com/snowarch/$1" "$dir"
        git -C "$dir" cat-file -e "$2^{commit}" 2>/dev/null || git -C "$dir" fetch -q origin
        git -C "$dir" -c advice.detachedHead=false checkout -q -f "$2"
        git -C "$dir" clean -q -fd   # a patch applied here before leaves new files behind
    done
    sroot=$cache/shell-root
    if [ "$(cat "$sroot/.brb-plan" 2>/dev/null)" != "$(cat "$tmp/keep")" ]; then
        echo "   a Void to run it in (the first time this takes a while)"
        rm -rf "$sroot"
        mkdir -p "$sroot/var/db/xbps/keys" "$sroot/etc/xbps.d"
        cp "$kit"/tools/var/db/xbps/keys/* "$sroot/var/db/xbps/keys/"
        cp "$repo/system/files/etc/xbps.d/brb.conf" "$sroot/etc/xbps.d/"   # no sudo: doas
        xbps xbps-install -r "$sroot" -R "$kit/brb" -R "$kit/void" -yi "${want[@]}" "${own[@]}" >"$tmp/log" 2>&1 ||
            { tail -n 20 "$tmp/log" >&2; exit 1; }
        cp "$tmp/keep" "$sroot/.brb-plan"
    fi
    rm -rf "$sroot/home/$user" "$sroot/tmp/inir"
    mkdir -p "$sroot/home/$user"
    grep -q "^$user:" "$sroot/etc/passwd" || echo "$user:x:1000:1000::/home/$user:/usr/bin/fish" >>"$sroot/etc/passwd"
    grep -q "^$user:" "$sroot/etc/group" || echo "$user:x:1000:" >>"$sroot/etc/group"
    cp -a "$cache/src/iNiR" "$sroot/tmp/inir"
    echo "   iNiR's installer"
    bwrap --unshare-user --uid 1000 --gid 1000 --unshare-pid --die-with-parent \
        --bind "$sroot" / --dev /dev --proc /proc --tmpfs /run --ro-bind /etc/resolv.conf /etc/resolv.conf \
        --clearenv --setenv HOME "/home/$user" --setenv USER "$user" --setenv LANG en_US.UTF-8 \
        --setenv PATH "/home/$user/.local/bin:/usr/bin:/usr/sbin" --setenv XDG_RUNTIME_DIR /run/user \
        --setenv SHELL /usr/bin/fish --setenv TERM xterm-256color \
        bash -c 'mkdir -p -m 700 /run/user; git config --global --add safe.directory "*"; cd /tmp/inir &&
            dbus-run-session -- ./setup install -y --skip-deps --skip-setups --compositor niri &&
            inir cli setup-supervisor turnstile void true &&
            for f in environment-variables functions tui native-cli package-installers user-providers; do
                source sdata/lib/$f.sh; done &&
            install_user_fonts && install_user_jetbrains_nerd && install_user_adw_gtk3' \
        </dev/null >"$tmp/log" 2>&1 || { sed 's/\x1b\[[0-9;]*m//g' "$tmp/log" | tail -n 30 >&2; die "iNiR's installer failed"; }
    # there is no turnstile here, so the installer picked its last resort: niri starting a runsvdir of its own. the new
    # system has turnstile, and two runsvdirs on ~/.config/service fight over the shell. setup-supervisor (the line
    # after the installer) moves it, and the sound and the bus, to turnstile
    grep -q 'session-handoff" "turnstile"' "$sroot/home/$user/.config/niri/config.d/50-startup.kdl" ||
        die "iNiR did not move to turnstile"
    # --skip-deps (the packages are ours) also skips the shell's fonts and GTK theme, which iNiR downloads into the
    # home; the lines after setup-supervisor fetch them. Without Material Symbols every icon shows as its name
    [ -s "$sroot/home/$user/.local/share/fonts/MaterialSymbolsRounded.ttf" ] &&
        [ -f "$sroot/home/$user/.config/fontconfig/conf.d/60-inir-font-aliases.conf" ] &&
        [ -d "$sroot/home/$user/.local/share/themes/adw-gtk3-dark" ] || die "iNiR's fonts or GTK theme are missing"
    # the Material family at the version shell/ii.patch is made for
    fam=$sroot/home/$user/.local/share/inir/plugins/ii
    [ -d "$fam" ] || die "iNiR's installer left no Material family"
    rm -rf "$fam" && cp -a "$cache/src/inir-hub/families/ii" "$fam"
    rm -rf "$sroot/home/$user/.cache" "$sroot/home/$user/.gitconfig"
    tar -C "$sroot/home/$user" --numeric-owner --owner=0 --group=0 -I 'zstd -T0 -12' -cf "$tmp/home.tar.zst" .
    mv "$tmp/home.tar.zst" "$kit/shell/home.tar.zst"
    echo "$stamp" >"$kit/shell/stamp"
fi
echo "   $(du -h "$kit/shell/home.tar.zst" | cut -f1)"

say "The dictation model"
for f in encoder.onnx advance.onnx vocab.json; do
    [ -s "$speech/$f" ] || die "no $speech/$f. Make it with speech/export.py (see readme, Dictation)"
done
cp -u "$speech"/{encoder.onnx,advance.onnx,vocab.json} "$kit/speech/"

say "The repo"
rm -rf "$kit/repo"
mkdir "$kit/repo"
tar -C "$repo" --exclude=./.git/index.lock -cf - . | tar -C "$kit/repo" -xf -
cp "$repo/install/install" "$kit/install"   # not a link: the backup disk may be exfat

say "The image to boot from"
if ! echo "$iso_sum  $kit/$iso" | sha256sum -c --status 2>/dev/null; then
    curl -fL --retry 3 -C - --progress-bar -o "$kit/$iso" $void/live/20250202/$iso
    echo "$iso_sum  $kit/$iso" | sha256sum -c --quiet
fi

say "Checksums"
(cd "$kit" && find . -type f ! -name sums -print0 | sort -z | xargs -0 sha256sum >"$tmp/sums" && mv "$tmp/sums" sums)
echo
echo "Ready: $kit, $(du -sh "$kit" | cut -f1)"
