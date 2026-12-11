# pi5HomeServer

**A Raspberry Pi 5 (2 GB) as a home server for cool home services**: one script to set it up, keep it healthy and add more services.

It ships with three services:

- **A private tunnel that works through the Great Firewall and secures hotel/airport Wi-Fi.** It uses VLESS + REALITY on TCP 443 (Xray), so to an observer it looks like an ordinary TLS 1.3 connection to a well-known website.
- **Network-wide ad blocking.** Pi-hole v6 filters home devices and every device connected through the tunnel.
- **Alerts that still work when the Pi is dead.** The Pi checks itself every 5 minutes and reports to Healthchecks.io. If the Pi or your home internet goes down, the missing check-in triggers the alert.

You manage everything with **one script (`pi5`)** and **one config file (`pi5.conf`)**, from your Mac, over SSH (port 52022, LAN only).
New services slot in as Docker Compose services and get the same firewall, logging, memory limits, backups and health checks ([Adding a service](#adding-a-service)).
Dashboards are optional and LAN-only: [Homepage + Beszel](#dashboard-optional) for one page of server and service health.

```
 phone / laptop (anywhere) ──TLS 443──▶ router ──▶ Pi 5 ─ Xray (VLESS+REALITY)
                                                        │      │ DNS
                                                        │      ▼
 home devices ──────────────── DNS ─────────────────────┴─▶ Pi-hole ──▶ 8.8.8.8
                                                    every 5 min: pi5 doctor ──▶ Healthchecks.io
```

**→ New here? Follow the step-by-step guide: [docs/SETUP.md](docs/SETUP.md)** (about 45 minutes, starting from a blank SD card).

## Quick start

```bash
brew install gum openssl qrencode
git clone https://github.com/matthewxfz3/pi5HomeServer.git && cd pi5HomeServer
./pi5           # menu → Guided setup: settings, flash the SD card, first boot, install,
                # router, phone, final validation. Resumable; run ./pi5 again to continue.
```

Guided mode uses [gum](https://github.com/charmbracelet/gum) when it's installed and plain prompts otherwise.

## Commands

`pi5` detects where it is running. On the **Mac** it copies the repo and config to the Pi and forwards commands over SSH. On the **Pi** it does the work.

| Setup | Operate | Monitor | Debug |
|---|---|---|---|
| `wizard` guided setup (or just `./pi5`) | `up` / `down` / `restart [svc]` | `status` summary | `doctor` checks + fixes |
| `validate` final end-to-end test | | | |
| `init` generate secrets | `update` new images | `monitor` live view | `debug bundle` diagnostics, secrets redacted |
| `connect` find the Pi | `backup` / `restore` | `top` btop | `logs [svc] [-f]` |
| `setup [step…]` install | `client [name]` QR codes | | `shell <svc>`, `bench`, `ssh`, `tunnel` |
| `config show\|check\|get` | | | |

Run `./pi5 help` for details.

## Configuration

- **[`pi5.conf`](pi5.conf)** holds the defaults and is committed. Every setting is documented inline. Highlights:
  - Google DNS upstream
  - 7-day Pi-hole history
  - zram with `swappiness=100`
  - TCP BBR
  - Bluetooth off
  - Wi-Fi off once Ethernet is in use
  - hardware watchdog
  - container memory limits
- **`pi5.local.conf`** holds secrets and your overrides. It is **gitignored**, created by `pi5 init` from [`pi5.local.conf.example`](pi5.local.conf.example). Your Mac keeps the master copy, and `pi5 push` copies it to the Pi with mode 600.

## Design choices

| Choice | Why |
|---|---|
| **Plain Xray** instead of the 3X-UI panel | The config is generated from `pi5.conf` and kept in git. It uses about 15 MB of RAM instead of about 100 MB, and there is no admin panel to attack or patch. |
| **SSH + btop + `pi5 doctor`** by default, dashboards opt-in | Saves RAM and SD-card writes. A Homepage dashboard fed by Beszel is optional (`ENABLE_HOMEPAGE=yes`, see [Dashboard](#dashboard-optional)), as is Uptime Kuma (`ENABLE_KUMA=yes`). |
| **Host networking** for Xray and Pi-hole | No Docker NAT overhead, and UFW actually applies. Ports Docker publishes skip UFW, so any published port is bound to the LAN IP and limited by a `DOCKER-USER` rule. |
| **DuckDNS updated by your router** (`ENABLE_DUCKDNS=no`, default) | The gateway already keeps the name current. `ENABLE_DUCKDNS=yes` makes the Pi do it with a systemd timer instead (no container, no RAM between runs). Doctor checks the name resolves to your public IP either way. |
| **SSH on port 52022**, not 22 | Less noise; 51022 is taken by another server on this network. Setup moves sshd from Imager's 22 to `SSH_PORT`, and the Mac side follows automatically. |
| **Healthchecks.io fed by `pi5 doctor`** | One external check covers both "the Pi is down" (no ping) and "something is broken" (a `/fail` ping that says what failed). |
| **Idempotent steps** using drop-in files and marked blocks | `pi5 setup` can always be re-run safely. Every change it makes is listed. |

**Expected RAM use:** about 350–450 MB of 2 GB, leaving more than 1.4 GB free.

## Security model

- The internet can reach only **TCP 443** (Xray REALITY). SSH, DNS and the Pi-hole admin page are allowed from the LAN only, through UFW plus `DOCKER-USER`.
- SSH runs on **port 52022**, keys only, with no root login and fail2ban. It is never forwarded on the router.
- Each device has its own UUID, so one device can be revoked without affecting the others.
- Secrets never enter git:
  - `.gitignore` covers `pi5.local.conf`, `data/` and `backups/`.
  - CI runs gitleaks.
  - `config show` and `debug bundle` mask or redact every secret.

## Known limits (and what this repo does about them)

| Risk | Mitigation |
|---|---|
| Monitoring can't report its own death | External heartbeat to Healthchecks.io: no ping produces an alert |
| Power or ISP outage while travelling | Use a UPS for the Pi and router. For guaranteed uptime in China, also keep a backup VPS. |
| microSD wear | zram (no swap writes), `noatime`, journald and Docker log caps, 7-day Pi-hole history, `pi5 backup` |
| Apps bypassing Pi-hole with DoH or hard-coded DNS | Tunnel DNS is forced to Pi-hole. The DoH resolver blocklist plus Pi-hole's iCloud Private Relay and Firefox canary handling (`BLOCK_DOH=yes`). |
| Tunnel speed | Limited by your home **upload** speed. `pi5 bench` measures it. |

## Adding a service

Every service is a Docker Compose service in [compose.yml](compose.yml), switched on from `pi5.conf`. For example, Home Assistant:

1. Add it to `compose.yml` behind a profile, with a memory limit and the shared log settings:
   ```yaml
     homeassistant:
       profiles: [homeassistant]
       image: ghcr.io/home-assistant/home-assistant:stable
       container_name: homeassistant
       network_mode: host            # UFW governs host-network ports
       restart: unless-stopped
       mem_limit: 512m
       volumes:
         - ./data/homeassistant:/config
       logging: *logging
   ```
2. In `pi5.local.conf`, add these two lines:
   ```bash
   EXTRA_SERVICES="homeassistant"
   LAN_PORTS="8123/tcp"
   ```
   The first starts the service's profile. The second opens its port to the LAN only.
3. Run `pi5 setup firewall stack`, then `pi5 doctor`.

`pi5 backup` already includes everything under `data/`. Use the `check_containers` pattern in `pi5` to add a doctor check for the new service. Mind the RAM: the base stack uses about 400 MB of 2 GB.

## Dashboard (optional)

One LAN-only page showing CPU, RAM, disk and temperature (from Beszel), Pi-hole stats, and a status dot for each container.

Below the cards is a panel showing:
- each container's health (healthy, starting, unhealthy, or not reporting);
- 6-hour line charts of CPU, memory, disk and temperature.

The panel comes from `templates/homepage/custom.js`. Your browser reads the data straight from Beszel, so the panel needs `BESZEL_AUTO_LOGIN=yes`.

**Tunnel usage.** The Xray card and the "Tunnel · last 6 hours" charts show:
- connections on 443;
- online sessions;
- traffic;
- DNS queries from tunnel users.

How it works:
- `pi5-tunnel-stats` records a sample every minute. It reads Xray's stats API, which listens on `127.0.0.1:10085`.
- The history is kept in RAM (`/run/pi5-stats`), so it never writes to the SD card and a reboot clears it.
- A read-only server on `127.0.0.1:9101` passes it to Homepage. Use `pi5 tunnel-stats` for the raw JSON.
- DNS counts run one minute behind, because Pi-hole saves queries to its database once a minute.

```bash
# pi5.local.conf (Mac)
ENABLE_BESZEL=yes
ENABLE_HOMEPAGE=yes
```

Then run `pi5 init` (generates `BESZEL_PASS`) and `pi5 setup firewall stack`. Open:

- Homepage: `http://<pi-ip>:3000`
- Beszel: `http://<pi-ip>:8090`. Log in as `BESZEL_USER` / `BESZEL_PASS`. Beszel keeps the history and can alert.
  To skip the login page, set `BESZEL_AUTO_LOGIN=yes`. Then anyone who can reach the Pi (LAN or tunnel) can use Beszel as that account, including changing its settings and alerts.

From outside the LAN, `pi5 tunnel` forwards both to `localhost`.

What setup does:
- **Beszel:**
  - creates the hub login on first start;
  - gives the agent the hub's key;
  - adds the Pi to the hub.
- **Homepage:**
  - Generates its config from [`templates/homepage/`](templates/homepage/). Local edits under `data/homepage` are overwritten.
  - Gets passwords through `HOMEPAGE_VAR_*` environment variables, so they are never written to its files.
  - Reads Docker through a read-only socket proxy bound to `127.0.0.1`, which can list containers but not change them.

`pi5 doctor` checks that the dashboard answers and that the Beszel agent reports.

Cost: about 260 MB more RAM, measured on a Pi 5: Homepage 165, socket proxy 45, Beszel hub 35, agent 17.

## Development

```bash
brew install shellcheck shfmt bats-core
git config core.hooksPath .githooks   # pre-commit: scripts/check.sh --fast
scripts/check.sh                      # shellcheck, shfmt, project lint, bats (what CI runs)
```

The code is split into modules: `pi5` is the entry point, shared and Mac code lives in `lib/` and `lib/mac/`,
and Pi code in `lib/pi/`, with **one file per setup step** holding the step and the doctor checks that verify it.
See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the layout and the rules `scripts/lint.sh` enforces,
and [CONTRIBUTING.md](CONTRIBUTING.md) for checklists (new step, check, service, command).

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs:
- **Lint and scan:** `scripts/check.sh --fast` (shellcheck on every file, shfmt, project lint rules), `docker compose config`, and a gitleaks secret scan.
- **Unit tests:** bats on Linux and on macOS (bash 3.2, controller mode), including structure tests (every step has checks, every module is loaded, every command is dispatched, `pi5` runs with an empty environment) and tests for the lint rules themselves.
- **Integration test:** on an arm64 runner, installs the Docker stack with `pi5 setup`, checks that `pi5 doctor` passes, and checks that running setup again makes **0 changes**.

On real hardware, run `./pi5 validate`, which walks through the [acceptance checklist](docs/SETUP.md#appendix-hardware-acceptance-checklist) in docs/SETUP.md, including:
- reboot the Pi
- crash the kernel with `echo c > /proc/sysrq-trigger` (the watchdog should reboot it)
- stop Pi-hole (Healthchecks.io should get a `/fail` ping)
- restore a backup onto a fresh SD card

## License

MIT
