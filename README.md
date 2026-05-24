# wifi-identity-reset

An educational Linux script that walks through every piece of identity a host presents to a Wi-Fi network link-layer MAC address, DHCP lease, ARP neighbor cache, DNS resolver cache, and hostname and re-initializes each one. A small lab for studying how an L2/L3 client is built up and how access points, DHCP servers, and captive portals actually track clients.

Useful when you want to:

- **See the OSI stack from the client side**: observe what the link layer (MAC), network layer (IP via DHCP), and application layer (DNS, hostname) each contribute to a "fresh" network identity.
- **Study DHCP lease behavior**: watch a server hand out a new lease after the client's MAC and stored lease file change.
- **Explore ARP caching**: flush the neighbor table and re-learn the gateway via ARP / NDP.
- **Understand captive-portal session keying**: many portals key sessions off MAC + DHCP fingerprint + hostname, so changing all three demonstrates which one mattered.
- **Practice safe network experimentation** on your own router/AP before touching real production networks.

Works on any modern Linux distro with either `NetworkManager` (`nmcli`) or a plain `wpa_supplicant` + `dhclient`/`dhcpcd` stack. The MAC change uses the standard Linux netlink interface, so any wireless driver that honors `ip link set address` will work (most do; some Intel/MediaTek drivers require a module reload see *Caveats*).

## Usage

```bash
chmod +x wifi-identity-reset.sh
sudo ./wifi-identity-reset.sh                # auto-detect interface + SSID
sudo ./wifi-identity-reset.sh -i wlan0       # pick an interface explicitly
sudo ./wifi-identity-reset.sh -i wlan0 -s "Home"  # pick interface + SSID
sudo ./wifi-identity-reset.sh -m AA:BB:CC:DD:EE:FF # set a specific MAC
sudo ./wifi-identity-reset.sh -r          # restore the factory (permanent) MAC
```

Sample run:

```
[*] Interface: wlp2s0
[*] SSID: Home
[*] Current MAC: 3b:64:c2:33:22:12
[*] Generated new MAC: 02:7A:2F:9C:3A:A0
[*] Stopping the current connection...
[*] Flushing DHCP lease...
[*] Setting MAC to 02:7A:2F:9C:3A:A0...
[+] MAC changed: 3b:64:c2:33:22:12 -> 02:7a:2f:9c:3a:a1
[*] Flushing DNS cache...
[*] Temporary hostname: host-m4p2qx
[*] Reconnecting...
[+] Done. IP: 192.168.1.20/24 on wlp2s0 (MAC: 05:2a:1e:9b:3e:a2)
```

## How it works

Each step maps to one layer of the stack:

| Step | Layer | What changes | Linux interface |
| --- | --- | --- | --- |
| 1. Disconnect | L2 association | wpa_supplicant / NM drops the AP | `nmcli device disconnect` / `wpa_cli disconnect` |
| 2. Flush DHCP lease | L3 client state | Stored lease files removed so client requests a new one | `/var/lib/dhcp/*`, `/var/lib/NetworkManager/*.lease` |
| 3. Flush ARP cache | L2/L3 binding | Neighbor table cleared, gateway re-learned via ARP | `ip -s -s neigh flush all` |
| 4. Change MAC | L2 identity | New locally-administered, unicast MAC (`02:xx:...`) | `ip link set dev … address …` |
| 5. Flush DNS cache | App layer | Resolver cache cleared so lookups go out fresh | `resolvectl flush-caches`, restart `systemd-resolved`/`nscd` |
| 6. Randomize hostname | DHCP option 12 | New hostname sent in the next DHCPDISCOVER | `hostname …` |
| 7. Reconnect | All | New association + new DHCP lease | `nmcli device connect` or `dhclient` |

The generated MAC always has the locally-administered bit set (`02:…`), which is the IEEE-defined range for software-assigned addresses that's the same range Android, iOS, and Windows use for their MAC randomization features.

After a reboot the kernel restores the permanent MAC stored in the NIC's EEPROM. No persistent change to your system. `-r` restores it immediately via `ethtool -P`.

## Requirements

- Linux with a Wi-Fi adapter that supports runtime MAC changes (most do).
- `bash`, `ip` (from `iproute2`), `sudo`.
- Optional but recommended: `iw`, `ethtool`, `macchanger`, `nmcli` (or `dhclient`/`dhcpcd`), `resolvectl`. The script degrades gracefully if some are missing.

## Caveats

- A few wireless drivers (some `iwlwifi`, `mt76`) reject MAC changes while the device is up. If the script reports `MAC change did not stick`, try `sudo modprobe -r <driver> && sudo modprobe <driver>` and re-run.
- Some Linux distributions configure NetworkManager to randomize the MAC automatically (`wifi.cloned-mac-address=random`). On those, this script is mostly redundant but still useful for seeing every step explicitly.
- Use this on networks you own or have permission to test. The goal is to understand the protocols, not to evade them.

## Keywords

linux wifi mac address change, dhcp lease flush linux, arp neighbor cache flush, networkmanager nmcli reconnect, wpa_supplicant dhclient, captive portal client identity, mac randomization linux, iproute2 ip link set address, osi model demo script.

## License

MIT.
