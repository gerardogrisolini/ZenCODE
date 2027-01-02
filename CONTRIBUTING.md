# Contributing to ZenCODE

Thanks for your interest in ZenCODE. This document describes how to build the
project, what the review expectations are, and which invariants a change must
preserve.

## Requirements

- Swift 6.4 or newer toolchain.
- **macOS**: macOS 26 (Tahoe) or newer on Apple Silicon, with a compatible Xcode
  or Apple command line tools installation that provides Swift 6.4 or newer.
  The compiler may require a newer host OS than the package deployment minimum;
  confirm the selected toolchain with `swift --version`.
- **Linux / WSL**: a Swift 6.4 or newer toolchain on `PATH`, or install one with
  [Swiftly](https://www.swift.org/install/linux/).

## Getting started

```bash
git clone https://github.com/gerardogrisolini/ZenCODE.git
cd ZenCODE
swift build -c release --product zen
```

## Validation

This is the single definition of the validation gate; the README and
[`Docs/release.md`](Docs/release.md) reference it instead of repeating it.
Run the same gate CI runs before opening a pull request:

```bash
swift build --target ZenCODECore          # fast shared-runtime compile
swift test                                # full non-live suite and release/CI gate
swift build -c release --product zen      # release product
swift build --package-path Sources/ZenApp # macOS app; when ZenApp or the ZenCODECore API it uses changes
Scripts/test-all.sh                       # every package with tests, in parallel
bash -n Scripts/*.sh                      # shell syntax
git diff --check                          # whitespace hygiene
```

For focused work, `swift test --filter <SuiteOrTestName>` is usually enough
during development, but the full suite must pass before review.

When you work on ZenCODE with ZenCODE, a command of `local.exec` that you did
not approve runs in a [sandbox](Docs/zen.md#command-sandbox) without network.
On macOS `swift build`, `test`, `run`, and `package` fail there: approve them,
or pass `--disable-sandbox` when there is nothing to download. Tests that start
sandboxed commands do not pass inside another sandbox, so run the full suite
outside of it, for example in a terminal. Nor can a sandboxed command on macOS
write the `zen` that runs it: when that is the one in `.build`, build it with the
`swift.build` tool or in a terminal.

**Do not start a development `zen` on your own settings.** A first start moves
the API keys and sign-ins of the support directory to the secret store of the
system. On macOS a build of `swift build` or `swift run` is signed ad hoc, so the
Keychain item then trusts that build only, and your installed `zen` must ask you
to read it. An installed `zen` without the secret store finds no keys any more.
Use a support directory for tests:

```bash
ZENCODE_SUPPORT_DIRECTORY="$(mktemp -d)" .build/debug/zen --setup
```

The same holds for the macOS app of `Sources/ZenApp`. Test processes never use
the secret store.

When bundled features, manifest wiring, or installer catalogs change, run
`BundledFeatureCatalogParityTests` and check the affected feature's
`--list-tools` output.

The bundled feature catalog is generated from each
`Sources/Features/*/feature-distribution.json`. After editing one, regenerate
`feature-catalog.json` and `ZenBundledFeatureCatalog.swift` from the repository
root; never edit those two files by hand:

```bash
swiftc Sources/ZenPackageMetadata/ZenFeatureCatalogRenderer.swift \
    Scripts/GenerateFeatureCatalog.swift -o /tmp/generate-feature-catalog
/tmp/generate-feature-catalog              # --check only verifies
```

ZenApp (`Sources/ZenApp`) is likewise a standalone package outside the root
graph; it builds the root package through a path dependency. It has no test
target. The CI job `macos` builds it, on macOS only, because the app requires
macOS 26 and SwiftUI.

The feature packages (`Sources/Features/*`) build separately. The CI
job `standalone-features` builds each of them on Linux, one job per feature,
and checks its `--list-tools` output. The job `macos` does the same on macOS for
every feature, one after the other. Both use `Scripts/ci-standalone-feature.sh`,
which you can run locally with the package path and the product name. If a
package gains a test target, the script runs its tests too.

`macos` is the only macOS job of a CI run, on purpose: GitHub cancels a macOS job
that gets no runner within 15 minutes, so add a step to it rather than a second
job. If it got no runner, run it again by hand. See
[Docs/release.md](Docs/release.md).

`Scripts/test-all.sh` runs `swift test` for the root package and the features
with test targets (ConfluenceTools, GithubTools, GitTools, SwiftTools and, on macOS,
GPTLiveTools, MacosTools and XcodeTools). It skips packages that declare no test
target or are unavailable on the platform.
Test cases run in parallel inside each package, and up to `--jobs`
packages (default 2) run at a time. `--only` selects packages,
`--scratch-root` gives each package its own build directory, and `--serial`
adds `--no-parallel` for diagnosis.

Live provider checks are opt-in through `ZENCODE_RUN_LIVE_*` environment
variables. Leave them unset for ordinary verification; CI never runs them.

## Architecture rules

[`Docs/architecture.md`](Docs/architecture.md) is the compatibility and
dependency-direction contract, and it is authoritative. In short:

- `Sources/ZenCODERuntime` (product `ZenCODERuntime`) owns the shared agent
  runtime: chat sessions, remote providers, tools, Telegram, voice, context,
  memory, sessions, and file-change tracking. It never depends on
  `Sources/ZenCODECore`.
- `Sources/ZenCODECore` (product `ZenCODECore`) owns the TUI, the interactive
  setup, ACP, and the CLI composition (`Runtime/Launcher`). It re-exports
  `ZenCODERuntime`, so `import ZenCODECore` keeps the whole public API. Runtime
  symbols that only it uses are `package`, never `public`, and each of its
  files that uses the runtime imports `ZenCODERuntime` explicitly.
- `Sources/ToolCore` holds dependency-light wire and descriptor types; keep
  Xcode-specific behavior out of it.
- `Sources/FeatureKit` owns executable-feature contracts; keep
  `Sources/FeatureMCPBridgeKit` generic and transport-focused.
- `Sources/LocalToolsSupport` provides reusable local file, search, text, and
  patch implementations.
- `Sources/zen` is the executable composition root.
- `SessionTaskOrchestrator` is the sole mutable task-graph owner.
- The core names no optional feature and depends on no feature package: a
  feature declares what it needs in its tools' `hostContract` or in the `host`
  block of its `feature-distribution.json` (see
  [Core and Optional Features](Docs/architecture.md#core-and-optional-features)).
  `CoreFeatureSeparationTests` reads the IDs, products, source folders, and tool
  names and namespaces from the catalog and fails on a core source that uses
  them; it does not find a feature described in prose.

Preserve public modules, executable names, wire formats, persisted formats, and
feature identities unless the change is an explicit, documented migration.

When a project `AGENTS.md` is present, update it and `Docs/architecture.md` in
the same change whenever an architectural boundary, cited path, build flag, or
validation gate moves.

## Dependencies

`Package.resolved` is tracked and pins release and CI revisions. Do not update
it incidentally. When resolution intentionally changes, run
`swift package resolve`, review the exact pins, and include the lockfile in the
same commit.

## Pull requests

- Keep changes focused; unrelated refactors make review harder.
- Explain the intent, not just the diff, and note any compatibility impact.
- Make sure CI is green on both macOS and Linux.
- Add a `CHANGELOG.md` entry under `## [Unreleased]` for user-visible changes.

## Releases

Releases follow [Docs/release.md](Docs/release.md): update
`ZenPackageMetadata.version`, resolve and commit the lockfile, run the release
gate, then push the matching annotated `vX.Y.Z` tag. The release workflow
verifies the tag contract and platform gates before publishing the archives and
SHA-256 checksums to the matching GitHub Release.

## Security

Do not open a public issue for a vulnerability. Follow
[SECURITY.md](SECURITY.md).

## License

By contributing, you agree that your contributions are licensed under the
project's [MIT License](LICENSE).
