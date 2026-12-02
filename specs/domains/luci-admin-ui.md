# Domain: LuCI Administration UI

## Purpose

Single browser page managing every proxy instance: a grid over the user-named `instance` sections of UCI `microsocks-app`, one typed form per section, and the cross-section validation gates that keep invalid or dangerous combinations out of committed state. This domain is the only writer of record of the configuration ([contracts/uci-schema.md](../contracts/uci-schema.md)) and owns the page's menu registration and the minimal UCI-only ACL that authorizes its rpcd calls ([architecture/security-model.md](../architecture/security-model.md)).

## Key Files

- `luci-app-microsocks/htdocs/luci-static/resources/view/microsocks-app/main.js` — the view: one `form.Map('microsocks-app')` with a `GridSection('instance')` over all sections
- `luci-app-microsocks/root/usr/share/luci/menu.d/luci-app-microsocks.json` — registers `admin/services/microsocks-app` → view `microsocks-app/main`; visibility depends on the ACL group and on UCI read access to `microsocks-app`
- `luci-app-microsocks/root/usr/share/rpcd/acl.d/luci-app-microsocks.json` — ACL group `luci-app-microsocks`: read and write on UCI `microsocks-app` only — no `file`, no `ubus` grants

## Core Types

**Instance grid** — `form.Map('microsocks-app')` with:

| Widget | Options | Notes |
| ------ | ------- | ----- |
| `GridSection instance` (add/remove enabled) | `enabled` Flag (`uinteger` 0/1), `listenip` Value (`ipaddr`), `port` Value (`port`, 1–65535), `_auth` DummyValue (derived auth-posture summary); modal-only: `bindaddr` Value (`ipaddr`), `user` Value, `password` Value, `auth_once` Flag (`uinteger` 0/1), `quiet` Flag (`uinteger` 0/1), `timeout` Value (`uinteger` ≥ 0), `whitelist` DynamicList (`ipaddr` per item) | grid columns carry the identity trio (`enabled`/`listenip`/`port`) plus the auth posture, so the current exposure of every instance is visible without opening the modal; the modal-only fields carry identical datatypes and validators — modal and grid validation differ in placement, never in strictness |

Datatypes are the view column of [contracts/uci-schema.md](../contracts/uci-schema.md): `uciname` for section names, `ipaddr` for `listenip`/`bindaddr`/each `whitelist` item, `port` for `port`, `uinteger` (0/1) for the three boolean flags, `uinteger` ≥ 0 for `timeout`, plain strings (no datatype) for `user`/`password`. Validators follow the LuCI convention `validate(section_id, value)`. Every widget maps to an existing schema option — the view invents no options and emits no argv.

**Section naming** — sections are added via the name prompt; the input validates with the `uciname` datatype (`[A-Za-z0-9_]+`), because the name is the user-visible identity of the whole stack: the init script opens the procd instance with it, so the UCI section, `ubus service list`, and `logread` all show the same string ([ADR-002](../decisions/002-named-procd-instance-per-section.md)). An add with an already-used name is rejected with an error notification — libuci's `add()` would silently overwrite the staged create record of a duplicate name (house rule, see luci-app-xray's UI domain).

**`_auth` column** — derived from the section's staged values at render time, never stored: `user`+`password` set → "password"; otherwise "open proxy"; suffixed with "+ whitelist (N)" when `whitelist` holds N entries and "+ auth-once" when `auth_once` is `'1'`. The pairing rule below makes the bare "password" string impossible without a user, so the column never understates exposure.

**Cross-section guards** — evaluated over all `instance` sections (committed values plus staged edits) when Save & Apply is pressed; a violation blocks the save with an error naming the affected sections:

1. **Duplicate endpoint**: two sections must not resolve to the same effective `listenip` + `port`. Resolution applies the effective defaults — unset/empty `listenip` counts as `0.0.0.0`, unset/empty `port` counts as `1080` — so two enabled both-default sections collide in the guard, not only explicit duplicates. The gate compares resolved pairs textually; wildcard-vs-specific overlaps on the same port (e.g. `0.0.0.0:1080` beside `192.168.1.1:1080`) pass this textual gate and collide only at bind time, where they surface as the respawn loop documented in [domains/instance-lifecycle.md](instance-lifecycle.md).
2. **`user`/`password` pairing**: accepted both-or-neither. In the binary the username is the auth gate — `-P` alone is silently ignored and the instance would run with NO authentication (a silent security downgrade), while `-u` without `-P` crashes on the first auth attempt (NULL comparison). Neither half is ever sent or stored alone through this view.
3. **`auth_once` guard**: `auth_once '1'` is rejected unless both `user` and `password` are set — it extends the pair's effect and is meaningless without it.

**Help-text mandates** (each option's description must carry the operator-facing warning; see [architecture/security-model.md](../architecture/security-model.md)):

- `listenip`/`port`: unset binds `0.0.0.0:1080` — an enabled instance without credentials is an open proxy on all interfaces the firewall passes; narrowing `listenip` to the LAN address is the recommended posture.
- `whitelist`: entries match exact address bytes, not subnets; a listed IP may use the proxy WITHOUT user/pass auth, so a stale or over-broad entry silently grants passwordless access.
- `timeout`: requires a microsocks binary with `-t` support (absent from packaged v1.0.5; present since upstream commit `2ea69c4`) — on a pre-`-t` binary a set `timeout` makes the instance exit at startup (usage banner) and respawn-loop; the version note in [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md) is the reference.

## Flow

```
page load:
  uci.load('microsocks-app')
  GridSection renders one row per instance section from committed UCI
    (credentials render in the form by design — UCI is readable through this ACL,
     architecture/security-model.md)

add instance:
  name prompt ── uciname + duplicate-name rejection ─▶ empty section (enabled '0')

edit row / edit modal:
  per-field datatype validators run as values are entered; a violation marks
  the field inline and keeps it marked

remove instance:
  staged deletion like any other edit; takes effect at apply like any commit

Save & Apply:
  1. cross-section guards over ALL instance sections (committed + staged):
       duplicate resolved listenip+port ──▶ save blocked, both sections named
       user/password pairing violated   ──▶ save blocked
       auth_once without the pair       ──▶ save blocked
     invalid ─▶ nothing crosses: no staging, no commit
  2. valid ─▶ stage + uci commit microsocks-app
        └─▶ procd reload trigger ─▶ stop + start of every enabled instance
            (downstream of this domain — domains/instance-lifecycle.md,
             architecture/data-flow.md)
  3. page re-renders from committed UCI; process state is NOT visible here
```

The view holds no privileged control channel: no restart button, no init-script invocation, no direct procd/ubus calls — a commit through Save & Apply is the only way this page changes the running service ([architecture/data-flow.md](../architecture/data-flow.md)).

## Invariants

- Every persistable control maps to an existing schema option; the view invents no options and no flags ([ADR-004](../decisions/004-superset-option-surface.md)).
- Invalid input never reaches a commit: datatypes and cross-section guards block saving inside the view ([contracts/uci-schema.md](../contracts/uci-schema.md)).
- The view's entire server-side influence is UCI read + write on `microsocks-app`; it never execs, never touches files, and never calls ubus or procd directly.
- Section names are `[A-Za-z0-9_]+` and unique; the add flow rejects duplicates before a staged record is created.
- Configuration written through this view never contains two enabled sections with equal resolved endpoints, an unpaired `user`/`password` half, or `auth_once` without the pair.
- The grid always shows the current exposure: `enabled`/`listenip`/`port` inline and the derived `_auth` column — the form makes the effective auth state visible without opening the modal.
- The page renders only when the ACL group grants access and the `microsocks-app` config exists (menu `depends`); unauthorized sessions see no page.
- The view reads committed values merged with its session's staged deltas (standard UCI semantics); after apply, committed state is the whole truth — the view never displays or caches process state.
- No `po/` translation resources exist yet; user-facing strings ship as `_()` defaults, including the mandated warnings above.

## Configuration

Menu registration (`root/usr/share/luci/menu.d/luci-app-microsocks.json`):

| Key | Value | Note |
| --- | ----- | ---- |
| path | `admin/services/microsocks-app` | Services menu, app-suffixed namespace ([ADR-001](../decisions/001-coexist-with-upstream-package.md)) |
| title | "MicroSocks" | menu display name |
| order | `60` | position within admin/services (house convention, as luci-app-xray) |
| action | `{ "type": "view", "path": "microsocks-app/main" }` | renders `htdocs/luci-static/resources/view/microsocks-app/main.js` |
| depends | `acl: ["luci-app-microsocks"]`, `uci: { "microsocks-app": true }` | hidden without the grant or the config |

ACL grants (`root/usr/share/rpcd/acl.d/luci-app-microsocks.json`, group `luci-app-microsocks`):

| Scope | Grants | Explicitly absent |
| ----- | ------ | ----------------- |
| `read` | `uci: ["microsocks-app"]` | no `file`, no `ubus` keys |
| `write` | `uci: ["microsocks-app"]` | no `file`, no `ubus` keys — in particular no rpcd `file exec` (contrast luci-app-xray, which must grant exec on a helper script; this app has no helpers) |

Form datatypes and their defaults/valid values are the view column of the schema contract's Options table ([contracts/uci-schema.md](../contracts/uci-schema.md)); the unset/empty semantics ("omit the flag", binary defaults apply) carry over unchanged into every widget.

## Extension Points

- **A new option/flag**: land in [contracts/uci-schema.md](../contracts/uci-schema.md) (+ [ADR-004](../decisions/004-superset-option-surface.md) superset verification) first, then add the widget with its datatype, help text, and — if it affects exposure — a contribution to the `_auth` derivation here.
- **Translations**: add `po/` resources for the menu title and strings; no structural change needed.
- **Derived grid columns** (e.g. an effective-endpoint display): DummyValue columns computed from staged values only — they never add options or cross the boundary.
- **Never**: rpcd exec grants or restart buttons (they widen the ACL and bypass commit semantics), raw argv passthrough fields ([ADR-004](../decisions/004-superset-option-surface.md)), or relaxing the pairing/duplicate guards — the guards are load-bearing security behavior, not convenience checks.

## Related Specs

- [contracts/uci-schema.md](../contracts/uci-schema.md) — option ownership, datatypes, validation rules this view enforces
- [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md) — what committed values become at start; the version note behind the `timeout` help text
- [domains/instance-lifecycle.md](instance-lifecycle.md) — the downstream consumer; the bind-time overlap table this view's duplicate gate can only narrow
- [architecture/data-flow.md](../architecture/data-flow.md) — the Save & Apply pipeline that starts at this page's commit
- [architecture/security-model.md](../architecture/security-model.md) — ACL scope rationale, credential exposure, mandated warnings
- [architecture/overview.md](../architecture/overview.md) — this view's place in the two-plane topology
- [ADR-002](../decisions/002-named-procd-instance-per-section.md) — why the duplicate-endpoint gate exists and why the section name is identity
- [ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md) — per-instance `enabled`; no master switch in the grid
- [ADR-004](../decisions/004-superset-option-surface.md) — the typed superset surface; no passthrough
