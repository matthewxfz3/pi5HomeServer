# pi5HomeServer: step-by-step setup guide

This guide takes you from a blank microSD card to a working tunnel and ad blocker, in about 45 minutes.
You type every command on your **Mac**. `pi5` connects to the Pi over SSH for you.

> **Easiest path: let `pi5` guide you.** Clone the repo (Part 3), run `./pi5`, and pick **Guided setup**.
> It walks you through every part below, from flashing the card to the final validation, checks each step,
> and resumes where you stopped. This guide is the same flow in writing, for reference.

| Part | What you do | Time |
|---|---|---|
| [0](#part-0--what-you-need) | Gather the hardware and accounts | – |
| [1](#part-1--flash-the-sd-card) | Flash the SD card with Raspberry Pi Imager | 10 min |
| [2](#part-2--first-boot) | Power on the Pi and check it is on your network | 5 min |
| [3](#part-3--get-the-repo-and-configure-it) | Clone this repo and enter your settings | 5 min |
| [4](#part-4--run-the-wizard) | The guided setup installs everything | 15 min |
| [5](#part-5--router-settings) | Reserve the IP and forward port 443 | 5 min |
| [6](#part-6--connect-your-devices) | Set up your phone and laptop | 5 min |
| [7](#part-7--everyday-use) | Everyday commands | – |
| [8](#part-8--troubleshooting) | Fixes, organised by symptom | – |
| [Final](#appendix-hardware-acceptance-checklist) | Final validation: `./pi5 validate` | 10 min |

---

## Part 0: What you need

**Hardware**
- Raspberry Pi 5 (2 GB is enough)
- microSD card, 32–64 GB, A2 class (e.g. SanDisk Extreme)
- **Official 27W USB-C power supply.** Weaker supplies cause throttling.
- **Active Cooler** for the Pi 5
- Ethernet cable to your router (recommended; Wi-Fi works too)
- Optional: a small UPS, so the tunnel survives power blips while you travel

**On your Mac**
```bash
brew install gum openssl qrencode        # guided UI, REALITY keys, QR codes
brew install --cask raspberry-pi-imager
ls ~/.ssh/id_ed25519.pub || ssh-keygen -t ed25519   # your SSH key
```

**Free accounts**
- **[DuckDNS](https://www.duckdns.org): usually already set up on your gateway**. The router keeps the name pointing at your home IP, so the Pi only needs the name, not the token. No DuckDNS yet? Add a subdomain there and enable DuckDNS on your router, or set `ENABLE_DUCKDNS=yes` and give `pi5 init` the token.
- **[Healthchecks.io](https://healthchecks.io).** Add a check with Period **5 minutes** and Grace **10 minutes**. Copy its **ping URL** (`https://hc-ping.com/…`). Add an email or app notification.

---

## Part 1: Flash the SD card

1. Insert the microSD card into your Mac and open **Raspberry Pi Imager**.
2. Choose:
   - **Device:** Raspberry Pi 5
   - **OS:** Raspberry Pi OS (other) → **Raspberry Pi OS Lite (64-bit)**. Lite has no desktop, which saves about 300 MB of RAM.
   - **Storage:** your microSD card
3. When Imager offers **OS customisation**, open it (Imager 1.x: *Edit settings*; Imager 2.x: the *Customisation* steps) and fill in:

   | Setting | Value |
   |---|---|
   | Hostname | `pi5` |
   | Username / password | e.g. `pi`, plus a strong password. You won't log in with the password, but Imager requires one. |
   | Wireless LAN | your Wi-Fi name and password. Set **Wireless LAN country** to your country (e.g. `US`). |
   | Locale | your time zone |
   | **SSH** (Services / Remote access tab) | **Enable SSH → Allow public-key authentication only.** Paste the output of `cat ~/.ssh/id_ed25519.pub` |

4. Save, then **Write**. Wait for *verify* to finish, then eject the card.

> **Prefer the command line?** `./pi5 flash` does all of this without the Imager window: it downloads
> Raspberry Pi OS Lite (64-bit), checks its SHA-256, asks for your Wi-Fi name and password (hidden), writes the
> card with your hostname, user, time zone and SSH key (password login off), then reads the card back to check.
> It needs your Mac password for `sudo` to write the raw disk.
>
> In guided mode, the **Flash the SD card** step shows this table with your own values, copies your SSH
> public key to the clipboard (paste with ⌘V) and opens Imager for you.

---

## Part 2: First boot

1. Put the card in the Pi.
2. Plug **Ethernet** into your router (recommended).
3. Connect the **27W power supply** last.
4. Wait **2–3 minutes**. On first boot the Pi resizes the card and joins Wi-Fi.
5. Check from the Mac:
   ```bash
   ping -c 3 pi5.local
   ```
   You should see replies. If you don't, see [Part 8 → the Pi isn't found](#the-pi-isnt-found). The wizard also retries for 3 minutes.

---

## Part 3: Get the repo and configure it

```bash
git clone https://github.com/matthewxfz3/pi5HomeServer.git
cd pi5HomeServer
./pi5            # → Guided setup (or run the pieces by hand: ./pi5 init, ./pi5 wizard)
```

You can do this before Part 1: guided mode asks for your settings first, so the values it shows for Imager
match. The **Your settings** step asks for the username, hostname, time zone, DuckDNS name, who updates
DuckDNS (your router, or the Pi with a token) and the Healthchecks.io URL, then runs `init`.

`init` creates `pi5.local.conf`. It is **gitignored and never committed**. It holds:
- **Generated automatically:**
  - the Pi-hole password
  - the REALITY key pair and short ID
  - one UUID per device (`XRAY_CLIENTS="phone laptop"`)
- **Asked for:**

  | Prompt | Answer |
  |---|---|
  | DuckDNS subdomain | your subdomain, just the name (e.g. `myhome`), not `.duckdns.org` |
  | Healthchecks.io ping URL | `https://hc-ping.com/…`. Press Enter to skip, but then nobody is alerted if the Pi dies. |

Expected ending:
```
    ✓ config ready (secrets masked):
      DUCKDNS_SUBDOMAIN      myhome
      DUCKDNS_TOKEN          ****9a1c
      ...
```

Want to change a default, such as the time zone, the REALITY camouflage site or the device names? Add the line to `pi5.local.conf`, for example `TZ=Asia/Shanghai`. Every option is documented in [`pi5.conf`](../pi5.conf).

---

## Part 4: The guided setup

```bash
./pi5            # menu → Guided setup   (same as: ./pi5 wizard)
```

Guided mode has 10 steps. It uses [gum](https://github.com/charmbracelet/gum) for menus and prompts when it is
installed, and plain prompts otherwise. It saves progress, so if anything stops it, fix the problem and run
`./pi5` again to continue where it left off (`./pi5 wizard --reset` starts over).

| Step | What happens | What you do |
|---|---|---|
| 1. Prepare this Mac | Checks `ssh`, `rsync`, OpenSSL, qrencode, Imager and your SSH key; offers to install what's missing | answer the install prompts |
| 2. Your settings | Asks for your settings and generates secrets ([Part 3](#part-3--get-the-repo-and-configure-it)) | type or accept each value |
| 3. Flash the SD card | Shows the Imager settings, copies your SSH key, opens Imager ([Part 1](#part-1--flash-the-sd-card)) | flash the card, confirm "Write Successful" |
| 4. First boot | Waits up to 5 minutes for SSH, writes `Host pi5` in `~/.ssh/config`, then checks the hostname, 64-bit OS and Lite ([Part 2](#part-2--first-boot)) | power on the Pi |
| 5. Reserve the IP | Shows the MAC address and IP of `eth0` / `wlan0` | reserve that IP on the router ([Part 5](#part-5--router-settings)) |
| 6. Install | Copies the repo to `/opt/pi5HomeServer` on the Pi and runs `setup` (below). Takes about 10 minutes, mostly image downloads. | answer **Yes** to the reboot |
| 7. Health check | Runs `pi5 doctor` | read any `fix:` hints |
| 8. Port forward | Shows exactly what to forward, then tests it | forward **TCP 443** ([Part 5](#part-5--router-settings)) |
| 9. Phone | Shows a QR code for each device and asks whether the cellular test worked | scan it ([Part 6](#part-6--connect-your-devices)) |
| 10. Final validation | Runs `./pi5 validate` ([below](#appendix-hardware-acceptance-checklist)) | answer each test |

The setup steps run in order. Each one can be re-run safely, and `pi5 setup <step>` runs just one:

| Step | Does |
|---|---|
| `base` | Updates the OS, installs `btop` and tools, enables automatic security updates, refuses to run if a desktop is installed |
| `memory` | Checks for zram swap (compressed RAM, no swapping to the SD card), sets `vm.swappiness=100` |
| `storage` | Mounts `/` with `noatime` and caps journald at 50M |
| `ssh` | Moves SSH from 22 to **52022**, key-only login, no root login, fail2ban. The Mac updates `ssh pi5` to the new port by itself. |
| `firewall` | UFW: only **443/tcp** is public. SSH, DNS and the Pi-hole UI are LAN-only. Docker can't bypass it. |
| `tune` | TCP BBR, Bluetooth off, Wi-Fi off **only if** Ethernet is up and your SSH session isn't on Wi-Fi, hardware watchdog |
| `docker` | Docker Engine with log limits (10m × 3) |
| `stack` | Starts Xray (VLESS+REALITY) and Pi-hole, and adds the DoH / Private Relay blocklists |
| `heartbeat` | Runs doctor every 5 minutes and reports to Healthchecks.io. DuckDNS is left to your router; with `ENABLE_DUCKDNS=yes` the Pi updates it every 5 minutes instead. |

Install runs on the Pi as a background job, so a dropped SSH connection doesn't stop it. To watch it again:

```bash
./pi5 setup --attach
```

A healthy `pi5 doctor` looks like this:
```
PASS  zram                 /dev/zram0 1007 MB
PASS  swappiness           100
PASS  bbr                  bbr + fq
PASS  ethernet             link up, 1000Mb/s
PASS  wifi                 off (Ethernet in use)
PASS  throttling           0x0
PASS  watchdog             /dev/watchdog0, systemd pings every 15s
PASS  firewall             only 443/tcp public
PASS  container:xray       running, mem 0.9% (12MiB / 128MiB)
PASS  container:pihole     running/healthy, mem 21% (54MiB / 256MiB)
PASS  dns-block            ad.doubleclick.net blocked (141278 domains on blocklists)
PASS  ssh                  listening on port 52022
PASS  ddns                 myhome.duckdns.org -> 73.x.x.x (updated by router)
...
27 pass, 0 warn, 0 fail
```

`WARN` lines are advice, and the setup works anyway. A common one is `wifi … Ethernet recommended`, when the Pi runs on Wi-Fi only. `FAIL` lines need fixing, and each one comes with a `fix:` hint.

---

## Part 5: Router settings

Full details with screenshots-in-words are in [router-xfinity.md](router-xfinity.md). In short:

1. **Reserve the Pi's IP** (wizard step 3), so the address never changes.
   - **Ethernet plugged in:** reserve the IP shown for **eth0**.
   - **Wi-Fi only:** reserve the IP shown for **wlan0**.
2. **Port forward TCP 443 → the Pi** (wizard step 7). **Never forward SSH (52022) or DNS (53).** If another server on your network already uses a port (e.g. 51022), leave its forward as it is.

---

## Part 6: Connect your devices

```bash
./pi5 client            # every device
./pi5 client phone      # one device
```

1. Install a client app. See [clients.md](clients.md). **Install it before travelling to China**, because the China App Store doesn't carry these apps.
2. Scan the QR code, or paste the `vless://` link.
3. **Test it properly:**
   - Turn **Wi-Fi off** on the phone so it uses cellular.
   - Connect in the app.
   - Open <https://ifconfig.me>. It should show your **home** IP.
   - Open a news site. Ads should be gone.
4. On the phone, turn off **iCloud Private Relay** (Settings → Apple ID → iCloud) and set the browser's "Secure DNS" setting to off or "Use current service provider". Both can let ads slip past Pi-hole. Pi-hole also blocks them network-wide.

---

## Part 7: Everyday use

All from the Mac (`./pi5 …`, or put the repo on your `PATH`):

| Command | Use |
|---|---|
| `pi5 status` | One-screen summary: RAM, zram, temperature, containers, public IP vs DuckDNS, last heartbeat |
| `pi5 monitor` | Live status that refreshes every 5 seconds |
| `pi5 top` | btop on the Pi (`q` to quit) |
| `pi5 doctor` | All health checks, with fixes |
| `pi5 logs xray -f` | Follow Xray logs (also: `pihole`, `setup`, `heartbeat`, `ddns`, `ssh`) |
| `pi5 update` | Pull new container images and restart. OS security updates are automatic. |
| `pi5 backup` | Back up config and data to `./backups/` on your Mac. **Do this after setup.** |
| `pi5 restore <file>` | Restore onto a freshly set-up Pi |
| `pi5 tunnel` | Open the Pi-hole admin at <http://localhost:8080/admin> through SSH (and the dashboard at <http://localhost:3000>, if enabled) |
| `pi5 ssh` | Shell on the Pi |
| `pi5 bench` | Measures DNS speed and upload speed. Upload speed is the tunnel's speed limit. |
| `pi5 debug bundle` | Diagnostics with secrets redacted, copied to `./backups/` |

**Optional dashboard:**
1. Add `ENABLE_BESZEL=yes` and `ENABLE_HOMEPAGE=yes` to `pi5.local.conf`.
2. Run `pi5 init`, then `pi5 setup firewall stack`.
3. Open `http://<pi-ip>:3000`. It shows CPU, RAM, disk, temperature, Pi-hole stats and container status. See the README's *Dashboard* section.

**Changing settings:**
1. Edit `pi5.local.conf` on the Mac.
2. Run `pi5 setup <step>`, e.g. `pi5 setup stack` after changing clients or ports.

It copies the new config to the Pi automatically.

**Adding a device:**
1. Add its name to `XRAY_CLIENTS` in `pi5.local.conf`.
2. Run `pi5 init`, which generates its UUID.
3. Run `pi5 setup stack`, then `pi5 client <name>`.

---

## Part 8: Troubleshooting

### The Pi isn't found
- **Still booting?** Wait until the green LED stops flickering, which takes 2–3 minutes on first boot.
- **Wrong Wi-Fi details or country** in Imager: plug in Ethernet, or re-flash.
- **Mac on a guest network or VPN:** turn off any VPN on the Mac and join the same network as the Pi.
- **Re-flashed the card?** Forget the old host keys: `ssh-keygen -R pi5.local` and `ssh-keygen -R '[pi5.local]:52022'`.
- **Find the IP in your router's device list**, then run `./pi5 connect 10.0.0.23`.

### The tunnel won't connect
1. Run `pi5 doctor`. `xray`, `firewall` and `ddns` must all PASS.
2. Test on **cellular**, not home Wi-Fi. Many routers can't loop back to their own public IP.
3. Check the router's port forward: **TCP 443 → the Pi's reserved IP**.
4. Check your home IP is public: the router's WAN IP must equal `pi5 status` → *Public*. If they differ, your ISP uses CGNAT, and you'd need a VPS relay.
5. In China, if it stops working, try a different `REALITY_SNI` / `REALITY_DEST`: a large non-blocked TLS 1.3 site, e.g. `addons.mozilla.org:443`. Avoid apple.com and microsoft.com, which Xray warns about. Then run `pi5 setup stack` and re-import the clients.

### Ads aren't blocked
- **Through the tunnel:** tunnel DNS goes to Pi-hole automatically. Check `pi5 doctor` → `dns-block` and `dns-resolve`.
- **Browser DoH or iCloud Private Relay** bypasses DNS filtering. Turn them off (Part 6).
- **Apps with hard-coded DNS:** `BLOCK_DOH=yes` blocks the common public DoH resolvers.

### Healthchecks.io says "down"
- **No ping at all:** the Pi is off, home internet is down, or the power is out. That's the alert working; a UPS helps.
- **A "failure" ping:** the message body contains the failing doctor checks. Run `pi5 doctor` for details.

### Something else
```bash
./pi5 debug bundle      # copied to ./backups/, secrets redacted
./pi5 logs setup        # last setup run
```

---

## Appendix: hardware acceptance checklist

Run these once after setup to prove the whole thing works end to end. **`./pi5 validate`** (the last guided
step) walks you through them: it runs the automatic ones (doctor, reboot, alert, watchdog, backup, speed),
asks you about the ones only you can see, and saves a PASS/FAIL report to `~/.config/pi5/validation-*.md`.

- [ ] **`pi5 doctor` shows 0 fail.**
- [ ] **From outside your network, only 443 is open.** On cellular, using a phone app like *Network Analyzer*, or from a cloud VM:
  ```bash
  nmap -Pn -p 22,53,443,8080,52022 myhome.duckdns.org
  ```
  Only 443 should show `open`.
- [ ] **Phone on cellular → tunnel → <https://ifconfig.me> shows your home IP, and ads are gone.**
- [ ] **Reboot.** Run `pi5 ssh sudo reboot` and wait. Afterwards `pi5 doctor` passes, Wi-Fi/Bluetooth show `off`, and zram is listed.
- [ ] **Container failure alert.** Run `pi5 ssh sudo docker stop pihole`. Within 5 minutes Healthchecks.io should get a **failure** ping naming `container:pihole`. Bring it back with `pi5 up`.
- [ ] **Outage alert.** Unplug the network cable. Healthchecks.io should alert after its grace period.
- [ ] **Watchdog.** This crashes the kernel on purpose:
  ```bash
  pi5 ssh 'echo c | sudo tee /proc/sysrq-trigger'
  ```
  The Pi should reboot by itself within about 15 seconds.
- [ ] **Backup restore.** Run `pi5 backup` and keep the file. On a fresh SD card, run `pi5 wizard --reset`, then `pi5 restore backups/pi5-backup-*.tar.gz`. Your existing phone profile should still connect.
- [ ] **`pi5 bench`.** Note your upload speed: that is your tunnel's top speed.
