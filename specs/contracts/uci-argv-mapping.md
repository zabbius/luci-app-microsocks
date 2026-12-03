# Contract: UCI Options <-> `microsocks` argv

## Boundary Rule

The init script `luci-app-microsocks/root/etc/init.d/microsocks-app` is the only argv builder, and the table below is the complete, authoritative option → flag mapping: a UCI option not listed here never reaches argv, and a flag not listed here is never emitted — there is no passthrough of raw strings ([ADR-004](../decisions/004-superset-option-surface.md)). microsocks is configured by argv alone — no config file, no environment variables, no reload protocol — so this mapping is the entire configuration surface of a running instance. UCI is read once per (re)start; argv never flows back into UCI. The option names, types, and validation live in [uci-schema.md](uci-schema.md); this file defines only their projection to the command line.

## Interfaces

### Option → flag mapping

Emission conditions reproduce the upstream init's semantics exactly: value flags are appended when the option is set and non-empty; boolean flags are appended when the boolean is `'1'`; everything else is omitted so the binary default applies ([ADR-004](../decisions/004-superset-option-surface.md)).

| UCI option | UCI type | argv token(s) | Emission condition | Effective default when omitted |
| ---------- | -------- | ------------- | ------------------ | ------------------------------ |
| `enabled` | bool | *(none — selection filter, not a flag)* | read once per section; anything other than `'1'` skips the section entirely (no instance is opened) | `'0'` — instance not started |
| `listenip` | string | `-i <listenip>` | option set and non-empty | binary default `0.0.0.0` |
| `port` | string | `-p <port>` | option set and non-empty | binary default `1080` |
| `bindaddr` | string | `-b <bindaddr>` | option set and non-empty | no outgoing bind (routing decides source IP) |
| `user` | string | `-u <user>` | option set and non-empty | no authentication |
| `password` | string | `-P <password>` | option set and non-empty (effective only together with `user`) | no authentication |
| `auth_once` | bool | `-1` | value is `'1'` (read with `config_get_bool`, default `0`) | off |
| `quiet` | bool | `-q` | value is `'1'` (read with `config_get_bool`, default `0`) | logging on (stderr → syslog) |
| `timeout` | string | `-t <timeout>` | option set, non-empty, and **not** `'0'` — `'0'` means the binary default and omits the flag | `0` = block until the OS signals activity |
| `whitelist` | list | `-w <ip1,ip2,...>` | list non-empty; all entries comma-joined into a **single** argv token, stored order preserved | flag omitted (no passwordless access) |

Flag semantics ground truth (microsocks source/README): `-1` auth-once mode (authenticated IPs are remembered and may then connect without auth); `-q` disable logging; `-i` listener address; `-p` listener port; `-u`/`-P` SOCKS5 user/pass auth (the username is the gate — `-P` alone is ignored by the binary); `-b` outgoing bind IP; `-t` idle timeout in seconds, `0` = block until socket activity; `-w` comma-separated whitelist of IPs that may use the proxy WITHOUT user/pass auth. SOCKS5 only, TCP only; IPv4/IPv6/DNS names supported. The upstream OpenWrt init exposes only `-p -i -b -u -P -1 -q`; `-t` and `-w` are app extensions per [ADR-004](../decisions/004-superset-option-surface.md) (`-w` has been in every relevant release, `-t` only since master commit `2ea69c4` — see the version note below).

### Canonical assembly order

The init script appends tokens in this fixed order (shared subset mirrors the upstream init's relative order, app extensions appended; the order is insignificant to the binary and fixed here for testability):

```
/usr/bin/microsocks -p <port> -i <listenip> -b <bindaddr> -u <user> -P <password> -1 -q -t <timeout> -w <ips>
```

### Process parameters (fixed, never derived from UCI)

Independent of any option, the init script sets per instance ([ADR-002](../decisions/002-named-procd-instance-per-section.md)): `procd_set_param command /usr/bin/microsocks`, `procd_set_param user microsocks`, `procd_set_param group microsocks`, `procd_set_param respawn`, `procd_set_param stderr 1`; the procd instance is opened with the UCI section name (`procd_open_instance "<section-name>"`).

### Version note: `-t` availability

| microsocks build | getopt string | Flags available |
| ---------------- | ------------- | --------------- |
| v1.0.5 and earlier — **the version currently packaged in the OpenWrt feeds** (`feeds/packages/net/microsocks`, 1.0.5-2) | `":1qb:i:p:u:P:w:"` | `-1 -q -b -i -p -u -P -w` |
| upstream master since 2026-08-25 (commit `2ea69c4`, "add timeout option, and change default timeout to forever"); no tagged release carries it yet | `":1qb:t:i:p:u:P:w:"` | all nine: `-1 -q -b -t -i -p -u -P -w` |

Consequence: `timeout '60'` on a pre-`-t` binary makes the process exit at startup with the usage banner (unknown option) and procd respawn-loops it; the banner reaches syslog through `stderr 1`. This is the only schema option whose flag can be absent from an installed binary; before relying on `timeout`, verify the installed binary accepts `-t` (e.g. `/usr/bin/microsocks` usage output) or ensure the feed provides a build with commit `2ea69c4`.

### Example

Section:

```
config instance 'lan'
    option enabled '1'
    option listenip '192.168.1.1'
    option port '9050'
    option user 'alice'
    option password 's3cret'
    option auth_once '1'
    list whitelist '192.168.1.23'
```

Command line assembled by the init script:

```
/usr/bin/microsocks -p 9050 -i 192.168.1.1 -u alice -P s3cret -1 -w 192.168.1.23
```

(`bindaddr`, `quiet`, `timeout` unset → their flags are omitted; `whitelist` entries are exact IPs — the view's `ipaddr` datatype, since the binary matches exact address bytes, not subnets — comma-joined into a single `-w` token when there are several.)

## Initialization

- argv is built from committed UCI on every `start`; `reload_service` is stop + start ([ADR-002](../decisions/002-named-procd-instance-per-section.md)), so every enabled instance is rebuilt from scratch — there is no incremental argv update.
- Sections are processed in UCI file order; each enabled section independently opens its own named procd instance, so a section with an unusable argv does not prevent other sections from starting (each fails alone, in its own respawn loop).
- Reads use simple `config_get` / `config_get_bool` with the defaults from the mapping table; the init script deliberately does not re-validate types — validation is the view's job ([uci-schema.md](uci-schema.md)).

## Data Flow Across Boundary

- **Direction and shape**: UCI strings and lists in, argv token array out, once per (re)start. Each option value crosses verbatim as one argv element (procd passes `procd_append_param command` arguments as individual `argv` entries, so spaces inside `user`/`password` stay inside their token).
- **List collapsing**: the `whitelist` UCI list is the only multi-value option — the init script joins its entries with commas into a single `-w` token in stored order. The binary treats the result as a set of exact IPs.
- **Boolean encoding**: UCI stores `'0'`/`'1'`; the init script reads booleans with `config_get_bool`, whose platform semantics (lib/functions.sh `get_bool`) also accept the word spellings: `1|on|true|yes|enabled` count as enabled, `0|off|false|no|disabled` count as disabled, and any other value falls back to the option's default (`0`, flag omitted). The upstream init uses the same helper, so both services behave identically; the view stores only `'0'`/`'1'` ([uci-schema.md](uci-schema.md)).
- **Credential visibility**: `user`/`password` cross the boundary as plain argv, where the binary scrubs them from its own argv copy after reading (its `zero_arg`); they remain readable in `/etc/config/microsocks-app` (root-only) and in the init script's shell variables for the lifetime of `start`.

## Error Propagation

- **Unset/empty never emits a broken token**: the emission conditions guarantee the daemon never sees empty-string arguments like `-p ''`; an unset option is indistinguishable from the binary default ([ADR-004](../decisions/004-superset-option-surface.md)).
- **Values the view would have rejected cross verbatim** (hand-edited UCI): the binary validates at startup. Failure mode for a bad value (non-numeric `port`, unresolvable `listenip`/`bindaddr`): usage banner or startup error to stderr → process exit → procd respawn loop; syslog carries the output (`stderr 1`).
- **`-P` without `-u` is a silent security downgrade**: the binary gates authentication on the username, so a password without a user is ignored and the instance runs with NO auth. The view prevents the pairing ([uci-schema.md](uci-schema.md)); hand edits produce this silent downgrade — the contract accepts it because the init script reproduces upstream's non-validating reads.
- **`-u` without `-P`** leaves the binary comparing passwords against a NULL string; the process crashes when a client first attempts auth (respawn loop at that moment). Also prevented only at the view layer.
- **Duplicate endpoints**: two enabled sections with the same resolved `listenip`+`port` → the loser fails on `bind()` and respawn-loops; the winner runs ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- **`-t` on a binary without `-t`**: usage banner + startup exit + respawn loop (see the version note above).
- The init script itself does not fail on bad options — every error above belongs to the per-instance process, keeping section failures isolated ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).

## Breaking Change Checklist

If you change anything in the mapping table, you MUST update all of:

- `luci-app-microsocks/root/etc/init.d/microsocks-app` (the actual `procd_append_param` sequence — keep it in the canonical order)
- [uci-schema.md](uci-schema.md) (Options table: meaning, datatype, defaults — and the Breaking Change Checklist there)
- `luci-app-microsocks/root/etc/config/microsocks-app` (factory file comments, if defaults change)
- `luci-app-microsocks/htdocs/luci-static/resources/view/microsocks-app/main.js` (form options whose emission or defaults changed)
- [domains/instance-lifecycle.md](../domains/instance-lifecycle.md) — option reads and assembly order
- [architecture/data-flow.md](../architecture/data-flow.md) — if the apply → argv rebuild flow changes

And for upstream-driven changes:

- A new/changed flag in the microsocks binary → re-verify the superset claim in [ADR-004](../decisions/004-superset-option-surface.md); add a typed option here or reject the flag explicitly in a new ADR — never emit it unvalidated.
- A version bump of the feed's microsocks package → re-verify the version note above (especially whether `-t` shipped) and update that table.
- A change in the upstream init's option surface or emission conditions → re-verify that this file's conditions still "reproduce the upstream semantics" claim and update both contracts.
