# Data Flow

## Context

The system has exactly two user-triggered change pipelines that are actually one mechanism (Save & Apply and a CLI `uci commit` both land in the same procd reload), one automatic pipeline (boot), one per-instance supervision loop, and one continuous packet path that the app never participates in after start. Because microsocks has no reload protocol, every settings change is a full stop + start of every enabled instance ([ADR-002](../decisions/002-named-procd-instance-per-section.md)) — knowing where each flow starts and ends prevents agents from "fixing" intentional behavior such as the whole-service bounce on apply or the view's inability to restart a single instance.

## Save & Apply Flow (view → uci commit → procd reload → N argv rebuilds)

```
LuCI view (microsocks-app/main.js)          rpcd (uci session)
─────────────────────────────────           ──────────────────
1. uci.load("microsocks-app")
   form.Map renders instance grid
2. user edits / adds / removes
   sections; per-field datatype
   validators + cross-section rules
   (duplicate endpoint, user/password
   pairing, auth_once guard) gate the
   save  ── invalid ─▶ save blocked in the view, nothing crosses
3. Save & Apply ────────────▶ stage + commit /etc/config/microsocks-app
                                     │
                                     ▼
                       procd reload trigger (service_triggers:
                       procd_add_reload_trigger "microsocks-app")
                                     │ fires on config change
                                     ▼
                       reload_service()  =  stop + start  [ADR-002]
                                     │
                                     ▼
                       start_service()  (details below)
                                     │
   view re-renders from              ▼
   committed UCI ◀── (page reload after apply)  all previously enabled
                                                 instances stopped, then
                                                 rebuilt from committed UCI
```

Inside `start_service()` — run identically on reload and at boot, as root, once per (re)start:

```
config_load microsocks-app
for every instance section in UCI file order:
    ├─ enabled != '1' ─▶ skip (no procd instance is opened at all)
    └─ enabled '1':
         config_get / config_get_bool each option (no re-validation)
         build argv in canonical order   (contracts/uci-argv-mapping.md):
           /usr/bin/microsocks -p <port> -i <listenip> -b <bindaddr>
                               -u <user> -P <password> [-1] [-q]
                               [-t <timeout>] [-w <ip,ip,…>]
         procd_open_instance "<section-name>"
         procd_set_param command /usr/bin/microsocks + appended flags
         procd_set_param user/group microsocks
         procd_set_param respawn; procd_set_param stderr 1
         procd_close_instance
         └─ this section's old process (if reloading) is replaced; failures
            of THIS instance (bad flag, bind collision) hit only it — in its
            own respawn loop (Supervision below)
no enabled sections ─▶ zero instances opened; start_service returns cleanly [ADR-003]
```

Key properties of this pipeline:

- **Commit is the trigger.** `Save & Apply` and `uci commit microsocks-app` from the shell are indistinguishable downstream: both fire the same reload and produce the same process set. The view holds no privileged restart channel of its own.
- **Everything restarts.** `reload_service` = stop + start restarts every enabled instance, briefly dropping all proxies — intentional, since microsocks cannot update a running process ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- **UCI is read once, at build time.** Argv is constructed from committed state; later UCI edits change nothing until the next reload.
- **The list order is stable.** Sections are processed in UCI file order, which also makes `ubus service list` output deterministic for identical configs.

## Boot Flow

```
boot ─▶ rc.common runs /etc/init.d/microsocks-app at START=95
        (late slot, after networking — the same ordering as the upstream init)
          │
          ▼
      start_service()  — the identical iteration shown above
          │
          ├─ service rc.d-disabled ─▶ nothing runs at boot at all
          ├─ zero enabled sections ─▶ zero instances; the service idles [ADR-003]
          └─ N enabled sections   ─▶ N named procd instances, respawned by procd
                                     for the rest of the uptime
```

- Boot-time autostart is the standard rc.d mechanism (`/etc/init.d/microsocks-app enable|disable`), deliberately outside UCI; per-instance selection is the `enabled` option, deliberately inside UCI ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).
- There is no boot-specific shortcut: boot and reload run the same `start_service`, so the running process set is always a pure function of committed UCI (plus rc.d enablement for the boot case).
- The factory file ships one disabled example section, so a fresh install starts zero proxies ([ADR-003](../decisions/003-per-instance-enabled-no-master-switch.md)).

## Supervision Loop (procd, per enabled instance — continuous)

```
procd instance "<section-name>"
  ├─ process exits (crash, startup error) ─▶ procd respawns it (respawn param)
  │      └─ startup-error cases (bad flag value, bind collision, `-t` on a
  │         pre-`-t` binary) produce a respawn loop; stderr output from every
  │         attempt reaches syslog via `stderr 1`
  ├─ operator stop (init stop / reload stop phase) ─▶ instance terminated
  └─ observable state: instance name in `ubus service list`, daemon output
     tagged in `logread` — name = UCI section name [ADR-002]
```

- Failure isolation is structural: each section got its own instance record, so a respawn loop degrades exactly one proxy and the rest keep serving ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- The init script itself cannot fail on a bad option value — errors belong to the per-instance process ([contracts/uci-argv-mapping.md](../contracts/uci-argv-mapping.md), Error Propagation).
- Restarting a single instance without touching the others is only possible through procd's ubus interface; the init script API is whole-service only. This is a deliberate consequence of [ADR-002](../decisions/002-named-procd-instance-per-section.md).

## SOCKS5 Connection Path (client ↔ microsocks, continuous)

```
LAN client (SOCKS5/TCP)
  │ connect to <listenip>:<port>          ← endpoint bound by -i / -p
  ▼
microsocks process (user microsocks, one listener)
  ├─ authentication decision:
  │    -u/-P set? ─▶ SOCKS5 user/pass handshake required;
  │    │             `-w`-listed client IP ─▶ allowed without auth;
  │    │             `-1` + previously authenticated IP ─▶ allowed without auth
  │    └─ no -u    ─▶ no auth (open proxy — see security-model.md)
  ├─ CONNECT target resolution via the OS resolver; SOCKS5 only, TCP only —
  │  there is no UDP ASSOCIATE and no SOCKS4
  ├─ outgoing connect, bound to -b address when set (else routing decides)
  └─ bidirectional TCP relay until either side closes;
     idle timeout only when `-t` was given (binary-version dependent,
     see the version note in contracts/uci-argv-mapping.md)
```

- The app's involvement ends when argv does: once the process runs, no app component participates in connections. Policy lives in the flags; enforcement lives in the binary; observation lives in syslog (unless `-q`).
- Everything security-relevant on this path (who may connect, with or without auth) is decided by `-u`/`-P`/`-w`/`-1` — their risks are laid out in [security-model.md](security-model.md).

## Invariants

- The running process set is always derived from committed UCI by the same code path (start_service): reload, boot, and manual start produce identical results for identical UCI.
- Any committed change to `microsocks-app` results in a full stop + start of every enabled instance; no pipeline performs a partial or incremental rebuild ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- An `enabled '0'` section never becomes a process; an `enabled '1'` section always gets an instance opened — even if that instance then respawn-loops ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- Argv is built exactly once per instance start and never flows back into UCI; the view's post-apply state is committed UCI, not process state.
- Invalid UI input never reaches a commit: every datatype and cross-section rule is enforced in the view before Save & Apply ([contracts/uci-schema.md](../contracts/uci-schema.md)).
- Each process handles exactly its own listener; connections of one instance never transit another instance or any app component.

## Anti-Patterns

- **Adding a graceful-reload path (SIGHUP, config re-read, socket handoff)** — microsocks has none and the contract fixes reload = stop + start; a "seamless" reload would be a new daemon feature, not an app feature ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
- **Restarting only the affected instance on apply** to avoid the whole-service bounce — instance selection by diffing UCI against runtime state reimplements procd's job and introduces desync; procd's ubus interface exists for targeted per-instance restarts.
- **Debouncing, deferring, or caching reloads** — the reload trigger must map 1:1 to commits; batching hides which commit produced the running state.
- **Making the view exec `/etc/init.d/microsocks-app`** (rpcd `file exec` grant, "Apply" button shortcut) — duplicates the trigger with a wider ACL; commit is the only intended control channel.
- **Reading uncommitted `/tmp/.uci` deltas in the init script** — the service must reflect committed state only; staged edits belong to the view's session.
- **Adding a boot-specific start path** (fast path skipping option reads, or an init-time config "optimization") — boot and reload share `start_service` by design; divergence creates a state reachable only at boot.
- **Generating a config file to "cache" argv between starts** — argv construction is cheap shell; a cache adds staleness in exchange for nothing ([ADR-002](../decisions/002-named-procd-instance-per-section.md)).
