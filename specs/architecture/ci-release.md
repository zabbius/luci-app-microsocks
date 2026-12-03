# CI Release Pipeline

## Context

The feed ships no packages of its own; a release is the `.apk` produced from a
`vX.Y.Z` tag by `.github/workflows/release.yml` on GitHub Actions. The apk is
built in the official OpenWrt 25.12 SDK container — the same package format and
dependency resolution a 25.12 router uses — and is installed directly from the
release asset (`apk add --allow-untrusted <file>.apk`, as `deploy.sh` does on a
staging router). The release job depends on the `microsocks` package from the
default `packages` feed for the binary and the service user ([ADR-001](../decisions/001-coexist-with-upstream-package.md));
the SDK resolves and rebuilds it during the build. Before building, the
workflow runs the repository's shell test harness (`tests/run.sh`); the build
starts only after it passes. The pipeline owns the release version contract;
nothing else produces release artifacts.

## Pipeline

```
push tag v* ──▶ workflow release.yml
                │
                ├─▶ job test (ubuntu-latest): tests/run.sh
                │      (bash + coreutils runner defaults — no interpreter build,
                │       no OpenWrt toolchain, no root)
                │        failure ──▶ no build, no release
                ▼
       job release (needs: test, contents: write)
                │
                ├─▶ guard: PKG_VERSION (luci-app-microsocks/Makefile) == tag minus 'v'
                │        mismatch ──▶ fail, no build, no release
                ▼
       openwrt/gh-action-sdk
        image  openwrt/sdk:x86_64-openwrt-25.12   (release SDK, apk-native)
        env    PACKAGES=luci-app-microsocks  FEEDNAME=microsockssub
                │  feeds.conf: default feeds + src-link microsockssub /feed/
                │  feeds update -a → feeds install -f → make package/…/compile
                ▼
       bin/packages/x86_64/microsockssub/luci-app-microsocks-<ver>-r<N>.apk
                ├──▶ actions/upload-artifact   (run artifact `luci-app-microsocks-apk`)
                └──▶ softprops/action-gh-release (Release of the tag, apk asset,
                                                 auto-generated notes)
```

On a failed build the SDK's `logs/` directory is uploaded as the run artifact
`build-logs` (best effort, `if-no-files-found: ignore`).

Both apk uploads target only the feed's own directory
(`bin/packages/*/microsockssub/`). The SDK also rebuilds dependency packages —
`microsocks` (the binary this app depends on, from the `packages` feed) and its
build dependencies — into `bin/packages/<arch>/base` and
`bin/packages/<arch>/packages`; those apks are never attached to the artifact
or the release. Uploads use `overwrite: true`, so re-running the same workflow
run replaces stale artifacts instead of failing on the fixed artifact names.

## Test Harness Gate

`tests/run.sh` is a bash harness that sources the real init script into stub
`rc.common` environments and asserts the exact argv of every opened procd
instance against the UCI → argv mapping contract
([uci-argv-mapping.md](../contracts/uci-argv-mapping.md)). It is host-only by
design — no OpenWrt build, no qemu, no root, no ucode — so the test job needs
nothing beyond the runner's default bash and coreutils and installs no
packages. A harness failure blocks the build (`needs: test`).

## Version Contract

- `PKG_VERSION` in `luci-app-microsocks/Makefile` is the single source of a
  released version. The guard strips the `v` prefix from the tag and requires
  equality.
- The match is exact, suffixes included: `v0.0.1-rc1` fails when `PKG_VERSION`
  is `0.0.1`. Pre-release distributions are out of scope — a tagged version is
  a release.
- The apk file name carries `PKG_VERSION` and the build release counter
  (`luci-app-microsocks-0.0.1-r1.apk`); `r<N>` comes from the build system,
  not from the tag.
- A release is identified by its tag; re-pushing an existing tag is not a
  supported release path (delete the release and re-tag from a fresh commit if
  a release must be redone).

## Configuration

| Workflow element | Value | Purpose |
| ---------------- | ----- | ------- |
| Trigger | `push: tags: ['v*']` | releases are tag-driven only |
| Test job | `tests/run.sh` | gates the release on the argv-mapping harness; runner defaults suffice |
| Guard step | `sed -n 's/^PKG_VERSION:=//p' luci-app-microsocks/Makefile` | extracts the package version in the runner checkout |
| `ARCH` | `x86_64-openwrt-25.12` | selects the release SDK container tag; one build for all devices |
| `CONTAINER` | `openwrt/sdk` | pins the image registry to the verified Docker Hub repository |
| `PACKAGES` | `luci-app-microsocks` | builds exactly the feed's package |
| `FEEDNAME` | `microsockssub` | the repo-mounted feed's name inside the SDK; the same name `deploy.sh` registers in a local buildroot, and the output subdir under `bin/packages/x86_64/` |
| Action pins | `checkout@v7.0.1`, `gh-action-sdk@v11`, `upload-artifact@v7.0.2`, `action-gh-release@v3.0.5` | reproducible pipeline; bump deliberately, in one change with this spec |

## Invariants

- Only tags matching `v*` trigger the release workflow; branches and PRs never
  build release artifacts.
- A release apk exists only if the tag matches `PKG_VERSION` — the guard runs
  before the build and fails the job otherwise.
- Release apks are built against the OpenWrt 25.12 release SDK container, one
  `x86_64` build; the package is `arch=all`, so no target matrix exists.
- The artifact is an `.apk` (OpenWrt ≥ 25.12 package format); the pipeline never
  produces `.ipk`.
- Release artifacts contain only the feed's own apk
  (`bin/packages/*/microsockssub/`); apks of SDK-rebuilt dependencies —
  including the `microsocks` binary package — are never attached to the
  artifact or the release.
- The release job runs only after the test job passes (`needs: test`); a
  failing harness blocks the build and the release.
- Packages are unsigned; installation relies on `apk add --allow-untrusted`
  (documented in the README and `deploy.sh`).
- Action references in this workflow are pinned to specific versions, never
  `@main` or other floating refs; transitive actions invoked inside
  `openwrt/gh-action-sdk` are pinned by its maintainer.
- The `FEEDNAME` in the workflow and the feed name `deploy.sh` registers stay
  the same (`microsockssub`); a rename is one change across both plus this
  spec.

## Anti-Patterns

- **Bumping `PKG_VERSION` without cutting the matching tag (or vice versa)** —
  the guard makes this a failed run, not a bad release; fix the tag, don't
  bypass the check.
- **Adding an arch matrix** — the package is `arch=all`; per-target builds
  duplicate byte-identical apks and waste runner time.
- **Switching the build to a snapshot/main SDK** — floating base, non-
  reproducible artifacts; retargeting is a decision that updates `ARCH`, this
  spec and the ADR together ([ADR-005](../decisions/005-release-ci-sdk-container.md)).
- **Producing ipk (24.10-style) artifacts** — retired package format; unsupported
  on the target platform.
- **Committing signing keys or secrets for the release** — none are needed;
  signing is a deferred decision (see ADR-005 alternatives).
- **Hand-uploading apk files to a Release** — bypasses the version contract and
  the SDK build; releases come from the workflow only.
- **Publishing dependency apks** (e.g. shipping the rebuilt `microsocks`
  package alongside the app) — the release is this feed's apk only; the router
  resolves `microsocks` from the official `packages` feed at install time.

## Related Specs

- [ADR-005](../decisions/005-release-ci-sdk-container.md) — why the SDK container
  build on tags, and the rejected alternatives
- [ADR-001](../decisions/001-coexist-with-upstream-package.md) — the upstream
  `microsocks` dependency the SDK build pulls in
- `deploy.sh` (repository root) — local build + staging-router install loop the
  release apk replaces for end users; registers the same feed name
