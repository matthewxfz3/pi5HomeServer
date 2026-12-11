# Router settings (Xfinity, plus other routers)

The Pi needs two router settings:

1. **A reserved (fixed) IP**, so its address never changes.
2. **One port forward: TCP 443 → the Pi**, so your devices can reach the tunnel from anywhere.

> **Forward only 443 to the Pi.** Never forward its SSH (52022), DNS (53) or Pi-hole admin (8080): those stay LAN-only by design. Forwards for other servers on your network (e.g. 51022) stay as they are.
>
> If DuckDNS is already updated by the gateway (the default, `ENABLE_DUCKDNS=no`), there is nothing to configure for it here.

Xfinity menus change often. If a label below doesn't match, look for the same idea under *Advanced settings*.

## 1. Reserve the Pi's IP

**Which interface:**
- **Ethernet plugged in** (recommended): reserve the IP shown for **eth0**. Wi-Fi is switched off later.
- **Wi-Fi only:** reserve the IP shown for **wlan0**.

`pi5 wizard` (step 3) prints both MAC addresses and IPs.

**Xfinity app:**
1. Open the **WiFi** tab → **See devices** / **Connected devices** → pick **pi5**.
2. Look for **Reserve IP** / **Reserved IP** and enable it. Keep the current IP.

**Xfinity web admin (`http://10.0.0.1`, if your gateway still offers it):**
- Connected Devices → Devices → **Edit** next to *pi5* → *Configuration: Reserved IP* → Save.

**Other routers:** look for *DHCP reservation*, *Static lease* or *Address reservation*, and bind the Pi's MAC to its current IP.

## 2. Forward TCP 443 to the Pi

**Xfinity app:**
1. Open the **WiFi** tab → **View WiFi equipment** → **Advanced settings** → **Port forwarding**.
2. **Add port forward** → choose device **pi5**.
3. Choose **Manual setup**: protocol **TCP**, port **443** (both external and internal).
4. **Apply.**

**Other routers:** *Port forwarding* / *Virtual server* / *NAT*: external TCP 443 → `<Pi IP>`:443.

## Checks

- **Test from outside your home.** Use a phone on **cellular**: connect the tunnel and open <https://ifconfig.me>. It should show your home IP. A test from inside your home Wi-Fi can fail even when everything is fine, because many routers don't support "hairpin" connections to their own public IP.
- **Is the IP actually public?** Compare the router's **WAN IP** (app → *Advanced settings* / *Gateway details*) with `pi5 status` → *Public*.
  - They match → good.
  - They differ → your ISP uses carrier-grade NAT (rare on Xfinity). Ports can't be forwarded; you'd need a small cloud VPS as a relay.
- **xFi Advanced Security** can block inbound connections. If the tunnel fails only from outside, check *Advanced Security → Blocked activity* and allow the Pi.
