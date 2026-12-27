#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Andrea Piani
#
# An RTL-SDR stick on a Raspberry Pi (or any Debian computer), for every device
# at home. It installs the system's own rtl_tcp, keeps it running, and announces
# it, so Etere.AI finds it without an address.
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
    [ -n "$root" ] || systemctl daemon-reload
    echo "Removed. The packages rtl-sdr and avahi-daemon are still installed."
    exit 0
fi

if [ -z "$root" ]; then
    apt-get update
    apt-get install -y rtl-sdr avahi-daemon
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
ExecStart=/usr/bin/rtl_tcp -a 0.0.0.0 -p $PORT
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
