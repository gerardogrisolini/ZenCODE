# AGENTS.md

ZenCODE is a Swift 6.4 package whose main executable is `zen` (macOS, Linux, WSL). Before changing an area, read its authoritative source: `CONTRIBUTING.md` (validation gate, dependencies, releases), `Docs/architecture.md` (compatibility surfaces, dependency direction, ownership, persistence, secrets, macOS signing), `Docs/memory.md` (memory), `Docs/release.md` (releases), and the header of `Scripts/rpios-test.sh` (Linux validation).

- Preserve public modules, executable names, wire and persisted formats, feature identities, and task-graph ownership unless an explicit migration changes them. Structural changes keep observable behavior and update registries, scripts, and parity checks together.
- Every root target enables `MemberImportVisibility`: import the module that defines each member you use.
- Add a `CHANGELOG.md` entry under `## [Unreleased]` for user-visible changes. Do not update `Package.resolved` incidentally.
- Validate with `swift build --target ZenCODECore`, `swift test --filter <Suite>`, `git diff --check`, and `bash -n Scripts/*.sh` after script edits; `Scripts/test-all.sh` runs the package tests in parallel and skips the packages without a test target (ZenApp and most features). Network, provider, and installer runs are dedicated checks, not routine validation. Root commands build neither `Sources/Features/*` nor `Sources/ZenApp`, which have their own manifests.
- Run package tests with the `swift.test` tool, not with `swift test` in the sandbox of `local.exec`: macOS does not nest sandboxes, so the tests that start one of their own are skipped there and the run is not full validation.
- Focused suites: memory engine `MemoryEngineTests`, memory facade also `MemoryServiceTests` and `MemoryEnhancementTests`, sensitive manifests `SensitiveManifestPermissionsTests`, secret store `AgentSettingsSecretsTests` and `SecretVaultTests`, bundled features `BundledFeatureCatalogParityTests`.
- Never start a built `zen` or ZenApp without `ZENCODE_SUPPORT_DIRECTORY` set to a test directory: a first start moves the user's real API keys and sign-ins to the secret store, under the signature of that build.
- A green macOS run is not evidence that Linux passes: reproduce Linux-only failures on the `zencode-rpios` machine.
