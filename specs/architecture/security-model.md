# Security Model

## Context

The package runs on a home router and manages listening network services. Trust boundaries: the LuCI session (an authenticated administrator — the only writer of configuration), the network clients that reach each SOCKS5 listener (untrusted until authenticated or whitelisted), and the upstream `microsocks` package sharing the device (trusted code, independently configured). The model is deliberately minimal: no root-owned helper tooling exists, so the entire surface is UCI read/write plus procd-supervised unprivileged daemons. Changes to the ACL, process parameters, or listener defaults must preserve the boundaries below.

## Privileges and Execution Paths

- **Daemon: unprivileged by construction.** Every app-spawned instance runs as user/group `microsocks` (`procd_set_param user/group`, [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md)) — the account provisioned by the upstream package's `USERID` ([ADR-001](../decisions/001-coexist-with-upstream-package.md)). No `microsocks` process ever runs as root, needs root, or receives root capabilities; its network privileges are exactly those of a plain user process binding ports > 1024 (all configured endpoints — the view's `port` datatype is 1–65535 — plus the 1080 default).
- **Init script: root only at boot/apply, no user input interpretation.** `start_service()` runs in procd's root context, reads UCI, and appends option values as individual argv elements (`procd_append_param` passes them as single tokens, so shell interpretation never applies to values). It never evaluates option content beyond the empty/non-empty and `'0'`/`'1'` comparisons of the mapping contract, and it never writes UCI.
- **Web session: UCI only, no exec anywhere.** The ACL group `luci-app-microsocks` (`luci-app-microsocks/root/usr/share/rpcd/acl.d/luci-app-microsocks.json`) grants read and write on exactly one UCI config — `microsocks-app` — and nothing else: no `file` grants, no `ubus` grants (contrast luci-app-xray, which must grant exec on a helper script; this app has no helpers to exec). The menu entry additionally depends on the ACL group and on the config existing (`root/usr/share/luci/menu.d/luci-app-microsocks.json`). A compromised or malicious admin session can therefore do only what the UI can do: shape UCI — it cannot read unrelated configs, touch system files, or invoke executables.
- **Argv transport of credentials.** `user`/`password` cross from UCI into the daemon as plain argv; the binary reads them at startup and scrubs its own argv copy afterward. They remain visible transiently in the init script's shell variables for the lifetime of `start` and persistently only in `/etc/config/microsocks-app` (see below).

```
capability map (who may do what):

admin session ─▶ uci read/write microsocks-app   (ACL luci-app-microsocks, the ONLY grants)
uci commit   ─▶ procd reload trigger ─▶ init.d (root) ─▶ opens/destroys instances
procd        ─▶ spawns microsocks as user/group microsocks (never root)
microsocks   ─▶ binds its one TCP endpoint; talks SOCKS5 to clients; stderr → syslog
everyone     ─▶ NO path from web session to exec, files, or the upstream service
```

## Credential Storage and Exposure

| Store | Contents | Protection |
| ----- | -------- | ---------- |
| `/etc/config/microsocks-app` (UCI conffile) | `user`/`password` in plaintext, per instance | root-owned UCI file; readable via the LuCI UCI ACL by design (the form must render the values), writable only through the same ACL or root |
| process argv (momentarily) | `-u <user> -P <password>` | the binary scrubs its own argv copy after reading; the window is process startup only |
| init script shell variables (momentarily) | option values during `start` | lives only for the duration of the init call |
| nothing else | — | no log file, cache, backup copy, or tmpfs artifact receives credentials |

- Plaintext-in-UCI is inherent to the schema: UCI stores plain strings, SOCKS5 user/pass auth needs the password recoverable at every process start, and there is no secret store on stock OpenWrt to defer to. Obfuscation would add a second "truth" without removing the plaintext file.
- The `-q` (quiet) flag suppresses daemon logging; the app adds no logging of its own, so no app path ever writes credentials to syslog. (Credentials cross argv, and the daemon's own logging does not echo argv.)

## Minimal ACL

- `read`: `uci: ["microsocks-app"]` — the form must load the config.
- `write`: `uci: ["microsocks-app"]` — Save & Apply must stage and commit it.
- The ACL grants exactly UCI read and UCI write on `microsocks-app` — new UI capabilities must be expressible through those grants; a feature that cannot be, needs a spec update here first.

## Network Exposure

- **Defaults are wide open when unset**: an enabled section without `listenip`/`port` binds `0.0.0.0:1080` (binary defaults, [ADR-004](../decisions/004-superset-option-surface.md)); without `user`/`password` it accepts unauthenticated clients. An enabled-but-unconfigured instance is therefore an open proxy on all interfaces the firewall passes — the view documents this in the option help, and `listenip` narrowing to the LAN address is the recommended posture.
- **Authentication is opt-in per instance**: `user` + `password` enable SOCKS5 user/pass auth (both required — the pairing rule in [contracts/uci-schema.md](../contracts/uci-schema.md) exists because `-P` alone is silently ignored by the binary, leaving NO auth: a silent security downgrade, and `-u` alone crashes on first auth attempt).
- **`whitelist` bypasses authentication for exact listed IPs** — the binary matches exact address bytes, not subnets, so entries are single IPs; an over-broad or stale entry silently grants passwordless access ([ADR-004](../decisions/004-superset-option-surface.md) names this risk; the view's help text must repeat it).
- **`auth_once` widens auth by design**: `-1` remembers IPs that authenticated once and lets them back in without credentials; it is only accepted together with a user/password pair.
- **Exposure choices are per instance and independent**: one instance may sit on `127.0.0.1` with auth while another binds a LAN address open to the whitelist; hardening one section never hardens the others.

## Port-Conflict Gate and Upstream Overlap

- **The view's duplicate-endpoint rule is the only gate.** Two enabled sections with the same `listenip`+`port` cannot both bind; the loser would respawn-loop forever. The view rejects the duplicate combination before commit ([contracts/uci-schema.md](../contracts/uci-schema.md), [ADR-002](../decisions/002-named-procd-instance-per-section.md)); hand-edited UCI bypasses the gate and exhibits the respawn loop described in the mapping contract's Error Propagation.
- **Upstream-instance overlap risk**: the upstream service (`/etc/init.d/microsocks`, single instance from `/etc/config/microsocks`) stays factory-disabled, but an operator may enable it independently of this app. Its instance answers to the same binary and can be configured onto an endpoint an app instance uses — no mechanism in either package prevents that bind collision; the losing process respawn-loops and both services report healthy-looking init state. Diagnosis: `ubus service list` distinguishes the two by instance/config name (upstream instance `microsocks` under config `microsocks`, app instances `<section-name>` under config `microsocks-app`), and `logread` carries each loser's bind error. Migrating from upstream means disabling it and re-entering settings in the app schema ([ADR-001](../decisions/001-coexist-with-upstream-package.md)).
- The app never resolves this overlap by touching upstream state: it neither reads `/etc/config/microsocks` nor stops `/etc/init.d/microsocks` ([ADR-001](../decisions/001-coexist-with-upstream-package.md)).

## Invariants

- Every `microsocks` process spawned by the app runs as user/group `microsocks`; no instance ever runs as root.
- The web session's server-side capabilities are exactly: read and write UCI config `microsocks-app` — no `file` grants, no `ubus` grants, no exec path of any kind.
- Credentials exist in exactly one persistent store (`/etc/config/microsocks-app`) and transiently during process start (argv until the binary scrubs it, init-script variables until `start` returns); no other artifact — log, cache, tmpfs, or backup copy created by the app — ever receives them.
- The app never writes to, reads, stops, or starts the upstream package's UCI config or init script; cross-package interaction is limited to depending on the binary and the `microsocks` service user ([ADR-001](../decisions/001-coexist-with-upstream-package.md)).
- A committed configuration never contains two enabled sections resolving to the same `listenip`+`port` when it was written through the view ([contracts/uci-schema.md](../contracts/uci-schema.md)).
- An instance without a `user`+`password` pair accepts unauthenticated clients subject only to the `whitelist`/`auth_once` extensions — and an instance with them authenticates every client not covered by those extensions; the view always makes the current state visible in the form.
- App components evaluate option values only through the emission conditions of the mapping contract; untrusted text can never become extra argv, shell input, or file paths ([ADR-004](../decisions/004-superset-option-surface.md)).

## Anti-Patterns

- **Widening the ACL** (adding `file` or `ubus` grants, access to other configs, or a restart-by-exec button) — the UCI-only grant is the whole model; any exec path from the web session would let a compromised admin session escape UCI-shaped influence.
- **"Obfuscating" or relocating the password** (base64 into a `password` field variant, moving secrets to a tmpfs or a helper-managed store) — false security with a new source of truth; UCI plaintext is the schema's honest state.
- **Factory-enabling anything** — the factory file's example section stays `enabled '0'` ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)); shipping an enabled or authless default listener would open a proxy on every install.
- **Logging option values** (e.g. echoing the assembled argv via `logger`) — that writes credentials to persistent syslog; debug belongs to the daemon's own stderr, which `-q` can silence.
- **Treating `-P` alone as "password protection"** — the binary gates auth on the username, so a password without user is NO auth; the both-or-neither rule in the view is load-bearing and must never be relaxed.
- **Solving the upstream overlap in code** (stopping or editing the upstream service to free a port) — violates app/upstream ownership ([ADR-001](../decisions/001-coexist-with-upstream-package.md)); the fix is operator configuration, diagnosable via `ubus service list` and `logread`.
- **Allowing raw argv passthrough** (`extra_args`) to express flags the schema lacks — unvalidated strings become invisible configuration with auth-bypassing potential; new flags enter only through the typed surface and [ADR-004](../decisions/004-superset-option-surface.md).
- **Relying on `timeout`'s availability silently** — on a pre-`-t` binary (packaged v1.0.5) a set `timeout` respawn-loops the instance at startup (usage banner to syslog); the version note in [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md) is the reference, and UI help must point at it.
