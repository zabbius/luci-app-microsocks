# ADR-004: Superset Option Surface — `timeout` and `whitelist` Beyond the Upstream Set

## Status

Accepted

## Context

The upstream init script exposes a strict subset of the binary's CLI: `port`, `listenip`, `bindaddr`, `user`, `password`, `auth_once`, `quiet` (flags `-p`, `-i`, `-b`, `-u`, `-P`, `-1`, `-q`). The microsocks binary itself accepts two more: `-t <seconds>` (idle timeout; `0` = block until the OS signals activity) and `-w <ip[,ip...]>` (comma-separated whitelist of addresses that may use the proxy without user/pass authentication). Both are directly useful for router deployments — idle timeouts shed abandoned connections; whitelisting lets LAN clients use the proxy without per-client credentials — but the upstream single-instance init has no option for either, so an app managing its own schema must decide whether to follow its subset or exceed it.

## Decision

The app's per-instance option surface is a strict superset of the upstream init's set, keeping upstream-compatible names for the shared options. Beyond the upstream set, every `instance` section additionally supports:

| Option | argv | Meaning |
| ------ | ---- | ------- |
| `timeout` | `-t <n>` | idle timeout in seconds; unset or `0` = block until socket activity (binary default) |
| `whitelist` | `-w <list>` | comma-separated list of IPs allowed to use the proxy without user/pass auth |

For every option, unset/empty means "omit the flag" (upstream semantics), so omitted settings degrade to the microsocks binary defaults (`port` 1080, `listenip` 0.0.0.0). Per-option datatypes are validated in the view; the authoritative option → flag table lives in [contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md).

## Consequences

- Positive: the app can express router-relevant setups the upstream UI cannot — per-instance idle-timeout hardening and passwordless LAN whitelists.
- Positive: upstream-compatible option names (`port`, `listenip`, `bindaddr`, `user`, `password`, `auth_once`, `quiet`) make the schema read the same way for operators who know the upstream config, and migration is transcription, not translation.
- Negative: the superset claim must be kept true against two moving parts: if the upstream init adopts a new flag, the app is expected to adopt it (or reject it explicitly in a new ADR); flags the binary grows are out of scope until added here and to the UCI → argv contract.
- Negative: `whitelist` bypasses authentication for the listed addresses — a misconfigured entry (e.g. an over-broad subnet) silently opens that instance; the view's help text and the security documentation must call this out.

## Alternatives Considered

- **Exact parity with the upstream option set** — rejected: it would permanently hide supported binary functionality (`timeout`, `whitelist`) that is central to multi-instance router use; the upstream init's omissions reflect its single-instance defaults, not binary limits.
- **A generic `extra_args` passthrough option appended verbatim to argv** — rejected: unvalidated strings would cross the UI → UCI → init boundary without datatype checks, making the effective command line impossible to validate and breaking the rule that every supported feature is a typed, validated option; a typed superset keeps the whole surface declarative. An escape hatch may be revisited by a future ADR if typed coverage ever lags a concrete need.
- **Rename options to a project-specific scheme** — rejected: needless divergence from names operators already know from the upstream config; it would make migration and cross-referencing with upstream documentation harder for zero capability gained.
