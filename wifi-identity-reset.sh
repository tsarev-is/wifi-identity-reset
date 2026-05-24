#!/usr/bin/env bash
# wifi-identity-reset.sh - educational script that walks through the layers a host
# presents to a Wi-Fi network (link-layer MAC, DHCP lease, ARP neighbor cache,
# DNS resolver cache, hostname) and re-initializes each one. Useful for
# studying how an L2/L3 client identity is built up and how captive portals
# and DHCP servers track clients.
#
# Usage:
#   sudo ./wifi-identity-reset.sh                  # auto-detect interface and SSID
#   sudo ./wifi-identity-reset.sh -i wlan0         # explicit interface
#   sudo ./wifi-identity-reset.sh -i wlan0 -s "Home WiFi"
#   sudo ./wifi-identity-reset.sh -m AA:BB:CC:DD:EE:FF   # use a specific MAC
#   sudo ./wifi-identity-reset.sh -r               # restore the permanent (factory) MAC
#
# Intended for use on networks you own or have permission to experiment with.

set -euo pipefail

IFACE=""
SSID=""
NEW_MAC=""
RESTORE=0

log()  { printf '\033[1;34m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }

usage() {
    sed -n '2,12p' "$0"
    exit 1
}

while getopts ":i:s:m:rh" opt; do
    case "$opt" in
        i) IFACE="$OPTARG" ;;
        s) SSID="$OPTARG" ;;
        m) NEW_MAC="$OPTARG" ;;
        r) RESTORE=1 ;;
        h|*) usage ;;
    esac
done

if [[ $EUID -ne 0 ]]; then
    err "Run as root: sudo $0 $*"
    exit 1
fi

need() {
    command -v "$1" >/dev/null 2>&1 || { err "Missing required tool: $1"; exit 1; }
}
need ip

# --- 1. Detect the Wi-Fi interface -------------------------------------------
if [[ -z "$IFACE" ]]; then
    if command -v iw >/dev/null 2>&1; then
        IFACE=$(iw dev 2>/dev/null | awk '/Interface/ {print $2; exit}')
    fi
    if [[ -z "$IFACE" ]]; then
        IFACE=$(ip -o link show | awk -F': ' '/wl/ {print $2; exit}')
    fi
fi
[[ -z "$IFACE" ]] && { err "Could not detect a Wi-Fi interface. Pass one with -i."; exit 1; }
log "Interface: $IFACE"

# --- 2. Current SSID (used to reconnect after the MAC change) ----------------
if [[ -z "$SSID" ]] && command -v iw >/dev/null 2>&1; then
    SSID=$(iw dev "$IFACE" link 2>/dev/null | awk -F': ' '/SSID/ {print $2; exit}' || true)
fi
[[ -n "$SSID" ]] && log "SSID: $SSID"

# --- 3. Pick / generate the new MAC ------------------------------------------
gen_mac() {
    # locally-administered, unicast (second bit of the first octet = 1, first bit = 0)
    printf '02:%02X:%02X:%02X:%02X:%02X\n' \
        $((RANDOM % 256)) $((RANDOM % 256)) $((RANDOM % 256)) \
        $((RANDOM % 256)) $((RANDOM % 256))
}

OLD_MAC=$(cat "/sys/class/net/$IFACE/address")
log "Current MAC: $OLD_MAC"

if [[ $RESTORE -eq 1 ]]; then
    if command -v ethtool >/dev/null 2>&1; then
        PERM_MAC=$(ethtool -P "$IFACE" 2>/dev/null | awk '{print $3}')
    fi
    [[ -z "${PERM_MAC:-}" || "$PERM_MAC" == "00:00:00:00:00:00" ]] && {
        err "Could not read the permanent MAC (ethtool -P). Pass one explicitly via -m."
        exit 1
    }
    NEW_MAC="$PERM_MAC"
    log "Restoring factory MAC: $NEW_MAC"
elif [[ -z "$NEW_MAC" ]]; then
    NEW_MAC=$(gen_mac)
    log "Generated new MAC: $NEW_MAC"
fi

# --- 4. Tear down the current connection -------------------------------------
log "Stopping the current connection..."
if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
    USE_NM=1
    nmcli device disconnect "$IFACE" >/dev/null 2>&1 || true
else
    USE_NM=0
    if command -v wpa_cli >/dev/null 2>&1; then
        wpa_cli -i "$IFACE" disconnect >/dev/null 2>&1 || true
    fi
    pkill -f "wpa_supplicant.*$IFACE" 2>/dev/null || true
    pkill -f "dhclient.*$IFACE"       2>/dev/null || true
    pkill -f "dhcpcd.*$IFACE"         2>/dev/null || true
fi

# --- 5. Flush DHCP lease and ARP cache ---------------------------------------
log "Flushing DHCP lease..."
rm -f "/var/lib/dhcp/dhclient.$IFACE.leases" \
      "/var/lib/dhcp/dhclient.leases" \
      "/var/lib/dhcpcd/$IFACE.lease" \
      "/var/lib/NetworkManager/internal-"*"-$IFACE.lease" 2>/dev/null || true

ip -s -s neigh flush all >/dev/null 2>&1 || true

# --- 6. Change the MAC -------------------------------------------------------
log "Setting MAC to $NEW_MAC..."
ip link set dev "$IFACE" down
if command -v macchanger >/dev/null 2>&1; then
    macchanger --mac="$NEW_MAC" "$IFACE" >/dev/null
else
    ip link set dev "$IFACE" address "$NEW_MAC"
fi
ip link set dev "$IFACE" up

CURRENT_MAC=$(cat "/sys/class/net/$IFACE/address")
if [[ "${CURRENT_MAC,,}" != "${NEW_MAC,,}" ]]; then
    err "MAC change did not stick (current: $CURRENT_MAC). The driver may not support runtime MAC changes."
    exit 1
fi
ok "MAC changed: $OLD_MAC -> $CURRENT_MAC"

# --- 7. Flush DNS cache ------------------------------------------------------
log "Flushing DNS cache..."
if command -v resolvectl >/dev/null 2>&1; then
    resolvectl flush-caches 2>/dev/null || true
fi
systemctl is-active --quiet systemd-resolved 2>/dev/null && \
    systemctl restart systemd-resolved 2>/dev/null || true
systemctl is-active --quiet nscd 2>/dev/null && \
    systemctl restart nscd 2>/dev/null || true

# --- 8. Randomize hostname (some captive portals key off it) -----------------
NEW_HOST="host-$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)"
log "Temporary hostname: $NEW_HOST"
hostname "$NEW_HOST" 2>/dev/null || true

# --- 9. Reconnect ------------------------------------------------------------
log "Reconnecting..."
sleep 1
if [[ $USE_NM -eq 1 ]]; then
    nmcli device connect "$IFACE" >/dev/null 2>&1 || true
    if [[ -n "$SSID" ]]; then
        nmcli device wifi connect "$SSID" ifname "$IFACE" >/dev/null 2>&1 || true
    fi
else
    if command -v dhclient >/dev/null 2>&1; then
        dhclient -r "$IFACE" >/dev/null 2>&1 || true
        dhclient "$IFACE"    >/dev/null 2>&1 || true
    elif command -v dhcpcd >/dev/null 2>&1; then
        dhcpcd -k "$IFACE" >/dev/null 2>&1 || true
        dhcpcd "$IFACE"    >/dev/null 2>&1 || true
    fi
fi

# --- 10. Verify --------------------------------------------------------------
sleep 3
IP_ADDR=$(ip -4 -o addr show "$IFACE" | awk '{print $4}' | head -n1)
if [[ -n "$IP_ADDR" ]]; then
    ok "Done. IP: $IP_ADDR on $IFACE (MAC: $CURRENT_MAC)"
else
    warn "Interface is up but no IP yet. You may need to pick the network manually."
fi
