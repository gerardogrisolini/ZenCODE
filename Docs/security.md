# Persisted credential security

## Current protection

ZenCODE persists provider API keys, subscription credentials, Telegram settings,
and durable command approvals in its application support manifests. The storage
boundary is centralized in
`Sources/ZenCODERuntime/Support/Storage/SensitiveFilePermissions.swift`.

On macOS, Linux, and WSL, that boundary applies the following protections to
`settings.json`, `permissions.json`, and `agents.json`:

- creates or normalizes the containing application-support directory to Unix
  mode `0700`;
- creates the temporary file at mode `0600` **before** manifest bytes are
  written, synchronizes it, then atomically renames it into place;
- normalizes an existing manifest and its containing directory on successful
  load, providing a permissions-only migration for installations created by
  older releases;
- refuses symbolic links and unexpected filesystem node types for sensitive
  files or their containing directory, rather than following a link and
  changing an unrelated target's permissions;
- preserves the existing JSON filenames, schema, and setup/provider flows.

The shared HTTP transport keeps a small, bounded cache of TLS client contexts,
keyed by the additional trust roots. An entry expires 10 minutes after its
context was created, so a long-running process picks up changes to the system
trust store.

`settings.json`, `agents.json`, and the other remote-reset writers additionally
share the cross-process `.manifests.lock` coordination boundary. Setup
prevalidates and serializes both payloads, verifies that neither manifest changed
since the interactive session began, and durably publishes a restrictive
transaction journal before replacement. Transactional renames and unlinks are
ordered with `fsync` on the parent directory. The journal is rollback-first:
until its unlink is durable, interrupted or failed work can only restore the
original bytes. Reported errors use byte-level CAS so they restore only files
still owned by that transaction. Delegation reads settings and
profiles under the same lock, so it observes one recovered generation. The
filesystem still supplies atomic rename per file rather than a native multi-file
rename primitive; lock, compare-and-swap, and journal recovery provide the
multi-file protocol.

Failures to apply required POSIX permissions cause the corresponding sensitive
manifest operation to fail rather than silently accepting a known weak mode.
No credential values are logged by this layer.

## Tool call history

ZenCODE does not write tool calls to the platform system log: no Unified
Logging record on macOS, and no `logger(1)`, syslog, or systemd journal record
on Linux/WSL. The terminal's `/tools logs` reads an in-memory history of the
current process instead, and only the interactive terminal keeps it: headless
runs, Telegram mode, ACP sessions, the macOS app, and host apps that embed the
Chat API record no tool call at all, since nothing there reads one. ZenCODE does
not create, rotate, retain, or parse a tool-log file, and the history is never
persisted: it is gone when the process exits.

Every direct tool execution of the interactive terminal adds one entry to that
history: the tool and call identifiers, structured arguments, session and
working-directory data, agent ID/name, model, coordinator/sub-agent ownership,
status, summary, and an optional execution duration. A delegated agent's calls
are kept under the root session that owns it, so a session's own history
includes its sub-agents. Failed and denied calls also keep the description of
their error and, when the call threw one, the concrete error type, domain,
code, localized description, debug description, failure reason, recovery
suggestion, and the underlying errors, four levels deep and four wide at most.
Child backends receive their own execution identity, so tools run by delegated
agents are attributed to that agent and its resolved model.

Sensitive argument keys are replaced structurally, and credential-shaped values
in arguments, identifiers, summaries, error descriptions, and error metadata
are redacted before the entry is stored (an error description before it is cut).
Large text fields are bounded in characters, and no output of a call that
succeeded is kept. The history is bounded too: the latest 100 calls of each
session, and the 32 sessions written most recently. Recording starts no process
and performs no I/O, so it cannot alter or delay a tool result.

The history is local to the process, performs no telemetry, and never writes to
ACP stdout. In the terminal, `/tools logs` starts no graphical viewer: it shows
the calls of the current session only (never another session's, nor a global
history) in a panel of its own. The viewer also treats the entries as
untrusted: terminal control characters and bidirectional controls are made
inert before display. See **Tool execution logs** in [zen.md](zen.md) for the
panel's keys and the output without the interactive layout.

The macOS app does not offer `/tools logs`: its window shows each tool call with
its status, duration, and error.

## Opt-in diagnostics

The shared platform system-log backend carries ZenCODE's opt-in diagnostics
(the level set in `zen --setup` › **Diagnostic logging**). Diagnostics are
disabled by default, secret-redacted, bounded in size, published as public
OSLog payloads, and emitted under subsystem `com.zencode.zen` with
`diagnostics-<category>` categories (for example `diagnostics-MemoryService`),
so level and category stay identifiable in Console or the journal. Diagnostics
never write to stdout, stderr, or an application-owned file; the legacy
`ZENCODE_LOG_FILE` override and `ZENCODE_LOG=stderr` destination were removed
and `ZENCODE_LOG` is ignored; `zen --doctor` warns while set. One always-visible
exception exists by design: semantic-embedding fallback errors always print one
redacted ERROR line to the preserved stderr descriptor (never stdout) and
additionally forward an opt-in copy to the system log.

## Backup archives

The setup **Data management** export writes the support directory to a
single gzip-compressed tar archive. Besides the export's own temporary files,
only the Linux `voice/` directory and the retired `embeddings/` directory are
left out: the first holds re-downloadable voice-message transcription programs
and models, the second what versions 10.1.0 to 10.2.0 left behind when they
offered local memory embeddings (a `llama-server` program, downloaded models,
and the key of a local server). Neither holds provider credentials. ZenCODE no
longer reads, writes, or deletes `embeddings/`, but still leaves it out of the
export. Versions of `zen` that predate 10.1.0 do not leave it out, so their
archives include its gigabytes and the key of the local server when the folder
exists. That archive is subject to the same plaintext limitation
described above: it contains provider API keys, tokens, and permissions
exactly as stored on disk, and gzip compression is not encryption. Export and
import prompts state this explicitly and print every path involved. Imported
payload files are recreated at mode `0600`, symlink entries are rejected, and
the import validates every entry's size and SHA-256 checksum before the
support directory is atomically replaced, with automatic restoration of the
previous directory on any failure. The export refuses to archive a support
directory that contains a symbolic link rather than silently skipping it, and
both export and import run under the shared `.manifests.lock` boundary; the
import's directory swap hard-links that lock so its inode — and therefore
cross-process mutual exclusion — survives the rename. Manifest size sums are
computed with overflow-checked arithmetic, so a crafted manifest cannot wrap
a `UInt64` total to slip under the size limit.

## Scope and limits

This is filesystem hardening, not encryption and not an operating-system
credential vault. Manifest payloads—and, while a coordinated update is pending,
the restrictive recovery journal—remain plaintext for the owning user and for
any principal that can act as that user (or as an administrator/root).
Filesystem ACLs, backups, synchronized folders, and an unencrypted host volume
can impose additional exposure outside these mode bits.

ZenCODE deliberately does not simulate a secret store. Using Keychain,
libsecret, or a platform credential manager directly would introduce
platform-specific behavior or dependencies that are not currently available to
the shared macOS/Linux/WSL runtime. The centralized filesystem boundary is the
migration seam for a future real vault: a platform adapter can store credential
material there while manifests retain compatible non-secret references. Until
that exists, restrictive filesystem permissions are the concrete portable
fallback.
