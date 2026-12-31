# Persisted credential security

## Current protection

ZenCODE persists provider API keys, subscription credentials, Telegram settings,
and durable command approvals. API keys and sign-ins go to the secret store of
the system (see [Secret store](#secret-store)). The rest is in its application
support manifests. The storage boundary of the files is centralized in
`Sources/ZenCODERuntime/Support/Storage/SensitiveFilePermissions.swift`.

On macOS, Linux, and WSL, that boundary applies the following protections to
`settings.json`, `settings.json.secrets`, `permissions.json`, and
`agents.json`:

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
- preserves the existing JSON filenames and setup/provider flows.
  `settings.json` stays at version 15, with the optional `secretsGeneration`
  key.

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
multi-file protocol. Where the system has a secret store, API keys and sign-ins
go to the store before the files change, so neither the new `settings.json` nor
the journal holds them, unless the store does not take secrets that were never
moved (see [Secret store](#secret-store)). A reset of the configuration deletes
them from the store as the last step of its transaction; when the store does not
answer or refuses, the files come back and nothing is reset. A reset also deletes
secrets that nobody can read or decrypt any more; when a later step fails, those
do not come back.

Failures to apply required POSIX permissions cause the corresponding sensitive
manifest operation to fail rather than silently accepting a known weak mode.
No credential values are logged by this layer.

## Secret store

These values are kept outside `settings.json`: the API keys of the providers,
the ChatGPT and Claude sign-ins of every account, the Telegram bot token, and a
password written in the base URL of a provider.

| System | Where the secrets are |
| --- | --- |
| macOS | The login keychain: one generic password per support directory, named `ZenCODE` (service `com.zencode.settings-secrets`) |
| Linux and WSL with systemd 256 or later running | `settings.json.secrets` in the support directory, encrypted with `systemd-creds --user` and bound to the user and the computer |
| Other Linux and WSL: no systemd, systemd older than 256 (for example Ubuntu 24.04), or a systemd that cannot encrypt for your user | In plain text in `settings.json`, as before. `zen --doctor` says why |

- **Linux test.** While there is no `settings.json.secrets`, `zen` asks systemd
  to encrypt and decrypt a test value. Without the credential socket or without
  permission, the system has no store. In the first 3 minutes after the computer
  starts it counts as not ready instead. Any other failure of the test is
  temporary and not remembered. A support directory that already has
  `settings.json.secrets` is never treated as a system without a store.
- **Migration.** Secrets still in `settings.json` move to the store at the first
  start of this version. When the store says that it holds nothing for the
  directory but does not take them, `zen` warns and goes on with the file: saves,
  setup, and the renewal of sign-ins write them there in plain text, and every
  start and save tries to move them again.
- **No way back.** Once the secrets have moved, they never go to the file again:
  when the store does not answer, refuses the program, or does not take a write,
  the operation fails.
- **Read back.** A secret leaves the file only after the store has accepted it
  and returned it. The order of the writes is in
  [architecture.md](architecture.md#settings-and-secret-storage).
- **Local tools.** No local tool can read, search, or change `settings.json`,
  `settings.json.secrets`, or `permissions.json`, nor the copies and temporary
  files of them.

### The program that may read them (macOS)

The Keychain gives the item to the program that created it and asks you before
it gives it to another one. `Scripts/install.sh` signs `zen` with a certificate
created on your Mac and the hardened runtime, so that the Keychain recognizes the
next version as the same program, and no other program can inject code into it
with `DYLD_INSERT_LIBRARIES`. Library validation is off, because the DS4 engine
is built on your Mac; a `zen` signed with a certificate loads only an engine
signed with the same one. A `zen` signed ad hoc loads any engine. See
[Code Signing on macOS](zen.md#code-signing-on-macos).

## Secrets in tool results

A shell command, a feature, or an MCP server runs as you and can obtain a secret,
for example from a project file or, on Linux, from the store. ZenCODE replaces
the secrets it knows with `[redacted by ZenCODE]` in the result of every tool
call, before the result is cut and before it reaches the model, the transcript,
and the saved sessions. The polls of a background job (`exec.job`) are filtered
too, and so is the output of the terminals that an ACP client shows.

The known values are the secrets of the saved settings listed above, the keys
and tokens that ZenCODE takes from the environment, and up to 256 earlier values
that were replaced while the process ran, for example by the renewal of a token.
The environment variables are:

- `ANTHROPIC_OAUTH_TOKEN`, `ANTHROPIC_ACCESS_TOKEN`,
  `ANTHROPIC_OAUTH_REFRESH_TOKEN`, and `ANTHROPIC_REFRESH_TOKEN`;
- `CHATGPT_ACCESS_TOKEN` and `CHATGPT_REFRESH_TOKEN`;
- `ZENCODE_GITHUB_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, `ZENCODE_GITLAB_TOKEN`,
  `GITLAB_TOKEN`, and `ZENCODE_JIRA_API_TOKEN`.

The commands and features that ZenCODE starts still get these variables; only
what comes back is filtered. The values are found as they are, inside a JSON
string, percent-encoded, and in Base64, also inside the Base64 of a longer text
such as a whole file.

The filter is not a boundary. It does not find:

- a secret that a command changes in another way, for example writes in
  hexadecimal, reverses, splits, encrypts, or prints only in part: a command
  written for this purpose gets around it;
- values shorter than 12 bytes, such as the placeholder keys of local servers;
- the first bytes of a secret, fewer than 8, where an output is cut or a process
  is still writing it;
- the tokens that features keep for themselves (for example Jira, GitHub,
  GitLab, or Figma) and other environment variables, unless the same value is
  also in the settings or in one of the variables above;
- images and other attachments of a result;
- what is not a tool result: your prompts and attachments, prompt files, the
  files added to the context, and the text of the model.

A project file that holds the same value as a setting is filtered too. The model
sees the placeholder, and a write that copies that result back writes the
placeholder instead of the value.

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
exists.

**The archive is not encrypted and holds your tokens in plain text.** Its
`settings.json` has every API key and sign-in, also the ones kept in the secret
store, because a store cannot be copied to another computer. It also has your
permissions and the other files as they are. gzip compression is not encryption.
Keep the archive where only you can read it, move it over a secure channel, and
delete it when you no longer need it. Export and import prompts state this and
print every path involved. The encrypted `settings.json.secrets` of Linux is left
out.

Export writes the complete `settings.json` to a temporary directory inside the
support directory and removes it; one left by an interrupted export is removed at
the next start of `zen`. When the secrets cannot be read, the export fails. After
an import, the secrets of the archive replace the ones of this computer, never
mixed with them, and move to the store. An archive written by an earlier version
of `zen` after the move holds no API keys or sign-ins that another computer can
use.

Imported payload files are recreated at mode `0600`, symlink entries are
rejected, and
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

The file permissions are hardening, not encryption. The manifests—and, while a
coordinated update is pending, the restrictive recovery journal—remain plaintext
for the owning user and for any principal that can act as that user (or as an
administrator/root). On a system without a secret store this includes the API
keys and sign-ins, and so it does while a store does not take secrets that were
never moved. Filesystem ACLs, backups, synchronized folders, and an
unencrypted host volume can impose additional exposure outside these mode bits.
`settings.json.invalid`, the copy setup keeps of a file it could not read, can
hold secrets in plain text; `zen --doctor` reports it.

Limits of the secret store:

- **Linux.** Another program that runs as your user, a command of the model
  included, can ask systemd to decrypt the file. The encryption keeps out other
  users and makes a copy of the file useless elsewhere.
- **Linux keys.** The file needs the key of the system,
  `/var/lib/systemd/credential.secret`. With a TPM2 chip it is also bound to the
  chip, and systemd 256 and 257 also bind it by default to the Secure Boot state.
  When the key of the system is missing, or the chip refuses after a change of
  Secure Boot, `zen` says that the secrets cannot be used and changes nothing.
  First put the key back or undo the change. If you cannot, `zen --setup` lets
  you import a backup or start over (default No). After the chip is cleared or
  replaced, `zen` only says that the secrets cannot be read: delete
  `settings.json.secrets`, then run `zen --setup` to start over.
- **macOS signing key.** Whoever can use the private key of the local
  certificate can sign a fake `zen`, which the Keychain trusts. Answer **Allow**,
  never **Always Allow**, when macOS asks to sign.
- **macOS installation.** A process of your user that is active while the
  installer runs can change the sources or the build before `zen` is signed. The
  signature then covers what it changed.
- **macOS over SSH.** The login keychain is locked there. Unlock it with
  `security unlock-keychain`; otherwise `zen` cannot read the secrets.
- **macOS support directory.** The keychain item belongs to the real path of the
  support directory. After you move or rename the directory, the secrets are not
  found. Put it back where it was and they are there again. To move it for good,
  export a backup first and import it afterwards.
- **Earlier versions of `zen`.** They do not know the store. After the move they
  find no API keys or sign-ins, and what they write is in plain text until this
  version moves it again.
