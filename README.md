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

## Trading agent (optional, paper only)

An AI agent that trades an **Alpaca paper account** (fake money) in AI-sector stocks, so you can watch how it does over time. The Alpaca endpoint is hard-coded to `paper-api.alpaca.markets`, so the agent cannot place real-money orders.

When it runs: twice per market day, `TRADER_RUN_OFFSET_MIN` (default 30) minutes after the open and before the close, in New York time. It reads Alpaca's calendar, so holidays are skipped and half-days are handled. A slot that was missed (for example, the Pi was off) is run late only while the market is still open.

Each run:
1. **Pick.** Gemini proposes up to `TRADER_MAX_PICKS` AI-sector tickers, starting from a seed list (NVDA, MSFT, GOOGL, META, AMZN, ANT, AMD, AVGO, TSM, …). Each pick is checked against Alpaca: it must be active and tradable.
2. **Analyze.** [TradingAgents](https://github.com/TauricResearch/TradingAgents) (pinned to v0.7.1) rates each held stock and each pick: Buy, Overweight, Hold, Underweight or Sell. Held stocks are rated first.
3. **Decide.** One Gemini call turns the ratings into a target weight per stock. A negative weight means a short.
4. **Clamp.** Code then enforces hard limits:
   - no more than `TRADER_MAX_POSITION_PCT` (default 20%) of equity in any one stock;
   - gross exposure at most `TRADER_MAX_GROSS_PCT` (150%); net exposure between −50% and +100%;
   - at most 10 positions;
   - shorts only on easy-to-borrow stocks, in whole shares;
   - after a 5% loss in a day, or a 15% drop from the peak, the agent may only shrink positions.
5. **Trade.** Market orders for the difference, sells and covers first. Changes under $200 are skipped. Every order has a fixed client order ID, so a repeated run never places an order twice.

Every run is saved to `data/trader/runs/<date>-<open|close>.json`: picks, ratings with reasons, targets, orders and fills, the account before and after, and the cost.

**Gemini budget.** Google reports no spend per API key, so the agent prices every call itself: tokens × the rates in [`trader/prices.json`](trader/prices.json). It logs each call to `data/trader/usage.jsonl`.
- Each run may spend at most what is left of `TRADER_BUDGET_USD` (default $50 a month), divided by the runs left in the month.
- At the monthly cap it stops analyzing and trading until the next month.
- One stock costs about $0.07 with `gemini-3.5-flash-lite`.
- As a backstop, set a spend cap on the AI Studio Spend page too.
- Update `prices.json` when Google changes prices. Gemini 3.8 Flash prices change on 1 January 2027.

```bash
# pi5.local.conf (Mac)
ENABLE_TRADER=yes
ALPACA_API_KEY=PK...          # paper account keys
ALPACA_API_SECRET=...
GEMINI_KEY=...                # AI Studio key
```

Then run `pi5 setup stack`. The first time, it builds the `pi5-trader` image on the Pi, which takes a few minutes.

With `ENABLE_HOMEPAGE=yes`, the dashboard gets a **Trading agent** section showing:
- equity, today's P&L, and P&L since the start compared with SPY;
- Gemini spend against the budget;
- an equity curve against SPY;
- positions;
- each run's actions, with reasons.

| Command | What it does |
| --- | --- |
| `pi5 trader status` | Account, positions, spend, next run |
| `pi5 trader run-now [--dry-run] [--max-tickers N]` | Run once now. `--dry-run` plans orders without sending them. |
| `pi5 trader pause` / `resume` | Keep analyzing, but log orders without sending them. Same as `TRADER_PAUSE=yes`. |
| `pi5 trader logs` | Follow the container log |

**When something goes wrong**, the agent reports it in four places:
- the dashboard section, as a red or amber box;
- the Status field on the Trading card;
- the container's Docker health, so the dot turns red in Homepage and in the Containers list;
- `pi5 doctor`, as FAIL or WARN.

Errors:
- the scheduler loop fails, with a count of how many times;
- the last run failed;
- a scheduled run was missed by more than 20 minutes;
- a run is stuck for more than 45 minutes;
- the scheduler has stopped updating.

Warnings:
- the agent is paused;
- the budget is reached;
- Gemini calls have no price in `prices.json`.

Each run also keeps the warnings it logged, grouped and counted. The dashboard lists them under each run.

Cost: about 30 MB of RAM idle and about 250 MB during a run (limit `MEM_TRADER=768`).

**Trading agent tab.** With the trader on, Homepage gets a second tab, **Trading agent**: the account, positions and agent actions, then the run log for checking how the agent decides.

It shows a scorecard of the last 30 days: every real call, priced now. A Buy or Overweight call counts as right if the stock went up, Sell or Underweight if it went down, and Hold if it moved less than 2%. Calls are grouped by rating, with the hit rate and average move.

Each run's full detail is there too:
- the picks and why they were chosen;
- each rating, with the target weight before and after the limits and the price at the time;
- orders, notes and log warnings;
- Gemini calls and cost, by stage and by stock.

The three newest runs also keep:
- every TradingAgents stage's report for each stock: analysts, bull/bear debate, trader, risk team, final decision;
- the run's own log.

The scheduler's recent log lines are at the bottom. The data is the trader's `log.json`, on `127.0.0.1:9102` and read through Homepage's proxy. Each run's details are saved in `data/trader/runs/<run>/`.

This is an experiment, not investment advice. Paper fills are simulated and ignore slippage and market impact.

## Google Drive archive (optional)

Once a day, history older than `GDRIVE_KEEP_DAYS` (default 30) moves from the SD card to a Google Drive folder. That covers trader runs, research reports and TradingAgents' logs. The folder is also mounted read-only at `/mnt/gdrive` for browsing.

```bash
# pi5.local.conf (Mac)
ENABLE_GDRIVE=yes
GOOGLE_DRIVE_CLIENT_ID=...apps.googleusercontent.com   # OAuth client, type "Desktop app"
GOOGLE_DRIVE_CLIENT_SECRET=...
GOOGLE_DRIVE_FOLDER_ID=...                              # from the folder's URL
GOOGLE_DRIVE_TOKEN='{...}'                              # rclone authorize drive <client_id> <client_secret>
```

Then run `pi5 setup archive`.

How it signs in: rclone acts as you, with an OAuth token. A service account can't be used, because Google gives it no storage in a personal Drive ("Service Accounts do not have storage quota").

If the OAuth consent screen's publishing status is **Testing**, Google expires the token after 7 days. Set it to **In production**; an unverified app is fine for your own use. If the token does expire, the archive run fails, `pi5 doctor` shows `gdrive-archive` FAIL, and you get a new token with `rclone authorize`.

Limits, to keep the load on Google low:
- **Upload cap:** at most `GDRIVE_DAILY_UPLOAD_GB` per calendar day (default 256; Google allows 750). Uploads are counted in `/var/lib/pi5/gdrive-uploads`. Files beyond the cap wait for the next day, oldest first.
- **Rate limits:** `GDRIVE_TPS` API calls per second (default 4), `GDRIVE_BWLIMIT` upload speed (default 8 MB/s), and 2 transfers at a time.
- **Low priority:** the job runs at idle priority, daily at `GDRIVE_ARCHIVE_AT` (03:30) with up to 15 minutes of random delay.
- **Read-only mount:** caches folder listings for 30 minutes, makes at most 2 API calls per second, and can't upload around the cap.
- **Disk pressure:** when the disk passes `GDRIVE_DISK_HIGH_PCT` (80%), history older than 1 day is moved as well.
- **Market-data cache:** TradingAgents' cache can be downloaded again, so it is pruned locally, not uploaded.
- **Backups:** `pi5 backup` archives include `pi5.local.conf` with all your keys. They are uploaded only with `GDRIVE_BACKUPS=yes`.

Commands: `pi5 archive status` and `pi5 archive run [--dry-run]`. The dashboard has a **Drive archive** card, and `pi5 doctor` checks the mount and the last run.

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
