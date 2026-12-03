# Domain: Instance Lifecycle (init.d)

## Purpose

The init script `luci-app-microsocks/root/etc/init.d/microsocks-app` is the service plane's whole logic: it projects committed UCI into a set of procd-supervised `microsocks` processes — one named instance per enabled `instance` section ([ADR-002](../decisions/002-named-procd-instance-per-section.md)) — and hands all supervision (respawn, stderr forwarding, naming) to procd. It is the only component that reads UCI on the service side and the only one that talks to procd ([architecture/overview.md](../architecture/overview.md)).

## Key Files

- `luci-app-microsocks/root/etc/init.d/microsocks-app` — rc.common/procd init script (`USE_PROCD=1`): section iteration, argv build, instance opening, reload trigger
- `/etc/config/microsocks-app` — its only input: committed UCI, read once per (re)start; the script never writes it ([contracts/uci-schema.md](../contracts/uci-schema.md))

## Core Types

The per-instance procd record — fixed parameters, never derived from UCI ([ADR-002](../decisions/002-named-procd-instance-per-section.md)):

```sh
procd_open_instance "<section-name>"
procd_set_param command /usr/bin/microsocks
#   + one procd_append_param command per set option, in the canonical order of
#     contracts/uci-argv-mapping.md:
#     -p <port> -i <listenip> -b <bindaddr> -u <user> -P <password> -1 -q -t <timeout> -w <ips>
procd_set_param user microsocks        # account provisioned by the upstream package, ADR-001
procd_set_param group microsocks
procd_set_param respawn                # procd restarts the process after any exit
procd_set_param stderr 1               # daemon stderr -> syslog
procd_close_instance
```

The reload trigger — any `uci commit microsocks-app` fires `reload_service()`:

```sh
service_triggers() { procd_add_reload_trigger "microsocks-app"; }
```

Section iteration and reads (shell, root context at boot/apply only):

```sh
config_load microsocks-app
config_foreach start_instance instance   # UCI file order; one procd instance per enabled section
# per section: config_get for value options, config_get_bool (default 0) for
# auth_once/quiet/enabled; no type re-validation — validation is the view's job
```

## Flow

```
boot (rc.d enabled, START=95) ────────┐
uci commit microsocks-app ────────────┼─▶ procd reload trigger ─▶ reload_service():  stop; start
manual /etc/init.d/microsocks-app ────┘                                                 │      [ADR-002]
                                                                                        ▼
                    start_service()  — the identical path on boot, reload, and manual start
                    config_load microsocks-app
                    for each instance section, in UCI file order:
                      ├─ enabled != '1' ─▶ skip — no procd instance is opened at all   [ADR-003]
                      └─ enabled '1':
                           config_get / config_get_bool each option (no re-validation)
                           build argv in canonical order (contracts/uci-argv-mapping.md)
                           procd_open_instance "<section-name>"  → fixed params → procd_close_instance
                    zero enabled sections ─▶ zero instances opened; start_service returns cleanly
```

**Reload semantics.** `reload_service` is deliberately `stop` + `start` — microsocks has no reload protocol, so every commit restarts every enabled instance, briefly dropping all proxies ([ADR-002](../decisions/002-named-procd-instance-per-section.md)). The commit is the only trigger: `Save & Apply` in the view and a shell `uci commit microsocks-app` are indistinguishable downstream, and the init script exposes no per-instance restart API — restarting one instance without the others is only possible through procd's ubus interface ([architecture/data-flow.md](../architecture/data-flow.md)). Boot and reload share `start_service`, so the running process set is always a pure function of committed UCI (plus rc.d enablement for the boot case).

**Supervision loop** (procd, per enabled instance — continuous):

```
procd instance "<section-name>"
  ├─ process exit (crash or startup error) ─▶ procd respawns it
  │     startup failures: bad flag value, bind collision, -t on a pre-2ea69c4 binary
  │     (usage banner) — each becomes a respawn loop of exactly this instance
  │     └─ stderr of every attempt reaches syslog via `stderr 1`
  ├─ operator stop / reload stop phase ─▶ instance terminated
  └─ observable state: `ubus service list` shows the instance under config
     microsocks-app, name = UCI section name; daemon output in `logread`
```

**Respawn/stderr policy.** Every instance runs with `respawn` and `stderr 1`; `stdout` stays unforwarded because the daemon logs to stderr (the upstream init carries the same choice as a commented-out `procd_set_param stdout 1`). The `-q` option silences the daemon's own logging, which is the app's only log-silencing mechanism — the init script itself logs nothing and echoes no argv (credentials cross argv; echoing them would write them to persistent syslog, [architecture/security-model.md](../architecture/security-model.md)). A failing section never blocks the others: each instance fails, respawns, and reports alone ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).

**Port-conflict gate — the precise overlap rule.** Two enabled sections collide exactly when their listener endpoints overlap at socket level, not when their option strings merely look similar:

| Enabled section A binds | Enabled section B binds | Outcome |
| ----------------------- | ----------------------- | ------- |
| `192.168.1.1:9050` | `192.168.1.1:9050` | collide — equal resolved pair; loser exits on `EADDRINUSE` |
| `0.0.0.0:1080` (wildcard, incl. via unset `listenip`) | `192.168.1.1:1080` | collide — a wildcard listener covers every IPv4 address of that port |
| `[::]:1080` | `[::1]:1080` | collide within the IPv6 family, same rule as the v4 wildcard |
| disabled section | anything | no collision — a section with `enabled '0'` never opens an instance, never binds ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)) |
| app instance | upstream `microsocks` instance | no coordination — separate service, factory-disabled; an operator can still create the overlap, diagnosable via `ubus service list` + `logread` ([ADR-001](../decisions/001-coexist-with-upstream-package.md)) |

Two gates sit on top of this runtime reality: the view rejects duplicate resolved `listenip`+`port` pairs before commit ([contracts/uci-schema.md](../contracts/uci-schema.md), [domains/luci-admin-ui.md](luci-admin-ui.md)); everything the gate cannot express textually (wildcard-vs-specific overlap, the upstream instance) manifests at bind time as the respawn loop above, visible in syslog through `stderr 1`. The init script performs no endpoint check of its own — bind-time failures are the daemon's, isolated per instance.

**Boot with zero enabled instances.** Boot uses the late `START=95` slot, the same ordering as the upstream init, so networking exists before the first listener binds. An rc.d-disabled service runs nothing at boot at all; an rc.d-enabled service with zero enabled sections opens zero instances and returns cleanly — a fresh install (factory file: one disabled example section) idles without proxies or errors ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).

## Invariants

- The running process set is always produced by `start_service` from committed UCI: boot, reload, and manual start yield identical results for identical configuration.
- Every section with `enabled '1'` has exactly one procd instance named after the section; every section with `enabled '0'` has none ([ADR-002](../decisions/002-named-procd-instance-per-section.md), [ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- Every instance carries the fixed parameters: `command /usr/bin/microsocks`, user/group `microsocks`, `respawn`, `stderr 1`; no instance ever runs as root ([architecture/security-model.md](../architecture/security-model.md)).
- A committed change always results in a full stop + start of every enabled instance; the init script offers no partial rebuild path ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- The commit is the only trigger into this domain; the script never watches anything else and never writes UCI.
- Per-section failures stay isolated: a respawn-looping instance never prevents other instances from running, and the init script itself exits cleanly regardless of option validity.
- Zero enabled sections produce zero instances and a clean exit; the service idles ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- The listener count equals the number of enabled sections, modulo an instance caught momentarily in a respawn attempt.

## Configuration

Script constants:

| Constant | Value | Effect |
| -------- | ----- | ------ |
| `CONF` | `"microsocks-app"` | UCI config name, reload trigger config, service identity (distinct from upstream `microsocks`, [ADR-001](../decisions/001-coexist-with-upstream-package.md)) |
| `START` | `95` | late boot slot (networking first), identical to the upstream init |
| `STOP` | `10` | early stop slot at shutdown, so proxies close before filesystem unmount (house convention; the upstream init leaves the default) |
| instance name | UCI section name | `[A-Za-z0-9_]+` (view-enforced `uciname`); the string shown by `ubus service list` and `logread` ([ADR-002](../decisions/002-named-procd-instance-per-section.md)) |

Options read per enabled section (read-side view of the mapping contract — flag semantics and emission conditions are authoritative in [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md)):

| Option | Read as | Default when unset | Valid values (view-enforced) | Argv effect |
| ------ | ------- | ------------------ | ---------------------------- | ----------- |
| `enabled` | `config_get_bool` (default `0`) | skip the section | `'1'` enables; anything else skips | selection filter, no flag |
| `listenip` | `config_get` | flag omitted → binary default `0.0.0.0` | IPv4/IPv6 address (`ipaddr`) | `-i <listenip>` |
| `port` | `config_get` | flag omitted → binary default `1080` | integer 1–65535 (`port`) | `-p <port>` |
| `bindaddr` | `config_get` | flag omitted → routing decides source IP | IPv4/IPv6 address (`ipaddr`) | `-b <bindaddr>` |
| `user` | `config_get` | flag omitted → no authentication | plain string | `-u <user>` |
| `password` | `config_get` | flag omitted → no authentication | plain string | `-P <password>` |
| `auth_once` | `config_get_bool` (default `0`) | flag omitted | `'0'`/`'1'` | `-1` when `'1'` |
| `quiet` | `config_get_bool` (default `0`) | flag omitted (logging on) | `'0'`/`'1'` | `-q` when `'1'` |
| `timeout` | `config_get` | flag omitted → binary default (block until activity) | integer ≥ 0; `'0'` omits the flag | `-t <timeout>` |
| `whitelist` | `config_list_foreach` (list) | flag omitted → no passwordless access | one or more exact IPs (`ipaddr` per item) | one `-w <ip,ip,…>` token, comma-joined |

Fixed process parameters:

| Parameter | Value | Note |
| --------- | ----- | ---- |
| `command` | `/usr/bin/microsocks` + appended flags | binary from the upstream feed package ([ADR-001](../decisions/001-coexist-with-upstream-package.md)) |
| `user` / `group` | `microsocks` | provisioned by the upstream package's `USERID`; never root |
| `respawn` | set | procd retries the process after any exit, including startup errors |
| `stderr` | `1` | daemon stderr → syslog; covers every respawn attempt |
| `stdout` | unset | the daemon logs to stderr; forwarding stdout would add nothing (upstream leaves the same TODO-commented choice) |

## Extension Points

- **A new option/flag**: enter through [contracts/uci-schema.md](../contracts/uci-schema.md) + [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md) first (re-verify the superset claim in [ADR-004](../decisions/004-superset-option-surface.md)), then add the read and the `procd_append_param` in the canonical order here — never a raw passthrough.
- **stdout forwarding**: flipping `procd_set_param stdout 1` on is safe if a future binary version emits useful stdout; keep `stderr 1` untouched — it carries startup diagnostics for the respawn loop.
- **Extra reload triggers** (e.g. network interface events): add `procd_add_reload_trigger` calls in `service_triggers` — this breaks the "commit is the only trigger" invariant, so it requires an ADR and updates to [architecture/data-flow.md](../architecture/data-flow.md) first.
- **Per-instance operations** (restart one proxy, query one instance's state): procd's ubus interface already provides them; the init script API stays whole-service — do not add per-section init actions ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).

## Related Specs

- [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md) — the authoritative option → flag table, canonical order, and `-t` version note
- [contracts/uci-schema.md](../contracts/uci-schema.md) — the schema this script reads without re-validating
- [domains/luci-admin-ui.md](luci-admin-ui.md) — the view that owns validation and the duplicate-endpoint gate's UI half
- [architecture/data-flow.md](../architecture/data-flow.md) — full apply/boot/supervision pipelines
- [architecture/overview.md](../architecture/overview.md) — this script's place in the two-plane topology
- [architecture/security-model.md](../architecture/security-model.md) — privilege model, credential exposure, upstream-overlap diagnosis
- [ADR-001](../decisions/001-coexist-with-upstream-package.md) — shared binary/user with the upstream package; its service stays untouched
- [ADR-002](../decisions/002-named-procd-instance-per-section.md) — the per-section instance model this script implements
- [ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md) — per-instance `enabled`; zero-enabled idle semantics
- [ADR-004](../decisions/004-superset-option-surface.md) — why `timeout`/`whitelist` exist here beyond the upstream set
