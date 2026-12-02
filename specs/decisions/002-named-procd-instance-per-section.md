# ADR-002: One Named procd Instance per UCI Section

## Status

Accepted

## Context

The app's purpose is to run several independent microsocks proxies on one router (e.g. one per interface, per subnet, or per user group). microsocks itself is a single-listener daemon configured purely by argv: it has no configuration file, cannot open multiple listeners in one process, and has no reload protocol — applying new settings means starting a new process with new flags. Supervision, crash recovery, and boot sequencing must therefore come from procd, and the mapping from persistent configuration (UCI) to running processes must be unambiguous.

## Decision

Every section of type `instance` in `/etc/config/microsocks-app` maps 1:1 to one procd instance:

- sections are user-named (`[A-Za-z0-9_]+`, validated by the view with the `uciname` datatype); the init script opens each with its section name (`procd_open_instance "<section-name>"`), so the UCI name, the procd instance name, and what `ubus service list` and `logread` show are the same string;
- the init script iterates all `instance` sections and, for each enabled one ([ADR-003](003-per-instance-enabled-no-master-switch.md)), builds the command line purely as argv — `procd_set_param command /usr/bin/microsocks` plus one `procd_append_param command` per set option; the authoritative option → flag table is the app's UCI → argv mapping contract, [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md);
- every instance runs as user/group `microsocks` (provisioned by the upstream package's `USERID`, see [ADR-001](001-coexist-with-upstream-package.md)) with `procd_set_param respawn`, so procd restarts crashed processes individually;
- configuration changes are applied by restart (`reload_service` = stop + start, reload trigger on `uci commit microsocks-app`), mirroring microsocks' absence of a reload protocol.

## Consequences

- Positive: independent lifecycles — instances start, crash, respawn, and stop individually; one broken section cannot prevent the others from running.
- Positive: observable — the instance name in `ubus service list` and in syslog corresponds directly to a UCI section, so a misbehaving proxy is traceable to its section without guessing.
- Positive: no intermediate representation — no generated config file to validate, cache, or clean up; UCI is the single source of truth and argv is its only projection.
- Negative: two sections with the same `listenip`/`port` endpoint collide at bind time — the daemon only reports the failure in syslog after start, so the view must reject duplicate endpoint combinations before they reach UCI.
- Negative: `ps` shows one `microsocks` process per enabled instance; listener count and memory grow linearly with the number of sections.
- Negative: any settings change restarts every enabled instance (stop + start), briefly dropping all proxies; restarting a single instance is only possible through procd's ubus interface, not through the init script.

## Alternatives Considered

- **Single instance from a single section (the upstream model)** — rejected: it is exactly the limitation the app removes; a router needing two listeners would have to manage the second one outside any UI.
- **One master script that forks and supervises children itself** — rejected: it reimplements procd's respawn and watchdog logic, hides per-process state from `ubus service list`, and adds a custom crash/restart path to maintain; procd already provides per-instance supervision for free.
- **Generate a config file that a wrapper translates to argv at start** — rejected: microsocks has no config-file support, so a generated file would just be an intermediate that a wrapper reads back and converts to argv anyway — an extra failure mode and a staleness hazard with zero added capability; the argv-only path keeps UCI as the sole source of truth.
