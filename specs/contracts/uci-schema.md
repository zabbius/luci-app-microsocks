# Contract: LuCI UI <-> init.d/procd via UCI (`microsocks-app`)

## Boundary Rule

UCI config `microsocks-app` (`/etc/config/microsocks-app`) is the single persistent store of user intent. Only the LuCI view writes it (through its rpcd session); operators may also write it with the `uci` CLI, and the schema below must tolerate such hand edits. The only reader of record is `luci-app-microsocks/root/etc/init.d/microsocks-app`, which projects every enabled `instance` section into one procd command line via the UCI → argv mapping ([uci-argv-mapping.md](uci-argv-mapping.md)). The init script never writes UCI, no component invents a second option store, and no derived config file exists — argv is the only projection of UCI ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).

## Interfaces

| Section type | Named | Written by | Read by | Options |
| ------------ | ----- | ---------- | ------- | ------- |
| `instance` | yes, user-named | view (and operators via `uci`) | init.d (whole schema), view (whole schema) | `enabled`, `listenip`, `port`, `bindaddr`, `user`, `password`, `auth_once`, `quiet`, `timeout`, `whitelist` |

There is exactly one section type and there is no `general` section — enable state lives on each instance ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)). Option names mirror the upstream `/etc/config/microsocks` set (`listenip`, `port`, `bindaddr`, `user`, `password`, `auth_once`, `quiet`) and extend it with `timeout` and `whitelist` ([ADR-004](../decisions/004-superset-option-surface.md)).

### Options

All options are optional. The universal rule: **unset or empty means "omit the flag"** — the instance then runs on the microsocks binary defaults ([ADR-004](../decisions/004-superset-option-surface.md)). Exact flag and emission conditions per option: [uci-argv-mapping.md](uci-argv-mapping.md).

| Option | Type | View datatype | Default behavior when unset/empty | Meaning |
| ------ | ---- | ------------- | --------------------------------- | ------- |
| `enabled` | bool | `uinteger` 0/1 | `0` (section is not started) | selects whether the init script starts this instance ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)) |
| `listenip` | string (IP) | `ipaddr` (IPv4/IPv6) | binary default `0.0.0.0` (all interfaces) | address the SOCKS5 listener binds |
| `port` | string (number) | `port` (1–65535) | binary default `1080` | TCP port the SOCKS5 listener binds |
| `bindaddr` | string (IP) | `ipaddr` (IPv4/IPv6) | no outgoing bind (connections use routing) | IP outgoing connections are bound to |
| `user` | string | plain string | no authentication | SOCKS5 username; effective only together with `password` |
| `password` | string | plain string | no authentication | SOCKS5 password; effective only together with `user` |
| `auth_once` | bool | `uinteger` 0/1 | `0` (flag omitted) | clients that authenticated once with user/pass are remembered per IP and may then connect without auth; requires `user` + `password` |
| `quiet` | bool | `uinteger` 0/1 | `0` (flag omitted; logging on) | disables the daemon's logging; with logging on, procd forwards stderr to syslog |
| `timeout` | string (seconds) | `uinteger` ≥ 0 | binary default `0` = block until socket activity | idle-connection reap time in seconds; requires a microsocks binary with `-t` support — see the version note below |
| `whitelist` | list of strings (IPs) | `ipaddr` per item | flag omitted | comma-joined into one `-w` value; listed IPs may use the proxy WITHOUT user/pass auth |

### Section names

Section names must match `[A-Za-z0-9_]+`: the LuCI add-section input validates them with the `uciname` datatype, because the name is the user-visible identity of the whole stack — the init script opens the procd instance with it, so `ubus service list`, `logread`, and the UCI section always show the same string ([ADR-002](../decisions/002-named-procd-instance-per-section.md)). UCI itself enforces name uniqueness within the file.

### Validation rules (enforced in the view before anything is committed)

1. Per-option datatypes as in the table above (`uciname`, `ipaddr`, `port`, `uinteger`, 0/1 bools).
2. **Duplicate endpoint rejection**: two `instance` sections must not resolve to the same `listenip` + `port` (two processes cannot bind it; the loser respawn-loops — see Error Propagation). The view rejects the duplicate combination before it reaches UCI ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
3. **`user`/`password` pairing**: the two options are validated both-or-neither. In the binary the username is the auth gate (`-P` alone is ignored) and `-u` without `-P` leaves the daemon comparing passwords against a NULL string, which crashes on the first auth attempt — so neither half is ever sent alone.
4. **`auth_once` requires the pair**: `auth_once '1'` is rejected unless both `user` and `password` are set (it extends their effect; without them it is meaningless, matching the upstream config's own comment).
5. **`timeout` ≥ 0**: `0` and unset are equivalent ("block until socket activity", the binary default).

## Initialization

- The factory file `luci-app-microsocks/root/etc/config/microsocks-app` ships with the package, is installed by the package `Makefile`, and is declared under `conffiles` so user sections survive upgrades. It contains header comments documenting the schema and a single disabled example section that documents the options in place:

  ```
  config instance 'example'
      option enabled '0'
      option port '1080'
      option listenip '0.0.0.0'
      # bindaddr, user, password, auth_once, quiet, timeout, whitelist:
      # unset/empty = flag omitted -> microsocks binary defaults
      list whitelist
  ```

  Real sections are created by the view (or `uci`) at runtime; the example stays `enabled '0'` ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- There is intentionally no bootstrap-time instance creation and no master switch — a freshly installed package starts zero proxies.
- Reads see committed values merged with staged `/tmp/.uci` deltas (standard UCI semantics), so a view form shows uncommitted edits while the init script reads committed state on (re)start.

## Data Flow Across Boundary

- **Write path**: Save & Apply in the view (or `uci commit microsocks-app`) → procd reload trigger fires → `reload_service` stops and starts the service ([ADR-002](../decisions/002-named-procd-instance-per-section.md)); the apply/restart pipeline is detailed in [architecture/data-flow.md](../architecture/data-flow.md).
- **Read path**: on `start`, the init script loads `microsocks-app`, iterates all `instance` sections, skips sections with `enabled != '1'`, and for each enabled section reads its options and appends the corresponding argv tokens ([uci-argv-mapping.md](uci-argv-mapping.md)), opening one named procd instance per section ([ADR-002](../decisions/002-named-procd-instance-per-section.md)); the per-instance lifecycle lives in [domains/instance-lifecycle.md](../domains/instance-lifecycle.md).
- **Shape of the data**: everything crosses as plain strings — UCI stores strings (bools as `'0'`/`'1'`) and lists; the mapping contract defines how each string becomes zero or more argv tokens (the `whitelist` list is comma-joined into a single token).
- **Direction**: view → UCI → init.d → procd → `microsocks` argv. Nothing flows back across this boundary — process state is observable via procd/ubus/syslog, not via UCI.

## Error Propagation

- Invalid UI input never crosses the boundary: the datatypes and validation rules above block saving in the view. The UI-side forms and guards are specified in [domains/luci-admin-ui.md](../domains/luci-admin-ui.md).
- Hand-edited UCI bypasses the view, and the init script reads options without deep validation (it reproduces upstream's simple `config_get` behavior). Consequences of values the view would have rejected, all visible in syslog via procd's stderr forwarding:
  - two enabled sections with the same `listenip`/`port`: the second process fails to bind and exits; procd's respawn keeps retrying it (respawn loop) while the other instance keeps running ([ADR-002](../decisions/002-named-procd-instance-per-section.md));
  - a `timeout` set on a microsocks binary without `-t` support (packaged v1.0.5): the binary rejects the unknown flag, prints its usage banner to stderr and exits at startup → respawn loop; see the version note in [uci-argv-mapping.md](uci-argv-mapping.md);
  - a non-numeric `port` or out-of-range value: the binary fails or misbehaves at startup; syslog carries the daemon's own error.
- An absent, empty, or all-disabled config is not an error: the init script starts zero instances and the service idles ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- The init script never blocks on a broken section: per-section failures do not prevent other instances from starting ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).

## Breaking Change Checklist

If you change a section type, option name, datatype, default, or validation rule, you MUST update all of:

- `luci-app-microsocks/root/etc/config/microsocks-app` (factory file + comments)
- `luci-app-microsocks/htdocs/luci-static/resources/view/microsocks-app/main.js` (form options, datatypes, validators, duplicate-endpoint guard, pairing rules)
- `luci-app-microsocks/root/etc/init.d/microsocks-app` (option reads and argv emission)
- [uci-argv-mapping.md](uci-argv-mapping.md) (the option → flag table and its version notes)
- [domains/luci-admin-ui.md](../domains/luci-admin-ui.md) — form tables and guards
- [domains/instance-lifecycle.md](../domains/instance-lifecycle.md) — instance iteration and option reads
- This contract's Interfaces and Options tables

Additionally, if the change is driven by the microsocks binary or the upstream init gaining/losing flags, re-verify the superset claim in [ADR-004](../decisions/004-superset-option-surface.md) before touching the schema.
