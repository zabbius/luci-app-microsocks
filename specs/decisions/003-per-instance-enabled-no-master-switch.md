# ADR-003: Per-Instance `enabled`, No Master Switch

## Status

Accepted

## Context

Each instance section needs a persistent way to say "this proxy should run". The sibling app luci-app-xray gates its whole service behind a single `general.enabled` master option — but that gate exists because all xray profiles there merge into ONE generated config and ONE supervised process, so a master switch has a real artifact to arm and disarm. Here every section is its own process ([ADR-002](002-named-procd-instance-per-section.md)); no shared runtime artifact exists that a master gate could apply to.

## Decision

The only enable state is per-instance: every `instance` section carries `enabled` (`0`/`1`, default `0`), and the init script starts exactly the sections with `enabled '1'`. There is no `general` section and no master switch in `/etc/config/microsocks-app`. Boot-time autostart of the whole service remains the standard rc.d mechanism (`/etc/init.d/microsocks-app enable|disable`), outside UCI.

## Consequences

- Positive: one toggle per proxy, next to its settings — no second place to check when a proxy is unexpectedly down.
- Positive: start/stop semantics stay trivial: the init script filters sections by `enabled` and nothing else; adding a section never touches existing ones.
- Negative: there is no single UCI flag meaning "turn every proxy off"; the operator reaches for `/etc/init.d/microsocks-app stop` (runtime) or `disable` (boot behavior).
- Negative: an rc.d-enabled service with zero enabled sections runs nothing — correct behavior, but it reads as a fault to operators who expect a running proxy right after package install.

## Alternatives Considered

- **Master switch `general.enabled` (the luci-app-xray pattern)** — rejected: it has no artifact to gate here — no shared config generation, no shared process; it would add a second lookup step to every "why is my proxy down?" diagnosis while the init script already skips disabled sections on its own.
- **Rely on rc.d enable/disable only** — rejected as the sole mechanism: rc.d selects what runs at boot for the service as a whole and cannot express "run instance A but not instance B", which is this app's core selection problem.
