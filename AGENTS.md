# AGENTS.md

OpenWrt feed package `luci-app-microsocks` (MIT — see `LICENSE`): a LuCI app for the `microsocks` SOCKS5 proxy. Users define any number of proxy instances as named UCI sections in `/etc/config/microsocks-app`; the init script turns every enabled section into its own procd-supervised `microsocks` process, configured by argv alone (no generated configs, no ucode helpers). The package coexists with the upstream `microsocks` feed package on the same device, sharing only the binary and the service user. The system spans browser (LuCI view), rpcd/UCI, and procd — check the specs before crossing any of those boundaries.

This repository is spec-first: `specs/` describes the intended behavior and the code implements it — a discrepancy between the two is a bug in whichever side is wrong.

## Specifications

Detailed system specs live in `specs/`. Before making structural changes, read the relevant spec:

- Start with `specs/INDEX.md` to find the right document for your task.
- `specs/META.md` defines spec formats and update rules.

Keep specs in sync: any change that alters documented behavior (UCI options, the option → argv mapping, lifecycle flow, ACL, exposure rules) requires updating the corresponding contract/domain spec in the same change. Decisions that constrain future work and had rejected alternatives go through the ADR process in `specs/decisions/`.
