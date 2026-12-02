# Architecture Overview

## Context

`luci-app-microsocks` is an OpenWrt feed package, not a single program. It lets operators run any number of SOCKS5 proxies on one router: each user-named UCI `instance` section in `/etc/config/microsocks-app` becomes its own procd-supervised `microsocks` process ([ADR-002](../decisions/002-named-procd-instance-per-section.md)). microsocks itself is configured purely by argv — no config file, no reload protocol — so the system has no generated artifacts and no ucode helpers; its entire intelligence lives in two components (a browser-side LuCI view and a shell init script) glued by two contracts: the UCI schema ([contracts/uci-schema.md](../contracts/uci-schema.md)) and the UCI → argv mapping ([contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md)). The app depends on the upstream `microsocks` feed package for the binary and the service user, so both packages always coexist on the device ([ADR-001](../decisions/001-coexist-with-upstream-package.md)). An agent changing any component must know which process it runs in and which contract carries its change.

## Components and Process Topology

| Component | File(s) | Process context | Role |
| --------- | ------- | --------------- | ---- |
| LuCI view | `luci-app-microsocks/htdocs/luci-static/resources/view/microsocks-app/main.js` | Browser (served by uhttpd) | Instance grid over UCI `microsocks-app`: per-section form options, datatypes, cross-section validation (duplicate endpoint, `user`/`password` pairing, `auth_once` guard); Save & Apply commits UCI |
| LuCI wiring | `luci-app-microsocks/root/usr/share/luci/menu.d/luci-app-microsocks.json`, `luci-app-microsocks/root/usr/share/rpcd/acl.d/luci-app-microsocks.json` | rpcd config | Page registration (`admin/services/microsocks-app` → view `microsocks-app/main`); ACL group `luci-app-microsocks` granting UCI read/write on `microsocks-app` only |
| Persistent state | UCI `microsocks-app` (`luci-app-microsocks/root/etc/config/microsocks-app`) | UCI | Factory conffile with header comments and one disabled example section; user-named `instance` sections are the single source of truth ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)) |
| Service wrapper | `luci-app-microsocks/root/etc/init.d/microsocks-app` | /etc/rc.common + procd (root at boot/apply only) | Iterates all `instance` sections in UCI order, skips `enabled != '1'`, builds one argv per enabled section per the mapping contract, opens one named procd instance per section; `reload_service` = stop + start |
| Supervisor | procd | procd daemon | Owns the N instance records: respawn on crash, stderr → syslog, per-instance name = UCI section name |
| Proxy daemon | `/usr/bin/microsocks` (from the `microsocks` feed package) | one procd instance per enabled section, user/group `microsocks` | The actual SOCKS5 TCP proxy; reads its entire configuration from argv; one listener per process |
| Upstream package artifacts | `/etc/init.d/microsocks`, `/etc/config/microsocks` (both owned by the `microsocks` feed package) | procd (dormant) | The upstream single-instance service: factory-disabled, never touched by this app, shares only the binary and the service user ([ADR-001](../decisions/001-coexist-with-upstream-package.md)) |

```
   browser (LuCI view microsocks-app/main.js)
     │  uci read/write config "microsocks-app"
     │  (rpcd session, ACL group luci-app-microsocks — no exec anywhere)
     ▼
┌──────────────────────────┐
│ rpcd (root)              │
│  uci add/set, apply      │
└────────────┬─────────────┘
             │ uci commit microsocks-app   (Save & Apply)
             ▼
┌──────────────────────────────────────────────────────────────┐
│ UCI /etc/config/microsocks-app   ← conffile, N× instance     │
│ (single source of truth; no generated file exists)           │
└────────────┬─────────────────────────────────────────────────┘
             │ commit event → procd reload trigger
             ▼
┌──────────────────────────────────────────────────────────────┐
│ /etc/init.d/microsocks-app   reload_service = stop + start   │
│  per enabled section (UCI order):                            │
│    config_get reads → argv per contracts/uci-argv-mapping.md │
│    procd_open_instance "<section-name>"                      │
└────────────┬─────────────────────────────────────────────────┘
             │ procd_set_param command /usr/bin/microsocks …
             │ user/group microsocks, respawn, stderr 1
             ▼
┌────────────────────┐  ×N  ┌───────────────────────────────┐
│ procd instance     │ ───▶ │ /usr/bin/microsocks -p … -i … │
│  "<section-name>"  │      │  one process, one listener    │
│  respawn, syslog   │      │  user microsocks (no root)    │
└────────────────────┘      └──────────────▲────────────────┘
                                           │ SOCKS5 over TCP
                              LAN clients ─┘
```

Upstream-package coexistence ([ADR-001](../decisions/001-coexist-with-upstream-package.md)) — a second, independent topology exists on the same device and shares exactly two resources, the binary and the service user:

```
/etc/config/microsocks  (upstream conffile, factory enabled '0')
        │ read by                        ┌── shared: /usr/bin/microsocks
        ▼                                │   (one maintained binary)
/etc/init.d/microsocks  (upstream)       │
  single section 'config' ──▶ procd instance "microsocks" ──▶ /usr/bin/microsocks
  dormant unless the operator                 user microsocks                ▲
  deliberately enables it ──────────────────────────────────────────────────
        ▲
        │ NEVER written or toggled by this app;
        │ the app owns only the -app suffixed paths
```

The two service identities stay distinct end to end: init script name, procd instance names (upstream names its one instance `microsocks`, the app names each `<section-name>`), and UCI config name — `ubus service list` and `logread` always show which service an instance belongs to.

## Layering Rules

- **Two planes, one dependency direction.** The administration plane (browser → rpcd → UCI) never calls downward into the service plane directly: the view cannot spawn, signal, or exec anything server-side; control reaches the service plane only through the UCI commit → procd reload trigger path. In the service plane, init.d is the only UCI reader and the only component that talks to procd.
- **UCI is the single persistent store; argv is its only projection.** The view (and operators via `uci`) write it; the init script reads it once per (re)start and builds command lines per [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md). Nothing between the store and the processes exists — no generated config, no cache, no environment file ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- **Presentation and validation live in the browser.** The view enforces every datatype and cross-section rule ([contracts/uci-schema.md](../contracts/uci-schema.md)); the init script deliberately does not re-validate and reproduces the upstream init's non-validating reads. Hand-edited UCI bypasses the view and is judged only by the binary at startup.
- **One process per proxy, supervision fully delegated to procd.** The app never forks or supervises processes itself; per-instance respawn, naming, and stderr forwarding are procd parameters set by the init script ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- **The app's resource namespace is `microsocks-app` / `luci-app-microsocks` and the upstream namespace is untouchable.** UCI config, init script, menu entry, ACL group, and view directory all carry the app name; `/etc/config/microsocks` and `/etc/init.d/microsocks` are never read, written, or toggled by app code ([ADR-001](../decisions/001-coexist-with-upstream-package.md)).
- **The option surface is a typed strict superset of the upstream init's set.** Every supported feature is a named, validated UCI option projected by the mapping contract; there is no passthrough of raw strings ([ADR-004](../decisions/004-superset-option-surface.md)).

## Invariants

- Every `instance` section with `enabled '1'` corresponds to exactly one named procd instance, named after the section; every section with `enabled '0'` corresponds to none ([ADR-002](../decisions/002-named-procd-instance-per-section.md), [ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- Every `microsocks` process spawned by the app runs as user/group `microsocks` with `respawn` and `stderr 1`; no instance ever runs as root.
- UCI `microsocks-app` is the single source of truth; the running system's configuration is fully determined by committed UCI plus the fixed process parameters of the mapping contract — no other persistent or temporary state exists.
- The init script never writes UCI, and the view never invokes init scripts, procd, or any executable; the only write path into the service plane is a UCI commit.
- Every enabled instance is started individually and fails individually: a broken section never prevents other sections from running ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- App resources and upstream resources never overlap by name or path; the app never modifies `/etc/config/microsocks` or `/etc/init.d/microsocks` ([ADR-001](../decisions/001-coexist-with-upstream-package.md)).
- Each `microsocks` process listens on exactly one TCP endpoint; listener count always equals the number of enabled sections (modulo a momentarily respawning instance).

## Anti-Patterns

- **Reusing or "improving" the upstream paths** (`/etc/config/microsocks`, `/etc/init.d/microsocks`) — rejected in [ADR-001](../decisions/001-coexist-with-upstream-package.md): the upstream package owns them, its schema cannot express multiple instances, and shared paths would make the two services indistinguishable.
- **Bundling a private `microsocks` binary** — duplicates a maintained feed package and forfeits the provisioned `microsocks` service user ([ADR-001](../decisions/001-coexist-with-upstream-package.md)).
- **Adding a `general` master switch** — there is no shared artifact for it to gate; per-instance `enabled` is the entire selection mechanism ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- **Generating an intermediate config file** (JSON, environment file, wrapper script) — microsocks reads argv only; an intermediate file adds a staleness and parsing failure mode with zero capability ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- **Reimplementing supervision in the init script** (forking a daemon, watch loops, custom restart logic) — procd provides respawn, naming, and logging; a custom supervisor hides per-instance state from `ubus service list`.
- **Passing operator text through to argv** (`extra_args`-style passthrough) — breaks the typed, validated surface; new binary flags enter only through the mapping contract and [ADR-004](../decisions/004-superset-option-surface.md).
- **Adding a ucode helper under `/usr/share/microsocks-app/`** (status queries, config "sanitizers") — every helper both needs an ACL exec grant and duplicates logic the contracts already define; observability comes from procd/ubus/syslog, and validation belongs to the view.
- **Making the view call `/etc/init.d/microsocks-app` directly** (e.g. an rpcd `file exec` grant for restart buttons) — the reload trigger is the apply mechanism; a direct call bypasses commit semantics and widens the attack surface for no functional gain.
