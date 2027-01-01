#!/bin/bash
# Bootstrap a new machine so the selfhosted Ansible inventory can join it (#397).
#
# This is only what has to happen on the machine before anything can reach it:
# a network (a Broadcom Wi-Fi driver and a Wi-Fi connection if there is no
# cable), the hostname, and Tailscale with SSH. Everything else (packages,
# sysctls, k3s, the join token, labels) is selfhosted/ansible/join.sh, run from
# the workspace afterwards, with every value taken from the inventory.
#
#   sudo ./bootstrap.sh <node-name> [--driver-cache DIR] [--tailscale-version V]
#
# --driver-cache DIR  install the Broadcom driver from pre-staged .debs (no network yet)
# --tailscale-version the Tailscale package to install; default: tailscale_version
#                     in selfhosted's ansible/inventory/group_vars/all.yml on main
# TS_AUTHKEY=...      (environment) log in with an auth key instead of a browser link
set -euo pipefail

usage() { echo "usage: sudo $0 <node-name> [--driver-cache DIR] [--tailscale-version V]" >&2; exit 2; }
[ "$EUID" -eq 0 ] || { echo "Run as root (sudo)." >&2; exit 1; }
[ $# -ge 1 ] || usage
NODE=$1; shift
[[ "$NODE" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || { echo "not a valid hostname: $NODE" >&2; exit 2; }
DRIVER_CACHE=""
TS_VERSION=""
while [ $# -gt 0 ]; do
    case "$1" in
        --driver-cache) DRIVER_CACHE=$2; shift 2 ;;
        --tailscale-version) TS_VERSION=$2; shift 2 ;;
        *) usage ;;
    esac
done
INVENTORY=https://raw.githubusercontent.com/zdiemer/selfhosted/main/ansible/inventory/group_vars/all.yml

echo "== 1. Wi-Fi driver"
if iw dev 2>/dev/null | grep -q Interface; then
    echo "A wireless interface exists; no driver needed."
elif BROADCOM=$(lspci -nn 2>/dev/null | grep 14e4) && [ -n "$BROADCOM" ]; then
    echo "Broadcom wireless: $BROADCOM"
    if [ -n "$DRIVER_CACHE" ]; then
        dpkg -i "$DRIVER_CACHE"/*.deb
    elif grep -q 43602 <<<"$BROADCOM"; then
        # BCM43602: the in-kernel brcmfmac driver, which only needs firmware.
        apt-get update && apt-get install -y linux-firmware
        modprobe brcmfmac || true
    else
        if ! { command -v ubuntu-drivers >/dev/null && ubuntu-drivers autoinstall; }; then
            apt-get update && apt-get install -y bcmwl-kernel-source
        fi
        # The open drivers fight wl. ansible/inventory host_files keeps this
        # file on the nodes that need it (zachd-ubuntu-2).
        printf 'blacklist %s\n' b43 b43legacy ssb bcma brcmsmac > /etc/modprobe.d/broadcom-blacklist.conf
        modprobe wl || true
    fi
    # wl is a DKMS module: rebuild it whenever apt installs a kernel.
    echo 'DPkg::Post-Invoke { "dkms autoinstall || true"; };' > /etc/apt/apt.conf.d/99-broadcom-dkms-rebuild
    sleep 3
else
    echo "No wireless interface and no Broadcom hardware; wired only."
fi

echo "== 2. Network"
if ip -4 route show default | grep -q .; then
    echo "Default route: $(ip -4 route show default | head -1)"
else
    IFACE=$(iw dev 2>/dev/null | awk '/Interface/ {print $2; exit}')
    [ -n "$IFACE" ] || { echo "No default route and no wireless interface. Plug in a cable (or reboot after the driver install) and rerun." >&2; exit 1; }
    nmcli device wifi rescan ifname "$IFACE" 2>/dev/null || true
    sleep 2
    nmcli -f SSID,SIGNAL,SECURITY device wifi list ifname "$IFACE" || true
    read -r -p "Wi-Fi SSID: " SSID
    # --ask: nmcli prompts for the password itself, so it is never in argv.
    nmcli --ask device wifi connect "$SSID" ifname "$IFACE"
    for _ in $(seq 1 15); do ip -4 route show default | grep -q . && break; sleep 2; done
    ip -4 route show default | grep -q . || { echo "Still no default route." >&2; exit 1; }
fi

echo "== 3. Hostname"
# Before Tailscale, so the tailnet registers the device under this name.
hostnamectl set-hostname "$NODE"
grep -qE "^127\.0\.1\.1\s+$NODE(\s|$)" /etc/hosts || sed -i -E "/^127\.0\.1\.1\s/d" /etc/hosts
grep -qE "^127\.0\.1\.1\s+$NODE(\s|$)" /etc/hosts || echo "127.0.1.1 $NODE" >> /etc/hosts
echo "Hostname: $(hostname)"

echo "== 4. Tailscale"
if [ -z "$TS_VERSION" ]; then
    TS_VERSION=$(curl -fsSL "$INVENTORY" | awk '/^tailscale_version:/ {gsub(/["'"'"']/, "", $2); print $2}')
    [ -n "$TS_VERSION" ] || { echo "Couldn't read tailscale_version from $INVENTORY; pass --tailscale-version." >&2; exit 1; }
fi
if ! command -v tailscale >/dev/null; then
    # install.sh adds Tailscale's apt repository and installs the latest;
    # the pin below then puts the inventory's version in place.
    curl -fsSL https://tailscale.com/install.sh | sh
fi
have=$(dpkg-query -W -f='${Version}' tailscale 2>/dev/null || true)
if [ "$have" != "$TS_VERSION" ]; then
    apt-get install -y --allow-downgrades "tailscale=$TS_VERSION"
fi
# --accept-dns=false: nodes resolve through systemd-resolved, never MagicDNS
# (the networking role checks it). --ssh: how join.sh reaches the machine.
UP=(--ssh --accept-dns=false --hostname="$NODE")
if [ -n "${TS_AUTHKEY:-}" ]; then
    tailscale up "${UP[@]}" --auth-key="$TS_AUTHKEY"
else
    echo "Open the login link Tailscale prints; this waits until you have."
    tailscale up "${UP[@]}"
fi
tailscale status --self --peers=false

cat <<EOF

Bootstrapped $NODE. From the workspace:
  1. Add $NODE to selfhosted's ansible/inventory/hosts.yml under servers or
     agents AND under joining, and write ansible/inventory/host_vars/$NODE.yml.
  2. selfhosted/ansible/join.sh $NODE
EOF
