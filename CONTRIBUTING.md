# Contributing

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first: it explains the layout and the rules.

## Set up

```bash
brew install shellcheck shfmt bats-core
git config core.hooksPath .githooks   # runs scripts/check.sh --fast before each commit
scripts/check.sh                      # everything CI runs: shellcheck, shfmt, lint, bats
```

## Checklists

**A new setup step**
1. Create `lib/pi/steps/<step>.sh` with `step_<step>`, `STEP_CHECKS_<step>="…"` and those `check_` functions.
2. Add the `source` line to `pi5` and the step name to `PI5_SETUP_STEPS`, in run order.
3. Write files only through `put_file` / `ensure_block` / `ini_set` / `render`. Run it twice: the second run must report `0 change(s)`.
4. If it needs a reboot, call `mark_reboot`. If it changes how the Mac reaches the Pi (port, key, address), reconcile on the Mac even when setup fails.
5. Add bats tests: the step on fixtures (`PI5_ROOT`), and each check passing and failing.

**A new doctor check**
- Add `check_<name>` to the step it verifies, and list it in that step's `STEP_CHECKS_`. If it belongs to no step, add it to `SYSTEM_CHECKS` in `lib/pi/doctor.sh`.
- Check the outcome, not the method. Give every FAIL or WARN a fix hint.
- Use `host_only <name> || return 0` if it needs real Pi hardware (CI skips it).

**A new service** (e.g. Home Assistant): see "Adding a service" in the README (compose profile + `EXTRA_SERVICES` + `LAN_PORTS`). Add a `check_` to the `stack` step if it needs its own health check.

**A new command**: add it to `usage` and to `controller_main` / `node_main` in `lib/cli.sh` (a structure test checks every command in help is dispatched). Mac code must stay bash 3.2.

**Calling an external tool**: use the wrapper (`apt_get`, `http_get`, `remote`, `imager_write`). For a new tool with quirks, add a wrapper in `lib/core.sh` (or its module) and a rule in `scripts/lint.sh` with a test in `tests/lint.bats`.

## Fixing a bug found on a real Pi

1. Write a test that reproduces it: a shim, a `PI5_ROOT` fixture, or `env -i`.
2. Fix it.
3. If it's a class of bug, add a lint rule or structure test so the next one fails in CI, and a row to the rules table in ARCHITECTURE.md.

## Style

- `shfmt -i 2`, shellcheck clean.
- Comments explain *why*, especially workarounds for OS or tool behaviour.
- Commit messages: one or two lines on why.
- Never commit `pi5.local.conf` (secrets). CI runs gitleaks.
