# luci-app-microsocks

A full LuCI app for [microsocks](https://github.com/rofl0r/microsocks) on
OpenWrt. Run **any number of SOCKS5 proxies** on one router: every user-named
UCI `instance` section becomes its own **procd-supervised `microsocks`
process**, configured by **argv alone** — no generated configs, no helper
daemons. The app **coexists** with the upstream `microsocks` feed package,
sharing only the binary and the service user.

* **Instances** — as many as you like, each an independent listener with its
  own enable switch, credentials, exposure and tuning. Instances are started
  individually and fail individually: a broken section never prevents the
  others from running.
* **Typed option surface** — a strict superset of the upstream init's option
  set with upstream-compatible names (`listenip`, `port`, `bindaddr`, `user`,
  `password`, `auth_once`, `quiet`) plus the binary-only extensions the
  upstream UI lacks: `timeout` (idle reap) and `whitelist` (passwordless
  IPs). Unset or empty means *omit the flag* — the instance then runs on the
  microsocks binary defaults.
* **Validation in the browser** — per-option datatypes plus cross-section
  guards: duplicate listen endpoints are rejected before commit, SOCKS5
  credentials are enforced both-or-neither (a lone `-P` is silently ignored
  by the binary — that would be *no* auth), and `auth_once` requires the
  credential pair.
* **One process per proxy** — each enabled section is one named procd
  instance (name = section name, so `ubus service list` and `logread` always
  say which instance is which), respawned on crash, running as the
  unprivileged `microsocks` user — never as root.

## Install from release

Every `vX.Y.Z` tag is built by CI against the official OpenWrt 25.12 SDK and
published as an `.apk` asset on the
[releases page](https://github.com/zabbius/luci-app-microsocks/releases). Copy
the asset to the router and install it (OpenWrt 25.12 or newer):

```
apk add --allow-untrusted ./luci-app-microsocks-0.0.1-r1.apk
```

Release packages are unsigned — `--allow-untrusted` is required (the same
flag `deploy.sh` uses for staging installs). The upstream `microsocks` package
(this app's only runtime dependency) is pulled from the official `packages`
feed automatically; it provides `/usr/bin/microsocks` and the `microsocks`
service user.

A fresh install starts **zero proxies**: the factory config ships a single
disabled example section, and every instance you create starts disabled until
you tick *Enabled*.

## Hooking into the build

The repository is a regular feed: the package lives in the
`luci-app-microsocks/` subdirectory of the feed root. Add to
`feeds.conf.default` of your fork:

```
src-git microsockssub https://github.com/<you>/luci-app-microsocks.git;master
```

or, for local development (no push needed per iteration):

```
src-link microsockssub /home/zab/Git/luci-app-microsocks
```

Then:

```
./scripts/feeds update microsockssub
./scripts/feeds install luci-app-microsocks
make menuconfig            # LuCI -> Applications -> luci-app-microsocks
make package/feeds/microsockssub/luci-app-microsocks/compile V=s
```

`microsocks` itself comes from the `packages` feed (`net/microsocks`) and
provides the `/usr/bin/microsocks` binary and the service user; its own init
script is not used — the app ships its own `microsocks-app` service (the
upstream script stays installed but factory-disabled, and the app never
touches it).

## Data model

Everything lives in the UCI config `microsocks-app`
(`/etc/config/microsocks-app`): one user-named `instance` section per proxy,
no `general` section — enable state lives on each instance.

| Option | Type | Default when unset | Meaning |
|---|---|---|---|
| `enabled` | bool | `0` — section is not started | selects whether the init script starts this instance |
| `listenip` | IP | binary default `0.0.0.0` (all interfaces) | address the SOCKS5 listener binds |
| `port` | 1–65535 | binary default `1080` | TCP port the SOCKS5 listener binds |
| `bindaddr` | IP | no outgoing bind | IP outgoing connections are bound to |
| `user` / `password` | string | no authentication | SOCKS5 user/pass auth; validated as a pair — neither half is ever sent alone |
| `auth_once` | bool | `0` (flag omitted) | clients that authenticated once are remembered per IP and may then connect without auth; requires `user` + `password` |
| `quiet` | bool | `0` (logging on) | `-q`: disables the daemon's logging (procd forwards stderr to syslog otherwise) |
| `timeout` | seconds ≥ 0 | binary default `0` = block until socket activity | idle-connection reap time; **requires a binary with `-t` support** — see Limitations |
| `whitelist` | list of IPs | flag omitted | comma-joined into one `-w` value; listed IPs may use the proxy **without** user/pass auth |

Section names must be `[A-Za-z0-9_]+`: the name is the identity of the whole
stack — the procd instance is opened with it, so `ubus service list`,
`logread`, and the UCI section always show the same string. The LuCI page
(`/admin/services/microsocks-app`) rejects duplicate names, duplicate
`listenip` + `port` combinations among enabled sections, and the broken
auth combinations above — none of that ever reaches UCI.

Example instance (auth for everyone except one whitelisted address; unset
options — `bindaddr`, `quiet`, `timeout` — simply omit their flags):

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

which the init script turns into exactly one command line:

```
/usr/bin/microsocks -p 9050 -i 192.168.1.1 -u alice -P s3cret -1 -w 192.168.1.23
```

## How it works

| File | Role |
|---|---|
| `luci-app-microsocks/root/etc/config/microsocks-app` | UCI schema (factory conffile: header + one disabled example section) |
| `luci-app-microsocks/htdocs/luci-static/resources/view/microsocks-app/main.js` | LuCI page: instance grid + modal editor, datatypes, cross-section guards |
| `luci-app-microsocks/root/usr/share/luci/menu.d/luci-app-microsocks.json` | page registration (`admin/services/microsocks-app`) |
| `luci-app-microsocks/root/usr/share/rpcd/acl.d/luci-app-microsocks.json` | ACL: UCI read/write on `microsocks-app` — and nothing else |
| `luci-app-microsocks/root/etc/init.d/microsocks-app` | procd wrapper: iterates sections, one named instance per enabled section |

Flow: add an instance in the grid, fill the modal (listen address/port,
optional bind address, optional credentials, whitelist, timeout), tick
*Enabled*, **Save & Apply**. The commit fires a procd reload trigger:
`reload_service` stops the service and starts it again, reading committed UCI
and building one command line per enabled section — there is no incremental
update, every reload rebuilds all argv from scratch. Per-instance lifecycle
events (crash, respawn, stderr) are visible in `logread`; the instance list
is `ubus service list`. The init script never writes UCI and the web UI
never executes anything server-side — the only write path into the service
plane is a UCI commit.

The web session's server-side capabilities are exactly **UCI read + write on
`microsocks-app`**: no `file` grants, no `ubus` grants, no exec path of any
kind. Credentials (`user`/`password`) exist in exactly one persistent store —
the UCI file — and transiently in process argv at startup (the binary scrubs
its own copy after reading); the app adds no logging of its own, so no app
path ever writes credentials to syslog.

## Security notes

This package manages listening network services — the defaults deserve a
deliberate choice:

* **An enabled instance without `listenip`/`port` binds `0.0.0.0:1080`, and
  without credentials it is an open proxy** on every interface the firewall
  passes. Narrow `listenip` to the LAN address and/or set credentials.
* **`whitelist` bypasses authentication entirely for the listed addresses**,
  and entries are exact IPs (the binary matches address bytes, not subnets).
  A stale or over-broad entry silently grants passwordless access.
* **`auth_once` widens auth by design**: after one successful
  username/password login, that client IP may reconnect without credentials.
* The form always shows the effective state (auth pair, whitelist size,
  open-proxy help text), so the current exposure of every instance is visible
  before Save & Apply.
* Instances are independent: hardening one section never hardens the others.

## Staging loop for development

`deploy.sh` (repository root) rebuilds the package in a local OpenWrt
buildroot, scp's the fresh `.apk` to a staging router, installs it with
`apk add --allow-untrusted --force-reinstall`, refreshes the LuCI menu caches
and restarts `microsocks-app` if it is enabled:

```
./deploy.sh              # build + install on the staging router
./deploy.sh -n           # install the apk already on the router, no rebuild
./deploy.sh -b           # build only
```

Router/buildroot targets are overridable via `ROUTER_HOST`, `ROUTER_USER`,
`OPENWRT_DIR`, `FEED_NAME` — see `./deploy.sh -h`. End users should install
the CI-built release apk instead (above).

## Limitations (not implemented)

* `timeout` needs a microsocks binary with `-t` support: the version currently
  packaged in the OpenWrt feeds (1.0.5) does **not** have it — upstream master
  gained `-t` in commit `2ea69c4` and no tagged release carries it yet.
  Setting `timeout` on a pre-`-t` binary makes that instance respawn-loop at
  startup (the usage banner lands in syslog).
* `whitelist` is exact IPs only — the binary has no CIDR matching; entries
  bypass authentication completely.
* SOCKS5 over TCP only — that is the daemon's whole protocol surface (no
  HTTP proxy mode, no UDP).
* The upstream `microsocks` service (`/etc/init.d/microsocks`) is not managed
  or reconciled by this app: if you enable it separately, endpoint collisions
  with app instances are possible — diagnose via `ubus service list` and
  `logread`.
* No translations (`po/`) yet.
