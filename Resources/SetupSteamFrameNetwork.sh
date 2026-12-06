#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

[ "$(id -u)" -eq 0 ] || fail "Run this network setup with sudo."
grep -Eq '^VARIANT_ID=("vr"|vr)$' /usr/lib/os-release ||
    fail "This setup requires Steam Frame OS."

source=$(dirname -- "$0")/driver-modules
config=/var/lib/lintra/steam-frame-network
release=$(uname -r)

for module in failover net_failover virtio_net; do
    file="$source/$module.ko"
    [ -r "$file" ] || fail "The matching $module module is missing."
    vermagic=$(modinfo -F vermagic "$file")
    [ "${vermagic%% *}" = "$release" ] || fail "$module was built for a different kernel."
done

install -d -m 0755 "$config/$release"
for module in failover net_failover virtio_net; do
    install -m 0644 "$source/$module.ko" "$config/$release/"
done

cat >"$config/load.sh" <<'LOAD'
#!/bin/sh
set -eu
modules=/var/lib/lintra/steam-frame-network/$(uname -r)
[ -d "$modules" ] || exit 0
for module in failover net_failover virtio_net; do
    [ -d "/sys/module/$module" ] || insmod "$modules/$module.ko"
done
LOAD

cat >/etc/systemd/system/lintra-steam-frame-network.service <<'UNIT'
[Unit]
Description=Load Steam Frame virtual Ethernet driver
Before=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/bin/sh /var/lib/lintra/steam-frame-network/load.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now lintra-steam-frame-network.service
printf '%s\n' "Steam Frame virtual Ethernet driver loaded."
