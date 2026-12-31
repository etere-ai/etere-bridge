#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Andrea Piani
#
# An RTL-SDR stick on a Raspberry Pi (or any Debian computer), for every device
# at home. It installs the system's own rtl_tcp, keeps it running, and announces
# it, so Etere.AI finds it without an address. Where the system's is too old for
# the RTL-SDR Blog V4 and V4L, it builds the one that knows them, in a folder of
# its own: the first time takes a few minutes.
#
#   sudo sh setup.sh              install, or bring up to date
#   sudo sh setup.sh --remove     take away what this script wrote
#
# DESTDIR=folder writes the files there and touches nothing else, for the tests.
set -eu

PORT=${PORT:-1234}
root=${DESTDIR:-}
unit=$root/etc/systemd/system/etere-bridge.service
announce=$root/etc/avahi/services/etere-bridge.service
deny=$root/etc/modprobe.d/etere-bridge.conf

# The V4 came with 2.0.0 and the V4L with 2.0.3. A version is a name that can be
# moved: the commit is what is built.
wanted=2.0.3
commit=797f8143266d983c56d8f35d2d442527529dd8a5
own=/usr/local/lib/etere-bridge
server=/usr/bin/rtl_tcp

case $PORT in
    '' | *[!0-9]*) echo "PORT must be a number" >&2; exit 2 ;;
esac
if [ -z "$root" ] && [ "$(id -u)" -ne 0 ]; then
    echo "Run it with sudo: sudo sh setup.sh" >&2
    exit 1
fi

if [ "${1:-}" = --remove ]; then
    [ -n "$root" ] || systemctl disable --now etere-bridge.service 2>/dev/null || true
    rm -f "$unit" "$announce" "$deny"
    [ -n "$root" ] || rm -rf "$own"
    [ -n "$root" ] || systemctl daemon-reload
    echo "Removed. The packages rtl-sdr and avahi-daemon are still installed."
    exit 0
fi

if [ -z "$root" ]; then
    apt-get update
    apt-get install -y rtl-sdr avahi-daemon
    if dpkg --compare-versions "$(dpkg-query -W -f '${Version}' rtl-sdr)" lt "$wanted"; then
        server=$own/bin/rtl_tcp
        if [ "$(cat "$own/commit" 2>/dev/null)" != "$commit" ]; then
            echo "This system's rtl-sdr is older than $wanted: building that one."
            apt-get install -y git ca-certificates gcc make cmake pkg-config libusb-1.0-0-dev
            work=$(mktemp -d)
            trap 'rm -rf "$work"' EXIT
            git -C "$work" init -q
            git -C "$work" fetch -q --depth 1 https://github.com/osmocom/rtl-sdr.git "$commit"
            git -C "$work" checkout -q FETCH_HEAD
            cmake -S "$work" -B "$work/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$own" \
                -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_RPATH="$own/lib" -DINSTALL_UDEV_RULES=OFF
            cmake --build "$work/build"
            cmake --install "$work/build"
            echo "$commit" > "$own/commit"
        fi
    fi
fi
mkdir -p "$(dirname "$unit")" "$(dirname "$announce")" "$(dirname "$deny")"

# Linux takes these sticks for television receivers and keeps them to itself.
cat > "$deny" <<EOF
blacklist dvb_usb_rtl28xxu
blacklist rtl2832
blacklist rtl2832_sdr
EOF

# rtl_tcp has no password: the kernel lets in only the addresses of a home
# network. It leaves when its listener does something it did not expect, and when
# the stick comes out: systemd puts it back.
cat > "$unit" <<EOF
[Unit]
Description=RTL-SDR receiver on the home network, for Etere.AI and other rtl_tcp programs
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
ExecStart=$server -a 0.0.0.0 -p $PORT
Restart=always
RestartSec=3
DynamicUser=yes
SupplementaryGroups=plugdev
IPAddressDeny=any
IPAddressAllow=localhost 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes

[Install]
WantedBy=multi-user.target
EOF

cat > "$announce" <<EOF
<?xml version="1.0" standalone="no"?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">%h</name>
  <service protocol="ipv4">
    <type>_rtl-tcp._tcp</type>
    <port>$PORT</port>
  </service>
</service-group>
EOF

[ -z "$root" ] || exit 0
for module in dvb_usb_rtl28xxu rtl2832_sdr rtl2832; do
    modprobe -r "$module" 2>/dev/null || true
done
systemctl daemon-reload
systemctl enable etere-bridge.service
systemctl restart etere-bridge.service avahi-daemon.service
echo
echo "Done. Plug the stick in: in Etere.AI, Settings, Receiver on the network, this computer appears by itself."
echo "In other programs: $(hostname).local, port $PORT."
echo "To see what it is doing: journalctl -u etere-bridge -f"
