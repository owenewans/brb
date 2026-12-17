# brb's stick: the installer starts by itself on the first console, once per boot
if [ "$(id -u)" = 0 ] && [ "$(tty)" = /dev/tty1 ] && grep -qw brb.install /proc/cmdline && [ ! -e /run/brb-install.started ]; then
    : >/run/brb-install.started
    brb-install
fi
