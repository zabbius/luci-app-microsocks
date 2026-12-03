# INDEX

Navigation for the specification system of `luci-app-microsocks`. Formats and update rules live in [META.md](META.md).

## Task → Spec

| Task | Read first | Then |
| ---- | ---------- | ---- |
| Understand the system / onboard | [architecture/overview.md](architecture/overview.md) | [architecture/data-flow.md](architecture/data-flow.md) |
| Add or change a UCI option | [contracts/uci-schema.md](contracts/uci-schema.md) | [contracts/uci-argv-mapping.md](contracts/uci-argv-mapping.md), [domains/luci-admin-ui.md](domains/luci-admin-ui.md), [domains/instance-lifecycle.md](domains/instance-lifecycle.md) |
| Add or change the option → argv mapping or an emitted flag | [contracts/uci-argv-mapping.md](contracts/uci-argv-mapping.md) | [contracts/uci-schema.md](contracts/uci-schema.md), [decisions/004-superset-option-surface.md](decisions/004-superset-option-surface.md) |
| Modify start/stop/reload/boot lifecycle | [domains/instance-lifecycle.md](domains/instance-lifecycle.md) | [architecture/data-flow.md](architecture/data-flow.md) |
| Change the LuCI page, grid, validators, menu, or ACL | [domains/luci-admin-ui.md](domains/luci-admin-ui.md) | [contracts/uci-schema.md](contracts/uci-schema.md), [architecture/security-model.md](architecture/security-model.md) |
| Change credentials, auth pairing, or network exposure | [architecture/security-model.md](architecture/security-model.md) | [contracts/uci-schema.md](contracts/uci-schema.md), [domains/luci-admin-ui.md](domains/luci-admin-ui.md) |
| Debug a port conflict or duplicate endpoint | [domains/instance-lifecycle.md](domains/instance-lifecycle.md) | [domains/luci-admin-ui.md](domains/luci-admin-ui.md), [decisions/001-coexist-with-upstream-package.md](decisions/001-coexist-with-upstream-package.md) |
| Understand upstream-package coexistence or naming | [decisions/001-coexist-with-upstream-package.md](decisions/001-coexist-with-upstream-package.md) | [architecture/overview.md](architecture/overview.md) |
| Security review of a change | [architecture/security-model.md](architecture/security-model.md) | affected contract |
| Release a version / change the release CI | [architecture/ci-release.md](architecture/ci-release.md) | [decisions/005-release-ci-sdk-container.md](decisions/005-release-ci-sdk-container.md) |
| Decide something that constrains future work | [decisions/_template.md](decisions/_template.md) | ADR bar in [META.md](META.md) |
| Change spec formats or add a spec file | [META.md](META.md) | — |

## Dependency Graph

Runtime dependencies between the two components, the store that separates them, and the processes they spawn — labeled with the contract that carries each crossing:

```
   operator `uci` CLI hand edits (same store; uci-schema tolerates them)
                        │
                        ▼
┌────────────────────┐ uci read/write (rpcd session,   ┌───────────────────────────────────┐
│   luci-admin-ui    │ ACL: uci "microsocks-app" only) │ UCI /etc/config/microsocks-app    │
│  (browser view +   │───────────────────────────────▶ │ N× user-named instance sections   │
│   menu.d, acl.d)   │        (uci-schema)             │ single source of truth;           │
└────────────────────┘                                 │ no generated config exists        │
                                                       └────────────────┬──────────────────┘
                                                                        │ commit → procd reload trigger
                                                                        ▼
                                                       ┌───────────────────────────────────┐
                                                       │ instance-lifecycle                │
                                                       │ (init.d wrapper + procd;          │
                                                       │  reload_service = stop + start)   │
                                                       └────────────────┬──────────────────┘
                                                                        │ one argv per enabled section
                                                                        │ (uci-argv-mapping)
                                                                        ▼
                                                       ┌───────────────────────────────────┐
                                  LAN clients ────────▶│ /usr/bin/microsocks ×N            │
                                    SOCKS5 over TCP    │ one listener per process,         │
                                                       │ user/group microsocks             │
                                                       └───────────────────────────────────┘
```

The upstream `microsocks` package runs its own dormant init/config alongside this pipeline, sharing only the binary and the service user ([ADR-001](decisions/001-coexist-with-upstream-package.md)). Read the contracts before changing any arrow: each one documents its breaking-change checklist.

## Directory

```
specs/
├── META.md                                       formats, update protocol, template rules
├── INDEX.md                                      this file
├── architecture/
│   ├── overview.md                               components, process topology, contracts map
│   ├── data-flow.md                              apply/restart pipeline, per-instance lifecycle
│   ├── security-model.md                         privileges, ACL, credentials, network exposure
│   └── ci-release.md                             tag → SDK-container build → apk artifact/release
├── domains/
│   ├── instance-lifecycle.md                     init.d: procd wrapper spawning N instances
│   └── luci-admin-ui.md                          LuCI view (main.js), menu.d, acl.d
├── contracts/
│   ├── uci-schema.md                             UCI config microsocks-app: options, defaults, validation
│   └── uci-argv-mapping.md                       option → argv flag mapping (entire config surface)
└── decisions/
    ├── _template.md                              ADR template
    ├── 001-coexist-with-upstream-package.md      coexistence contract with the feed package
    ├── 002-named-procd-instance-per-section.md   1:1 UCI section → named procd instance
    ├── 003-per-instance-enabled-no-master-switch.md   per-instance enable; rc.d owns autostart
    ├── 004-superset-option-surface.md            timeout + whitelist beyond the upstream set
    └── 005-release-ci-sdk-container.md           release CI: SDK-container build on tag
```

Entry point for agents: `AGENTS.md` at the repository root points here.
