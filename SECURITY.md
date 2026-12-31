# Security Policy

## Supported versions

ZenCODE is developed on `main` and released as `vX.Y.Z` tags. Security fixes
land on `main` and are shipped in the next release; only the latest release is
supported.

| Version | Supported |
| ------- | --------- |
| latest release | ✅ |
| older tags | ❌ |

## Reporting a vulnerability

**Do not open a public issue for a security vulnerability.**

Report it privately through GitHub's
[private vulnerability reporting](https://github.com/gerardogrisolini/ZenCODE/security/advisories/new)
for this repository. That channel keeps the discussion confidential until a fix
is available.

Please include:

- affected version or commit, and the platform (macOS, Linux, or WSL);
- a description of the issue and its impact;
- reproduction steps or a proof of concept;
- any suggested mitigation.

You can expect an initial acknowledgement within a few days. Once the report is
confirmed, the fix and disclosure timeline are coordinated with the reporter.
Please allow a fix to ship before public disclosure.

## Scope

ZenCODE is a coding agent that executes tools on the user's machine and talks to
remote model providers. Reports are especially relevant for:

- persisted credential handling (see below);
- the tool authorization and approval system, including bypasses of the
  configured permission boundaries;
- sandbox or file-scope escapes in local file, patch, and shell tooling;
- the ACP bridge and the SwiftNIO HTTP/SSE/WebSocket transport;
- installer scripts and the release/ref pinning contract;
- feature executables and the MCP bridge.

## Credential storage

ZenCODE keeps provider API keys, subscription sign-ins, and the Telegram bot
token in the secret store of the system: the login keychain on macOS, and a file
encrypted with `systemd-creds --user` on Linux with systemd 256 or later. A
system without such a store keeps them in plain text in `settings.json`. So does
ZenCODE, with a warning, while a store does not take secrets that were never
moved to it. Durable approvals and the other settings are in application-support
manifests, protected by a centralized filesystem boundary (`0700` directories,
`0600` files, atomic writes, symlink refusal). Backup archives hold the tokens
in plain text.

The file permissions are hardening, **not** encryption, and the secret store does
not protect against every program that runs as your user or against root. The
full threat model and its explicit limits are documented in
[Docs/security.md](Docs/security.md). Reports pointing out weaknesses *within*
that stated model are in scope; the documented limits themselves are known.

## Model and content trust

Content retrieved from the web, from a page snapshot, or returned by a tool is
untrusted data, and model output can be influenced by it. Prompt-injection
findings are most useful when they show a concrete escalation, such as bypassing
tool authorization, exfiltrating credentials, or writing outside the approved
scope.
