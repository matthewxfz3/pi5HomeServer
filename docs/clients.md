# Client apps

Each device gets its own UUID (`XRAY_CLIENTS` in `pi5.local.conf`), so you can revoke one device without touching the others.
Show the link and QR code with `pi5 client <name>`.

| Platform | App | Notes |
|---|---|---|
| iPhone / iPad | **Streisand** (free), **Shadowrocket** (paid), FoXray | Scan the QR code. Not in the China App Store: install before travelling, using a non-China Apple ID. |
| Android | **v2rayNG** | GitHub releases or Google Play. In the app: **+** → *Import config from QR code*. |
| macOS | **Streisand** / FoXray (Apple Silicon), V2Box | Paste the `vless://` link. |
| Windows | **v2rayN** | *Servers* → *Import bulk URL from clipboard*. |
| Linux | Nekoray / Throne, or `xray` directly | |

## Settings to check in the app
- **Protocol** VLESS, **flow** `xtls-rprx-vision`, **security** REALITY, **fingerprint** `chrome`. These all come from the link.
- **DNS:** leave the default, or set remote DNS to `8.8.8.8`. Either way, DNS through the tunnel is answered by **Pi-hole**, so ads are filtered.
- **Routing mode:** *Global* sends everything through home. In China, *Rule / bypass China* keeps Chinese sites fast and direct.

## Keep ads blocked on the device
- iPhone: Settings → [your name] → iCloud → **Private Relay: Off**. On networks using this Pi-hole, Private Relay is also refused automatically (Pi-hole answers NXDOMAIN for `mask.icloud.com`).
- Chrome / Edge: Settings → Privacy → **Use secure DNS: Off**. Firefox switches its automatic DoH off by itself on a Pi-hole network (Pi-hole answers Firefox's `use-application-dns.net` check).

## Revoke a device
1. Remove its name from `XRAY_CLIENTS`.
2. Delete its `XRAY_UUID_<name>` line.
3. Run `pi5 setup stack`.
