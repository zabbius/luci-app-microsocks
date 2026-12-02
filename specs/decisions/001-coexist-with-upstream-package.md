# ADR-001: Coexist with the Upstream `microsocks` Package

## Status

Accepted

## Context

The app manages the `microsocks` binary, but that name is already claimed on an OpenWrt system: the `microsocks` feed package installs `/usr/bin/microsocks`, its UCI config `/etc/config/microsocks` (declared a conffile), and its init script `/etc/init.d/microsocks`, and provisions the system user/group `microsocks` (`USERID microsocks:microsocks`). The upstream init reads a single named section `config` and supervises exactly one instance — precisely the limitation this app exists to remove ([ADR-002](002-named-procd-instance-per-section.md)). The app depends on the `microsocks` package for the binary and the service user, so both packages are installed together and every path and name the app uses must be free of collisions with it.

## Decision

The package is `luci-app-microsocks`; every internal resource is named `microsocks-app`:

- UCI config `/etc/config/microsocks-app`, init script `/etc/init.d/microsocks-app` (procd);
- LuCI view `view/microsocks-app/main.js`, menu entry `admin/services/microsocks-app`, ACL group `luci-app-microsocks`.

The app never writes to or toggles the upstream package's paths: `/etc/config/microsocks` and `/etc/init.d/microsocks` stay owned by the upstream package, and its factory config keeps `enabled '0'`, so its single-instance service stays dormant unless an operator deliberately enables it.

## Consequences

- Positive: zero file collisions — both packages install, upgrade and coexist cleanly; the app keeps full ownership of its schema, lifecycle and ACL.
- Positive: the `microsocks` system user/group provisioned by the dependency's `USERID` is reused for the app's instances, so no duplicate service account exists.
- Negative: the strings `microsocks` (feed package, binary, upstream UCI/init) and `microsocks-app` (this app's resources) coexist; docs and code must use each precisely.
- Negative: a dormant upstream init script and its unused UCI config ship on the device — harmless, but visible to operators and a plausible source of "which config is live?" confusion.
- Negative: operators migrating from the upstream single instance must re-enter their settings in the app's schema — there is no shared config to import from.

## Alternatives Considered

- **Reuse the upstream UCI config `/etc/config/microsocks`** (write instances into its paths) — rejected: its schema holds exactly one `config` section and its init opens exactly one procd instance, so multiple instances are unexpressable; both packages would claim the same conffile and fight on every upgrade; and the app would couple to the internal format of a foreign package's file.
- **Take over the upstream init path `/etc/init.d/microsocks` with a new config** — rejected: overwriting another package's init script breaks its own start/stop contract, and procd service identity (`/etc/init.d/microsocks-app status|start|stop`) must stay distinct from the upstream service so operators can always tell the two apart.
- **Bundle a privately built `microsocks` binary inside `luci-app-microsocks`** — rejected: duplicates a package already maintained in the feeds, drifts from its version, and forfeits the provisioned `microsocks` system user; depending on the feed package keeps exactly one maintained binary on the device.
