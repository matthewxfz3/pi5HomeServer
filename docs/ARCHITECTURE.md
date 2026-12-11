# Architecture

`pi5` is one command with two modes. On the **Mac** (controller) it guides setup and forwards
commands over SSH. On the **Pi** (node) it does the work. Mode comes from `uname`
(`PI5_MODE` overrides it).

```
 Mac: ./pi5 <cmd> ── lib/cli.sh controller_main
        │  local:     init, config, client, flash, wizard, validate, connect, push
        └─ forwarded: auto_push (rsync) ─ ssh pi5 ─▶ Pi: /opt/pi5HomeServer/pi5 <cmd>
                                                         lib/cli.sh node_main
                                                         setup · doctor · status · up · …
```

## Layout

```
pi5                     entry: strict mode, bootstrap_env, globals, step order, sources every module
lib/core.sh             environment contract, output, tool wrappers, idempotent file helpers
lib/net.sh              IPv4 math (pure bash)
lib/config.sh           load pi5.conf + pi5.local.conf, resolve "auto", validate
lib/secrets.sh          key/UUID/password generation, `init`, `config`
lib/clients.sh          VLESS links + QR codes
lib/cli.sh              help, controller_main, node_main, main
lib/mac/                Mac only: ssh transport, ui (gum), flash, wizard, validate
lib/pi/setup.sh         step runner, verify, detached systemd job, shared step helpers
lib/pi/steps/<step>.sh  one setup step each: step_<step> + STEP_CHECKS_<step> + its check_ functions
lib/pi/doctor.sh        report(), run_checks, doctor_checks, system-wide checks
lib/pi/{operate,monitor,debug}.sh
scripts/check.sh        everything CI checks (shellcheck, shfmt, lint, bats)
scripts/lint.sh         project rules (below)
tests/                  bats: unit tests with PATH shims, structure and lint tests
```

`lib/*.sh` and `lib/mac/*.sh` must run on **macOS bash 3.2**. `lib/pi/` may use bash 5.

## Setup steps and their checks

Each step lives in `lib/pi/steps/<step>.sh` and holds three things:

| Part | Purpose |
|---|---|
| `step_<step>` | applies the change. Idempotent: writes only through `put_file`, `ensure_block`, `ini_set`, `render`, which count changes. A second run must report `0 change(s)` (CI checks this). |
| `STEP_CHECKS_<step>="…"` | names the doctor checks that prove the step worked |
| `check_<name>` | one check each, reporting through `report PASS\|WARN\|FAIL\|SKIP <name> <detail> [fix hint]` |

`PI5_SETUP_STEPS` in `pi5` sets the order. From the step files:

- `pi5 setup` runs the steps, then **verifies** them with their checks (advisory, because some only pass after a reboot).
- `pi5 doctor` runs every step's checks plus `SYSTEM_CHECKS`. The heartbeat timer runs doctor every 5 minutes, so a failing check reaches Healthchecks.io.

**Check outcomes, not methods.** For example, "no swap device is backed by the SD card" is better than
"our zram config file exists". An OS update that changes a default then shows up as a failing check.

## Rules

Each rule exists because breaking it caused a real failure on a Pi. `scripts/lint.sh` and
`tests/structure.bats` enforce them; `# lint:allow <rule> (reason)` marks a deliberate exception.

| Rule | Enforced by | Incident it prevents |
|---|---|---|
| Normalise the environment once, in `bootstrap_env` (HOME, PATH) | structure test: `env -i` run | setup died under systemd: `HOME: unbound variable` |
| apt only through `apt_get`/`apt_install` (waits for the dpkg lock) | lint `apt` | setup failed while a fresh Pi ran unattended-upgrades |
| every `curl` has `-m`; must-succeed downloads use `http_get` (retries) | lint `curl` | a Wi-Fi blip on first boot aborted the Docker install |
| Imager only through `imager_write` | lint `imager` | `/dev/rdiskN` rejected by the Imager CLI |
| ssh to the Pi only through `remote`/`remote_raw`/`SSH_OPTS` (pinned key, port) | lint `ssh-opts` | a passphrase key in the agent made every probe fail |
| Pi code never prompts, reads `/dev/tty` or `$HOME` | lint `pi-interactive` | setup runs in a systemd unit with no terminal |
| Mac code stays bash 3.2 | lint `bash32` + macOS CI job | macOS ships bash 3.2 |
| `put_file` never in a pipeline | lint `pipe-put_file` | change counts lost in a subshell |
| every step has a file, `step_`, checks; every check is run | structure tests | setup changes that doctor never verified (zram writeback) |
| every module is sourced; every help command is dispatched | structure tests | dead or unreachable code after a refactor |
| state that spans Mac and Pi is reconciled even on failure | code review (e.g. `sync_ssh_port` after any setup) | Mac kept using port 22 after a half-finished setup |

shellcheck runs on **every file**: `shellcheck -x pi5` only reads the modules it sources and does
not report problems inside them. `lib/.shellcheckrc` turns off the checks that can't see across modules.

## Testing

| Layer | Where | What |
|---|---|---|
| Static | `scripts/check.sh --fast` (pre-commit, CI) | shellcheck, shfmt, project lint |
| Unit | `tests/*.bats` on Linux and macOS (bash 3.2) | functions with PATH shims; `PI5_ROOT` points system files at fixtures |
| Structure | `tests/structure.bats`, `tests/lint.bats` | the rules above, and that lint catches each bug class |
| Integration | CI on arm64 Ubuntu | real Docker stack, doctor, setup twice gives 0 changes, setup as a background systemd job |
| Hardware | `./pi5 validate` on the real Pi | exposure, reboot, alerting, watchdog, backup, speed |
