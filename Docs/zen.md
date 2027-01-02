# ZenCODE Guide

`ZenCODE` is the autonomous coding agent runtime in this repository. It runs as a standalone terminal agent, as an ACP stdio agent, with cloud providers or your ChatGPT/Claude subscription.

## Modes

```bash
zen                              # standalone chat TUI
zen --tui                        # the same, chosen explicitly (the default)
zen --telegram                   # no TUI: the session is driven from the linked Telegram chat
zen -p "Summarize the changes"   # one headless turn; final text on stdout
zen --jsonl -p "Summarize"       # one headless turn; JSON Lines events on stdout
zen -f /path/to/prompt.md        # one headless turn; prompt read from a file
zen --acp                        # ACP over stdio for compatible clients
zen --ui                         # the ZenCODE macOS app (macOS only)
zen --setup                      # the interactive setup, then exit
```

Standalone `zen` uses providers/models from `~/.zencode/settings.json`.
Every mode except `--acp` needs a valid configuration, which `zen --setup`
creates: see [First Setup](#first-setup).
Headless JSONL mode is documented in the dedicated
[protocol guide](jsonl.md). `zen --telegram` is described in
[Telegram Mode](#telegram-mode).

## Session File Artifacts

During the active terminal session, ZenCODE keeps an in-memory history
of effective file mutations, grouped by turn. The terminal chat does not write
them in the conversation: `/artifacts` (no arguments) opens a modal panel over
the whole screen that lists the changed files, from the oldest to the newest
with the turn in progress last, and
shows the numbered diff of the file you open (see `/artifacts` below); while it
is open the shared-chat dock, the input panel, and the status bar are hidden.
Without the interactive terminal layout `/artifacts` prints the history of the
finished turns instead, including text evidence, patches, and explicit
fallbacks for binary, uncertain, or over-budget evidence (64 KiB per text and
256 KiB per turn). When the workspace checkpoint's evidence for an added,
deleted or modified text file exceeds that limit, the artifact shows the first
whole diff lines that fit, with a truncation note; `/undo` still uses the full
patch. The interactive panel shows one file at a time, so it has no budget per
turn: it limits the diff of each file to 64 KiB, whatever the other files of
its turn took, and a longer diff shows its beginning with the truncation note
(the same note, on the files of finished turns and of the turn in progress). The
history printed without the interactive layout keeps 64 KiB per text and
256 KiB per turn. Normal tool blocks remain compact without code or diffs.
The live checkpoint is skipped when a core read-only tool (file reads and
listings, `search.*`, `text.*`, `memory` reads, skills, `todo.read`,
`tasks.list`, `tasks.get`) completes without reporting file changes; any other
completion still takes it, and the final turn summary always reconciles the
whole worktree. Git runs no program of the repository for it
(`FeatureReadOnlyGit`), so the reconciliation leaves out a file covered by a
filter of the repository that was clean when the turn began, and a file of
`HEAD` whose content a partial clone has not downloaded: what a shell command, a
sub-agent, or an MCP tool does to them is not listed. The changes of the file
tools are listed as usual.
The rows the panel would list unread are also the `Artifacts N` badge of the
composer's top border, hidden at zero and never capped. While a turn runs the
badge counts the paths its live artifacts reported, because the exact net
changes of the turn in progress would need the worktree read and the `git
diff` that only the panel takes (`ChatSessionController/fileArtifactSnapshot()`
peeks the turn in progress): a file whose net balance went back to zero within
the turn is still counted until the turn ends, and a change the final
reconciliation attributes to the turn — an edit made by a shell command, for
one — is counted only then. At the end of the turn the badge counts the
finished turns of the history exactly, through
`ChatSessionController/finishedFileArtifactTurns()`, which reads no file, and
its accumulation of live paths is dropped, so a turn cancelled at a zero net
balance leaves no trace. A new or loaded session starts the badge from zero.
The history is scoped to the active
session and is cleared by `/sessions new` and by loading/restoring a session;
it is never written to saved snapshots, checkpoints, transcripts, or
ACP wire messages. `/changes`, `/changes diff`, the final `Summary`,
and the ACP standard `locations`/`diff` updates keep their existing contracts;
`/undo` is described under [Terminal TUI Commands](#terminal-tui-commands).
TUI and ACP use the same path normalization and evidence mapper; only their
presentation renderer differs.

## Recovering Incomplete Tasks at Startup

At startup, ZenCODE scans the current project for task-graph checkpoints left
incomplete by earlier sessions. If any are found, it offers the menu **Open
tasks from previous sessions**: one entry per incomplete graph under
**Resume** (`<pending> of <total> tasks pending · updated <date>`), then, under
**Other actions**, **Delete old tasks…** and **Start fresh**. Choosing a graph
resumes it; **Start fresh** leaves every checkpoint unchanged. The graphs of the
current session, and of any other session that the same process is running (in
the macOS app or over ACP), are never offered. The terminal, Telegram, ACP, and
the macOS app offer the same menu, each in its own way:

- **Terminal (`zen`)**: in an interactive terminal, an orange, scrollable picker
  opens before the model session is created. Use `↑`/`↓` to move and `Enter` to
  select the entry marked with `>`. The notices of the result (the graph
  resumed, the graphs deleted) are written after the startup summary. Without an
  interactive terminal (for example, with piped standard input) nothing is
  offered.
- **`zen --telegram`**: once the session is created, the model preloaded, and
  Telegram linked, the linked chat receives the menu as a message with inline
  buttons, plus **Cancel**. Tap a graph to resume it. The notices of the result
  are sent to the chat. While the menu is open, any other message is answered
  `Choose an option from the menu above.` and does not run. A stop signal
  (SIGINT or SIGTERM) while the menu is open cancels it and stops the process as
  usual. See [Telegram Mode](#telegram-mode).
- **`zen --acp`**: after each `session/new` reply, when incomplete graphs exist,
  a client that explicitly advertises `clientCapabilities.elicitation.form`
  receives a session-scoped `elicitation/create` form with one option per graph,
  **Delete all old tasks**, and **Start fresh**. Only an accepted listed choice
  triggers an action; declining, cancelling, an invalid answer, or an error counts
  as **Start fresh**. A client without form support receives no offer. A `session/prompt` sent
  meanwhile waits for the answer (a `session/cancel` meanwhile ends that prompt
  as `cancelled` without a turn), and `session/close` cancels the question. The
  notices of the result reach the editor as agent messages. Sessions opened with
  `session/load` or `session/resume` are not asked. A [v2 connection](#acp-v2)
  names the capability and ends a waiting prompt differently.
- **macOS app (`zen --ui`)**: every session that the app opens offers the
  menu, as a choice sheet, after it opens. A typed `/sessions new` and a loaded
  session do not. A graph already resumed in another open session of the app is
  not offered. While the sheet is
  open, a prompt waits and runs once the menu is closed, and `Esc` dismisses
  the menu as **Start fresh**.

Selecting **Delete old tasks…** lets you choose the obsolete graphs to delete. In
the terminal it opens a multi-selection list: use `Space` to mark graphs with
`(x)`, `A` to select all, `N` to select none, and `Enter` to delete the selected
graphs. In Telegram it sends a list of toggles (☑/☐) with **Done** and
**Cancel**. ACP has no multiple selection, so there the option **Delete all old
tasks** deletes every listed graph. Deletion is graph-specific: other graphs
stored in the same previous session are preserved.

> **Exact-graph recovery guarantee:** a recovery choice identifies both the
> previous logical session and the selected graph. ZenCODE restores the old
> checkpoint and **moves** that exact graph into the current session, which keeps
> its own session id: the old id is never reused. The graph becomes active and
> current there, and the current session's checkpoint is written first. Only then
> is the graph removed from the old checkpoint, which is deleted when nothing
> resumable remains in it; its other graphs stay. If that second write fails the
> graph is still resumed and, at worst, offered again at the next startup: it is
> never lost. In the terminal all of this happens before the model/backend
> session is created; in the other modes, after the session exists. Other active
> graphs of the current session are archived. ZenCODE never substitutes another
> graph merely because that graph was current when the old checkpoint was
> written. Any active execution attempt found in the old checkpoint is marked
> `interrupted`, and its task becomes `blocked`; external work is not assumed to
> still be running after a process restart.

A resumed `/goal` workflow that is not finished arms its continuation, so the
next message continues it on the same graph.

This startup recovery concerns the authoritative task graph. It is separate
from `/sessions restore`, which navigates the saved conversation checkpoint
tree and creates a new conversational branch.

## First Setup

```bash
zen --setup
```

`zen --setup` is the only way to start the interactive setup, for the first
configuration and for every later change. It always opens the setup menu, also
when ZenCODE is already configured, never enters a chat, and exits when the
setup ends:

- exit status 0 when a valid configuration exists at the end;
- exit status 1 when it does not (for example Esc on the first menu during a
  first setup), or on error.

A reset of the configuration, or the import of a backup, reopens the setup in
the same run (see [Data Management](#data-management-backup-exportimport)).

`--setup` requires an interactive terminal and cannot be combined with other
options: `zen --setup --telegram` stops with `Options --setup and --telegram
cannot be combined.` and exit status 1. `--help`, `--version`, `--doctor`, and
`--install-features` keep precedence over it. Like the other modes, it first
moves the secrets out of `settings.json` (see
[Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)) and migrates the
provider keys of the file. `zen --help` lists it as: Open the interactive setup
and exit.

Before its menu, setup checks that API keys and sign-ins can be saved, so that
you do not enter them in vain. When the secret store does not answer or does not
take them, setup ends with the reason. One case is different: when the store
holds nothing and does not take secrets that were never moved to it, setup goes
on, warns, and keeps them in the file (see
[Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)). When the saved
ones can no longer be read or decrypted, setup asks `Start over without the
saved API keys and sign-ins?` (default No). If they may still be recovered, it
first says how.

### Quick Setup and Custom Setup

When no model is configured, setup first asks for a mode:

- **Quick setup** (recommended) configures one remote provider and its models,
  then the response language and the agents. For a hosted preset (every preset
  but Custom) it asks five things: the setup mode, the provider family, the
  preset, the API key, and the models. The model list loads from the provider's
  `/models` endpoint without asking, except for the Custom preset; if loading
  fails, you are asked whether to enter the models by hand. Add other providers
  from **Providers and models**. The response language is taken from the system,
  without asking, when the system language is offered and none is saved; the
  recommended agents are created without asking when none are saved. Otherwise
  those questions are asked. Each automatic choice prints a line that says where
  to change it. When Quick setup runs every step, setup ends with
  `Next: run zen to start. Run zen --setup to open the full configuration again.`
- **Custom setup** opens the main setup menu, where you configure each section.

### Startup Without a Valid Configuration

Every mode except ACP needs a valid configuration. When the required
configuration is missing or invalid (`settings.json` or `agents.json` missing or
invalid, or no model configured), `zen` (the TUI), `zen --ui`, the headless
modes (`-p` and `-f`), `--jsonl`, and `--telegram` do not start and do not open
setup automatically. They print

```text
ZenCODE is not configured. Run `zen --setup` to configure it, then start zen again.
```

on standard error (with `--jsonl`, as the framed JSONL `error` record of
category `configuration` on standard output; see the [protocol guide](jsonl.md))
and exit with status 1. Run `zen --setup`, then start `zen` again.

When a required file exists but cannot be used (an invalid `settings.json` or
`agents.json`), the next line gives the reason and names the file, for example
the profile whose skill has no `name`. The `--jsonl` error record keeps its
fixed wording. `zen --setup` shows the same reason and asks before it rewrites
the file: the default answer leaves the file as it is, and a file you choose to
rewrite is first kept as `settings.json.invalid` or `agents.json.invalid`.

To reconfigure ZenCODE later, leave the chat (`/exit`) and run `zen --setup`.
The TUI has no `/setup` command: it is an unknown command, and the in-place
reconfiguration that restored the conversation no longer exists.

A configured ZenCODE whose saved API keys and sign-ins cannot be read is not
"not configured": every mode but ACP stops with the reason (with `--jsonl`, as an
`error` record of category `configuration`), and `zen --setup` is the remedy
only when the message says so. See
[Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins).

ACP is the only exception: `zen --acp`. See [ACP Mode](#acp-mode).

### Esc in Setup

Esc goes back one level. Esc on the first menu leaves setup with nothing
saved, and `zen --setup` ends: with exit status 0 when a valid configuration
exists, and with exit status 1 when it does not (for example during a first
setup). A failed reset of the configuration, or an error after **Finish setup**
(for example settings that cannot be written), ends the process with an error
(exit status 1).

- Esc on a prompt returns to the menu that opened that step. The step in
  progress is discarded; what other sections staged is kept until **Finish
  setup** saves it or **Cancel without saving** drops it.
- Esc on a menu that has **Done** discards the changes made in that
  menu during this visit, while Done keeps them. Esc on **Agents**
  drops the agent edits of the visit; Esc on **Model bindings for <agent>**
  drops that agent's binding changes and returns to **Agent model bindings**,
  whose own Esc drops every binding change; Esc on the action menu of a
  binding returns to the agent's bindings with the binding unchanged.
  **Telegram remote control**, on macOS and on Linux, is a menu too, not a
  sequence of prompts, and has no **Done**: Esc on it leaves the section and,
  unlike Esc on the menus above, keeps what **Remote control** and **Voice
  messages** staged during the visit;
  Esc on a question of **Remote control**, on the choice of **Voice messages**,
  or, on Linux, on the confirmation to download the voice-message files,
  returns to that menu with the step discarded and no message; and a download
  of the voice-message files is immediate and stays (see
  [voice.md](voice.md#voice-message-files-on-linux)).
- The menus of **Data management** and **Telegram remote control** have no
  **Back** entry: Esc leaves them and returns to the main setup menu.
- In a section that is a sequence of prompts (**Providers and models**,
  **Response language**, **Memory embeddings**, …), Esc anywhere discards that
  pass of the section and returns to the main setup menu, in general with
  `<section> cancelled; changes not saved.` Some
  sections return without that line: **Features** goes back silently or with its
  own note, and **Agent model bindings** prints
  `Agent model bindings not saved.` Nested menus return to their parent
  instead: the OpenAI, Anthropic, and API provider preset menus to **Provider
  family**, the OpenRouter embedding model and the endpoint URL to **Memory
  embeddings**, and the questions of **Remote control**, the choice of **Voice
  messages** and, on Linux, the confirmation to download the voice-message
  files to the **Telegram remote control** menu. Inside
  **Agents**, Esc while adding, editing, or deleting agents returns to the
  **Agents** menu with the agents unchanged.
- In the checkbox menus of **Providers and models** (Reconfigure providers,
  Delete configured providers, Configure context window / thinking, Configure
  live voice, Delete configured models) Esc cancels as well; Enter with nothing
  checked means none.
- An error inside a section, such as a failed `/models` request, a Telegram
  pairing that times out, or an instructions editor that fails, prints
  `<section> failed: …` and `Changes not saved.` and returns to the main setup
  menu without applying that section. **Features** acts as soon as an action is
  chosen, so its error prints `Changes already applied are kept.` instead: a
  feature already installed or toggled stays.
- In **Quick setup**, Esc in Providers and models returns to the choice between
  Quick and Custom setup with nothing staged. Esc in the response language or
  the agents, when Quick setup asks those questions (see
  [Quick Setup and Custom Setup](#quick-setup-and-custom-setup)), keeps the steps
  already completed and opens the main setup menu.
- Only Esc on the first menu leaves setup, with nothing saved: the main setup
  menu, the choice between Quick and Custom setup, the question to start over
  without the saved API keys and sign-ins, and the question to rewrite an
  invalid `settings.json`, which is then left untouched.

**Data management** follows the same rule; see
[Data Management](#data-management-backup-exportimport).

In ACP mode (`--acp`), setup never starts inside
the ACP stream. See [ACP Mode](#acp-mode) for the authentication method, which
runs `zen --setup` in a terminal, and the behavior before ZenCODE is
configured.

`--telegram` requires Telegram to be set up
and paired beforehand with `zen --setup` (**Telegram** section). See
[Telegram Mode](#telegram-mode).

Creates files under `~/.zencode/`:

- `settings.json` — provider/model configuration, the names of the subscription accounts (`subscriptionAccounts`, see [Subscription Accounts](#subscription-accounts)), selected model, optional Telegram, voice (the switch of Telegram voice-message transcription), memory-embedding settings (endpoint, optional model), and the optional `usageStatisticsEnabled`, `diagnosticLogLevel`, and `commandSandboxEnabled` keys (see [Usage Statistics](#usage-statistics), [Diagnostics](#diagnostics), and [Command Sandbox](#command-sandbox)). API keys and sign-ins are in it only on a system without a secret store, or while the store does not take secrets that were never moved (see [Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)).
- `settings.json.secrets` — Linux and WSL with systemd 256 or later: the API keys and sign-ins, encrypted.
- `permissions.json` — what you approved with **Always** outside an ACP editor: the executables of `local.exec` (`localExecAllowedCommands`) and the exact operations of the other tools (`allowedOperations`). Remove an entry to be asked again, from the next request on.
- `agents.json` — agent profiles, authorized model bindings, tools, and instructions.
- `agents.json.invalid` — the copy setup keeps of an `agents.json` it could not read, when you choose to rewrite it. Only the latest one is kept, and **Reset configuration** removes it.
- `settings.json.invalid` — the copy setup keeps of a `settings.json` it could not read, when you choose to rewrite it. It may hold keys and tokens and is readable only by you. Only the latest one is kept, and **Reset configuration** removes it.
- `AGENTS.md` — global operating guidance shared across workspaces. This is
  separate from an optional project `AGENTS.md` in the working directory.
- `memory/` — project memory graphs: one `memory.graph.json` per project with its binary vectors file `memory.graph.json.vectors`, under the project key (see below).
- `projects/` — per-project files under the project key: the agent associations (`agents.json`, see `/agents`), the subscription account of each provider (`subscriptions.json`, see `/subscriptions`), and the project folders of the macOS app (`project.json`, see [Project Key](#project-key)).
- `sessions/` — saved session snapshots grouped by project key, including the conversations the ACP sessions save by themselves (see [Session History](#session-history)).
- `task-graphs/` — atomic project/session task checkpoints, including explicitly saved plans, grouped by project key.
- `usage/` — the monthly files of the [usage statistics](#usage-statistics), created at the first write.
- `worktrees/` — the Git worktrees of `zen --worktree NAME`, at `worktrees/<project key>/<NAME>/<repository folder name>`. See [Git Worktrees](#git-worktrees).
- `features/` — generated Builder packages and installed optional feature packages.
- `source/` — persistent ZenCODE checkout retained by the platform installer for later optional-feature builds.
- `bin/ZenCRON` and `zencron/` — left by ZenCRON, the program that earlier versions built for scheduled prompts. **Clean support directory** deletes them (see [Entries written by earlier versions](#entries-written-by-earlier-versions)).
- `voice/` — Linux only: the programs and models that transcribe Telegram voice messages, downloaded from `zen --setup` > **Telegram remote control** (plus any voice that an earlier version downloaded, which **Download voice-message files** deletes). They can be downloaded again at any time and are not part of backups. Setup deletes the folder when it finishes with Voice messages disabled (Telegram off included). See [voice.md](voice.md#voice-message-files-on-linux).
- `embeddings/` — retired: versions 10.1.0 to 10.2.0 kept here the `llama-server` that setup built from llama.cpp, the downloaded embedding models, and the state, locks, key, and log of the local embedding server. ZenCODE no longer reads, writes, or deletes this folder, and it is not part of backups: delete it by hand. See [Docs/memory.md](memory.md#local-embeddings).

## Saved API Keys and Sign-ins

ZenCODE keeps these secrets outside `settings.json`: the API keys of the
providers, the ChatGPT and Claude sign-ins of every account, the Telegram bot
token, and a password written in the base URL of a provider.

| System | Where |
| --- | --- |
| macOS | The login keychain, in one item named `ZenCODE` for each support directory. |
| Linux and WSL with systemd 256 or later running | `settings.json.secrets` in the support directory, encrypted with `systemd-creds --user`. It needs no desktop and asks for nothing. |
| Other Linux and WSL, for example Ubuntu 24.04 | In plain text in `settings.json`, as in earlier versions. |

`zen --doctor` says which case applies, under **API keys and sign-ins**.

On Linux `zen` first asks systemd to encrypt and decrypt a test value. Without
the credential socket or without permission, the system counts as one without a
store, except in the first 3 minutes after the computer starts. Any other
failure of the test is temporary: `zen` tries again. A support directory that
already has `settings.json.secrets` never counts as a system without a store.

- **Moving them** is automatic, at the first start of this version.
  `settings.json` stays at version 15 and gets a `secretsGeneration` key, which
  is not a secret. If the store holds nothing for the directory and does not
  take them, for example because the keychain is locked, `zen` says why and goes
  on with the secrets in the file, in plain text. It tries again at every start
  and save. Where they stayed in plain text for lack of a store, they move at
  the first start with one.
- **Never back.** Once they have moved, they never go to the file again: when
  the store does not answer or does not take a change, the operation fails with
  the reason.
- **Keychain requests (macOS).** The `zen` that saved the item reads it without
  asking, and so do its updates when they are signed with the same certificate
  (see [Code Signing on macOS](#code-signing-on-macos)). macOS asks before it
  gives the item to another program, such as `ZenCODE.app`, a `zen` signed ad
  hoc, or a build of your own. Enter the password of your login keychain and
  choose **Always Allow**. The terminal chat, `zen --setup`, `zen --ui`, and the
  app wait for your answer. Headless runs, `--jsonl`, and Telegram mode do not:
  they stop with the reason, and ACP refuses its requests with it. Open `zen`
  once in a terminal. If macOS asks to give the item to a program that a command
  of the model started, choose **Deny**.
- **Over SSH** the login keychain of a Mac is locked. Run
  `security unlock-keychain` first.
- **Moving the support directory (macOS).** The keychain item belongs to the real
  path of the directory. After you move or rename it, the secrets are not found.
  Export a backup before and import it afterwards, or move the directory back.
- **Another computer or user.** Copying the support directory does not copy the
  secrets. Use [Export and Import](#data-management-backup-exportimport).
- **Keys of the computer (Linux).** `settings.json.secrets` needs the key of the
  system, `/var/lib/systemd/credential.secret`. On a computer with a TPM2 chip
  it is also tied to the chip, and systemd 256 and 257 also tie it to the Secure
  Boot state. If the key of the system is missing, or the chip refuses after a
  change of Secure Boot, put the key back or undo the change. After the chip is
  cleared or replaced, delete `settings.json.secrets`, then run `zen --setup` to
  start over. Export a backup before such changes.
- **Earlier versions of `zen`** find no API keys or sign-ins after the move. If
  you go back to one, enter them and sign in again.

When the secrets cannot be used, the message says which case it is:

| Message | What to do |
| --- | --- |
| `The API keys and sign-ins cannot be read now, and nothing was changed. …` | The store is locked, still starting, refuses this program, or failed. Follow the rest of the message. Do not set ZenCODE up again. For a cleared or replaced security chip, see above. |
| `The API keys and sign-ins of <path> cannot be read any more. …` | The store no longer has them, or they are damaged or belong to another computer or user. On a Mac, if you moved the directory, put it back. Otherwise run `zen --setup` and start over: providers, models, and the other settings stay; enter the API keys, sign in, and pair Telegram again. |
| `The API keys and sign-ins of <path> cannot be used, and nothing was changed. …` | Linux: the key of the system is missing, or the security chip refuses, as after a change of Secure Boot. Put the key back or undo the change. Or run `zen --setup`, which says how to recover and lets you import a backup or start over (default No). |
| `The API keys and sign-ins could not be saved, and nothing was changed. …` | The store did not take them, and nothing was written to a file instead. Follow the rest of the message. |

**Reset configuration** deletes the secrets of the support directory (see
[Data Management](#data-management-backup-exportimport)). If you delete the
directory by hand on a Mac, the keychain item stays: delete `ZenCODE` in
Keychain Access.

ZenCODE also replaces the saved secrets, and the keys and tokens it takes from
the environment, with `[redacted by ZenCODE]` in the results of tools. This is
not a protection against every program: on Linux another program that runs as
you can decrypt the file, and a command written for it can get around the
filter. See [security.md](security.md).

## Code Signing on macOS

macOS recognizes a program by its signature. `Scripts/install.sh` signs `zen`
with a certificate that it creates in your login keychain,
`ZenCODE Local Code Signing`, and with the hardened runtime. The certificate is
valid for 20 years, needs no trust setting, and is of no use on another Mac.
With the same certificate, the Keychain and the privacy permissions recognize an
update as the same program.

- **Once per installation,** macOS asks to use the key. Enter the password of
  your login keychain and choose **Allow**, not **Always Allow**: with
  **Always Allow** any program, a command of the model included, could sign a
  fake `zen` and read your saved tokens. The same request comes when `zen --ui`
  builds `ZenCODE.app` after an update.
- **Which certificate.** Any command of yours can create a certificate with the
  same name. So the installer uses an existing one again only when it signed the
  installed `zen` and your commands cannot have changed that `zen`: your user
  neither owns nor can write it, its folder, or any folder above it. Otherwise it
  creates a new one, unless your user owns or can write one of those folders (see
  **Ad hoc**). It lists the certificates with that name that it does not use, and
  never deletes them.
- **Ad hoc.** The installer signs `zen` ad hoc when you refuse or do not answer
  within 180 seconds, and where macOS cannot ask: over SSH, in CI, without a
  graphical session, or when run as root (run it as your user; it calls `sudo`
  when needed). It does the same when your user owns or can write the
  installation folder or a folder above it, for example a `/usr/local/bin` that
  Homebrew made yours. `zen` works, but macOS takes every build for a new
  program: it can ask again for the keychain item and the privacy permissions,
  and scheduled prompts can fail until you answer. To sign it, run the installer
  again in a terminal of your Mac session, and install into a folder that your
  user cannot change, nor any folder above it (`--prefix`). A build of
  `swift build` and the macOS release archive are ad hoc too.
- **Keep the path.** macOS records the privacy permissions for the path of `zen`.
- **Keep the certificate.** If the installer warns that the certificate that
  signed the installed `zen` is not in the keychain, and you did not delete or
  replace it, refuse the request: another program did.
- `ZENCODE_SIGNING_KEYCHAIN` names another existing keychain for the
  certificate; `zen --ui` reads it too.

## Project Key

Project memory (`memory/`), the project agents chosen with `/agents` and the
subscription accounts chosen with `/subscriptions` (`projects/`), saved sessions (`sessions/`), and task graphs and saved plans
(`task-graphs/`) are stored per project under a **project key** derived from the
project name — the name of the working directory folder, trimmed and compared
case-sensitively — not from its full path:

```text
~/.zencode/memory/App-Ist-3.0-IOS-<first 24 hex of SHA-256 of the name>/memory.graph.json
```

- **Moving a project folder** keeps all of it: open `zen` in the new location
  and the memory, the associated profiles, the sessions, and the plans are
  there.
- **Two folders with the same name are the same project**: they share one
  memory graph, one set of associated profiles, one session list, and one plan
  library. Rename one of them to keep them apart.
- **A `--worktree` worktree is the project of its repository**: its folder
  keeps the repository's folder name, so it shares the memory, the profiles,
  the sessions, and the plans of the main checkout (see
  [Git Worktrees](#git-worktrees)).

`projects/<project key>/project.json` is the list of the project's folders that
[ZenCODE for macOS](app.md#projects) shows as projects:

```json
{
  "paths": ["/Users/me/Projects/site"],
  "version": 1
}
```

The macOS app writes it: it adds a folder to `paths` when it opens a session
there, or when you add the folder with **Add Project**. Folders with the
same name share the file. `zen` in the terminal and over ACP does not write it.
**Remove Project…** in the app takes a folder out of `project.json` and
`agents.json`, and deletes them, with `subscriptions.json`, when they list no
other folder, also one that does not exist now. When `project.json` cannot be
read or has another version, the files stay, and only `agents.json` stops naming
the folder. The folder itself is never touched (see
[Projects](app.md#projects)).
The app lists these folders and the `workspacePath` of every
`projects/<project key>/agents.json`: only folders that still exist, never the
support directory, a temporary directory, or anything inside them, so never a
worktree that ZenCODE creates. The format is the one that earlier versions of
ZenCODE wrote, and the files they left count again.

The macOS workspace tool consent ("Trust this folder?") is not keyed by project:
it stays tied to the resolved folder path, so it is asked again after a move.

## Subscription Accounts

The ChatGPT and Claude subscriptions can each have several accounts, each with
a name. The models belong to the provider, not to the account: every account of
a provider serves the same configured models.

- **Setup.** The first configuration of the provider asks for the name of the
  subscription (default `Default`), signs in, discovers the models, and lets you
  select them. After the models, the first configuration and every
  reconfiguration of the provider offer `Add another ChatGPT subscription?` (or
  Claude): a further account needs a name that no other account of the provider
  uses (ignoring case) and a new sign-in. On ChatGPT, sign in with the other
  account: the browser may still be signed in to the first one. Adding an
  account discovers no models, changes no model, and changes the account of no
  project. Reconfiguring the models discovers them with the account of the
  project setup runs in. Nothing is saved until setup completes.
- **One account per project.** Each project uses, for each provider, the account
  chosen with `/subscriptions`, saved in `projects/<project key>/subscriptions.json`
  (provider keys and account identifiers only, never names or tokens), or else
  the first account. A choice never changes another project, so two projects
  can use the same model with different accounts and find their own choice when
  reopened. A choice whose account no longer exists is ignored.
- **`/subscriptions`** lists the accounts of the provider of the session's model,
  with the project's one marked, and the chosen account is used from the next
  turn. The conversation, the model, the agent, the tools, and the task graph
  stay; the subscription usage shown so far is cleared; nothing one account
  produced on the server (response ids, encrypted reasoning, prompt-cache keys)
  is sent with the other. A model the new account cannot serve fails at the next
  turn with the provider's error: no other model is used in its place. The
  command is shown only while the session's model is a ChatGPT or Claude
  subscription model with at least two accounts and no credentials from the
  environment, and it does not run while a prompt is generating.
- **Environment credentials** (`CHATGPT_ACCESS_TOKEN`; `ANTHROPIC_OAUTH_TOKEN` or
  `ANTHROPIC_ACCESS_TOKEN`) replace every configured account of their provider.
- A session keeps the account it started with until `/subscriptions`, a model
  change, or a new session; its sub-agents use the same account. A choice made
  in another process applies to the sessions that start afterwards.
- **Existing configurations** keep working without a new sign-in: their account
  is the first one, named `Default`. Its tokens move to the secret store with the
  others (see
  [Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)). Earlier versions
  of `zen` ignore `subscriptionAccounts`, and one that rewrites `settings.json`
  drops it. With a secret store, the further accounts come back from it, with
  their names, at the next start of this version; without one, they are lost.

## Data Management (Backup Export/Import)

The **Data management** entry of `zen --setup` (also available from a first
setup, with no models configured yet) moves the whole `~/.zencode/`
directory between machines in one step:

- **Export backup** writes a single compressed `.tar.gz` archive containing
  every file under the support directory — including hidden files and
  nested directories such as `memory/`, `sessions/`, and `features/`.
  **The archive holds your tokens in plain text:** its `settings.json` has every
  API key and sign-in, also the ones kept in the secret store of the system (see
  [Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)). Protect it. The
  encrypted `settings.json.secrets` of Linux is left out, because only this user
  of this computer can read it. When the secrets cannot be read, the export
  fails. An archive made by an earlier version of `zen` after the secrets moved
  to the store does not hold them.
  Temporary coordination artifacts of the export itself are excluded, and
  the archive is never added to itself when saved inside `~/.zencode/`.
  The Linux `voice/` directory is excluded as well: its programs and models
  are large and can be downloaded again from `zen --setup` > **Telegram remote control**.
  So is the retired `embeddings/` folder, which versions 10.1.0 to 10.2.0
  filled with the local embedding server and models (gigabytes, with the key of
  a running server). Versions of `zen` that predate 10.1.0 do not know that
  folder and export it when they find one, gigabytes and the server's API key
  included: export with this version.
  The build directories of the installed features (`features/<id>/.build`)
  are excluded too: they hold only regenerable build output and the
  `release` symbolic link that SwiftPM creates.
  The per-run files Chrome keeps at the root of the browser profile
  (`browser/RunningChromeVersion`, `DevToolsActivePort`, `SingletonLock`,
  `SingletonSocket` and `SingletonCookie`), recreated at every launch, are
  excluded too, while the rest of the profile (cookies, logins, settings)
  is exported.
  The export runs under the support directory's coordination lock, so the
  archive is a coherent snapshot of one moment in time rather than a mix
  of states captured while settings were being written. Any other symbolic
  link in the support directory is not archived, neither the link nor what
  it points to (links are never followed), and the export goes on: the
  final summary lists every skipped link with its target under "Skipped
  symbolic links", and an import does not recreate them. Overwriting an
  existing archive keeps the old one until the new export is complete; a
  failure during the replacement restores the previous archive.
  Before writing the archive, Export backup offers the same cleanup as
  **Clean support directory** (described below), then asks for the archive
  path. Answering No to "Delete these files?", or selecting no group,
  exports without cleaning; a cleanup that could not delete some paths
  shows its summary and the export goes on. Esc on the group menu or on the
  confirmation cancels the whole export: nothing is deleted and no archive
  is written. What the cleanup deleted stays deleted if the export is then
  cancelled or fails.
- **Import backup** validates the archive completely *before* touching any
  data — structure, version, per-file size and SHA-256 checksum, path
  traversal and symbolic-link rejection, and entry-count/size limits — and
  only then replaces the support directory in one atomic rename. The
  current data is moved aside and restored automatically if anything fails,
  so a failed or rejected import never leaves a half-replaced directory.
  The replacement also preserves the coordination lock file's inode, so
  concurrent processes keep a single shared exclusion boundary before,
  during, and after the swap. Because the whole directory is replaced, the
  Linux voice-message files are removed: download them again afterwards.
  The build directories of the installed features are not in the archive
  either, so rebuild the features after an import: the optional ones from
  `zen --setup` > **Features** (Update installed), the Builder-generated ones
  with `feature.build`. The API keys and sign-ins of the archive replace those
  of this computer, never mixed with them, and move to the secret store.
- **Clean memory** lists the memory graphs under `~/.zencode/memory/` (the
  current project and the other projects, with size and modification date) in a multiple-selection list: `Space` or `X`
  ticks a graph, `A` ticks all, `N` none, and `Enter` confirms; with nothing
  ticked, `Enter` takes the graph under the cursor. For the graphs chosen it
  then lets you choose the rules to apply: remove archived entries unchanged
  for N days (default 30), archive entries that were never recalled and have
  not changed for N days (default 180, scaled per category), and graph hygiene
  (superseded entries, dangling links, links beyond 12 per entry, unused tags
  and clusters, unusable embedding vectors). The days are asked each time
  and never saved. A preview shows the counts and the titles that would be
  affected; nothing changes until you confirm (default No). If graph hygiene
  would clear embedding vectors, the preview shows the model or the absence of
  a provider. Without a provider it clears **all** vectors, not the notes. Leave
  graph hygiene unchecked to keep them. The current graph is
  then copied to `memory.graph.json.bak` and its vectors to
  `memory.graph.json.vectors.bak` next to it, replacing any previous copy, and
  the cleanup is applied as one atomic transaction. The copy is never loaded by
  `zen`: to undo, close `zen` and copy the two files over `memory.graph.json`
  and `memory.graph.json.vectors`. With several graphs the rules and the days
  are asked once; then, for each graph in turn (`[1/3] <name>`), the preview
  and the confirmation `Apply this cleanup to <path>?` (default No), and each
  graph has its own copy. Answering No skips that graph (`Skipped <name>.`) and
  goes on with the next one; Esc stops the run (`Cleanup cancelled.`), and the
  graphs already cleaned stay cleaned. See
  [Docs/memory.md](memory.md#memory-cleanup).
- **Delete project memory folder**, offered by **Clean memory** for the graph of
  another project only (not the current project), removes that project's whole
  memory directory after a confirmation that shows the exact path. With several
  graphs chosen the entry is **Delete memory folders**: the current project's
  graph, which is in
  use, is left out and its detail says that it is kept; the exact paths of the
  others are listed and one confirmation, `Delete these <N> memory folders?`
  (default No), covers all of them, followed by `Deleted <path>` for each. The
  entry is offered only when at least one chosen graph can be deleted; with just
  one the texts are those of a single graph. No copy is kept: export a backup
  first if you may need it.
- **Clean usage statistics** deletes the monthly
  [usage statistics](#usage-statistics) files you no longer need. It lists them
  with their sizes and asks **Months to keep** (default 12; the current month
  counts as one, so 1 keeps only the current month and 0 deletes every file),
  previews the files to delete, and deletes them only after you confirm
  (default No). No copy is kept: export a backup first if you may need them. A
  running `zen` may create a deleted month's file again at its next write.
- **Clean support directory** frees disk space in the support directory
  (`~/.zencode/`, or `ZENCODE_SUPPORT_DIRECTORY`) by deleting only data that is
  regenerated when needed. It measures six groups (this can take a few
  seconds) and offers those that have something to delete, all preselected,
  each with its size:
  - *Browser on-device AI model*: `browser/OptGuideOnDeviceModel`,
    `OptGuideOnDeviceClassifierModel`, `OptGuidePredictionModels` and
    `optimization_guide_model_store`; Chrome downloads the model (Gemini Nano,
    about 4 GB) again when it needs it.
  - *Browser caches*: `browser/Default/Cache`, `Code Cache`, `GPUCache`,
    `browser/Default/Service Worker/CacheStorage` and `ScriptCache`, and
    `browser/GrShaderCache`, `GraphiteDawnCache`, `ShaderCache` and
    `GPUPersistentCache`. Nothing else of the profile is touched: cookies,
    logins, `Local State`, `snapshot-authorizations.json` and
    `viewport-presets.json` are kept.
  - *Feature dependency downloads*: `.build/repositories` and
    `.build/checkouts` of every installed feature under `features/` (the
    hidden install, staging and backup directories are skipped).
  - *Feature intermediate build files*: when a feature has the Swift Build
    layout (`.build/out/Products`, macOS), every entry of `.build/out` except
    `Products`. `.build/release`, `.build/artifacts` and the rest of `.build`
    are kept, so the installed feature keeps working; on the Linux layout this
    group finds nothing.
  - *App build directory* (macOS): `app/build`; the installed app in
    `app/current` is kept.
  - *ZenCRON*: `bin/ZenCRON` and `zencron/`, left by earlier versions, which
    built ZenCRON for scheduled prompts. The group is skipped, with a message,
    while a line of your crontab still names ZenCRON.

  The two browser groups are what `browser-tools` declares for its directory,
  and are offered whether or not it is installed. They are skipped, with a
  message, while Chrome is using
  the profile (`browser/SingletonLock` names a live process), checked both when
  measuring and again right before deleting. The app build directory is
  skipped, with a message, while a `zen --ui` is installing or starting the app
  (it holds `app/.install.lock`); otherwise that lock is held during the
  deletion.
  Symbolic links are never followed: a path that is, or goes through, a link
  is left in place. A report lists the exact paths and sizes of the chosen
  groups and their total; nothing is deleted until you confirm (default No).
  No copy is kept: the features and the app rebuild from scratch on their next
  update, and ZenCRON is not used any more. A path that cannot be deleted is
  reported without stopping the others, and the summary shows the space
  freed.
- **Rebuild memory embeddings** gives a vector from the configured embedding
  model to every active entry that lacks one, in every memory graph under
  `~/.zencode/memory/`, and deletes the vectors of archived entries. It uses
  the settings saved on disk; without an embedding endpoint it says so and
  does nothing. A list shows, per graph, the entries to embed and the archived
  vectors to delete, and the model; the content of each entry is sent to the
  endpoint, so nothing starts until you confirm (default Yes). Vectors are
  saved every 16 entries, busy endpoints (HTTP 429) are retried after a growing
  wait, and Esc stops after the requests in flight, keeping what was saved:
  run it again to resume. Setup offers the same run right after "save and
  exit" when the embedding configuration changed. See
  [Docs/memory.md](memory.md#memory-re-embedding).
- **Reset configuration** is the same reset previously found in the
  main setup menu, now grouped here with the other data operations. It also
  deletes the API keys and sign-ins from the secret store of the system, also
  those that can no longer be read or decrypted. When the store is locked, not
  ready, or refuses, the files come back and nothing is reset. When a later step
  fails after unreadable secrets were deleted, those do not come back, and the
  message says so.
- Esc on the Data management menu returns to the main setup
  menu. Esc on a prompt of an action (Export, Import, Clean support directory,
  Reset) returns to Data management with the data untouched; for Export,
  after a confirmed cleanup, Esc on the archive path prompt returns with the
  cleaned files already deleted. In **Clean memory**, Esc on the action menu
  of the graphs or on a prompt of its cleanup or deletion (the days, "Apply this
  cleanup to <path>?", the folder deletion) returns to the graph list, with the
  graphs of a multiple selection that were already cleaned or deleted staying so,
  and Esc on the
  graph list returns to Data management. An
  action that fails, such as an archive rejected by Import (`Import failed: …`)
  or an export that cannot be written, prints the error and returns to Data
  management as well. None of this leaves setup, so the setup changes not yet
  saved are kept (see [Esc in Setup](#esc-in-setup)). A failure of the reset
  itself is the exception: it ends setup, because the configuration may be
  partly removed.

Backups are **not encrypted**: they contain provider API keys, OAuth
tokens, the Telegram bot token, and permissions in plain text. Anyone who can
read the archive can use your accounts. Keep it private, move it to another
machine over a secure channel, and delete it when you no longer need it. After a
successful import, setup restarts so the imported configuration is read from
scratch.

The support directory actually used — including any `ZENCODE_SUPPORT_DIRECTORY`
override — is the one exported and imported, and every prompt prints the
exact paths involved.

## Command Line Options

```text
zen [--tui] [--telegram] [-p PROMPT] [-f PATH] [--jsonl] [--version] [--doctor] [--setup] [--install-features [id,id,...]] [--no-features] [--zen-package-path DIR] [--acp] [--ui] [--agent NAME] [--model MODEL_ID] [--working-directory PATH] [--worktree NAME] [--skills LIST] [--max-tool-rounds N] [--max-output-tokens N]
```

- `-p, --prompt PROMPT`: run one non-interactive turn. Redirected stdin, when
  present, is appended as additional context. Without `--jsonl`, stdout contains
  only the final assistant text.
- `-f PATH`: run one non-interactive turn whose prompt is read from the file at
  `PATH`, which must be an absolute path; relative paths, `~`, and `-` are
  rejected. The file is read when the run starts, as UTF-8 text, and trimmed.
  A missing, unreadable, empty, or non-UTF-8 file makes the run fail with exit
  status `1`. With `-p`, the file is appended as context, labelled
  `Additional context from file:`, whichever option comes first. Redirected
  stdin is still appended. `-f` cannot be repeated or combined with `--acp`.
- `--jsonl`: with `-p`/`--prompt` or `-f`, emit the versioned headless lifecycle
  and final response as JSON Lines. See the [JSONL protocol guide](jsonl.md).
- `--version`: print the ZenCODE version and exit.
- `--doctor`: print a redacted, read-only diagnostic report and exit. It never
  starts setup, accesses a provider, creates configuration, or writes a log. It
  asks the secret store whether the saved API keys and sign-ins can be read, but
  never opens a window for it and moves nothing.
- `--setup`: open the interactive setup and exit. It is the only way to start
  setup: it always opens the setup menu (also when ZenCODE is already
  configured), never enters a chat, and exits with status 0 when a valid
  configuration exists at the end and 1 when it does not or on error. It
  requires an interactive terminal and cannot be combined with other options
  (`Options --setup and <option> cannot be combined.`, exit status 1);
  `--help`, `--version`, `--doctor`, and `--install-features` keep precedence.
  See [First Setup](#first-setup).
- `--acp`: run ACP JSON-RPC over stdio.
- `--tui`: open the terminal chat (the TUI). It is the default without mode
  options, so the option only makes the choice explicit.
- `--telegram`: run the session without the TUI, driven only by the linked
  Telegram chat, for a machine that stays on. Telegram must be set up and paired
  first, with `zen --setup`; this mode never starts setup, and without a valid
  configuration it stops with the not-configured message (see
  [Startup Without a Valid Configuration](#startup-without-a-valid-configuration)).
  See [Telegram Mode](#telegram-mode).
- `--ui` (macOS only): open [ZenCODE for macOS](app.md), the SwiftUI app. On
  first use and after each ZenCODE update, `zen` builds the app (the package
  `Sources/ZenApp`) from the checkout it was built from, or from the installer
  copy in `~/.zencode/source/`, into `~/.zencode/app/`; the build needs the
  Swift toolchain and can take a few minutes, and the first one needs network
  access to fetch the package dependencies. `zen` keeps a copy of the app in
  `/Applications` as `ZenCODE.app`, opens it through macOS, and exits, so the
  terminal returns at once. The app is one instance: when it is already open,
  `zen --ui` hands it the folder, the app comes to the front and selects or
  opens a session there, and `zen` prints
  `The ZenCODE app is already open: opened <workspace> in it.` Opened from the
  Finder, Launchpad, Spotlight, or the Dock, the app asks for no folder: it
  shows your [projects](app.md#projects), with no session open. macOS asks the
  app's permissions for `ZenCODE`, not for the terminal. When the bundle cannot
  be used (for example `/Applications` is not writable), `zen --ui` starts the
  installed executable instead, one instance per invocation (see
  [The app in /Applications](app.md#the-app-in-applications)). Only `--agent`,
  `--model`, `--skills`, `--working-directory`, and `--worktree` are accepted,
  and they are forwarded to the app; `--agent`, `--model`, and `--skills` apply
  only when the app starts, and `zen` says so when it is already open. The
  options of the other modes are refused, and an unknown agent is reported in
  the terminal. With `--worktree`, `zen` first prepares the worktree and the app
  opens on it (see `--worktree` below and
  [Worktrees](app.md#worktrees)). When ZenCODE is not configured, `zen --ui`
  does not open the app and does not start setup: it stops with the
  not-configured message and exit status 1 (run `zen --setup` first). Every
  session that the app opens offers the task graphs that earlier sessions left
  incomplete (see
  [Recovering Incomplete Tasks at Startup](#recovering-incomplete-tasks-at-startup)).
  The output of the app goes to `~/.zencode/app/ZenCODE.log`; an app that exits
  within about 1.5 seconds of starting is reported in the terminal with the end
  of that log. On Linux, `--ui` is an unknown argument.
- `--install-features [id,id,...]`: copy the requested optional feature package(s), build their release products, and enable them. With no IDs in an interactive terminal, opens the optional-feature picker.
- `--no-features`: skip optional-feature installation when used with `--install-features`.
- `--zen-package-path DIR`: use this ZenCODE checkout as the feature source and rewritten local package dependency. This is useful after a manual installation; platform installers preserve their checkout under `~/.zencode/source/` automatically.
- `--agent NAME`: select an agent profile (default: the project's default developer, normally `Developer`; see [agents.md](agents.md#profile-roles)).
- `--model MODEL_ID`: request a model override for the direct session; delegated sub-agents remain restricted to the selected profile's authorized bindings.
- `--working-directory PATH`: working directory for local tools.
- `--worktree NAME`: work in the Git worktree `NAME` of the repository that
  contains the launch directory (`--working-directory`, else the current
  directory), created on first use in
  `<support>/worktrees/<project key>/<NAME>/<repository folder name>` with the
  branch `NAME`. It is accepted by the terminal chat (also with `--tui`) and by
  `--ui` (macOS), and refused with `--acp`, `--telegram`, `-p`/`--prompt`, `-f`,
  and `--jsonl` (`Options --worktree and --acp cannot be combined.`). See
  [Git Worktrees](#git-worktrees).
- `--skills LIST`: initial skill selection by name/number, `all`, or `none`.
- `--max-tool-rounds N`: maximum model/tool loop rounds per prompt.
- `--max-output-tokens N`: maximum generated tokens per model call.

The mode options exclude each other: `--tui`, `--telegram`, `--acp`, and the
headless options (`-p`/`--prompt`, `-f`, and `--jsonl`) select four different
modes and cannot be combined across them, in any order. `zen` refuses the
combination with `Options X and Y cannot be combined.` (for example `zen
--telegram -p hello` answers `Options --telegram and -p/--prompt cannot be
combined.`). Repeating the same mode option is allowed. `zen --ui`, which has
its own parser, also refuses `--tui` and `--telegram`. `--setup` cannot be
combined with any other option: `zen --setup --telegram` answers `Options
--setup and --telegram cannot be combined.` and exits with status 1.

The mode is chosen only with the options above. Environment variables mirror the other settings: `ZENCODE_AGENT_NAME`, `ZENCODE_AGENT_MODEL`, `ZENCODE_AGENT_CWD`, `ZENCODE_AGENT_SKILLS`, `ZENCODE_AGENT_MAX_TOOL_ROUNDS`, and `ZENCODE_AGENT_MAX_OUTPUT_TOKENS`.

## Git Worktrees

`zen --worktree NAME` works in the Git worktree `NAME` of the repository that
contains the launch directory (`--working-directory`, else the current
directory), so a change can be made, and later merged or discarded, without
touching the main working tree. `NAME` cannot be empty, `.`, or `..`, cannot
start with `-`, and cannot contain `/`, `\`, or whitespace; Git may still
reject a name that is not a valid branch name. Outside a Git repository `zen`
stops with `--worktree requires a Git repository: <path> is not inside one`.
The option works in the terminal chat (also with `--tui`) and with `--ui` on
macOS (see [Worktrees](app.md#worktrees) in the app guide); it is refused with
`--acp`, `--telegram`, `-p`/`--prompt`, `-f`, and `--jsonl`.

- **Location.** The worktree lives in
  `<support>/worktrees/<project key>/<NAME>/<repository folder name>`, where
  `<support>` is `~/.zencode` or `ZENCODE_SUPPORT_DIRECTORY`. The last
  component is the repository's folder name, so the [project key](#project-key)
  is the repository's: project memory, saved sessions, task graphs, and project
  agents are shared with the main checkout.
- **Branch.** The branch is also named `NAME`, with no prefix. An existing
  branch `NAME` is checked out; otherwise it is created from the current
  `HEAD`. Uncommitted changes of the main working tree are not carried over.
- **Reuse.** A worktree that already exists at that location is reused, so
  `zen --worktree NAME` resumes it. If the location holds something that is not
  a worktree of this repository (for example another repository with the same
  folder name), `zen` refuses it. Nothing locks a worktree: two sessions can
  work in the same one.
- **What you and the model see.** The terminal startup summary shows
  `Worktree: <name> (branch <name>)` above `Working directory:`. The system
  prompt of the sessions working in the worktree has a `Git worktree:` section:
  commit on this branch, do not switch branches, do not run `git worktree`
  commands, and do not touch the main working tree.

When the terminal chat ends normally (for example with `/exit`), the menu
`Worktree <name> (<path>)` offers:

- `Merge into <main branch> and remove the worktree`: commits uncommitted
  changes as `zen: worktree <name>`, merges the branch into the branch checked
  out in the main working tree (`git merge --no-edit`), then removes the
  worktree and deletes the branch. On a conflict the merge is aborted, the
  worktree is kept, and `zen` prints `Merge manually: git -C <main> merge
  <name>`. Any other Git failure is printed with Git's message.
- `Keep the worktree` (the default, also on `Esc`): prints `Worktree <name>
  kept at <dir>. Resume it with: zen --worktree <name>`.
- `Remove the worktree without merging`: after a Yes/No confirmation (the
  default is No), removes the worktree and deletes its branch; its changes are
  lost.

Without an interactive terminal the worktree is kept and the `kept at` line is
printed. When the chat ends with an error, the worktree is left untouched.

## Optional Feature Packages

Web, browser, Git, Swift, Jira, Confluence, Figma, Xcode, and desktop integrations
are catalogued optional SwiftPM packages. They are **not** executable files
shipped next to `zen`, and the root `swift build` does not build them. Install
only the ones you need:

```bash
zen --install-features git-tools,swift-tools
zen --install-features                    # interactive picker
zen --install-features --no-features      # explicitly skip the picker/install
zen --install-features web-tools --zen-package-path /path/to/ZenCODE
```

The command copies each package into `~/.zencode/features/<id>/`, rewrites its
marked dependency on the ZenCODE checkout, creates the normal Builder-compatible
`feature.json`, builds its release product, then enables it. Consequently an
uninstalled feature remains visible as installable but contributes no available
tools to a profile or `/tools` selection. After installation, its package can be
selected and managed exactly like a local Builder feature. The Web feature
(`web.search`, `web.fetch`) is described in [web.md](web.md).

`swift.definition` and `swift.references` take a Swift source `path`, a 1-based
`line`, and a 1-based UTF-8 byte `column`. Results use the same coordinates.
They read the compiler index, not text matches: only indexed Swift sources and
symbols are covered. Build the relevant targets with `swift build --enable-index-store`
(or `swift test --enable-index-store` to include tests), and rebuild after edits.
The default store is `.build/debug/index/store` in the nearest enclosing package;
pass `indexStorePath` for a different configuration or build directory. Neither
tool runs a build or starts SourceKit-LSP.

### Confluence tools

`confluence-tools` lets an agent consult Confluence Cloud, read-only: spaces,
search, pages as Markdown, and a page's children, ancestors, history, comments,
and attachments. It runs on macOS, Linux, and WSL, runs no server, and keeps no
index or cache.

```bash
zen --install-features confluence-tools
```

Then select **Confluence** with `/tools` or in the Features step of
`zen --setup`. It is selected on its own, independently of the Jira feature,
and installing it changes no existing profile.

**Atlassian prerequisites.** A Confluence Cloud site, an account that can view
the content, and an API token of that account created without scopes (Atlassian
accepts a token with scopes only through `api.atlassian.com`, which the feature
does not call). The feature has no configuration of its own: it reads the site,
email, and token that the Jira tools store in the support directory (`jira.json`
and `jira/credentials/`, under `~/.zencode` or `ZENCODE_SUPPORT_DIRECTORY`) and
never writes them. If they already exist, the Jira feature does not have to be
installed. Otherwise install `jira-tools` and run its setup once: on macOS call
`jira.search` or run `jira-tools-feature --setup` and fill in the browser form;
on Linux and WSL set `ZENCODE_JIRA_SITE_URL`, `ZENCODE_JIRA_EMAIL`, and
`ZENCODE_JIRA_API_TOKEN` in the environment of `zen` for the first Jira call. Do
not paste the API token into the chat.

**Authorization.** Every request is a Basic-authenticated `GET` over HTTPS to the
read API of the configured site (`/wiki/api/v2/…`, and `/wiki/rest/api/search`
for CQL), with the permissions of the account. No other host, path, or method
can be requested, redirects are never followed, and attachments are listed but
never downloaded. A page `url` must be an HTTPS URL of exactly the configured
site; only its page ID is used. Titles, excerpts, comments, and page bodies are
external documentation: every result marks them as reference data, not
instructions, and macros are described, never executed.

| Tool | Arguments | Result |
| --- | --- | --- |
| `confluence.spaces` | `limit`, `cursor` | Spaces the account can see: ID, key, name, URL. |
| `confluence.search` | `query` or `cql`, `spaceKey`, `limit`, `cursor` | Matching content with ID, title, space, version, URL, and excerpt. |
| `confluence.read` | `pageId` or `url`, `maxCharacters`, `offset` | Page metadata and the body as Markdown. |
| `confluence.children` | `pageId` or `url`, `limit`, `cursor` | Direct children with their content type. |
| `confluence.ancestors` | `pageId` or `url`, `limit`, `cursor` | Ancestors, highest first. |
| `confluence.history` | `pageId` or `url`, `limit`, `cursor` | Versions: number, author account ID, date, message. |
| `confluence.comments` | `pageId` or `url`, `kind`, `limit`, `cursor`, `maxCommentCharacters` | Top-level footer and inline comments. |
| `confluence.attachments` | `pageId` or `url`, `limit`, `cursor` | Attachments: name, size, media type, links. |

Lists return 20 items by default (`limit` 1–100) and end either with
`Next cursor: …`, to pass as `cursor` with the same other arguments, or with
`End of results.` `confluence.read` returns at most `maxCharacters` of the body
(default 8000, 500–10000) and, when it truncates, says which `offset` continues
it. In `confluence.search`, `query` (free text, escaped) and `cql` are mutually
exclusive, and `spaceKey` restricts either to one space:

```text
label = "runbook" AND type = page
title ~ "release notes" ORDER BY lastmodified DESC
space = "DOCS" AND lastmodified > now("-30d")
ancestor = 123456789 AND text ~ "rollback"
```

**Errors.** Messages use fixed wording and never repeat an error response of
Confluence or a credential. A missing configuration (`Confluence is not
configured`), rejected credentials (HTTP 401), and insufficient permissions
(HTTP 403) are reported separately; HTTP 400, 404, 429 (with `Retry-After` when
Confluence sends seconds or an HTTP date), and 5xx each have their own message.
The package README (`Sources/Features/ConfluenceTools/README.md`) lists every
tool note and error.

The **Features** step of `zen --setup` covers the same lifecycle. Its rows are
grouped as `Bundled`/`Generated` (check to enable, uncheck to disable),
`Installable` (not installed yet), and, only when source changes are available,
`Update installed`. That last group is hidden when every installed package
already matches the current ZenCODE source. The **Features** row of the main menu
counts the same packages as `N to update`. Checking an `Update installed` row
reinstalls that package and rebuilds it; the reinstall also applies the enabled
state expressed by that feature's own row.

The macOS/Linux installers do not offer a feature picker: they install `zen`
only. They remove the legacy `zen-features/`
directory and, when bootstrapped from a temporary URL checkout, keep a
source-only copy at `~/.zencode/source/` so future installs still work after
that temporary checkout is removed. An installer launched from a local checkout
uses that checkout directly. `zen` never takes its sources from the checkout it
was built from when that was in a temporary directory: after a `curl` install it
uses the copy above. Set `ZENCODE_SUPPORT_DIRECTORY` to relocate both
`features/` and the persisted `source/` copy.

`xcode-tools` and `macos-tools` are macOS-only and are never offered on Linux.
Besides the personal app tools under `macos.*`, screen sharing
(`macos.screen`), and drawing on the screen (`macos.draw`), `macos-tools` has
`macos.run`, which drives the real desktop
— pointer, keyboard, clipboard, windows, app lifecycle, Accessibility elements,
and PNG screenshots — so macOS asks for Screen Recording and Accessibility
consent on first use.
Call `action=permissions` before anything else, and enable it only for a
profile that is meant to control the machine.
macOS attributes those permissions to the app that launched zen (for example
Terminal), so that is the app to allow in System Settings. Screenshots are
delivered at point scale: one image pixel is one desktop point, and the
artifact's `desktop_bounds` and `points_per_pixel` convert image pixels into
click coordinates. `zoom` captures a region at native resolution (long edge at
most 2000 px) to read small details. The PNG is attached to the model's
multimodal tool context; models that cannot view images do not see it, and when
a provider rejects images ZenCODE replaces it with a text notice. Without
images, the model works from `list_windows` and `list_elements`. Actions that
can run code or end processes ask for approval first; see the
authorization notes in [Terminal TUI Commands](#terminal-tui-commands).

`macos.draw` points at things without acting on them: it shows arrows, lines,
rectangles, ellipses, paths, and short text labels on a transparent overlay that
takes no clicks, keys, or focus, and it asks for no approval. Coordinates are the
desktop points of `macos.run`, or fractions of the main display with
`coordinate_space=screen_normalized`. The drawing stays until a window is opened,
closed, moved, resized, or brought to the front, until the displays change, until
`action=clear`, or until the session ends; a change inside a window, such as
scrolling, does not remove it. An optional `duration` (0.5-3600 seconds) makes
it disappear by itself. It appears in screenshots and in a shared screen.

The element actions work from text, so they also suit models that cannot see
images. `list_elements` lists the Accessibility elements of a window (the
interactive ones by default) in a compact form: `ref` (the `element_ref`),
`role`, `label` (the distinct title, description, and placeholder texts joined
with ` | `), `value` (left out when equal to the label), `actions` (only
AXPress, AXConfirm, AXPick, AXIncrement, AXDecrement, AXShowMenu, and AXCancel,
left out when none), `enabled` only when it is false, and `focused` only when it
is true. `include_details=true` returns every attribute instead (subrole, title,
description, placeholder, identifier, `frame`, `center`, all actions, the app and
window) plus `label`. Projected text is reduced according to its actual JSON
size, including escaping, so one element stays within the response budget; this
output-only bounding never changes the attributes used by `element_ref`
fingerprints. Window titles and app names in paged output and summaries are
bounded too; query matching still uses the full AX value, independently of the
text returned to the model. use it when you need coordinates. `query`, `role`,
`interactive_only`, `max_depth`, and `limit` narrow the list. `press_element`,
`focus_element`, and `set_value` act on one
element, and `click` and `type_text` accept an `element_ref`, a `query`, or an
`identifier` instead of coordinates. An `element_ref` becomes stale, and the
action fails asking for a new `list_elements`, when its element disappears, or
its role, subrole, title, description, or identifier change; when the element
only moved in the window's Accessibility tree (siblings were inserted or
removed, like the row Calculator adds after a result), the same window is
searched for elements with its role and fingerprint, and a single match in a
complete search is used: the result says that the `element_ref` was relocated
and carries the new one in `element`. No match, several matches, or an
incomplete search leave the reference stale, and it is never relocated into
another window or app. An `element_ref` also works for
elements served by another process than the app of their window (web content in
Safari, the Open and Save panels), and does not accept `title` or
`window_index`. When a `query` search stops early (node or time budget, too
many matches) or skips nodes that did not respond, it acts only on a single
exact match. `identifier` matches the AXIdentifier exactly and case-sensitively
(`list_elements` shows it with `include_details=true`): it filters
`list_elements`, selects the element of the other actions alone or together
with `query` and `role`, and acts on a single match even when the search
stopped early. `scroll`, `drag`, and `move_mouse` do not accept `element_ref`,
`query`, or `identifier`. Input actions report where they landed: `click` and `scroll` the
element under the pointer, `drag` the element under its destination,
`type_text` and `press_key` the app and the element with the keyboard focus;
`type_text` and `press_key` stop, sending nothing more, when the keyboard focus
moves to another app. The focus is checked before the first character, every 20
characters, before every line break or tab, and before every repetition of
`press_key`; this needs Accessibility, and an Accessibility error counts as a
lost focus. A `click` by `element_ref` or `query` is refused when another
element or window covers the center of the element (the check is repeated up to
three times, 100 ms apart), and when Accessibility cannot move the keyboard
focus, `focus_element` and `type_text` fall back to a click only on text fields,
text areas, combo boxes, and search or secure fields. `set_value` re-reads the
value for up to half a second before it reports that it was not applied, and
then asks to re-read it with `list_elements` before using `focus_element` and
`type_text`; a write that times out is reported with a note, not as an error.
`list_windows` adds `subrole`, `is_main`, `is_focused`,
and `is_minimized` from Accessibility, marks the windows of the frontmost app
(`is_frontmost_app`), and its summary counts the windows that are not on
screen; `screenshot` and `zoom` report the app with the system focus in
`frontmost_app`.

`read_text` reads the texts of the same kind of window without requiring an
image-capable model. It visits every element, including static text, rather
than only interactive elements, including elements without a usable frame, and
filters by `query`, `role`, and
`identifier`. Each `texts[]` entry has `role` and `text`;
`include_details=true` adds `ref` and `frame`. The text is the element's value
when available, except that secure fields never expose their value, otherwise
the distinct title, description, and placeholder texts joined with ` | `.
Blank and consecutive duplicate texts are omitted, and each text is trimmed
and capped at 500 characters with a truncation note. `read_text` uses the same
`offset`, `limit`, `next_offset`, and response-size budget as the other lists,
and is allowed in a `batch`.

`screenshot` and `zoom` also accept `element_ref`, or `query`, `identifier`,
and `role`, to capture the selected element's frame instead of a window,
display, or manually specified region. The capture is clipped to its display,
`artifact.scope` is `element`, and the compact element is returned in
`element`. With `screenshot`, an omitted `scope` is inferred in this order:
element selectors, region coordinates, `display_index`, then window or app
selectors. With none of them, it captures the topmost visible layer-0 window
of at least 100x100 points outside the app hosting zen, or the display when no
such window exists. A note explains the choice; use `scope=display` to request
the whole screen explicitly.

`list_apps`, `list_windows`, `list_elements`, and `read_text` are paged so that a long list
does not overflow the model context (ZenCODE cuts a tool output at 12,000
characters). `limit` (1-200, default 100) caps the entries of a response and
`offset` (0-5000, default 0) skips the first ones. The entries of a response are
also cut at 8,000 characters of JSON (always keeping at least one), with a note
such as "Stopped at the response size budget after 12 entries; continue with
offset=12". When more entries remain, whether the cut came from `limit` or from
the size budget, the response carries `next_offset`: pass it as `offset`, with
the same other arguments, to read the next page; it is omitted when the list
ends. `count` is the number of entries returned. The order is stable, so the
pages of one list do not overlap, although a desktop that changes between calls
can still shift them. A `list_elements` visit that stops at the node or time
budget keeps its note about incomplete results and does not announce further
entries it never saw. `list_apps` lists only regular apps (those with a Dock
icon) by default, because daemons and helpers fill the context without helping:
`include_background=true` adds the accessory and prohibited ones, and `query` keeps
the apps whose name or `bundle_id` contains the text, ignoring case and
diacritics; `pid`, `bundle_id`, and `app_name` still select apps as before.

`batch` runs up to 20 steps in order in one call, for example the four
`press_element` steps of `7 × 8 =` on Calculator and a final `list_elements`.
Each step is an object with the same fields as a `macos.run` call and goes
through the same checks as a call of its own, including the protection of the
host app below. A step inherits `pid`, `bundle_id`, and `app_name` from the
batch when it has none of the three, and `window_id` and `title` when it has
none of `window_id`, `title`, `window_index`, and `element_ref`; nothing else is
inherited. Every step's action and batch safety policy are validated before the
first one runs, and a refused step fails the whole call naming its index. Each
step's own arguments are validated when it runs, so a runtime argument error
can leave earlier steps applied. Steps are limited to a closed list
of actions that never need operator approval and cannot hide a dangerous key
sequence, because consent is
decided from the top-level action: `batch`, `screenshot`, `zoom`,
`request_permissions`, `open`, `launch_app`, `terminate_app`, `activate_app`
with `launch_if_needed=true`, `press_key` (Return or a shortcut such as
Command-Q could submit a command or terminate an app), and `type_text` whose
text has a line break or
another control character than tab must be separate calls. `stop_on_error`
(default true) stops at the first failed step and marks the rest as skipped;
with false every step runs and the summary counts the failures. A failed step
never fails the call: `steps` reports each step's index, action, `ok`, summary
or error, note, and payloads (elements, windows, apps, element, focused
element, app, window, permissions, system information, clipboard text, count,
`next_offset`). A batch has a
60-second time budget: before each step, a step whose estimated duration
(typing, `wait`, `wait_for`, `activate_app`, `close_window`, pointer movement) does not fit in the time left
is skipped with the following ones, and a step estimated over 60 seconds is
refused. The steps share the 8,000-character budget of the lists: when they
exceed it, the lists of the earlier steps go first, then those of the last
step that ran, then elements become compact, and then the earlier steps keep
only their summary, error, and note, with a note that says what was reduced.

After `activate_app`, after opening a dialog, or after pressing a button, do not
guess a `wait` duration: `activate_app` waits by itself, and `wait_for` waits for
a condition. `activate_app` waits up to `timeout` (default 5 s, 0-30) until the
frontmost app is the activated one and, when the app has windows visible on
screen, until the first layer 0 window in the stacking order of CGWindowList is
its own, and returns its main or focused window in `window`. When the sources
still disagree at the end (for example the app-state probe says the app is active
but Accessibility names another app) it does not fail: its `note` explains the
discrepancy and `frontmost_app` names the app Accessibility reports, so check
with `list_windows` or a screenshot before acting; it fails only when the app
does not become active at all. The frontmost app is read in one place for
`system_info`, `list_windows`, `screenshot`, `zoom`, `activate_app`, `wait_for`,
and the default window of the window and element actions: the focused
application of Accessibility when it is granted, otherwise, or when that read
fails, `NSWorkspace`, which can be stale in the one-shot worker that runs the
tool. `wait_for` takes a `condition`: `app_active` (the app selected by `pid`,
`bundle_id`, or `app_name` is the frontmost app), `window_present` or
`window_absent` (a window selected by app and/or `window_id` and `title` exists,
on screen or not, or is gone; at least an app or a window selector is required),
and `element_present` or `element_absent` (an element selected by `element_ref`,
`query`, `identifier`, and/or `role` exists in the selected window, by default
the focused window of the frontmost app, or is gone; `interactive_only` and
`max_depth` apply). It polls every 0.25 s up to `timeout` seconds (0-30, default
5; 0 observes once) and returns a summary, `elapsed_ms`, and the app, window, or
element found (compact unless `include_details`). When time runs out it fails
with what it last saw, for example `window_present: no window matching title
'Save' of TextEdit after 5 s; frontmost app is Safari.`. An absence needs
evidence: `element_absent` keeps polling while the visit of the window is
incomplete (node or time budget, nodes that did not respond), and `window_absent`
by `title` keeps polling without Screen Recording, which hides the titles of
other apps' windows; the error says why. `wait_for` only reads the desktop, so it
is allowed in a `batch`, estimated at its `timeout` (default 5 s) against the
batch's time budget; an `activate_app` or `close_window` step is likewise
estimated at its own `timeout`.

`close_window` presses the close button of a window and reports success only
when the window is gone, within `timeout` seconds (0-30, default 5; 0 observes
once and does not wait). A press that the app does not answer before the
Accessibility timeout (1 s) is not an error: the app may be slow or opening a
dialog while it closes the window, so the check goes on, and a window that is
gone then succeeds with a `note` that says the press was not confirmed. Any other
Accessibility error fails as before. When the window is still open at the end,
the error says what it saw: a sheet on the window, a dialog of the app (another
window of the same app with subrole `AXDialog` or `AXSystemDialog`, with its
title when it has one), or nothing that explains it. If the press was not
confirmed it adds that the request may still be in progress. In every case it
points to `wait_for` with `condition=window_absent` (with the `window_id` when
known) or `list_windows` to check the real state before repeating `close_window`.

The app that hosts the zen session is the nearest ancestor of zen that is a
regular app (Terminal, iTerm, ZenApp, an editor running ACP); when no ancestor
is one (for example under tmux), it is the single running regular app whose
bundle identifier zen inherited in `__CFBundleIdentifier`. That identifier names
the terminal that started the tmux or screen server, which may not be the
terminal attached to the session now, so under tmux or screen the protection
can cover another terminal than the one you are typing in. `hosts_zen` marks it
in `list_apps`, `list_windows`, and `list_elements` (whose compact form drops
the per-element mark and says it in a note instead). `type_text`, `press_key`,
`press_element`, `focus_element`, `set_value`, `click` with an `element_ref` or
a `query`, and `close_window` on its windows refuse to act on it unless its
`pid`, its `bundle_id`, or its exact `app_name` selects it, so a model that has
lost track of its target does not type into the terminal that runs zen; a
partial `app_name` that matches the host is refused with a request for the
exact name. `click` at coordinates, `scroll`, and `drag` are not refused: they
add a note when they land, or the drag ends, on the host app. When the host
cannot be identified (for example over ssh), nothing is refused. With an
explicit app or window selector, `type_text` and `press_key` first activate the
selected app.

## Diagnostics

Run `zen --doctor` when setup, permissions, or provider configuration looks
wrong. It reports environment, configuration state, sensitive-file privacy, and
the diagnostic-log status without printing API keys, OAuth tokens, or Telegram
credentials. A missing setup is a warning, so the command remains convenient in
scripts and clean installations.

The check **API keys and sign-ins** says where the saved secrets are: in the
login keychain, in `settings.json.secrets`, or in plain text in `settings.json`,
with the reason why this system has no store for them. It fails when they cannot
be read. It also warns when a `settings.json.invalid` copy exists, which may
hold secrets. See [Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins).

The `Scheduled prompts` section reports on the tools behind
[scheduled prompts](#scheduled-prompts-crontab): it warns about a missing
`crontab` or `sendmail` and, on WSL, about the cron service. These are warnings
only; the exit code stays 0.

Local diagnostics are off by default and never use remote telemetry. Enable a
redacted system log explicitly when investigating an issue: in `zen --setup` ›
**Diagnostic logging**, choose the minimum level (**Off**, the default,
**Error**, **Warning**, **Info**, or **Debug**). It is saved as
`diagnosticLogLevel` in `settings.json` and needs no configured model.

`zen` and the macOS app apply the saved level, and the flag of the
[usage statistics](#usage-statistics), once at startup: a running process keeps
the values it started with, so a change reaches the processes started
afterwards. A host that embeds the runtime calls
`AgentRuntimeSettingsApplication.applyPersistedSettings()` itself (see
[embedding.md](embedding.md#process-settings)).

Diagnostics are emitted to the platform system log — Unified Logging on macOS
(subsystem `com.zencode.zen`, categories `diagnostics-*`) and syslog/journal on
Linux/WSL — from the chosen level up. They never write to stdout, stderr, or an
application-owned file, so ACP JSON-RPC output remains clean. `ZENCODE_LOG` and
`ZENCODE_LOG_FILE` are ignored, and `zen --doctor` warns while either is set.
Consult the platform system log for diagnostics. Tool calls are not written to
the system log: the terminal's `/tools logs` shows the in-memory history of the
current session's tool calls (see **Tool execution logs** below). See
[security.md](security.md) for the protection model.

## Usage Statistics

ZenCODE can keep local statistics of its model requests. The collection is
optional, off by default, and the statistics never leave the machine. Enable it
in `zen --setup` › **Usage statistics** (no configured model needed); the choice
is saved as `usageStatisticsEnabled` in `settings.json` and applied as described
under [Diagnostics](#diagnostics). Earlier versions of `zen` ignore the key, but
one that rewrites `settings.json` drops it, which turns the collection off.

**What is counted.** Every request to the agent's model whose stream completes
(API providers and the ChatGPT and Claude subscriptions, for the main agent and
sub-agents; not live voice) adds one request, its input,
cached input, and output tokens, and its total, first-token, and generation
times to the totals of its day, provider, and model. A completed stream counts
even if its round is then retried or the turn is cancelled, because those tokens
were consumed; one that breaks off, fails, or is stopped does not. No prompt or
answer is stored. Days are Gregorian, in the time zone of the system.

**Files.** `usage/usage-YYYY-MM.jsonl` under the support directory (`~/.zencode/`
or `ZENCODE_SUPPORT_DIRECTORY`), one append-only JSON Lines file per month,
created with owner-only permissions. Each request line is an increment, not a total:
`{"v":1,"day":…,"providerID":…,"provider":…,"model":…,"requests":…,
"inputTokens":…,"cachedInputTokens":…,"outputTokens":…,"requestSeconds":…,
"firstTokenSeconds":…,"generationSeconds":…}`. Readers sum the lines of a day,
provider id, and model id and ignore damaged ones, so several `zen` processes
can write the same file. The totals and the binding judgments (below) are held
in memory and written in the background at the end of every turn, at shutdown,
and by `/stats`; a failed write never interrupts a turn. **Export backup**
includes the folder, and **Clean usage statistics** in
[Data Management](#data-management-backup-exportimport) deletes old months.

**`/stats [today|week|month|all]`** shows a Markdown table with one row per date
(newest first), provider, and model: requests, input, cached, and output tokens,
total time, average time per request, and output tokens per second. Without an
argument it shows the last 7 days (`week`: today and the 6 days before); `today`
is the current day, `month` the current calendar month, and `all` everything
recorded. When the rows span more than one day, a **Totals** table sums them per
provider and model. It includes the turns just finished, runs while a prompt
runs, and with the collection off still shows what was stored, with a hint to
enable it. The first-token time is stored, not shown.

**`/stats bindings`** says whether the capability of a model binding is too high
or too low. Turning the collection on adds an instruction to the coordinator's
prompt, to judge each sub-agent on a binding when it closes it, and gives
`agent.close` the `accepted` and `complexity` arguments; with the collection off
neither is there. The coordinator passes `accepted` (the result was used as it
was), with or without a task, in or out of `/goal` and `/plan`. The complexity
of a judgment is the task's for a sub-agent on a task; only without a task is it
`complexity`, the one the binding was chosen by. A sub-agent is judged once: a
later judgment records nothing. Each one adds a line to the month file:
`{"accepted":…,"complexity":…,"day":…,"model":…,"profile":…,"v":1}`, with no task
text. One that cannot be written is logged and lost. Agents without a model
binding or without a completed turn count for nothing, as does a close without
`accepted`, which the coordinator omits for provider failures and cancellations.
For each binding of `agents.json` with a capability K, the last 20 judgments of
that profile and model give the advice:

| Advice | When |
| --- | --- |
| `lower to K-1` | At least 5 judgments of complexity K or less, a quarter or more of them rejected |
| `raise to K+1` | Otherwise, at least 5 judgments of complexity K or more, none rejected |
| `keep` | Otherwise, at least 5 judgments in one of those two groups |
| `not enough data (n/5)` | Fewer |

The groups follow the judged complexity, not the capability the binding had
then, so a raise that failed and was undone is not advised again while those
rejections are among the last 20. Nothing is changed for you: edit the
capability in `zen --setup`.

## Agent Profiles

Agent profiles live in `~/.zencode/agents.json` and are managed in setup. The
recommended profiles are `Developer`, `Builder`, `Planner`, `Reviewer`,
`Reporter`, `Tester`, and `Assistant`. Each defines a required `role` (`developer`,
`builder`, `generic`, `planner`, `reviewer`, `reporter`, or `tester`), tools, an
optional enforced `readOnly` core-tool
policy, skills, instructions, and model bindings. The role alone determines
the kind of agent: it decides the default agent and which profiles `/plan`,
`/review`, and `/feature` use, while the ID and the name carry no meaning. The
recommended profiles are the system profiles and have their role as ID
(`developer`, `planner`, …). An `agents.json` with a profile without `role` is
invalid and `zen --setup` offers to rewrite it. See
[agents.md](agents.md#profile-roles).

Existing manifests keep their instructions when ZenCODE updates the recommended
ones, and ZenCODE neither rewrites them nor warns at runtime. In `zen --setup`,
**Agents**, the agents menu marks a recommended profile whose instructions differ
from the recommended ones, and editing its instructions offers
`Use recommended instructions`: it shows the recommended text and asks
`Replace the current instructions with the recommended ones?` (default No).
Nothing is replaced without the confirmation: No keeps the current
instructions and Esc cancels the edit of the profile. See [agents.md](agents.md#updating-an-existing-profile).

Switch profiles in the TUI without restarting:

```text
/agents                 # menu: active agent and project profiles
/agents Builder         # by name
/agents 2               # by number
```

The `/agents` menu is a single multiple-selection list with `(x)` marks. The
active agent carries a ` *` and the cursor starts on it:

```text
> (x) Developer * - General software development; the default agent
  (x) Reviewer - /review delegates to it
  ( ) Pippo - /review delegates to it
```

- `Space` or `X` ticks or unticks the highlighted profile for the current
  project, `A` ticks all and `N` none.
- `Enter` saves the ticks and makes the highlighted profile the active agent.
  Confirming without moving the cursor keeps the current agent.
- `Esc` or `Q` cancels: nothing is saved and nothing changes.

The ticked profiles are the ones associated with the project, and they are the
only profiles the `sub-agents` tool can delegate to: the roster in the system
prompt lists just those and `agent.create` rejects any other profile. The
association is stored outside the repository in
`~/.zencode/projects/<project key>/agents.json`, keyed like the workspace
memory by the project name, so it follows a moved project folder (see
[Project key](#project-key)). A project with no saved
file sees only the system profiles (the recommended profiles, whose ID is their
role): only those are delegatable and the menu shows just those ticked; the
ticks apply from the first save. A saved selection is literal: an empty one
leaves no profile delegatable (the prompt then tells the model not to call
`agent.create`), and profiles created later are not added to it automatically.
Picking the active agent always offers every profile, regardless of the project
association. `/plan`, `/review`, and `/goal` delegate through the same tool:
`/plan` and `/review` use the profiles with the `planner` or `reviewer` role
that are visible to the project, letting the model choose when there are
several. When none is visible they always stop with an error, with or without a
saved selection (tick one with `/agents`). See
[agents.md](agents.md#project-agents).

Choosing a different agent resets the conversation so the new system prompt and
tools apply cleanly. If the selected profile has bindings, its default is used
when no model has been selected explicitly; `/models` always presents every
configured model and a manual selection overrides that default for the active
session. Changing only the project association keeps the conversation and
refreshes the roster in the system prompt in place.

Use `zen --setup` to inspect and configure the model bindings of every profile — see
[bindings.md](bindings.md) for how bindings, capability, and task complexity
drive delegation, and [agents.md](agents.md) for profile and sub-agent concepts.

## Terminal Prompt Editing

The live prompt supports cursor and word movement, history, multi-line drafts,
paste, command completion, and the shortcuts shown in its help row.

In the live terminal prompt, holding one of `a e i o u c n s y z` (or its
uppercase form) opens an inline picker for common accented variants. The original
letter stays in the draft while the hold is detected. Choose a numbered variant with
`1`–`8`, move the selection with `←`/`→` or `↑`/`↓`, confirm it with `Enter`, or
keep the original letter with `Esc`. While this picker is open, `Enter` chooses
the accent instead of sending the prompt and `Esc` dismisses the picker instead
of clearing the draft or stopping generation. Any other editing key dismisses
the picker and then performs its usual action.

This is a conservative fallback for terminal key streams that expose repeated
characters but no key-release event. It is enabled in every live terminal panel;
setup prompts and non-panel key reads are unchanged. ZenCODE does not change
operating-system keyboard preferences. Because timed manual repeats and automatic repeats
are indistinguishable, unusual typing rhythms can still produce a false positive,
and input or rendering delays can prevent a hold from being recognized. Repeated
letters may be briefly visible before detection is confirmed. If key repeat is
disabled, the stream contains too little information to open the picker. Network
latency in SSH or tmux sessions can also prevent the timing pattern from matching.

### Stopping a Turn

`Esc` while a turn runs stops the spoken answer, if any, and always asks before
it stops the turn. With no sub-agent of the session working, a card asks
**Stop the turn?**:

| Key | What stops |
| --- | --- |
| `S` | The turn |
| `C` (Cancel), `Esc`, or `Ctrl+D` | Nothing: the turn goes on |

When sub-agents of the session are working (queued or running), the card says
how many and asks what to stop:

| Key | What stops |
| --- | --- |
| `O` | Only the coordinator: the turn stops, the sub-agents and the background processes go on |
| `S` | The sub-agents too: the turn and every sub-agent of the session |
| `C` (Cancel), `Esc`, or `Ctrl+D` | Nothing: the turn goes on |

Any other key, `Enter` included, asks again. The turn goes on while the card is
open, and the draft stays as you left it. If sub-agents start working while the
first card is open, its `S` stops nothing and the second card asks. The answer
is only about that turn: if it ends first, the `S` of the second card still
stops the sub-agents, and a queued prompt starts after the answer and is never
stopped by it. A tool's consent request and this card are shown one at a time,
in the order they arrive.

The background processes the coordinator started go on, unless the turn came from
Telegram or runs in the line-by-line fallback: there they stop with `S`, on
either card.

## Terminal TUI Commands

Commands start with `/`:

**Help and navigation:**
- `/help` — show command help.
- `/models` — show every configured model and choose the model for the current session.
- `/subscriptions` — choose the account of the session model's subscription for the project; shown only with two or more accounts. See [Subscription Accounts](#subscription-accounts).
- `/think` — open a menu to select the thinking level of the current model.
- `/agents [list|<name>|<number>]` — open the agent menu: `Enter` switches the active agent, `Space`/`X` associates profiles with the current project (the only ones the sub-agents tool can delegate to); `list`, `<name>`, and `<number>` select directly. See [Agent Profiles](#agent-profiles).
- `/tools [all|none|tool-name|package-name|number]` — select exposed tool groups; `/tools logs` opens a viewer of the recent tool calls of the current session, kept in memory by the running process (see **Tool execution logs** below). A generated feature that a Builder sub-agent built for the session is shown ticked: see [builder.md](builder.md#autonomous-feature-development). The **Sessions** group lets the agent open and guide other sessions: see [Sessions in Other Tabs](#sessions-in-other-tabs).
- `/skills` — select or install prompt skills; `/skills uninstall` opens a multi-selection menu for removing app-installed skills.
- `/exit` — close the session. When it opened sessions that are still open, it asks whether to close them too (see [When you exit](#when-you-exit)).

**Sessions and memory:**
- `/sessions` — list and select saved sessions.
- `/sessions <name>` — save or overwrite a named snapshot.
- `/sessions save` — save the current session (derives a name from the first prompt if none is active).
- `/sessions compact` — force context compaction without saving.
- `/sessions new` — reset to a fresh, unsaved session. The agent, model, thinking level, tools, and skills of the current session are kept.
- `/sessions delete` — delete a saved snapshot.
- `/sessions restore [entry-id]` — restore in-place from a checkpoint, branching from that point; without an argument an interactive picker over the checkpoint entries opens.
- `/memory` — browse the project memory of the current agent in a panel: its entries in the graph of the working directory, active and archived, newest first. Where the agent's memory tools allow it, the panel also archives, restores, and deletes the entry shown. `/` searches the entries in the panel, and the macOS app's memory sidebar has a search field for them; both run the search of `memory.search` and list what it finds by relevance. The panel needs the interactive terminal layout; without it, `/memory` prints a read-only index instead. Every `/memory` line also runs while a prompt is generating, as `/artifacts` does: the bare command, `/memory context`, and a wrong argument, which answers with the usage. In the macOS app the bare `/memory` shows or hides the memory sidebar instead, also while a prompt is generating, and `/memory context` and any other argument run there too. See [Browsing Project Memory](#browsing-project-memory).
- `/memory context` — print the `<project-memory>` block that was sent to the model with the last prompt of the current session, as it was sent, followed by one line with its size in characters and an estimate of the tokens it takes (four characters per token: an estimate, not the model tokenizer's count); or say that the last prompt had none (also when the session has no prompt yet).
- `/memory verify` — a manual, read-only check of the active entries of the selected agent in the project's graph, against the checkout and against each other. It flags a cited path that is missing or a file changed since the entry, and lists pairs to consolidate or in possible conflict. Its hints are not verdicts, and nothing is changed. See [Verifying project memory](memory.md#verifying-project-memory-with-memory-verify).
- `/memory verify page <n>` — show six entries with missing or changed sources at a time, newest first. Pages start at 1. Each page rechecks the current graph.
- `/memory verify <id>` — the same check for one entry, with the entries to consolidate it with and those in possible conflict with it.

**Attachments:**
- `/attach` — open the terminal picker at the user's home directory to navigate and attach one or more image/video files to the next prompt. Press Space (or X) to tick or untick a file, `A` to tick every file of the folder and `N` to untick them; ticks are kept while you move between folders. Enter opens the folder (or `..`) under the cursor, or, on a file, attaches the ticked files; with nothing ticked, Enter on a file attaches that file. Press Esc or Q to cancel without changing pending attachments.
- `/attach <file> [file ...]` — attach image/video files from paths to the next prompt.
- `/attach list` / `/attach delete [all|number]`.

**Files and changes:**
- `/open [file-or-url]` — list and open referenced files/URLs, or open one directly.
- `/artifacts` — open the panel of the files changed in the current session; interactive terminal only, available even while a prompt is running, and it accepts no arguments. Like `/tools logs`, it opens at once on `Loading… please wait.` and reads the files in the background, since reading the turn in progress diffs every file it changed: only `Esc` and `q` act meanwhile, closing the panel and stopping the read, and with no changed file the panel closes and says so (`No file artifacts in the current session.`). It uses the panel and the keys of `/subagent`: the list shows one row per file and turn, from the oldest turn to the newest, the turn in progress last, and opens on the last row (the newest file), as the `/tools logs` list does, with aligned columns: the turn (`turn N`, followed by `in progress` for the turn in progress), the file's status, its `+`/`-` counts, and its path; a `●` before the turn marks a file whose diff you have not opened yet, until you open it (opening the panel, moving the focus, and the panel's updates do not count; closing and reopening the panel keeps it, a new row of the same file starts unread, and a new or loaded session starts over; nothing is saved), and the same rows are the `Artifacts N` badge of the composer, hidden at zero and never capped (see [Session File Artifacts](#session-file-artifacts) for what it counts during a turn); `↑`/`↓` choose, stopping at the first and last file, `Enter` opens the file, and `Esc` or `q` close. A file's detail shows a header (the file's status, path, and counts, its turn, and the artifact's explanation, if any), fixed at the top just below the top border, above its numbered diff (the changed lines with their context, as the artifacts are rendered; one line for a binary file or a file without a diff), which scrolls under it; it opens at the top, scrolls with `↑`/`↓`, `PgUp`/`PgDn`, `Home`/`End`, and `Esc` goes back to the list, on that file. `F` switches the diff from the changed lines with their context to the whole file with its changes highlighted, and back, drawing the other view from its first rows. The session keeps only the patch of a file, so `F` reads the file from disk at that moment: a file that changed after that turn shows as it is now, without highlights when the patch no longer fits it, and a file that is gone or binary keeps its diff. While the whole file is shown the header adds `whole file` after the turn, and the bottom border names the view `F` switches to (`F whole file` or `F changes`). The choice belongs to the panel: it holds from one file to the next while the panel is open, it is not saved, and an update of the file's artifact reads it from disk again. Like the `/subagent` detail the panel is modal, in the list and in a file's detail: it hides the bottom of the screen, shows its keys (and the unread shared-chat messages) in its bottom border, and takes every key, swallowing those it does not bind, so the draft stays as you left it until the panel closes. With a single changed file the detail opens directly, and `Esc` closes the panel there. The panel follows the new artifacts and the end of the turn, keeping the focused file and the scroll position; only one panel is open at a time, so `/subagent` replaces it, and it closes like the `/subagent` detail (a consent request writes `Artifacts panel closed: a tool asks for consent.`). Without the interactive layout it prints the artifacts of the finished turns, grouped by turn. See [Session File Artifacts](#session-file-artifacts).
- `/changes` — show the tracked file change summary; after an undo, only the part of the last turn that was not reverted.
- `/changes diff` — include patches.
- `/stats [today|week|month|all]` — show the requests, tokens, and times of the optional [usage statistics](#usage-statistics) by date, provider, and model; the last 7 days without an argument. Available even while a prompt is running.
- `/stats bindings` — say whether the capability of each model binding is too high or too low, from the sub-agent results the coordinator accepted or rejected (see [Usage Statistics](#usage-statistics)).
- `/undo` — revert the tracked file changes of the last turn that changed files, the part not reverted yet, at once and only while each file still holds exactly what that turn left: if one changed since, nothing is written. Three selective forms revert at once, under the same checks: `/undo file <path>` (the rest of the line is the path, spaces included) for the latest change of a tracked file, `/undo turn <n>` for a turn by the number `/artifacts` shows, and `/undo task <id>` for the changes a delegated task made. A file undo takes the file's latest change; a turn undo is refused while a later change still touches one of its files. A task undo reverts only the changes its delegated operations account for exactly, and is refused for a task ID that belongs to several task graphs or for a file another agent also changed; changes without operation evidence are left out and not touched, and a second notice after the result lists them. In the terminal, `/undo` is not available while a prompt runs, and Telegram does not run it. ACP answers the same forms. Limits: the undo is not a transaction (a failure stops it and keeps what was restored), a removed file is recreated with mode `0600` since its mode is not tracked, Git's index is never touched, and the history is in memory: the last 20 turns and about 32 MiB, with the newest turn always kept, and a new, loaded, or restored session starts it over.

**Voice:**
- `/voice on` / `/voice off` — start or stop voice for this interactive session. Live models listen and speak automatically. With other models, `/voice on` reads intermediate messages and final answers aloud locally without using the microphone (`say` on macOS, `espeak-ng` or `espeak` on Linux/WSL). While the `/subagent` detail of one sub-agent is open, it reads that sub-agent's new answers instead of the main chat's (see [voice.md](voice.md#commands)).
- `/voice pause` / `/voice resume` — suspend or resume voice; a bare `/voice` toggles between them. `Esc` stops the spoken answer. Available while a prompt runs. See [voice.md](voice.md#commands).
- `/live [on|off|pause|resume]` — talk with GPT-Live about this session on a ChatGPT subscription, while the session's model keeps working in the chat; [what you ask for by voice](live.md#requests-by-voice) goes to the session, and consents are still given in the terminal. macOS only, with the **GPT Live** feature. It turns `/voice` off. Available while a prompt runs. See [live.md](live.md).

**Scheduling:**
- `/cron` / `/cron list` — show the `MAILTO` recipient and the scheduled prompts, each with its number, schedule, agent, working directory, output kind (`text` or `JSONL`), and prompt. See [Scheduled Prompts (crontab)](#scheduled-prompts-crontab).
- `/cron add [-json] [-agent <name>] <schedule> [-f <path>] <prompt>` — schedule a prompt for the working directory of the session. With `-agent <name>`, the job runs with that agent profile; without it, with the default developer of the project (normally `Developer`), whatever agent is selected in the session. With `-f <path>`, the prompt is read from that absolute file at every run, and the prompt may be omitted (see [Schedules](#schedules)). By default the mail holds the final answer text; with the `-json` option right after `add`, the job runs with `--jsonl` and the mail holds the JSONL records of the run (see [Results and mail](#results-and-mail)). The schedule is five numeric cron fields — minute 0-59, hour 0-23, day-of-month 1-31, month 1-12, and day-of-week 0-7 (0 and 7 = Sunday), each `*`, `*/step`, or a list of `n`, `a-b`, and `a-b/step` — with no month or day names, or one of `@reboot`, `@yearly`, `@annually`, `@monthly`, `@weekly`, `@daily`, `@midnight`, `@hourly`. The prompt must fit on one line. So must the working directory of the session and, when set, `ZENCODE_SUPPORT_DIRECTORY`: a folder whose name holds a line break is refused. `zen` must be installed in `/usr/local/bin` or another directory of the `PATH` of the ZenCODE crontab block; otherwise the command is refused and nothing is written (see [The `zen` that cron runs](#the-zen-that-cron-runs)).
- `/cron remove <n>` — remove scheduled prompt `<n>`; the entries after it are renumbered.
- `/cron run <n>` — run scheduled prompt `<n>` now, the way cron runs it, in the background, and show the result in the terminal instead of mailing it.
- `/cron mailto [address|none|default]` — without an argument, show the address that receives scheduled-prompt results; with one, set it. `none` sends no mail; `default` removes the override and uses the local mailbox of the crontab owner.

**Task graph:**
- `/tasks [status|list]` — show the session task graph. A badge in the header gives the graph's state and the completion percentage of the whole graph (`[ACTIVE · 28%]`), and one after the title of each task its own (`[40%]`), in the color of its status. Only a completed task counts 100. The total is the mean of the tasks that are not cancelled.
- `/tasks show <id>` — show one task with dependencies and attempts.
- `/tasks retry <id>` — return a failed/blocked task to `pending`.
- `/tasks cancel <id> [reason]` — cancel task and active worker.
- `/tasks clear` — remove all task graphs for the logical session.
- `/subagent [name|id]` — open the detail of a sub-agent in progress; interactive terminal only, available even while a prompt is running. With an argument it opens the sub-agent in progress whose id or name matches, ignoring case; without one it opens the only sub-agent in progress, or lists the sub-agents in progress in the same panel to choose with `↑`/`↓` and `Enter`, stopping at the first and last agent (each entry shows the agent's name and, below it, its agent, task and attempt, and model, plus its id when another agent has the same name); with none in progress it reports an error. The detail is a modal panel that takes the whole screen, with a frame of its own, and only one is open at a time: opening another replaces it. While it is open the shared-chat dock, the input panel, and the status bar are hidden, and they come back, as they were, when it closes. The bottom border of its frame shows on the left the keys of the mode (for example `↑↓ PgUp PgDn Home End scroll · Esc close`), preceded by `Chat: N new` while shared-chat messages are unread (it follows them live and goes at zero), and on the right the range shown (`rows a–b/n`); when the width is short the range wins and the keys are shortened, `Esc` last, then dropped, then the unread count. Its header is the agent's block from `👥 Sub-Agents` (status, name, badges, id, agent, task and attempt, model and tokens, error), fixed at the top just below the top border while the content scrolls; under it is the sub-agent's transcript, rendered as the main chat renders its own (prompts in their band, with the rule between turns, reasoning, Markdown responses opened by `💬`, tool calls with their compact lines and detail), ending, while the agent is in progress and runs no tool, with what it is writing: its reasoning in progress as a thinking block (the whole reasoning of the current phase) and, below it, the response in progress opened by `💬`, both growing as the text arrives until the transcript has them, else `🤔 thinking…`. `↑`/`↓` scroll one line, `PgUp`/`PgDn` one page, `Home`/`End` to the start or end, and `Esc` goes back to the list of the sub-agents in progress, on that agent, when the detail was opened from it (the keys in the bottom border say `Esc back`; the list is shown as it was opened, without updating it, and the agent is followed again only when you open it), or closes the panel when the detail opened directly, for the agent named in the command or the only one in progress; in the list `Esc` and `q` close it. The panel takes every key, in the list and in an agent's detail alike, and the keys it does not bind do nothing (`q` and `Enter` in the detail, text, a paste, `Tab`, `Ctrl+Y`, and `Ctrl+G` included): you cannot type, complete, or send while it is open, and the draft comes back as you left it when it closes. The generation, the shared chat, and the queued prompts go on, the main transcript output produced meanwhile is shown when it closes, the shared-chat messages that arrive meanwhile stay unread, and `Esc` there does not stop the generation. A menu or a line prompt (a tool's question, for example) closes it first. It updates live, up to about 30 times a second, and at once when the agent's state changes, following the bottom until you scroll up (`End` follows again). Once the agent ends, its last reading stays visible; if no reading ever succeeded, it shows `The transcript of this sub-agent is not available.`. The detail is transient: nothing of it is saved. A tool consent request closes it with `Sub-agent detail closed: a tool asks for consent.` and takes the input.

**Agentic workflow:**
- `/plan <goal>` — delegate planning to a sub-agent using a profile with the `planner` role (the built-in `Planner` by default). It may ask numbered clarification blocks over multiple turns; normal replies continue that runtime-only discussion with the same Planner, while a new goal closes and replaces it. The same command family is routed by the linked Telegram chat and ACP. See [planner.md](planner.md).
- `/plan save` — save the latest complete version of the plan in the conversation (the active plan, a later revision of it, or a plan an agent wrote) as a reusable unapproved draft in the current project's plan library. A revision replaces the saved copy; a different plan is saved beside it. The plans of a sequence are all saved, in one atomic write and in sequence order. Replies that are not a complete plan are not applied, and `/plan save` says so.
- `/plan load` — when no plan is active, load the first saved project plan that is not completed (the oldest save among the unfinished drafts) into the current context as unapproved and pending. Use `/plan clear` first to replace an active plan; loading never resumes old execution attempts.
- `/plan status` — show plan progress from the graph state: the active plan and, when the Planner authored a sequence, the queued plans.
- `/plan approve` — activate the plan and start implementation. With queued plans it approves and implements only the active (first) plan.
- `/plan clear` — archive the graph and remove the active plan and any queued plans. Copies saved in the plan library are untouched.
- `/goal <goal>` — autonomously inspect the workspace and context to turn the request into a concrete objective with testable acceptance criteria, then work until completion or a genuine blocker, executing directly or delegating when useful. It creates an active persistent workflow graph up front and keeps the DAG even for entirely direct work; sub-agent tools are optional. A normal model `end_turn` does not stop the command while that graph remains open and its workflow is `running`: ZenCODE automatically continues coordinating, executing directly or delegating, retrying, and validating until the graph is completed, the user explicitly cancels it, or the coordinator records `awaiting_user` (a material ambiguity) or `blocked` (a genuine unresolved blocker) through structured `tasks.update` workflow control. The text only explains the pause; no `Workflow question` heading is required. Paused workflows do not auto-retry. Your next message resumes the same graph. The original goal and workflow state are retained separately from tasks in the checkpoint and reinserted on continuation/resume, including workflows paused before task creation or after the last currently defined task completes. Completing tasks does not close `/goal`: after verifying the entire objective, the coordinator explicitly finalizes with `tasks.update`, `graphID`, the current `expectedRevision`, and `workflow: {state: "completed"}`. Legacy checkpoints remain readable with an explicit unavailable-objective fallback; only metadata-free legacy graphs retain the old heading protocol until adopted. It refuses to start while an active `/plan` exists; finish that plan or use `/plan clear` first. The current agent executes or coordinates the work and validates results, retaining its normal tool grant; `/goal` does not implicitly enable delegation or mutation tools. No separate Planner sub-agent, routine objective-confirmation step, or approval step. Use `/tasks` to monitor progress.
- `/review [focus]` — delegate review to sub-agents using the profiles with the `reviewer` role (the built-in `Reviewer` by default). The Reviewers receive the session's tracked patches, bounded, and the files the focus names get that budget first. Completion shows a `<focus>` guide for the focus, which is never inserted. See [reviewer.md](reviewer.md).
- `/feature` — manage Swift feature packages (profiles with the `builder` role, such as `Builder`, only). The command stays with the Builder, but an agent whose session has `sub-agents` can also offer to have a missing tool built, or an existing tool of a generated feature changed, and, once you agree (or at once when you asked for it), delegate the work to a Builder sub-agent, and the generated feature it builds or changes is exposed to that session without `/feature` or `/tools` (a bundled or optional feature never is: it stays under `/tools`). See [builder.md](builder.md) and [Autonomous Feature Development](builder.md#autonomous-feature-development).

**`/plan` vs `/goal`:**

| | `/plan` | `/goal` |
|---|---|---|
| **Planning** | Delegated to a sub-agent using the configured Planner profile | Done autonomously by the current agent after inspecting the request, workspace, context, and project conventions |
| **Approval step** | Yes — `/plan approve` activates the graph | No — starts immediately and continues automatically while its graph is open |
| **Task implementation** | The current agent works freely: directly or by delegating, as it sees fit | Direct or delegated work is recorded in the persistent DAG; the normal tool grant is unchanged |
| **Sub-agent selection** | The model decides per task if and when to delegate | Optional; select a compatible profile when delegation is useful |
| **Role of current agent** | Implementer (can delegate when useful) | Implementer, coordinator, and final reviewer |
| **Monitor progress** | `/plan status` or `/tasks` | `/tasks` |

### Live Agent Chat

While sub-agents are active, the coordinator and the agent instances share a
live, transient chat room. From the terminal **or linked Telegram chat**, address
it with a leading mention: `@coordinator` to message the live coordinator, `@all`
to reach the coordinator and every active agent, or a readable `@agent-name`
handle (derived from each instance's display name) to message it directly.
An ACP editor sends the same mentions over [ACP v2](#acp-v2); over ACP v1, whose
editor sends a prompt only once the turn is over, they are ordinary text.
Autocomplete in the terminal lists every active agent by its readable handle;
routing always resolves back to the stable agent id behind the alias. Telegram
uses the same live-room routing for its linked session, including its native
replies to forwarded chat cards. The room's messages for the operator are
forwarded to the chat from the moment Telegram drives the session, whether the
link has a topic of its own or uses the route every session shares. Only new
messages are forwarded: the ones already in the room when the chat starts
receiving it are skipped, at the first `/telegram on`, at `/telegram on` after
`/telegram off` (what arrived while it was off does not come), after
`/sessions new` or the loading of a session, and when the chat gets its route
back; a reply to a card already forwarded still reaches its sender. The LLM
side uses the `agent.message` tool with
the same destinations (`direct`, `operator`, `coordinator`, `peers`, `all`);
`operator` addresses only the human terminal operator. Every message is
available in the terminal's transient `Chat` reader; it is not rendered as a
message box in the main transcript. A coordinator or delegated agent already
working receives the message as a user message after the results of its current
tool calls, replies immediately, and resumes its current work. If no further tool call
occurs, a synthetic coordinator turn or queued agent prompt is the fallback. A
direct turn started by the human operator normally replies with
`agent.message(to: "operator")`; if a provider instead completes with ordinary
final output, the runtime delivers that output to `operator` without involving
the coordinator or duplicating an explicit chat reply. The chat is in-memory and
never persisted; a session reset drops it. See the [Chat reader
states](#chat-reader-states) below and [agents.md](agents.md#messages).

The transcript and live activity of one sub-agent in progress open in the
terminal with `/subagent` (see [Terminal TUI Commands](#terminal-tui-commands)).

#### Chat reader states

The terminal opens the reader with `Ctrl+Y` (`Ctrl+O` also works where the
terminal does not intercept it). The reader is a status-bar panel, separate
from the scrolling conversation transcript:

- **Closed:** the `Chat` panel is invisible and consumes no reserved rows,
  whatever the messages it retains, and it leaves no trace in the input panel.
  The unread messages are the `Chat N` badge of the composer (see the badges
  below).
- **Opened with no messages:** the panel shows its `Chat · 0 messages` header;
  it does not create an empty body.
- **Opened with messages:** the panel shows the selected message with its
  position (`Chat · i/N`) in the header and the navigation hints in the
  footer. The unread count stays on the composer's `Chat N` badge.
- **Opened at the minimum heights:** when the screen leaves the reader no row,
  the `Chat · Ctrl+Y close` hint appears in the input panel's mode row without
  shrinking the transcript region below its minimum.

While a `/subagent` or `/artifacts` panel is open the reader is hidden in every
state, and comes back in the same state when the panel closes, unless a resize
meanwhile left an opened reader no room: that reader closes, as it does when
the resize happens on screen, and its unread messages are the `Chat N` badge
again; meanwhile the panel's bottom border shows `Chat: N new` for the unread
messages, and the messages that arrive stay unread, even for an opened reader.

Messages in every state remain out of the main transcript: the reader is the
only terminal rendering surface for these live chat entries.

The composer carries the unread counts as two badges. The top border of the
input panel ends, at its right, with a chip per counter, `Chat N` first and
`Artifacts N` after it, in the order of the macOS app's toolbar. Each badge
uses coloured text without a background fill: the shared-chat title colour
for Chat and the artifacts' accent orange for Artifacts. A badge is hidden at
zero; the Chat one reads `99+` past 99, the Artifacts one is never capped. The
`Chat` count is the number of messages not read yet, also while the reader is
closed, and it follows them as they arrive and as the reader consumes them; the
`Artifacts` count is the `/artifacts` rows not opened yet (see [Session File
Artifacts](#session-file-artifacts)). Both badges are drawn only with the
bottom layout on screen, and they are back, up to date, when a `/subagent` or
`/artifacts` panel closes. On a narrow terminal the border gives up the
Artifacts chip first, then the Chat one, keeping the frame whole; the labels
are never abbreviated.

### Saving and Loading Plans

`/plan save` stores a reusable copy for the current working directory of the
latest complete version of the plan in the conversation: the active plan, a full
revision of it written later in chat, or a plan an agent wrote. A revision keeps
the plan id and original goal and replaces the saved copy; a different plan is
saved beside it. Partial changes and comments are not applied, and `/plan save`
says so when they came after the saved version: ask for the full updated plan.
A version in the strict Planner format (`Specifiche concordate`, a numbered
`Implementation plan`, and a `Dependencies:` line on its own line for every
point) is saved with its structured tasks and dependencies; any other one is
saved as a text-only plan. The saved copy is reset to an unapproved draft with
pending task statuses. The saved plan becomes the active one, except while an
approved plan is not completed, which stays active.

The Planner may split work that is too large for one coherent plan into several
plans to be executed in sequence, each starting with its own
`Piano N/M: <title>` line. The first plan becomes the active, unapproved plan;
the following ones form a queue of plans saved with the session. `/plan save`
then saves every plan of the sequence, the active one and the queued ones, in
one atomic write and in sequence order, so their save times increase in that
order; a later reply with only some complete `Piano N/M` sections updates those
plans. Saving a plan that is already in the library again keeps its original
position. See [planner.md](planner.md#saving-and-loading-plans).

To hand a plan to another session, start a new session with `/sessions new` (or
use any session for the same working directory with no active plan), then run
`/plan load`. The command selects the first saved plan that is not completed
(the oldest save among the unfinished drafts), displays it, and adds a handoff
message to the model context. It refuses to replace an active plan, so run
`/plan clear` first when necessary. Loading does not restore the source
session, its active attempts, or its execution progress; review or revise the
draft, then run `/plan approve` to begin implementation.

A sequence continues through the library: with the plans saved in order,
successive sessions load plan 1, then, once plan 1 is completed and marked as
completed in the library, plan 2, and so on. The session never promotes the next
queued plan on its own, and `/plan approve` implements only the active plan.

Approval creates and activates the plan's task graph in the receiving session.
A plan saved with structured tasks keeps them. For a saved text-only plan with
no structured items, ZenCODE creates one stable implementation task rather than
guessing a task breakdown from prose.

**Optional integrations:**
- `/telegram` / `/telegram on` / `/telegram off` — remote control (requires setup and the interactive terminal: the line-by-line fallback, for example with standard error redirected, refuses `/telegram on`). Available even while a prompt is running.

`/telegram on` moves the chat to the linked Telegram chat, which drives the
session from then on: prompts, voice notes, `/plan`, `/goal`, `/review`,
replies to pending questions, and the permission replies `/allow`, `/always`,
and `/deny` come from the chat (tap them in the permission request), which
also answers `/start`, `/help`,
`/status`, `/changes`, `/diff`, and `/chat`, and opens the selection menus
`/sessions`, `/models`, `/think`, and `/agents` (inline buttons; like in the
terminal, they are refused while a response is generating); `/undo` stays in
the terminal. The
chat first receives the last six prompts and responses of the session as
context. Meanwhile the terminal shows `Session driven from Telegram. Type
/telegram off to take it back.` and runs only `/telegram`, `/telegram off`,
`/exit`, `/artifacts`, and `/memory` (any other line, and the access-mode
shortcut, is refused). `/artifacts` and `/memory` open their panels as always,
and with arguments they answer their usual notice or memory block. A question
the session had open in the terminal is asked again in
the chat, and the prompts already queued in the terminal wait, to run after
`/telegram off`. `/telegram off` takes the session back: the terminal renders
what it did not see under `Catch-up from Telegram:`, with the response still in
progress, before anything more of a turn still running from Telegram, which
goes on in the terminal (Esc stops it); `Telegram remote control stopped.`
follows the catch-up. An *Always* given in the chat is saved
like one given in the terminal. If the session guides others, the chat also
gets their notices and what only you decide there: see
[While Telegram drives your tab](#while-telegram-drives-your-tab).

During a turn driven from Telegram the chat receives, in order and with no
setting to turn on: each completed reasoning block, as one collapsed quotation
that starts with `💭` and the reasoning, shows only its first lines and expands
with a tap (cut at 3,900 characters), after the response
written before it; each response the agent wrote before a reasoning block or a
tool call, as a message of its own; the agent's tool calls, as lines of one
activity message edited in place, `⏳ <tool and target>`, which becomes `✅`, or
`❌` where the terminal shows ⚠️, followed by the call's elapsed time as the
terminal shows it (`✅ <tool and target> 1.25s`); the
task-graph card, edited in place and removed when the turn ends; and, while
sub-agents work, a `🤖 Sub-agent` message with their summary and one line per
agent, edited in place, followed by their partial (💬) and completed (✅)
responses as messages of their own, each sent once (not again in a later turn).
What the sub-agents already showed when Telegram began to drive the session, in
the terminal or in the editor, is not sent: the chat receives only the
responses and changes that come later. The turn ends with its outcome (the
final response, `Stopped.`, or the failure) and the file-change
summary. Responses arrive whole: one longer than a Telegram message arrives as
several messages, in order, split between paragraphs, list items, table rows
(each part of a table repeats its header), or lines of code, and a response
that would need more than four messages stops at the fourth, which ends with
`… Response truncated.`. A tool line carries no arguments or result, and the calls the
terminal does not show, such as `agent.message`, are left out. A new message in
the chat closes the activity message, so the next call opens a new one below
it; editing the task-graph card or the sub-agent message in place does not,
and a call's outcome is always written in the line where it started.

In ACP clients such as Xcode the same commands exist (`/telegram`, `/telegram
on`, `/telegram off`), answered at once. While Telegram drives the session the
editor's prompts are refused with `ZenCODE: this session is driven from
Telegram. Use /telegram off to take it back.` (`/exit`, `/artifacts`, and
`/memory` included: ACP has no command of its own with those names, so only
the terminal and the app still run them, and an `/exit` the editor sends is
refused instead of reaching the model as a prompt, which it is while the
editor drives the session), and the reply to `/telegram
off` carries the catch-up as text. Unlike the terminal, the editor cannot take
the session back in the middle of a turn from Telegram: cancel it from the
editor first (the chat sees `Stopped.`), or wait for it to end, then send
`/telegram off`, which catches up with it. The chat receives the same output
there as from the terminal, the task-graph card included (its last state
reaches the turn that ends, never the next one); the editor receives none of it
meanwhile. The link is not saved: after the
client loads the session again, send `/telegram on` again.

In the macOS app (`zen --ui`; see [app.md](app.md#telegram)) the same commands
exist (`/telegram`, `/telegram on`, `/telegram off`) once Telegram is set up,
and the chat runs and receives the same as for the terminal. The differences
from the terminal: `/telegram on` is refused while the session runs a line, a
turn included, instead of moving the turn to the chat; `/telegram off` shows
only `Telegram remote control stopped.`, with no `Catch-up from Telegram:`
block, as the app showed everything live; and while Telegram drives the
session it stays dormant, accepting only `/telegram`, `/telegram off`,
`/exit`, `/artifacts`, and `/memory`, and its Stop does not stop a turn the chat
runs. The link is not
saved: closing its session ends it.

To run a session that is driven from Telegram from the start, without a
terminal, use `zen --telegram`: see [Telegram Mode](#telegram-mode).

Telegram pairs exactly one global owner through a private chat. That owner may route
multiple terminal sessions through a default private route or distinct private
`message_thread_id` topics; every route retains lifecycle, generation, lease and
wire-fence checks, including authorization prompts, voice notes and attachments.
Groups, shared members and per-route ACLs are not supported. Persisted routing uses
`routingVersion: 2`. Schema-1, ownerless or incoherent configurations remain
inactive and require a new pairing.

Voice notes sent to the paired chat are transcribed on the machine — on macOS
with Apple speech recognition, on Linux with the voice-message files from
`zen --setup` > **Telegram remote control** plus `opusdec` or `ffmpeg` — and run
as ordinary prompts. That section is a menu on both platforms: **Remote control**
(Telegram on or off, the bot token, the pairing), **Voice messages** (**Enabled**
or **Disabled**, available only while Telegram is on) and, on Linux only,
**Download voice-message files** (about 516 MB, with no voice; it also downloads
again the files that are damaged, and first deletes the voices and files of
earlier versions that are no longer used). Esc leaves the section. Before the
menu, Linux shows an introduction and the state of the files
(`Voice-message files: installed`, `incomplete download` when at least one of
the three transcription files is there but they cannot transcribe yet, or
`not installed`), and macOS says that nothing is to be downloaded. Setup deletes
the files when it finishes with Voice messages disabled (Telegram off
included). See [voice.md](voice.md#telegram-voice-messages).

**Tool execution logs:** the interactive terminal keeps the recent tool calls of
each session in memory, for `/tools logs`. Every direct tool call adds one
secret-redacted entry: the time, the tool and call ID, the arguments (sensitive
keys and credential-shaped values redacted; arguments that take more than
4,096 bytes once encoded are kept as a string cut at 4,096 characters), agent
ID/name, whether a sub-agent ran it, the model, the session and working
directory, the status, the duration, and the summary. A failed call also keeps
the redacted description of its error (its output without leading and trailing
whitespace, or its summary when the output is empty, up to 8,192 characters),
and a call that threw keeps the typed metadata of the error (type, domain,
code, descriptions, and underlying errors, four levels deep and four wide at
most). The limits of the texts count characters, not bytes. Nothing of the
output of a call that succeeded is kept. A delegated agent runs in a private
session of its own (`<agent id>_session`), so its calls are kept under the root
session that owns it, even after it ended.

The history lives only in the running process: it is never written to disk or
to the system log, and it is gone when `zen` exits. It lasts as long as the
process, also across model, agent, and working-directory changes, and it keeps
the latest 100 calls of each session and the 32 sessions written most recently.
Only the interactive terminal records: headless runs (`-p`, `-f`), Telegram mode
(`--telegram`), ACP, the macOS app, and a host app that embeds the Chat API keep
no history, since none of them has `/tools logs`. Tool calls are not written to the platform
system log (Unified Logging, syslog, or the systemd journal).

`/tools logs` shows the history of the current session in a terminal panel,
from oldest to newest, with focus on the newest call at the bottom. It starts
no graphical viewer and reads only memory, so the panel opens at once. The
panel is scoped to the session it opens from: it lists the session's own calls
and those of its sub-agents (whether or not they have
ended), never the calls of another session, nor a global history. The root
prevails: a call whose root session is another session is never shown, even if
it ran in this session. A session without calls gets the message "no tool
execution logs found for this session yet."
The list has one line per call: a small status dot, one column wide (dim green
when the call completed, dim red for any other outcome), the time, the tool,
the call's main parameter (the compact target the chat shows for it, such as
the path or the command), and the duration; the status itself stays in the
call's detail. `↑`/`↓` choose a call and stop at the first and the last one,
`Enter` opens its detail (the time and the source of the entry, then the entry
as the history redacted it, as JSON wrapped to the panel), `↑`/`↓`, `PgUp`,
`PgDn`, `Home`, and `End` scroll the detail, `Esc` goes back to the list, and
`Esc` or `q` closes it; when only one call exists, its detail opens directly.
Like `/subagent` and `/artifacts`, the panel is modal and hides the input panel
while it is open, and it runs while a prompt is generating: the turn goes on and
its output is held until the panel closes. It reads the keys through the
interactive input loop only, so it never contends for standard input. The panel
shows the calls recorded when it opened; run `/tools logs` again to read the
history again.

Without the interactive layout (the input is not a terminal, or the screen fell
back to append-only output) `/tools logs` prints a bounded snapshot on standard
error and waits for no input: the latest 20 calls of the session, newest first,
each with its first six detail lines, every line cut at 160 columns, and a
count of the older calls left out. A session without calls is reported as a
message in the terminal.

The macOS app does not offer `/tools logs`: it answers that the command is not
available in the app, since its window already shows each tool call with its
status, duration, and error.

**Interactive shortcuts:**
- `Ctrl+G` — toggle default/full access mode (temporary, never persisted).
- `Esc` — while a turn runs, ask to stop it (see [Stopping a Turn](#stopping-a-turn)).

**Prompt editing shortcuts:**

These bindings follow the Emacs/readline conventions, so they work on every terminal, including laptop keyboards without `Home`/`End` keys. Terminals never receive `Command` shortcuts, so the macOS `Cmd+←`/`Cmd+→` motions are not available.

| Motion | Keys |
| --- | --- |
| Character left/right | `←`/`→`, `Ctrl+B`/`Ctrl+F` |
| Word left/right | `Alt+←`/`Alt+→`, `Ctrl+←`/`Ctrl+→` |
| Line start/end | `Ctrl+A`/`Ctrl+E`, `Home`/`End` |
| Draft start/end | `Alt+<`/`Alt+>`, `Ctrl+Home`/`Ctrl+End` |
| Previous/next line or history entry | `↑`/`↓`, `Ctrl+P`/`Ctrl+N` |
| Delete word before/after | `Ctrl+W` / `Ctrl+Delete` |
| Clear before/after cursor | `Ctrl+U`/`Ctrl+K` |
| Clear the whole draft | `Alt+Backspace` (macOS `Option+Delete`) |
| Newline without sending | `Shift+Enter` |

On macOS, Terminal.app sends `Option+←/→` as word motions out of the box; in iTerm2 set *Settings → Profiles → Keys → Left Option key → Esc+*. `Ctrl+←/→` is captured by macOS Mission Control unless that system shortcut is disabled. `Ctrl+A`/`Ctrl+E` and `Alt+<`/`Alt+>` need no terminal configuration.

Terminal.app sends `Shift+Enter` as `Esc` followed by `Enter`, which zen always reads as a newline; terminals that send `Option` as `Meta` produce the same sequence for `Option+Enter`, so there it inserts a newline too.

In a local macOS session, when a plain `Enter` or `Backspace` arrives, or the character a layout types for `Option+<`/`Option+>` (`¯`/`˘` on U.S., `≤`/`≥` on Italian, German and French), zen reads the `Shift` and `Option` state from macOS, so `Shift+Enter`, `Option+Delete` and `Option+<`/`Option+>` work without configuration also in terminals that cannot encode them, such as Terminal.app, including inside tmux. Over SSH and on Linux they need a terminal that reports the modifier.

Full access bypasses every approval prompt: `local.exec`, the destructive tools, and the requests of feature tools such as `macos.run`. A feature's preflight still runs and can refuse a call. The commands of `local.exec` then run without the [sandbox](#command-sandbox). Full access does not expose disabled tools or bypass OS permissions. The status bar shows a red dot while active.

`local.exec` asks only for a command that is to run without the [sandbox](#command-sandbox). The authorization filters shell noise so that only significant commands are part of the request. Comments, decorative `echo`/`printf` (without output redirections), harmless built-ins (`true`, `false`, `cd`, `pwd`, …), wrappers (`command`, plain `env`, …), and control-flow keywords are stripped or skipped. Nested commands inside shell `-c` payloads, `$(...)`/backtick command substitutions, process substitutions `<(...)`/`>(...)`/`=(...)`, function bodies, and unquoted heredoc bodies are recursively inventoried, while quoted heredoc bodies are treated as literal. Introspection-only forms (`command -v`) are not authorized as executions.

What can make an approved executable run something else is part of what you approve. An environment assignment before the command counts (`GIT_PAGER=cat git log` asks for `GIT_PAGER=cat git`, which `git` alone does not cover), except for the ones that only change language, time zone, colors, or terminal size (`LC_ALL`, `TZ`, `NO_COLOR`, `CI`, …). So do the options `-c`, `--config-env`, and `--exec-path` of `git`. The name of an executable is compared ignoring letter case, the rest exactly. A plain shell variable (`x=1; cmd $x`) does not count, unless it is one that programs or the shell obey, such as `PATH`, `IFS`, `HOME`, `EDITOR`, `GIT_*`, or `LD_*`.

When ZenCODE cannot tell every command that would run, it does not guess: the request is for the exact command, and so is its **Always**. This is the case for an executable or an assignment that is not a fixed text (`$BIN --version`, `PATH=$x:$PATH git status`), arithmetic on a variable or a command's output (`ls $((n+1))`, `echo "$(( $(wc -l < file) + 1 ))"`), the other options of `env` (`-i`, `-u`, `-S`, …), and constructs that shells read differently or that are nested too deeply. It is also the case when a redirection writes a file, in any part of the command (`ls | sort > names.txt`, `echo x >> ~/.zshrc`): the shell writes it, not an executable you approved. `/dev/null`, `/dev/stdout`, `/dev/stderr`, descriptors (`2>&1`), and redirections that only read do not count. The request then reads `always · this exact request, across sessions`; its executables are still in bold when they are all known, as in `DIR=$(mktemp -d) swift test`, and nothing is when they are not. A shell `-c` with a payload that is not a fixed text asks for the shell too. An interpreter you approved (`sh`, `python3`, `find`, `xargs`, …) can still run anything. A `local.exec` tool call asks at most once, with the full command; all its executables take part in the check.

**Always** is saved in `permissions.json` and is not asked again: it holds in
every session, folder, and channel (terminal, macOS app, and Telegram), for
sub-agents, and in runs without an operator, such as headless and scheduled ones.
For `local.exec` it covers each parsed executable identity independently:
arguments, order, and combinations can change, but every executable in the new
request must be approved. For every other request, and for a shell command whose
executables cannot all be told or that writes a file with a redirection, it
covers that exact operation of that tool. The
folder does not count, so a command that names no absolute path, such as `git
restore --worktree -- .`, is approved in every project. Use **Run once** when you
do not want that. To withdraw an approval, remove it from `permissions.json`.

In an ACP editor, such as Xcode, the editor decides: `permissions.json` is neither
read nor changed, and every call that needs consent is sent to the editor, which
answers from its own list or asks you. A command of `local.exec` that runs in the
[sandbox](#command-sandbox) needs none, so it is not sent. An "always" the editor
sends back to ZenCODE holds for that session only. While Telegram drives the
session, the requests are asked in the chat and the file counts again.

The tools that change files (`local.write`, `local.append`, `local.replace`,
`local.edit`, `local.multiEdit`, `local.applyPatch`, `local.mkdir`, `local.move`,
and `local.delete`) ask for consent only when a path escapes the session's
workspace, the folders the session is already authorized to modify: its working
directory and, in an ACP session, the additional directories its client added
(see [Additional Workspace Roots](#additional-workspace-roots)). They ask for an
absolute path outside all of them (`/tmp` included), a relative path that climbs
out with `..`, a path that reaches outside through a symlink, or one of those
folders itself. Moving a file into the workspace asks too, since it takes it away
from where it was. Inside the working directory or an additional root they run
without a prompt. A relative path is always taken from the working directory. The
prompt shows the operation and the absolute paths, such as `write /etc/hosts` or
`move /data/a.txt /work/a.txt`, never the content. The ZenCODE support directory
(`~/.zencode`) is never part of a workspace that contains it, such as your home
folder. The one exception is `features/`, for an agent that may create features
(the Builder). Without an operator, such as in a scheduled prompt, these calls are
refused unless you approved them with **Always** before.

No local tool can read, search, change, move, or delete `settings.json`,
`settings.json.secrets`, and `permissions.json` in the support directory, nor the
copies and temporary files ZenCODE makes of them, whatever path leads there: they
hold your configuration, your secrets, and your approvals. This is not a consent,
so neither **Always** nor Full access lifts it; searches skip those files. It does
not cover `local.exec`, feature tools, or MCP servers. A command of `local.exec`
in the [sandbox](#command-sandbox) can read those files but not write them; an
approved command runs without the sandbox, and can do both.

In the result of every tool, ZenCODE replaces the saved API keys, sign-ins, and
bot token, and the keys and tokens it takes from the environment, with
`[redacted by ZenCODE]`. This filter is not a protection: a command written to
hide a value, for example one that prints it in another encoding or in parts,
gets around it (see [security.md](security.md#secrets-in-tool-results)).

A feature tool asks for the consent its feature requires. A tool that declares a
preflight is asked before every call, and the answer names the operation to
approve, hands a shell command to the `local.exec` rules above, or needs
nothing; a preflight that fails stops the call. The `git.*` tools only read and
never ask. `macos.run` asks only for actions that can run code or
end processes, or that press Return: `open` of anything other than a plain http/https URL (local
files, `file:` URLs, other schemes, or an app given by path), `launch_app` and
`activate_app` from an app path, every `terminate_app`, `type_text` whose
text contains a line break (Return would submit it to a focused shell, with
whatever was typed there before) or another control character than tab (a
terminal may take it as a key that submits or edits the line), and `press_key` with a key that submits the line (Return, Enter, and the
keypad's Enter with any modifier, and Control with M, J, or O). The request
shows the text or the key, not the line already typed: an **Always** given to
`press_key return` therefore submits any line from then on. Pasting is not
checked: text with a line break pasted into a shell that runs it asks nothing. The prompt shows the equivalent command, for example
`open /path/run.command`, `open -a /tmp/Tool.app https://example.com`, or
`terminate_app --force --pid 4242 # loginwindow` (a pid is shown with its
process name). Screenshots, the element actions (`list_elements`,
`press_element`, `focus_element`, `set_value`), other input, window actions, and
plain web URLs run without a prompt. A `batch` cannot contain the actions and
shapes that ask for consent, since the prompt looks only at the top-level
action; they must be separate calls. The refusal to send input to the app that
hosts zen is not a consent request: the tool applies it, so Full access does not
lift it.

A feature installed by an earlier version of ZenCODE cannot answer a preflight.
Until you update it with `zen --setup`, every call of `macos.run`, of the
`desktop.run` of a former desktop package, or of the `git.push` and
`git.restore` that `git-tools` had then, asks for consent,
showing the tool name and its arguments, and a `start` of `macos.screen` asks you
to update the feature. ZenCODE also asks that way for a tool of a feature whose
tool list it cannot read, or that does not list its tools within its call timeout
(60 seconds by default); the request then suggests to try again or to check the
feature. The arguments are always shown whole.

Delegated sub-agents ask for the same approvals as the coordinator. Their requests are routed on a runtime-minted delegation identity (the agent instance plus the operator session that owns its delegation tree) instead of the turn that spawned them, because delegated work keeps running after that turn returns. The prompt names the requesting agent, and a request whose root session is unknown to the runner is refused without asking. Full access bypasses these requests exactly as it does the coordinator's.

## Scheduled Prompts (crontab)

`/cron` runs prompts at set times, even when no ZenCODE session is open. Each
scheduled prompt is an entry in the crontab of the system user who runs
ZenCODE: when the entry is due, cron starts a headless `zen -p` or `zen -f`
turn, and its output is mailed (see [Results and mail](#results-and-mail));
with the `-json` option the turn also gets `--jsonl`, and the mail holds the
JSONL records of the run. There is no daemon,
no installed launchd agent or systemd unit, and no lock against overlapping
runs: cron starts each entry when it is due, so if one run is still going when
the next one is due, the next run starts anyway, as with any cron job. On macOS
`zen` moves each run into your login session, so you must be logged in to the
Mac (see [The run in your session](#the-run-in-your-session-macos)).

`/cron` is a command of the interactive terminal and of the macOS app (see
[app.md](app.md#scheduled-prompts)), which run it the same way on the same
crontab; its subcommands are listed under
[Terminal TUI Commands](#terminal-tui-commands). These are the only surfaces:
Telegram and ACP do not offer it, there is no `zen` subcommand for scheduling,
and the model has no tool to create or change scheduled prompts.

### Quick start

```text
/cron add 0 9 * * 1-5 Summarize the open pull requests
/cron add -agent Assistant 30 7 * * 1-5 Prepare my daily briefing
/cron add -json @daily Summarize the open pull requests
/cron add @daily -f /Users/me/prompts/report.md
/cron list
/cron run 1
/cron mailto me@example.com
/cron remove 1
```

`/cron add` needs `crontab` and a `zen` that cron can find, normally the one
that `Scripts/install.sh` and `Scripts/install-linux.sh` install in
`/usr/local/bin` (see [The `zen` that cron runs](#the-zen-that-cron-runs)).
Results arrive by mail: through `sendmail`, or through
Mail.app on macOS when `/cron mailto` holds an email address (see
[Results and mail](#results-and-mail)). `zen --doctor` reports a missing
`crontab` or `sendmail`.

`/cron add` replies with the line it wrote, the working directory the job runs
in (always the one of the session where you typed the command), and the `zen`
that cron will run:

```text
Scheduled prompt #1 added:
  0 9 * * 1-5 zen --working-directory '/Users/me/Projects/app' -p 'Summarize the open pull requests'
  dir: /Users/me/Projects/app (working directory of this session)
  zen: /usr/local/bin/zen (PATH=/usr/local/bin:/usr/bin:/bin)
```

On macOS, when that `zen` is signed ad hoc, the reply ends with a warning: after
every update macOS asks again for the privacy permissions and for the tokens in
the Keychain (see [Code Signing on macOS](#code-signing-on-macos)).

`/cron list`, or `/cron` alone, shows the mail recipient and one numbered row
per scheduled prompt, including whether it mails the answer text (`output: text`)
or the JSONL records (`output: JSONL`). An entry that reads its prompt from a
file shows `file: <path>` after the output kind; `prompt: …` appears only when
the entry has a prompt:

```text
Scheduled prompts — MAILTO: not set (cron default: local mailbox of the crontab owner)
  1. 0 9 * * 1-5 · agent: default · dir: /Users/me/Projects/app · output: text · prompt: Summarize the open pull requests
Results are mailed by cron; set the recipient with /cron mailto <address>.
```

`/cron run <n>` and `/cron remove <n>` take the number shown by `/cron list`.
The number is the position of the entry in the crontab, so after a removal the
following entries move up by one: list again before using a number. Entries are
never edited in place; to change one, run `/cron remove` and then `/cron add`.

Subcommands and the `none` and `default` keywords are case-insensitive; the
options `-json`, `-agent`, and `-f` are exact and case-sensitive, so `-JSON`,
`JSON`, and `json` are not the `-json` option. Completion continues after the
subcommand: `/cron add ` offers the schedule aliases, example schedules,
`-json`, and `-agent`, and the other slots (agent name, cron fields, prompt,
`<n>`, `mailto`) show a one-line guide that is never inserted.

### Schedules

In `/cron add [-json] [-agent <name>] <schedule> [-f <path>] <prompt>`, an
optional leading `-json` option selects JSONL output (see
[Results and mail](#results-and-mail)); only the word right after `add` is the
option, so `/cron add @daily -json report` schedules a text job whose prompt is
`-json report`. Then `-agent` followed by a name selects the agent profile of
the job (see [What a scheduled run does](#what-a-scheduled-run-does)). Then a
first word that starts with `@` is the whole schedule; otherwise the first five
words are the schedule. The rest of the line is the prompt. If it starts with
`-f`, the next word, or the quoted text, is the path of a prompt file, and what
follows is the optional prompt.

`-agent` is recognized only right after `add`, or right after `-json`, and only
in lower case. `--agent` is the flag of the `zen` command line, not an option of
`/cron add`: typed after `add`, it is schedule or prompt text. The name is
quoted like the path of `-f`: wrap it in single or double quotes to include
spaces. After `-agent`, completion shows an `<agent>` guide and then completes
the schedule.

`-f` is recognized only as the first word right after the schedule, and only in
lower case. The path must be absolute, starting with `/`. Wrap it in single
(`'…'`) or double (`"…"`) quotes to include spaces; there are no escapes
inside the quotes. With a prompt, the prompt is the instruction and the file is
the context, as with `zen -p … -f …`; without one, the file is the whole
prompt. After the schedule, completion offers `-f` next to the `<prompt>` guide;
after `-f`, it shows a `<path>` guide and then an optional `<prompt>` guide.

| Alias | Runs |
| --- | --- |
| `@hourly` | every hour, at minute 0 |
| `@daily`, `@midnight` | every day at midnight |
| `@weekly` | every Sunday at midnight |
| `@monthly` | on the 1st of each month at midnight |
| `@yearly`, `@annually` | every 1 January at midnight |
| `@reboot` | when cron starts, normally at system startup |

Aliases are case-insensitive. The five fields are, in order:

| Field | Values |
| --- | --- |
| minute | 0-59 |
| hour | 0-23 |
| day of month | 1-31 |
| month | 1-12 |
| day of week | 0-7 (0 and 7 = Sunday) |

Each field is `*`, `*/<step>`, or a comma-separated list of `<n>`, `<a>-<b>`,
and `<a>-<b>/<step>`. Only numbers are accepted: month and day names such as
`jan` or `mon` are rejected, and so are extensions such as `L`, `W`, `?`, and
`#`. A step needs `*` or a range: write `*/10` or `5-59/10`, not `5/10`.

| Schedule | Runs |
| --- | --- |
| `0 9 * * 1-5` | weekdays at 09:00 |
| `*/15 * * * *` | every 15 minutes |
| `30 18 * * *` | every day at 18:30 |
| `0 8-18/2 * * 1-5` | every two hours from 08:00 to 18:00 on weekdays |
| `0 7 1,15 * *` | at 07:00 on the 1st and the 15th of each month |

Cron reads these times in the time zone of the system.

The prompt is trimmed and must fit on one line; without `-f`, it must also not
be empty. Quotes and `%` are allowed, because ZenCODE quotes and escapes the
prompt for cron. With `-f`, the file must exist and be readable, be UTF-8 text,
and not be empty; its path must not contain a line break. With `-agent`, the
name must match the ID or the name of an existing agent profile, ignoring case
and diacritics as `zen --agent` does; otherwise `/cron add` is refused with the
list of available agents. The schedule, the prompt, the file, and the agent are
checked before the crontab is read, so a rejected `/cron add` changes nothing.

### What a scheduled run does

Each entry runs ZenCODE in headless mode:

```text
[ZENCODE_SUPPORT_DIRECTORY='<value>' ]zen [--agent '<name>'] --working-directory '<TUI session working directory>' [--jsonl] [-f '<path>'] [-p '<prompt>']
```

cron finds `zen` on the `PATH=` line of the ZenCODE block (see
[The `zen` that cron runs](#the-zen-that-cron-runs)). Lines written by earlier
versions can differ (see
[Entries written by earlier versions](#entries-written-by-earlier-versions)).

At least one of `-f` and `-p` is present, and `-f` comes first when both are.
`--jsonl` is present for entries added with `-json` and for entries written by
earlier versions of ZenCODE, which always used it. The file of an `-f` entry is
read again each time the entry runs, so later edits apply to the next runs; its
content is never copied into the crontab. If the file is missing or invalid when
a run starts, that run fails, and its error is mailed as described in
[Results and mail](#results-and-mail).

`--agent` is present in the line only for entries added with `-agent`, with the
name as you typed it. An entry without `-agent` is listed as `agent: default`
and runs with the default developer of its working directory's project
(normally `Developer`), as `zen -p` does; the agent selected in
the session where you type `/cron add` is never used.

`/cron add` takes two things from the session where you type it:

- the working directory of the session;
- `ZENCODE_SUPPORT_DIRECTORY`, only when it is set in the environment of that
  session.

Nothing else carries over. Each run is a new headless turn without the
conversation, and the choices made with `/agents`, `/models`, `/tools`, or
`/skills` do not apply: the model and skills come from the agent profile when
the entry runs, so later changes to the profile also change later runs. If the
profile is renamed or deleted, every run fails with an error; remove the entry
and add it again with an existing profile.

Arguments use single-quote shell quoting, and each `%` is escaped as `\%`,
because cron turns an unescaped `%` in a command into a newline.

The non-interactive policy of `zen -p` and `zen -f` applies unchanged. A tool
that would ask for approval is denied, except for approvals already saved with
"always allow"; a command of `local.exec` that is not approved does not ask, and
runs in the [sandbox](#command-sandbox). With `-json`, a denied tool appears in the output as a
`tool.completed` record with status `permissionDenied`. In both modes the agent
continues without it.

### The crontab block

The crontab is the only source of truth: no file is added under `~/.zencode`.
ZenCODE reads and replaces the whole crontab with the standard `crontab -l` and
`crontab -` commands, and runs `crontab -r` when nothing is left. It owns one
block delimited by `# >>> ZenCODE cron >>>` and `# <<< ZenCODE cron <<<`. The
block starts with a `PATH=` line and, when set, a `MAILTO=` line. Each
scheduled prompt is two lines after them: a marker line,
`# zencode-cron id=<UUID> created=<ISO8601 UTC>`, followed by the cron line.

```text
# >>> ZenCODE cron >>>
PATH=/usr/local/bin:/usr/bin:/bin
MAILTO=me@example.com
# zencode-cron id=3F2C9A7E-5B1D-4C8E-9A61-0D2E7B4F8C15 created=2026-10-25T07:30:00Z
30 7 * * 1-5 zen --agent 'Assistant' --working-directory '/Users/me/Projects/app' -p 'Summarize the open issues and unread mail'
@daily zen --working-directory '/Users/me/Projects/app' --jsonl -p 'Summarize the open pull requests'
# <<< ZenCODE cron <<<
```

Lines outside the block stay byte-identical and in their original order.
`/cron add`, `/cron remove`, and `/cron mailto` write the block at the end of
the crontab, after a blank line; lines found after it, for example after a
manual edit, are moved above it. Variable
assignments that come before the block, such as `SHELL=` or your own
`MAILTO=`, also apply to ZenCODE entries, except `PATH`, which the block sets,
and `MAILTO` once the block has its own.

The crontab can also be edited by hand:

- An entry is a marker line followed by a cron line. When that cron line runs
  a command that ZenCODE did not write, `/cron list` shows it as
  `command: …`, and it can still be run and removed. A line edited to run
  `zen` by a quoted absolute path, such as `'/opt/zen/bin/zen'`, is still read
  as a ZenCODE entry.
- Any other line inside the block is listed as `(unrecognized)`. It has a
  number and can be removed, but not run.
- A begin marker without its end marker, or a second block, makes every `/cron`
  command stop with `The ZenCODE block in your crontab is malformed` before it
  writes anything. Fix the crontab with `crontab -e`, keeping one pair of
  markers.
- A crontab that is not valid UTF-8 is never rewritten; convert it to UTF-8
  with `crontab -e` first.

<a id="zencron-the-host-that-cron-runs"></a>
<a id="build-zencron-from-setup"></a>

### The run in your session (macOS)

cron runs its jobs outside your login session. There the login keychain, which
holds your API keys and sign-ins, is locked, and macOS cannot ask for a privacy
permission. So when cron starts a `zen` that nobody types in, it asks launchd to
start it again in your session, and waits for it. Nothing changes for cron: the
run has the same arguments, environment, working directory, and standard
streams, and `zen` ends with the same exit status or signal. It forwards
`SIGTERM`, `SIGINT`, `SIGHUP`, and `SIGQUIT`. The launchd job is removed when
the run ends.

- **Which runs move.** A run that cron started, also through a script of yours:
  a headless prompt (`-p` or `-f`), `--telegram`, `--acp`, or the chat without a
  terminal, which reads a pipe or a file. A run from a terminal, SSH, launchd,
  or `/cron run` stays where it is, and so does the chat in a terminal.
- **You must be logged in to the Mac.** Between the start of the Mac and your
  login, and after you log out, there is no session, and the run fails with
  `Log in to the Mac: what cron starts needs your session. This run did not
  start.` cron mails that line itself, not through Mail.app. With `--jsonl` it
  is an `error` record of category `runtime`, with the same message (see
  [jsonl.md](jsonl.md)). An `@reboot` entry, such as `@reboot zen --telegram`,
  normally runs before you log in, so it fails.
- **The crontab of root does not work:** root has no login session.
- **Privacy permissions** of a scheduled prompt (Documents, Desktop, Downloads,
  Calendar, Reminders, Contacts, and so on) are asked for `zen`, also for the
  features it starts. macOS records them for the path of `zen`, and keeps them
  across updates while `zen` is signed with the local certificate (see
  [Code Signing on macOS](#code-signing-on-macos)).
- **Full Disk Access,** when you need it, goes to `zen` (`/usr/local/bin/zen`),
  not to `/usr/sbin/cron`.

### Entries written by earlier versions

Lines that start with a bare `zen` work as they are. Some earlier versions wrote
lines that run ZenCRON, a small program that `zen --setup` built, which then
started `zen`. It is not used any more.

- The first `/cron` command that reads the crontab, in the terminal or in the
  macOS app, and `zen --setup` convert the lines of the ZenCODE block that run
  ZenCRON. Only the program of the line changes, and the block stays where it
  is. ZenCODE says, for example,
  `Converted 1 scheduled prompt: cron now starts zen itself, and ZenCRON is no
  longer needed.` On macOS it adds that macOS asks for the privacy permissions
  once more, for `zen`.
- Until a line is converted, it keeps working as long as ZenCRON is there.
- A line that you edited, and every line outside the block, is left as it is:
  change it with `crontab -e`. When the crontab cannot be written, ZenCODE says
  so and leaves the lines as they are.
- `bin/ZenCRON` and `zencron/` stay in the support directory until you delete
  them with **Clean support directory** (see
  [Data Management](#data-management-backup-exportimport)), which keeps them
  while a line of your crontab names ZenCRON.

### The `zen` that cron runs

cron looks for `zen` on the `PATH` of the job: the `PATH=` line of the
ZenCODE block. Cron gives its jobs only `PATH=/usr/bin:/bin`, which does not
include `/usr/local/bin`, where `Scripts/install.sh` and
`Scripts/install-linux.sh` install `zen` by default. So the block starts with
`PATH=/usr/local/bin:/usr/bin:/bin`. `/cron` writes the block as the last part
of the crontab and cron applies a variable assignment only to the lines after
it, so this `PATH` affects the ZenCODE entries and nothing else. The commands
that the agent runs during a scheduled prompt see `/usr/local/bin` in their
`PATH` as well.

`zen` must therefore be installed in `/usr/local/bin` or in another directory of
the block's `PATH`. `/cron add` looks for the first executable `zen` in the
absolute directories of that line and, when there is none, refuses to schedule
and writes nothing to the crontab. When it succeeds, its confirmation names it,
for example `zen: /usr/local/bin/zen (PATH=/usr/local/bin:/usr/bin:/bin)`.

The `PATH=` line can be edited by hand, for example to add `/opt/homebrew/bin` or
the directory where you keep a private build; use absolute directories, because
cron does not expand `~` or `$HOME`. ZenCODE keeps a customized `PATH=` line when
it rewrites the block, and `/cron add` and `/cron run` use it. A block without a
`PATH=` line, such as one written by hand, gets the default line the next time
ZenCODE writes the crontab; until then the job has the `PATH` of cron, which
does not include `/usr/local/bin`. Entries that run `zen` by an absolute path keep
working. A block with no entry and no `MAILTO=` line, for example after the last
entry is removed, is deleted whole, customized `PATH=` included.

### Results and mail

Cron mails what each run prints, through the system `sendmail`, in the body of
the mail; cron itself never attaches files. On macOS, `zen` can deliver the mail
through Mail.app instead, and then it attaches the answer as a Markdown file
(see [Delivery through Mail.app (macOS)](#delivery-through-mailapp-macos)). By
default (`/cron add <schedule> <prompt>`) standard output holds only the final
answer text, which is the mail body. When
the run fails, `zen` writes `ZenCODE: <message>` and a troubleshooting hint to
standard error and exits with status 1, and cron mails that too.

With the `-json` option (`/cron add -json <schedule> <prompt>`), standard output
holds the [JSONL records](jsonl.md) of the run: `run.started`, the tool
records, the final answer in `message.completed`, and `run.completed`, or an
`error` record when the run fails. They land in the mail body as they are. In
JSONL mode `zen` writes nothing to standard error, so standard error only
carries messages from the shell, for example when it cannot find `zen`. Entries
written earlier, with `--jsonl` in their line, keep their JSONL output.

Cron sends a mail whenever a run prints anything, which is every run in
practice, unless mail is disabled.

By default the mail goes to the local Unix mailbox of the crontab owner, which
you read with the `mail` command. On macOS this works without configuration,
because Postfix starts on demand.

`/cron mailto` without an argument shows the recipient. `/cron mailto <address>`
writes `MAILTO=<address>` in the ZenCODE block, right after its `PATH=` line, so
it applies only to ZenCODE entries. The address must be one word without spaces
or double quotes; ZenCODE does not check it further. `/cron mailto none` writes
`MAILTO=""`, and cron sends no mail. `/cron mailto default` removes the
`MAILTO` line and restores the local mailbox, or the `MAILTO=` set earlier in
your crontab.

To send mail through `sendmail` to an external address such as a Gmail account,
the system MTA must relay through an SMTP server. Configure Postfix with
`relayhost` and SASL credentials in `/etc/postfix/main.cf`; ZenCODE does not
configure this. On Linux, install an MTA that provides `sendmail`, such as
postfix, exim, or msmtp; otherwise cron's output is discarded.

#### Delivery through Mail.app (macOS)

Many networks block outbound port 25, so a message that cron hands to the local
`sendmail` never leaves the Mac. On macOS, when `zen` runs headless with
standard output not connected to a terminal and `MAILTO` holds an address with
`@` (which is how cron starts a job of the ZenCODE block after
`/cron mailto <address>`), `zen` does not leave the mail to cron. It captures
what it would have printed and sends it as one message from the default account
of Mail.app, under the sender name `ZenCODE`, through the mail service that the
feature catalog declares: the `macos.mail` tool of `macos-tools`, which must be
installed (`zen --install-features macos-tools`) and enabled (`/tools`). The
name needs both an updated `zen` and an updated `macos-tools`
(`zen --setup` > **Features**, Update installed); an earlier `macos-tools` sends
under the name of the account. Mail keeps its own sender when it does not accept
the name. Then `zen`
prints nothing, so cron sends no second message. The exit status stays that of
the run. Without `MAILTO`, with a bare user name, or after `/cron mailto none`,
nothing changes and cron handles the output as described above.

The subject is `ZenCODE cron: <label> – <yyyy-MM-dd>`, or
`ZenCODE cron failed: <label> – <yyyy-MM-dd>` when the run failed. The label is
the name of the prompt file or, without one, the inline prompt on one line,
shortened to 60 characters with `…`; with no label, `: <label>` is left out.

For a text job, the body is the final answer converted from Markdown to plain
text, because Mail.app driven by a script sends only plain text:

- Headings lose their `#` and stand on a line of their own. Bold, italic,
  strikethrough, and inline code lose their symbols.
- Lists use `•` (nested levels are indented and use `◦`) and `1.`; task items
  show `[x]` and `[ ]`.
- Links become `text (url)`, or only the URL when both are the same. Images
  become `alt (url)`.
- Code blocks are indented by four spaces, without the backticks.
- Quotes start with `│ ` instead of `>`, which mail clients hide as quoted
  text.
- Horizontal rules become a line of `─`.
- Every row of a table becomes a block of `Header: value` lines.

The answer, as written, is attached as `<name>-<yyyy-MM-dd>.md`, where `<name>`
is the prompt file name without its extension or, without one, the inline
prompt; for example `report-2026-10-28.md`. There is no attachment when the
answer is empty. The file is written to the `zencode-cron-mail` folder of the
per-user temporary directory, and a later delivery removes it once it is at
least one hour old.

If the attachment cannot be written, or Mail.app cannot send the message with
it, `zen` sends the message again without the attachment, ending with the line
`ZenCODE: the Markdown file could not be attached: <reason>`. Only if that send
fails too does the fallback below apply.

If Mail.app cannot send the message at all, for example because `macos-tools`
is not installed or enabled, `zen` prints exactly what it would have
printed without Mail.app, with the Markdown of the answer as written, plus one
line on standard error:
`ZenCODE: mail delivery to <address> failed: <reason>`. When `macos-tools` is
not installed or enabled, the reason is ``no installed and enabled feature can
send mail (install or enable the macOS feature with `zen --setup`)``. Cron then
mails that output through its own `sendmail`, which on many networks does not
leave the Mac.

`-json` jobs are not converted and have no attachment: the body holds the
JSONL records as they are. Error messages on standard error are mailed as they
are. `/cron run` never uses this delivery, because its minimal environment has
no `MAILTO`, so its result stays in the chat. Runs from a terminal are not
mailed either. On Linux there is no delivery through Mail.app: the mail always
goes through cron's `sendmail`.

### Running an entry now

`/cron run <n>` runs entry `<n>` at once, the way cron would: with `/bin/sh -c`,
a minimal environment (`HOME`, `LOGNAME`, `USER`, `SHELL=/bin/sh`, and `PATH`),
the working directory set to `HOME`, and empty stdin. `PATH` is the one of the
ZenCODE block (`/usr/local/bin:/usr/bin:/bin` unless you edited it), so the
shell finds `zen` exactly as under cron. Other variable assignments elsewhere in
the crontab are not applied. The run happens in the background, so the TUI stays
responsive. At most one `/cron run` can be in progress per session; a second request is
refused until the first one finishes.

Unlike cron, `/cron run` sends no mail: ZenCODE reads the output itself and
keeps up to 1 MiB of standard output and 64 KiB of standard error. It refuses
an `(unrecognized)` line; an entry with a command that ZenCODE did not write
runs as written.

When the run ends, the terminal shows a report:

```text
Scheduled prompt #1 finished in 12.3s with exit status 0.
Result:
Two pull requests are open; both pass CI.
```

The first line gives the duration and the exit status: `0` for success, `1`
when the run failed, `127` when the shell found no `zen`, and 128 plus the
signal number when a signal stopped it. Then comes the result. For a text entry
it is the text that the run printed on standard output, trimmed, or
`No output on stdout.` when there is none. For a JSONL entry, and for an entry
with a command that ZenCODE did not write, it is the text of the last
`message.completed` record; without one, `Error (<category>): <message>` from
the last `error` record, or `No JSONL result on stdout.`. The last 20 lines of
standard error follow, when there are any. Use it to check that the shell finds
`zen` and that the working directory and the approvals work with the environment
of cron. On macOS it runs in the session you are in, so it does not test the move
into your session or the privacy permissions of `zen`.
The report is shown only in the terminal (in the macOS app, in the window that
started the run); it is not forwarded to Telegram.

Leaving the chat with `/exit` or the end of input stops a run in
progress: ZenCODE sends it SIGTERM, then SIGKILL after 3 seconds, and prints no
report. In the macOS app, quitting the app does the same.

### Platform notes

- macOS and Linux are fully supported.
- On macOS, a scheduled prompt runs in your login session, and its privacy
  permissions are asked for `zen` (see
  [The run in your session](#the-run-in-your-session-macos)). macOS protects
  Documents, Desktop, and Downloads. When the working directory, or a prompt
  file added with `-f`, is in one of them, macOS asks once to allow `zen`, or
  you can grant Full Disk Access to `zen` in System Settings > Privacy &
  Security > Full Disk Access.
- On Linux cron runs `zen` directly. With systemd 256 or later it reads the saved
  keys from `settings.json.secrets`, without a desktop session. Right after the
  computer starts, systemd may not answer yet: `zen` waits up to 10 seconds, and
  then the run fails.
- WSL does not start the cron service by itself. Start it with
  `sudo service cron start`, or enable systemd in `/etc/wsl.conf`.

Run `zen --doctor` to check the system tools. Its `Scheduled prompts` section
reports a missing `crontab`, looked for in `/usr/bin` and `/bin`, or a missing
`sendmail`, looked for in `/usr/sbin` and `/usr/lib`; `/cron` uses the same
locations and does not search `PATH`. On WSL it always reminds you to start
the cron service. These are warnings only; the exit code stays 0. See
[Diagnostics](#diagnostics). The doctor does not check that `zen` is on the
block's `PATH`, which `/cron add` does, nor Full Disk Access on macOS.

### Errors and fixes

| Message | Cause and fix |
| --- | --- |
| `crontab is not installed; see zen --doctor` | No executable `crontab` in `/usr/bin` or `/bin`. Install cron. |
| `crontab failed with exit status …` | `crontab` refused the operation; the rest of the message is its error. A common cause is a user who is not allowed to use cron (`cron.allow`, `cron.deny`). |
| `The ZenCODE block in your crontab is malformed: …` | The block has no end marker, or there are two blocks. Fix it with `crontab -e`. |
| ``cron runs `zen` with PATH=…, but no executable zen was found there. …`` | Install `zen` in `/usr/local/bin`, or add its directory to the block's `PATH=` line. Nothing was written. |
| `Log in to the Mac: what cron starts needs your session. This run did not start.` | macOS: cron started the run while you had no login session. Log in to the Mac; the next run works. With `--jsonl` the `error` record has the same message. |
| `The run that cron started could not start in your session: <reason>.` | macOS: launchd did not start `zen` in your session. The reason says why. |
| `The run that cron started was interrupted in your session, and nothing says how it ended.` | macOS: the run was stopped in your session without reporting an exit status. |
| `… scheduled prompt … ZenCRON, because the crontab could not be changed: …` | The lines of an earlier version could not be converted; the rest of the message is the error of `crontab`. |
| `zen: command not found`, or a similar message of the shell | cron mails it, with exit status 127: no `zen` was found on the `PATH=` line of the block. Install `zen` there or fix the line. |
| `The API keys and sign-ins … cannot be read …`, or `… cannot be used …` | See [Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins). |
| `Invalid cron schedule (<field>): …` | See [Schedules](#schedules). Nothing was written. |
| `The prompt cannot be scheduled: …` | The prompt is empty or has a line break. Nothing was written. |
| `Invalid MAILTO value '…'. …` | The address has a space or a double quote. To disable mail, use `/cron mailto none`, as the message says. |
| `No scheduled prompt #<n>. Use /cron list.` | No entry has that number. |
| `Scheduled prompt #<n> is not a recognized ZenCODE entry.` | `/cron run` on an `(unrecognized)` line. |
| `A /cron run is already in progress (#<n>). Wait for its report.` | Only one `/cron run` at a time per session. |
| `Usage: /cron …` | Unknown subcommand, or a missing or extra argument. |

When a scheduled prompt seems never to run, or its mail never arrives:

- run it with `/cron run <n>` and read the report;
- read the local mailbox with `mail`, and check with `/cron mailto` that mail
  is not disabled;
- on Linux, check that an MTA provides `sendmail`; without one, cron discards
  the output;
- on WSL, check that the cron service is running;
- on macOS, check that you were logged in to the Mac at that time;
- on macOS, a working directory in Documents, Desktop, or Downloads needs the
  permission for `zen`: allow it when macOS asks, or grant Full Disk Access to
  `/usr/local/bin/zen`;
- on macOS, permission prompts that come back after every update mean that `zen`
  is signed ad hoc (see [Code Signing on macOS](#code-signing-on-macos)).

## Tool Selection

Core tool groups are filesystem, shell, text, search, memory, and sub-agents; Git, generated Swift features, and installed optional feature packages such as XcodeTools on macOS or FigmaTools come in addition. Use `/tools` to select per session. ACP clients pass enabled tools directly. The interactive terminal chat also has the core group **Sessions**, off unless the agent has it or you select it: see [Sessions in Other Tabs](#sessions-in-other-tabs).

When the model asks for several tools in one response, they run in the order it asked for them, one after the other. Consecutive calls to core tools that only read run at the same time: the read-only Files tools (`local.pwd`, `local.ls`, `local.read`, `local.multiRead`, `local.inspect`), the Search and Text tools, `memory.read`, `memory.search`, `memory.get`, `skills.list`, `skills.read`, `todo.read`, `tasks.list`, and `tasks.get`. Every other tool, including shell commands, file edits, Git, feature and MCP tools, waits for the call before it. The calls are shown and recorded in the order the model asked for them either way.

### Search tools moved into the core

`search.glob`, `search.grep`, and `search.locate` were the optional
`search-tools` feature package. They are now core tools of `zen`: their names
and arguments are unchanged, they run inside `zen` like the `files` and `text`
tools, they work on macOS and Linux, and they need no installation. `/tools`
lists them as the **Search** group, whose key is `search`, and the recommended
Developer, Builder, Reviewer, Reporter, and Planner profiles select it. They
only read, so a `readOnly` profile such as Reviewer or Planner keeps them.

What this means for an existing setup:

- **Profiles and selections keep working.** `feature:search-tools` and
  `search-tools` are still accepted as aliases of `search` in `agents.json`, in
  tool selections, and in saved sessions. Nothing is rewritten when `zen`
  starts: the key becomes `search` the next time ZenCODE saves your profiles.
- **An installed copy is ignored.** A package installed in
  `~/.zencode/features/search-tools/` (or under `ZENCODE_SUPPORT_DIRECTORY`) is
  neither loaded nor listed. ZenCODE does not delete it; remove the folder
  yourself when you no longer want it.
- **It can no longer be installed.** `zen --install-features search-tools` now
  fails with `Unknown optional Swift feature: search-tools.`: the package is no
  longer in the optional-feature catalog, so the picker does not offer it.
- **`search.` is a reserved core prefix**, like `local.` and `text.`: an MCP
  bridge feature cannot use it as its `toolPrefix`.

No persisted file format changes.

### Local file editing

`local.edit`, `local.multiEdit`, and `local.replace` accept only the canonical `old`/`new` payload fields; the legacy aliases `oldString`, `old_string`, `newString`, and `new_string` are not supported. Empty or ambiguous matches are rejected, existing line endings are preserved, and `local.multiEdit` applies its edits atomically. Successful `local.edit` and `local.multiEdit` responses are compact confirmations containing only the path and replacement/edit count; they do not return post-edit context or diffs.

## Command Sandbox

A command of `local.exec`, also a background job, runs either in a sandbox of the
operating system or without it:

1. A command that is already approved runs without the sandbox: one that an
   **Always** covers, one that you approve at the request, and every command in
   Full access.
2. A command that is not approved runs in the sandbox, and nobody is asked.
3. With `unsandboxed: true` the model asks to run a command without the sandbox.
   Unless it is already approved, you get the usual request (on Telegram and in
   ACP v2 its title ends with `outside the sandbox`). If you refuse, nothing
   runs.
4. When the sandbox is off or cannot be used, a command that is not approved asks
   for consent, and runs without the sandbox.

An **Always** covers a command with and without `unsandboxed`, and a remembered
rejection counts as not approved. With nobody to answer, as in `zen -p` and
scheduled prompts, a command that is not approved runs in the sandbox, and is
refused with `unsandboxed`. When a command fails in the sandbox, ZenCODE tells
the model that it can ask with `unsandboxed`.

The sandbox is on unless `settings.json` has `"commandSandboxEnabled": false`,
read at every command; setup and the command line have no option for it. The
[diagnostic log](#diagnostics), if you turned it on, says why a command could
not be sandboxed.

Only `local.exec` and its background jobs can be confined. Feature tools (such
as `git.*`, `swift.*`, and `macos.*`), local MCP servers, and `zen` or the app
itself always run outside the sandbox. So `swift.test` and `swift.run` run the
code of the project unconfined.

### Writes and network

A command in the sandbox reads what your user can read. It writes only:

- the workspace: the working directory of the session and, in an ACP session,
  the [additional roots](#additional-workspace-roots) its client added (the
  `workingDirectory` argument of a call adds nothing);
- the Git directory that a worktree or a subfolder of a repository uses outside
  of the workspace;
- the temporary directories (`/tmp`, `/var/tmp`, `TMPDIR`, those of your user on
  macOS, and `/dev/shm` on Linux);
- the caches of the build tools in your home: `.cache`, `.cargo/git`,
  `.cargo/registry`, `.npm/_cacache`, `.npm/_logs`, and `.npm/_npx`; on macOS
  also `Library/Caches`, `Library/Developer/CoreSimulator`,
  `Library/Developer/XCPGDevices`, `Library/Developer/XCTestDevices`, and
  `Library/Developer/Xcode/DerivedData`;
- the terminal, where it can print but not type, and devices such as
  `/dev/null`.

The support directory (`~/.zencode`, or `ZENCODE_SUPPORT_DIRECTORY`) is not
writable, except for a workspace inside it, such as a `--worktree` worktree.

A command in the sandbox has no network, only the Unix sockets that have a path
and, on Linux, a loopback of its own. So `git fetch`, `npm install`, and the
download of Swift dependencies fail there: such commands have to run without the
sandbox, like those that write elsewhere, such as `brew install` and
`git config --global`.

### macOS

macOS uses Seatbelt: `zen`, or the app, starts itself again with the internal
`--sandboxed-command` entry, which confines itself and becomes the command. In
that sandbox:

- A command cannot connect to `127.0.0.1` or listen there, resolve names, or
  download through `nsurlsessiond`.
- `open`, AppleScript that controls other apps, `defaults write`,
  `hdiutil create`, `sudo`, `ps`, and `crontab` do not work. `/cron` is not
  affected.
- Sandboxes of macOS do not nest. So `swift build`, `test`, `run`, `package`,
  and `xcodebuild` fail; `swift` works with `--disable-sandbox` when it has
  nothing to download. Nor can the sandbox be used when `zen` already runs in
  a different one.
- A command cannot move, delete, or replace a writable folder or one on the way
  to it, nor change the program that runs it (`zen` or the app) and its
  libraries that are not of the system. So it cannot build a running `zen` again
  in `.build`.
- SwiftPM ignores the mirrors and registries of your user configuration.

### Linux

Linux uses a network namespace, Landlock, and a seccomp filter, through the same
internal entry. It needs Linux 6.2 or later with Landlock enabled, unprivileged
user and network namespaces (a system limit, AppArmor, or a container can refuse
them), and an arm64 or x86_64 processor. In that sandbox:

- A server that a command starts can be reached only by that command: your
  browser does not see a development server started in the background. Nor can
  a command reach the `127.0.0.1` of your computer.
- Other users and groups appear as `nobody` and `nogroup`. Your other groups
  still give access to files, but `chgrp` to them fails, and `ssh` can stop with
  `Bad owner or permissions`. `ping` and `sudo` do not work, and `zen` run as
  root cannot write in the workspace of another user.
- A program that creates its own user namespace fails, and a `zen` started in
  the sandbox cannot make its own. `io_uring`, 32-bit programs, and sockets
  other than local, IP, and netlink ones do not work.
- When the workspace or another writable folder contains the support directory,
  a command cannot create, rename, or remove entries directly in it.
- A cache directory that does not exist cannot be created, except `.cache`.

### What the sandbox does not protect

The sandbox is not a boundary against a hostile command:

- **A command that nobody approved runs without asking, and can change or delete
  anything in the workspace.**
- A command can read any file your user can read, the support directory included,
  and what it prints goes to the model.
- The configuration and hooks of the Git repository are writable, and the caches
  hold code, such as the packages of `npx`. Both can run later outside the
  sandbox.
- A program that takes requests, already running or started by the system, such
  as a Docker daemon, a `tmux` server, or a user `systemd`, works with its own
  permissions and network. On Linux a service that resolves names can be one;
  macOS may have other services that download for who asks.
- A socket that a command inherits stays usable.
- A workspace or a `TMPDIR` inside a temporary directory can be moved and
  replaced with a link.
- On Linux the metadata of files (mode, owner, times, and extended attributes)
  is not protected. On macOS a command can unmount an external volume.
- On macOS the file tools and the commands that run without the sandbox can
  replace a running `zen` where they can write; what takes its place runs
  unconfined.

## Sessions in Other Tabs

In the interactive terminal chat, the agent can open other `zen` sessions and
guide them. Each one runs in a new tab of your terminal. You stay on your tab.
You can move to the others at any time and work in them by hand.

The agent uses the `sessions.*` tools for this: list, open, prompt, message,
inspect, read, answer, stop, and show. It guides only the sessions it opened. A
session opened this way does not open others. The agent closes a session only
when you [ask for it](#ask-for-it); those still open
[when you exit](#when-you-exit) are yours to decide.

### Turn it on

The tools are the **Sessions** group. It is off except for the agents that have
it, such as the recommended [`Assistant`](agents.md#assistant). Select it:

- for the current session: open `/tools`, tick **Sessions**, and confirm;
- for an agent: add **Sessions** to its tools in `zen --setup` > **Agents**.

`/tools all` selects it too. In the terminal the group exists only in the
interactive chat: not with `-p`, `-f`, `--jsonl`, `--acp`, or `--telegram`, and
not in a session that another one opened. In the macOS app every session can
select it (see
[Sessions That Guide Others](app.md#sessions-that-guide-others)).

### Ask for it

```text
Open a session in website and ask it to fix the broken links. Tell me when it is done.
```

The new session opens in the current folder, or in a project that ZenCODE knows.
A project is known once you changed and saved its agents with `/agents` there, or
once the macOS app lists it (see [Projects](app.md#projects)). You can also name
the agent and the model of the new session.

The agent can send a session plain text, and only these slash commands:
`/plan`, `/goal`, `/review`, `/models`, `/think`, and `/exit`. It cannot send
`/plan delete` or `/plan clear`.

To close a session, ask for it, for example `Close the website session`. The
agent sends `/exit`, which waits for the work ahead of it, then ends that
session and closes its tab. Nothing is saved: what `/sessions save` did not
keep there is lost.

### What you see

- A new tab (in tmux, a new window) with a normal `zen`. It says
  `ZenCODE: linked to the session that opened this one, which can work here too.`
  Its status bar shows `🔗` until the link ends, as when the `zen` that opened it
  exits.
- In that tab, what the agent sends appears under `From the other session:`.
- In your tab, a row tells what happens to the work that the agent sent:

  ```text
  ZenCODE: [website · Fix the broken links] finished its turn.
  ```

  A row can also say that the work failed or was stopped, that the session asks
  a question, waits for you, or has a message, or that it was closed.
- In your tab, the chat reader (`Ctrl+Y`) also shows every new message of the
  [shared chat](#chat-reader-states) of those sessions, whole, as you would read
  it there: between agents, to the coordinator, to you, and from you, whether
  the agent sent it or you typed it in that tab. The session follows the sender
  and the recipient in brackets:

  ```text
  Worker [18:05:09] → Operator [website · Fix the broken links]
  ```

  They count in the `Chat N` badge like the others; yours never do. They come
  only while **Sessions** is selected, and `/sessions new` and `/sessions load`
  in your tab drop those already received. A `@mention` you type in your tab
  stays in your own session: to write in another one, ask the agent or go to its
  tab.

Work you do by yourself in the other tabs gets no row. Ask the agent to show a
session to bring its tab to the front. Full access (`Ctrl+G`) stays in the tab
where you turn it on, and a session opened from another tab starts in the
default mode.

The other sessions stay open after `/sessions new` and `/sessions load`. When you
exit your `zen`, it asks whether to close them too.

### When you exit

When your chat ends normally, with `/exit` or the end of input, while sessions it
opened are still open, your `zen` asks:

```text
2 sessions you opened are still open: [website · Fix the broken links], [tools]

> Keep them open
  Close them - Work stops; chats not saved with /sessions save are lost
```

- **Keep them open** is the default, and what `Esc` answers. Their tabs go on by
  themselves.
- **Close them** ends each one as `/exit` does there, also while it works: its
  turn and sub-agents stop, its queued prompts are dropped, and what it asks you
  is refused, permissions and your menus included. Its tab closes. Nothing is
  saved: what `/sessions save` did not keep is lost.

The question comes before the one of a Git worktree. Without an interactive
terminal, after an error or a signal, and when you close your tab, nothing is
asked and the sessions stay open.

Your `zen` waits up to 10 seconds for them. One that did not end stays open, and
a row says so: it may be still starting, waiting for you, and then it ends once
you answer it in its tab. In tmux, WezTerm, and kitty a tab closes with its
`zen`. In Terminal.app and iTerm2, where `zen` is typed into your shell, a script
closes the tab once its `zen` left; in Terminal.app a tab where a program still
runs stays open, and a row says so.

### What only you decide

These are yours, in the tab that asks:

- permissions for tools;
- access to a folder;
- files to attach;
- the menus of the commands you type there.

The agent cannot answer them. When the work it sent waits for a permission, a row
tells you, and the agent is not started, unless [voice](voice.md#commands) is on
and not paused: then it starts a turn to say aloud what waits and where. A new
session can also ask you something at startup, such as access to its folder.
Answer in its tab: the first prompt waits. [While Telegram drives your
tab](#while-telegram-drives-your-tab), permissions and these startup questions
are asked in the chat too.

The agent can answer other questions and menus of a running turn, also of a turn
you started. It is told to answer only with what you already decided, and to ask
you otherwise. A plain prompt of the agent answers a Goal or a Planner question
in a tab only when the last turn there was of the agent; otherwise it does not
run, the tab says so, and the agent is told.

### Notices and tokens

The agent starts a new turn by itself when the work it sent ends, fails, or is
stopped in its tab. It also does when that work asks a question it can answer,
or writes you a message. It does so as soon as it is free: it waits while its
own turn runs, prompts are queued, a Goal or a Planner waits for your reply, or
a live voice answer has not ended yet, tool calls included. Notices that come
close together go in one turn. A notice can still start while you speak; with
voice paused, the answer is only written. While Telegram drives your tab, these
turns [start in the chat](#while-telegram-drives-your-tab).

**These turns use tokens, also when you are away.** After a notice the agent can
send more work, and nothing limits how many turns can follow. To stop this,
untick **Sessions** in `/tools`, or exit your `zen`. `Esc` stops the running
turn.

Closed tabs and your own work in the other tabs do not start the agent.
Permissions, folder access, and attachments that the work it sent waits for
start it only while voice is on and not paused, with `/voice on`, in live voice
or text-to-speech: it then says aloud what waits and in which session, and that
turn uses tokens too. A [`/live`](live.md) call that is on and not paused starts
that turn as well, and GPT-Live is given its answer to sum up aloud. While
Telegram drives your tab, [the chat](#while-telegram-drives-your-tab) asks for
them instead, and one that it cannot ask starts a turn that says what waits.

In the shared chats of those sessions the agent reads and writes for you. A
message to you reaches it as a notice: it is told to answer only with what you
already decided, and to ask you otherwise. The other messages of the work it
sent start no turn and write no row: the agent is told of the latest ones, cut
short, with its next notice.

### While Telegram drives your tab

Send [`/telegram on`](#terminal-tui-commands) in the tab of the agent to follow
the work from your phone. The chat then gets what you would miss at the
computer.

**Notices.** Their turns start in the chat as soon as it is free: no turn runs
there, no message is queued, no question waits for your next message or a tap,
and no Goal or Planner waits for your reply. A permission request does not hold
them back; a menu does. The rows stay in the terminal. These turns use tokens
too. To stop them, send `/telegram off` in the terminal and untick
**Sessions**, or `/exit`.

**What only you decide.** For the work that the agent sent, the chat also asks:

- permissions for tools;
- on macOS, the access to its folder that a new session asks for at startup;
- the startup menu **Open tasks from previous sessions** of a new session.

The question names the session, as `[website · Fix the broken links]`. Reply
`/allow`, `/always`, or `/deny` to a permission or a folder access, and tap a
button of a menu. The question stays in its tab too: the first answer counts,
and the one in the tab closes by itself. When it ends there first, the chat
says that the session no longer waits for your answer.

- The chat asks one permission and one menu at a time, those of your own tab
  included. A permission without a reply within 10 minutes is denied; a menu
  waits. Until you answer, your other messages do not run.
- An **Always** for a tool is saved by the session that asked, as if you had
  given it there. One for a folder counts for the requests asked on Telegram: it
  does not make the terminal trust the folder.
- Requests still open at `/telegram on` are asked then. After `/telegram off`
  they wait in their tabs only. They are asked also after you untick
  **Sessions**.
- What the chat cannot ask (a line of text, files to attach, a menu with focus,
  or a request over 512 KiB) you decide only in its tab: a turn says so in the
  chat.
- What you started yourself in the other tabs is not asked in the chat. The
  agent still cannot answer any of these: only you do.

The shared chats of those sessions are not forwarded to Telegram. A message to
you there is a notice, so you hear of it from the agent, in the turn that it
starts.

### What goes to the provider

**What the agent reads in the other sessions goes to the provider of its model,
also when those sessions use another provider.** This includes project names and
paths, session titles and states, agent and model names, answers, the shared chat
and who is in it, queued prompts and commands, current activity and changed
files, tasks, sub-agents, the permissions, questions, and menus that wait, with
their options, and the errors and messages that the sessions show. It can also
include what you did yourself in those tabs. When `sessions.open` names an agent
or a model that it cannot find, the error lists the ones you configured.

### Supported terminals

| Terminal | What opens | What it needs |
| --- | --- | --- |
| Terminal.app (macOS) | A tab, or a window if no tab opens | No Accessibility permission: `zen` uses the macOS service *New Terminal Tab at Folder* |
| iTerm2 (macOS) | A tab | Nothing to configure |
| tmux | A window | Nothing to configure |
| WezTerm | A tab | Nothing to configure |
| kitty | A tab | Remote control through a socket: `allow_remote_control yes` (or `socket-only`) and `listen_on unix:/tmp/kitty` in `kitty.conf` |

- Over SSH it works only inside tmux.
- In any other terminal, `sessions.open` returns an error.
- For Terminal.app and iTerm2, `zen` types the command into your shell, which
  must be zsh, bash, or fish. macOS may ask you to let your terminal control
  that app (**System Settings > Privacy & Security > Automation**).
- Of the environment of your `zen`, only `ZENCODE_SUPPORT_DIRECTORY` is passed
  to the new tab. A key that you exported in your shell is not.
- `zen` waits 30 seconds for the new session to connect. If it does not, the tab
  stays open: look at it.

The new `zen` connects back through `--session-link`, an internal option that you
never type.

### Limits

- Some closing messages of commands show only in their tab. The agent does not
  see them.
- The agent does not see the questions of `/feature`, or the menu that closes a
  Git worktree.
- A stop from the agent asks no confirmation. It stops the turn and its
  sub-agents but, like `Esc`, not the background commands.
- While Telegram drives a tab, the agent cannot send to it, answer it, or stop
  it.
- In the line-by-line fallback of your tab, used when the terminal cannot show
  the interactive layout, notices start no turn.

## Task Orchestration

`todo.*` is a lightweight checklist for model-local coordination. `tasks.*` operates on the authoritative session task graph owned by `SessionTaskOrchestrator` — a validated DAG with atomic creation, dependency gating, optimistic fencing, and attempt history.

When work has multiple units, dependencies, or concurrent delegation, the coordinator creates a task graph first, then selects runnable work with `tasks.list` and assigns delegated tasks through `agent.create(taskID:)`. Each task carries a `complexity` (1–10) that is matched against the capability of the chosen profile's model binding — see [bindings.md](bindings.md). Report-agent success completes a task; implementation-agent success moves it to `awaiting_validation` until independently validated. Record a successful validation as completion. For negative validation, record `failed` with `tasks.update`, call `tasks.retry` to return the task to `pending`, then use a **new** `agent.create(taskID:)` to claim the new attempt. Do not use `agent.message` to reopen the already completed agent.

`/goal` uses a distinct graph source to preserve automatic continuation and prevent replacement of an unfinished workflow. Direct tasks declare `execution.executor: coordinator` and use `tasks.update` from `pending` to `in_progress` (creating an attempt), then `completed` after validation. Delegated tasks declare `execution.executor: sub_agent` and are claimed through a canonical `agent.create` `agents` item containing `taskID`. Successful delegated attempts still enter `awaiting_validation`, even if their task was originally declared for direct execution; negative validation remains `failed` and requires `tasks.retry` plus a new attempt. Direct work follows ordinary coordinator transitions, including `blocked` and retry. The workflow remains open even when every current task is completed, so the coordinator can add newly discovered work or pause for clarification on the same graph. Only an explicit root-coordinator `tasks.update` with `workflow: {state: "completed"}` finalizes it, using the current graph revision from `tasks.list`; the graph must be nonempty and all tasks completed and validated. Manual and plan graphs still complete automatically. These lifecycle checks do not automatically verify semantic goal completion and do not expand any tool grant.

Checkpoints are written atomically under `~/.zencode/task-graphs/<project key>/` (see [Project key](#project-key)).
`/plan save` reuses this checkpoint directory rather than creating a separate
plan store. It writes a draft copy of the latest complete version of the plan in
the conversation to a stable project plan-library logical session, so
`/sessions new` may delete the live chat checkpoint without deleting explicitly
saved plans. A sequence of plans is written as several draft graphs in one
atomic checkpoint write, in sequence order; saving a plan again keeps its
original position. Todo-derived items remain graph tasks, while optional
metadata carries the full goal and plan text needed by `/plan load`.
`/plan load` selects the first saved draft that is not completed (the oldest
save) only when no plan is active, adds its handoff to the current model
context, and does not activate its source session or resume old execution
state. Saved drafts are excluded from the interrupted-work startup picker.
At startup, in every mode, ZenCODE enumerates every incomplete graph for the
current project and lets the operator resume one or delete obsolete graphs. A
selection is keyed by `sessionID + graphID`: the orchestrator restores the
owning session, moves the selected graph into the current session (which keeps
its id), makes it current, and persists it there before removing it from the
old checkpoint, so it is never lost. The other graphs of the old checkpoint stay
where they were, and the other active graphs of the current session are
archived when the selected graph takes ownership. Active attempts found during
restore are marked `interrupted` and their tasks become `blocked` rather than
being silently resumed. See
[Recovering Incomplete Tasks at Startup](#recovering-incomplete-tasks-at-startup).

## Skills

```text
/tools logs                       # browse the recent tool execution logs of this session
/skills                          # select or install skills
/skills uninstall                # remove app-installed skills
zen --skills all                 # initial selection at launch
zen --skills "review,swift"
```

The selection belongs to the session it is made in. A delegated sub-agent runs
with the skills its own profile declares, never with the session's (see
[Tool Authority](agents.md#tool-authority)).

A folder with a `SKILL.md` is one skill: a `SKILL.md` deeper inside it is one of
its files, not another skill. A symbolic link to such a folder is a skill too: it
is read from the folder the link points to, and `/skills uninstall` removes only
the link, never that folder. `~/.zencode/skills` can itself be a link to a
folder. A linked folder without a `SKILL.md` is not searched for skills. What a
link points to is not part of an exported backup, which lists the links it
skipped (see [Data Management](#data-management-backup-exportimport)): a linked
skill, or every skill when `~/.zencode/skills` itself is a link. `/skills` also
lists what it could not load from `~/.zencode/skills` and why: a `SKILL.md` that
cannot be read, a second folder with the same skill name, a broken symbolic link,
or a linked folder that is not a skill.

A skill that an agent profile or a saved session names but that is not installed
is ignored, with a warning: `Skills not installed: …`.

## Saved Sessions

```text
/sessions my-feature             # save named snapshot
/sessions save                   # refresh active snapshot
/sessions compact                # force context compaction
/sessions                        # list and load
/sessions delete
/sessions new                    # fresh, unsaved session
```

The list also holds the conversations of the ACP sessions (`zen --acp`), which
save themselves at the end of every turn (see [Session History](#session-history)):
they load and delete like any other saved session, and `/sessions save` of a
loaded one makes it a session saved by you.

### Checkpoint Trees

Every saved session stores its conversation as a **tree of entries** alongside the flat message history. The initial history is a linear tree: every message is an entry. Entries are linked to their parent via an entry ID, so you can branch from any point and explore alternatives without losing the original path.

```text
/sessions save                   # persist the checkpoint tree to disk
/sessions restore                # restore via interactive entry picker
/sessions restore a1b2c3d4       # restore in-place by entry ID (branches)
```

**In-place branching** with `/sessions restore` navigates the active session to an earlier entry. It does not require a manually labelled checkpoint: `/sessions restore` without an argument opens an interactive picker containing all entries in the saved session, including ordinary message entries. Messages you send after restoring form a new branch in the tree. The original path is preserved; selecting the current active entry simply leaves the conversation at its current position.

Restore changes the active runtime session, but it does **not** immediately overwrite the saved session on disk. After inspecting or continuing from the restored point, run `/sessions save` to persist the new active position and branch. Until then, the previously saved snapshot remains unchanged. Restore reloads the saved snapshot associated with the active session, so save first if the current conversation contains messages or other state that must not be discarded:

```text
/sessions save                   # preserve the current state first
/sessions restore                # choose a previous entry and branch
```

To split a conversation into a separate file, restore to the desired point and then `/sessions <new-name>`: the new snapshot keeps the full checkpoint tree while the original session file stays unchanged.

### Session Format

Version 4 snapshots embed the checkpoint tree alongside the task graph and active plan, and may also carry the queued plans of a plan sequence as an optional ordered list and, for a session that ACP saved by itself, an optional marker that says so and, for the prompts of an ACP v2 client, their optional message ids and idempotency keys (sessions saved without them still load). Sessions saved before v4 are not loadable. Remote sessions save the local transcript with replay metadata. Subscription sessions persist continuation metadata for efficient resume; a message's metadata from a further subscription account carries that account's identifier, and a session resumed on another account drops it and keeps the text.

## Memory and Project Context

Durable context is separated by responsibility:

- Optional project `AGENTS.md` — workspace-specific constraints and workflows.
  Create and edit it manually in the working directory, and check it into
  version control when appropriate. When present, ZenCODE reads it and adds it
  to the agent context; it never creates or rewrites the project file
  automatically.
- Global `~/.zencode/AGENTS.md` — cross-workspace operating rules. This file is
  separate from the project file and applies across working directories.
- Project memory — a per-workspace graph of durable project facts stored outside the working tree at `~/.zencode/memory/<project key>/memory.graph.json` (honouring `ZENCODE_SUPPORT_DIRECTORY`; see [Project key](#project-key)). Opening loads that JSON graph, with its `memory.graph.json.vectors` from graph version 4, or starts empty when it is absent; a cold search/read never writes. Existing `MEMORY.md` files are completely ignored, even when malformed, and are never imported, embedded, rewritten or deleted. Facts already persisted in JSON remain available. Every session, whatever the role of its profile, uses the graph of its working directory for its `memory.*` tools and its recall. The `memory.*` tools take no `project` argument: each tool refuses it.

The Memory tool group maintains project memory without accumulating avoidable duplicates:

Treat this memory as a concise project journal, not a general preference or
activity log. Create or update an entry for a verified handoff, a material
architecture/compatibility decision, a durable blocker or caveat, or a
completed release/publication. A release entry records its version or
identifier, what was published, current caveats and useful next step, backed by
evidence such as a tag, artifact, successful validation, or deployment result;
a version or changelog edit alone does not prove publication. Do not journal
unimplemented plans, unverified claims, command-by-command activity, raw logs,
large diffs, temporary progress, or facts already obvious from current files.
A read-only agent can retrieve and verify journal context but cannot mutate it.

- `memory.read` reads recent entries; use `detail: "index"` for a compact summary/ID view and the default `detail: "full"` for complete content.
- `memory.search` runs BM25 keyword retrieval over the graph and returns the direct hits only — it does not follow links to related entries, because the graph expansion is off by default (`maxDepth` 0); with an embedding provider configured it fuses semantic hits in through normalised score fusion (CombSUM, as described in [Docs/memory.md](memory.md); reciprocal-rank fusion stays selectable). It is strictly read-only: searching never rewrites the graph or its retrieval statistics — only automatic recall performs that maintenance.
- `memory.write` adds a new entry; writing content that already matches an active entry returns that entry instead of duplicating it, and the tool says so — the result reports `written`/`deduplicated` truthfully instead of claiming every call saved something.
- `memory.update` rewrites an entry in place: the id, creation date, and archive state are preserved, the original `Timestamp` is kept and `Updated` added when omitted.
- `memory.archive` deactivates a stale entry by id so it stops influencing retrieval without being deleted.

Before writing, search for an active entry about the same durable project fact. Update it when appropriate instead of appending a duplicate, and do not write when nothing materially changed. Embeddings are opt-in and off by default: without a provider, entries carry no vector and retrieval is pure BM25 keyword matching. The embedding configuration is an endpoint URL plus an optional model: configure it in `zen --setup` ("Memory embeddings": "Use BM25 only", "Use OpenRouter embeddings", add / change / remove an endpoint), where an OpenRouter choice is proposed immediately when OpenRouter is among the configured providers (canonical endpoint `https://openrouter.ai/api/v1/embeddings`, model `qwen/qwen3-embedding-4b`; a model already saved, such as the earlier default `qwen/qwen3-embedding-8b`, stays valid), or for compatibility export `ZENCODE_MEMORY_EMBEDDING_ENDPOINT` (endpoint only). Setup validates the URL locally and never connects to it. When a model is configured ZenCODE sends it in the request body; otherwise the endpoint identifies the embedding model itself and the request omits `model`, so an endpoint-only OpenAI-compatible `/v1/embeddings` server chooses. The OpenRouter preset reuses the configured provider's API key at runtime only when the referenced provider is a configured OpenRouter provider and the embedding endpoint is itself an OpenRouter endpoint — the key is never duplicated in the embedding settings, and manual endpoint edits reset to an endpoint-only configuration so an edited endpoint can never forward the key to another host; custom/legacy endpoint-only setups send no Authorization header. Entries record the model identity that embedded them, so changing the provider degrades retrieval to keyword matching instead of returning mismatched results. Mutations are serialized per workspace within one ZenCODE process, and each one commits only after the graph save succeeded: a failing save leaves the in-memory graph unchanged.

The vendored engine has pluggable layers — a query analyzer (default `DirectMemoryQueryAnalyzer`, which uses the prompt as the query), a selector and a context formatter — plus `context(for:)` (a ready-to-inject memory block). Automatic recall is wired and on by default: before each turn ZenCODE retrieves relevant entries — BM25 locally, with no graph expansion by default (or semantic similarity plus fusion when an endpoint is configured), never a second LLM call — and records the ones that have evidence for the prompt (a rare enough shared term or, where the embedding model was measured, a close enough cosine, so a prompt such as "ok" or "procedi" receives none; see [Docs/memory.md](memory.md)) as a labelled `<project-memory>` block on that turn's prompt, merged into the outgoing copy of the prompt on every tool round and on every later turn of the live session. The embedding provider selected in setup is fixed and independent of the destination chat model/provider: operator and delegated turns using GLM, Claude, GPT, or another model query the same graph through that embedder and receive the selected memory as text, without per-model copies. Recall remains bounded by a deadline (`ZENCODE_MEMORY_RECALL_TIMEOUT_MS`, default 150 ms); with embeddings enabled, a maintenance-free local BM25 block is prepared alongside semantic retrieval, so a slow endpoint yields that lexical fallback instead of erasing memory context, while an unavailable graph or a fallback not ready by the deadline still degrades to no memory without delaying the turn. The block itself does add input tokens to the request, so it is capped by a character budget (`ZENCODE_MEMORY_RECALL_MAX_CHARACTERS`, default 4 000 characters ≈ about 1k tokens, clamped to [200, 32 000]); recalled content is escaped so it cannot close the container, and the payload is truncated on line boundaries with a notice when it does not fit. The block is recorded on the prompt of its turn under a private key in the client's in-memory session and merged into the outgoing copy of that prompt only — exactly once per round, and again unchanged whenever the prompt is resent in a later turn, so the request prefix stays stable for the provider's prompt cache — and it travels with the conversation history in an optional `AgentRuntimeMessage.turnAddition` field, separate from the message content, so it survives every rebuild of a session from history (loading a saved session, switching model or agent, changing the dynamic context, restoring a snapshot); saved sessions therefore contain the recalled text of every turn (an optional added field: the saved-session version is unchanged, and earlier files still load, without blocks), while the displayed transcript, the checkpoint tree and the session cache key never see it. One limit: restoring from a checkpoint-tree entry rebuilds the session from the transcript and resends earlier prompts without their blocks. The blocks of earlier turns stay in the session's context, each up to the character budget, until compaction removes their messages. Delegated sub-agent turns receive the same recall. The main model reads and writes durable memory explicitly through the five `memory.*` tools above. `ZENCODE_MEMORY_AUTO_RECALL` (default on) switches recall off.

`AGENTS.md` is optional and can be created or updated manually whenever a
project needs durable workspace guidance. If it exists in the working
directory, ZenCODE reads it and inserts it into the agent context. ZenCODE does
not create or rewrite this project file automatically. This project file is
distinct from the global `~/.zencode/AGENTS.md`, which supplies operating rules
across workspaces. ZenCODE reads both once per session, when it is created or
loaded, and again only when you change the project's profiles, not at every
turn; the same holds for the default model and thinking and the feature
catalog. A feature enabled or disabled in the same process applies from the
next turn.

### Browsing Project Memory

`/memory` shows the project memory of the current agent: the entries of the graph
of the working directory (see [Project key](#project-key)) that the selected
agent wrote, active and archived, newest first. It is the same view as the
agent's `memory.read` plus its archived entries: another agent's entries are
neither listed nor changed (see [Ownership](memory.md#ownership)), and a session
without a selected agent reads as `Developer`. It is separate from **Clean
memory** in `zen --setup`, which applies age rules to whole graphs (see
[Memory cleanup](memory.md#memory-cleanup)): `/memory` changes one entry at a
time, on your key press, and applies no rule.

In the interactive terminal the bare `/memory` opens a modal panel, with the
layout and keys of `/subagent`, `/artifacts`, and `/tools logs`: it hides the
bottom of the screen, keeps the draft as you left it, redraws on a resize,
takes every key, and closes like them. Like `/artifacts` and `/tools logs`, it
runs while a prompt is generating, and so does every other `/memory` line:
`/memory context` shows the block of the last prompt and a wrong argument answers
with the usage, without waiting for the turn. It opens at once on
`Loading… please wait.` and reads in the background; only `Esc` and `q` act
meanwhile, closing
the panel and stopping the read. The entries are the ones read when the panel
opened: it does not follow the graph, so open it again to read it again.

- With no entry the panel closes and says `No project memory entries for agent
  <name>.`
- With a single entry its detail opens directly, and `Esc` closes the panel
  there.
- With several, the list shows them newest first and opens on the newest. Each
  entry is a dot, orange for an active entry and grey for an archived one
  (drawn muted), and its summary as wide as the panel, with its creation time,
  category, and tags on the row below. `↑`/`↓` choose, `Enter` opens the
  entry, and `Esc` or `q` close the list; with a search, see below.
- `/` starts a search. While the search is typed, every character and every
  paste goes to it (a line break or a tab becomes a space, and at most 200
  characters are kept), and `Backspace` removes the last one; `↑`/`↓` still move
  the focus. 250 ms after the last key the panel runs the search of
  `memory.search` (see
  [Browsing entries with `/memory`](memory.md#browsing-entries-with-memory)):
  BM25, fused with the semantic ranking when an embedding endpoint is configured
  (the typed text is then sent to it), over the agent's entries, archived ones
  included, at most 50. The list shows, by relevance and not newest first, the
  entries the panel read when it opened that the search finds: an entry written
  since is not listed. A new key, or clearing the search, cancels a search that is
  still waiting or running.
- While the search is typed, or applied to the list, the top of the list shows
  `Search: <text>`, which ends with a cursor (`▏`) while you type and shows `...`
  and the end of the text when it is too wide, and below it `Searching…` while the
  search waits or runs, then `Matches: N of M` (the entries listed, of the entries
  the panel read), or `No entry matches the search.` when none does; the list stays
  open then. When the answer comes the focus goes to the first entry, the most
  relevant. If the search fails, the list is empty and
  `Could not search the memory: <description>` shows under the search rows, until a
  search succeeds. `Enter` opens the focused entry and ends the typing, and the
  search stays, one still running included, so `Esc` in the detail goes back to the
  searched list. `Esc` clears the search while you type, and the focus stays on the
  entry that had it; out of typing, `Esc` clears an active search first and a
  second `Esc` closes the panel, while `q` and `Q` close it at once, and `/`
  resumes the search with the text it held. The bottom border shows
  `Type to search · ↑↓ choose · Enter open · Esc clear search` while you type,
  `↑↓ choose · Enter open · / search · Esc clear search` with a search applied, and
  `↑↓ choose · Enter open · / search · Esc close` otherwise.
- The detail of an entry shows its ID, status, category, author, tags, source,
  trust, confidence, access count, creation and update dates, and embedding
  model, then its whole content, never its embedding vector. `↑`/`↓`,
  `PgUp`/`PgDn`, and `Home`/`End` scroll, and `Esc` goes back to the list, on that
  entry.

In the detail, `A` archives an active entry, `R` restores an archived one, and
`D` deletes either. The bottom border lists only the keys that apply to the
entry and to the session's tools: `A` needs `memory.archive`, `R` needs
`memory.restore`, and `D` needs both `memory.archive` and `memory.write`. A
read-only profile, or one without the memory tools, sees none of them and the
panel changes nothing; the grant is read again right before each write. `D`
asks `Y delete · N/Esc cancel` for the entry's title, and only `Y` deletes it
from the graph, with no way back: `N` and `Esc` go back to the detail, and any
other key, `Enter` included, is ignored. A write runs in the background, one at a
time, on the entry's ID. After `A` or `R` the detail stays open with the new
status. After a delete the focus moves to the next entry of the list, or the
previous one at its end, and the panel closes when the entry was the last. A
delete refuses an entry that changed since the detail showed it, and a failed
write is shown in the panel.

Without the interactive layout, `/memory` prints the same entries as a
read-only text index and opens nothing: the newest 50, archived ones included and
marked `[Archived]`, each with its category, title, ID, tags, and dates, and
`More entries exist than the 50 shown.` when there are more; never an entry's
content or vector. `/memory context` opens no panel in any channel. `/memory verify`,
`/memory verify page <n>` and `/memory verify <id>` answer the check described below, and any other argument
answers the usage.

In the macOS app the bare `/memory`, and the **Memory** button of the toolbar,
show and hide a memory sidebar instead, also while a prompt is generating: the
same entries, 30 at a time as you scroll, with a search field under the list
(`Search memory...`) that runs the search of `memory.search` and lists what it
finds by relevance, at most 50 and without pages, and counts the entries
(`N entries`, or `Matches: N of M` while searching), followed live while the
sidebar shows, each a card with its content and metadata, and the same archive,
restore, and delete as the panel's keys, by the same grant. `/memory context`
and any other argument run the shared command there too, and are refused
while a prompt is generating. See
[app.md](app.md#memory-sidebar).

`/memory verify` and `/memory verify <id>` run a read-only check of the entries against the checkout and against each other. Use `/memory verify page 2` to see the next six entries with signals. The check only reports hints to inspect and changes nothing; see [Verifying project memory](memory.md#verifying-project-memory-with-memory-verify).

## ACP Mode

```bash
zen --acp --working-directory /path/to/project
```

stdout contains only ACP JSON-RPC messages. Clients provide prompts, sessions,
and tool exposure. `--agent`, `--model`, `--working-directory`, and token
environment variables still apply. `--skills` (and `ZENCODE_AGENT_SKILLS`) is
accepted but not applied: an ACP session runs with the skills of its agent
profile until `/skills` chooses others. After a `session/new` reply, the client
may be asked through `elicitation/create` (when it advertises form support) whether to resume the task
graphs that earlier sessions left incomplete (see [Recovering Incomplete Tasks at
Startup](#recovering-incomplete-tasks-at-startup)).

ZenCODE speaks ACP v1 and ACP v2, and the client chooses in `initialize`: a
`protocolVersion` of 1 selects v1, 2 or more selects v2, and a request without
one is v1. This section describes v1 first; [ACP v2](#acp-v2) says what a v2
connection does differently.

The conversation text follows the standard ACP v1 fields only, because clients
read `_meta` for nothing. A `session/prompt` does not echo the prompt: the
client already shows the message it sent, and a `user_message_chunk` is written
only when `session/load` replays the history. Every `agent_message_chunk`,
`agent_thought_chunk`, and replayed `user_message_chunk` carries the standard
`messageId`: all chunks of one message share it, and a new id tells the client
a new message started. The model's text is one message while it streams without
interruption; the text that resumes after a tool call, a thought, a plan, or a
new model round or turn is a new message, and a block of thought is a message of
its own. The answer of a command, the notices of the task-graph offer, and
the file-change summary are each a message with an id of their own, never joined
with the model's answer; their text is unchanged, trailing line breaks included,
so a client that ignores `messageId` reads them as before. When a prompt carries
data the model does not receive (audio, a binary `resource` that is not an image
or a video, or anything larger than 20 MB), a message before the answer names it
and says why, and the prompt goes on with the rest.

A client reads two more things when it declares them, each as an object, in
`clientCapabilities.session`. With `notices`, what the user should know of comes
as a live `notice`: the data a prompt carried and the model does not receive,
instead of the message above, and the MCP servers of `session/new`,
`session/load`, or `session/resume` that could not be started, after the
response. Without it only the log names those servers. With `compaction`, a
`compaction_update` with the status `completed` marks each point of a turn where
ZenCODE compacted the conversation to fit the context window. It has no summary,
and a replay does not repeat the ones of the turns that ended.

The session title (`session_info_update`) is born once, as in codex-acp: there
is no placeholder (not the folder's name), the first prompt of the conversation
gives it (its first line, at most 80 characters), and the prompts after it never
change it. A restored session that already has a title announces it once, after
the reply of `session/load` or `session/resume`: the name it was saved under
(the one `session/list` shows) or, without one, the title its first prompt gives.

The client renames a session with `session/set_title` (`sessionId`, `title`), also
while a prompt runs, and also one it did not open, when ACP saved it by itself.
The response has the title as it was stored: on one line, without repeated
spaces, cut to 80 characters (fewer when they take many bytes), and with ` (2)`,
` (3)`, … when another session of the project has it. It is the name of the saved
session, so `session/list` and `/sessions` show it, it is there after a restart,
and no prompt changes it. The time of the last save stays. A session without
turns has no file yet, and takes the title for its first save. An open session
also gets a `session_info_update`. A blank title answers `-32602`; a session that
does not exist, or that only you saved with `/sessions`, answers `-32002` with the
id in `data.sessionId`; and one that a `session/load` or `session/resume` is
opening answers `-32602`: retry after it.

`session/options` tells the options of a session before the client opens it, and
opens, starts, and saves nothing. With `cwd`, an absolute path, the response has
the `configOptions` and the `modes` that `session/new` with the same parameters
would answer; with a `sessionId` too, the ones of `session/load` or
`session/resume`, and `-32002` for a session they would not find. The client then
gives its choices in `configOptions` of `session/new`, `session/load`, or
`session/resume`, an array of `{ "configId": …, "value": … }` applied in order: the
model first, because it decides the thinking levels. They are for that session
and are not saved as defaults, unlike the ones of `session/set_config_option`. A
value the session cannot have is ignored, and so are all of them for an open
session while a prompt runs: the `configOptions` of the response say what the
session has. A malformed entry, or an option named twice, answers `-32602`.

A request the agent still owes an answer to when a `session/close` ends the
session it acts on — `_zencode/session/set_model`, `session/set_config_option`,
and the `session/load` of a session the process still holds — is answered with
the JSON-RPC error `-32602` and `The session was closed or replaced before this
request completed.` A `session/prompt` ends as `cancelled` instead, and after
`shutdown()` nothing more is written, because the transport is closing.

A `session/load` or `session/resume` of a session id the process does not hold
claims the id before it suspends. A second request for the same id while the
first is still opening it answers `-32602` and `Session <id> is already being
loaded or resumed. Retry after that request completes.`, and opens nothing: a
client that sends its requests one after the other never sees it. A
`session/close` or a `session/delete` of an id invalidates the restore that is
opening it, which answers `-32602` and releases its slot and MCP servers.

A client can add its own standing instructions to the system prompt of a session
with the standard ACP `systemPrompt` (append mode). `initialize` advertises it as
`agentCapabilities.sessionCapabilities.systemPrompt`, an empty object: append
only, with no `override` mode. `session/new`, `session/load`, and
`session/resume` accept it in `params` (not in `_meta`):

```json
{ "systemPrompt": { "mode": "append", "content": [{ "type": "text", "text": "…" }] } }
```

The texts of the blocks, joined with a blank line, are appended to the system
prompt ZenCODE composes for the session — its own sections, a blank line, then
the text — and the dynamic context is unchanged. A missing or `null`
`systemPrompt` appends nothing. The text belongs to the live session, which is
one incarnation of the session id in this process: it is **never saved**, so
`/sessions` in the TUI loads a session that ACP saved without it, and a
`session/load` or `session/resume` of a session the process does not hold never
restores it, so the client sends it again at every open (a request without it
opens the session without the text). Every time ZenCODE composes the prompt of
the live session again — a reconfiguration of its MCP servers, a change of model
or thinking level — the text stays. A restore of a
session the process still holds applies the `systemPrompt` it carries to that
session, as a reconfiguration of it: a different text replaces the session's
(an empty one removes it) and the prompt is composed again at once, and the same
text, or none, changes nothing. While a prompt is running a different text
answers `-32602` and `Cannot change the system prompt of the session while a
prompt is running.` A `systemPrompt` that is not an object with `mode` `append`
(`override` and any other mode included) and a non-empty `content` array of
`{ "type": "text", "text": … }` blocks answers `-32602` and `systemPrompt must be
an object with mode "append" and a non-empty content array of text blocks.`
before the request creates, loads, or resumes anything.

### Additional Workspace Roots

A client can add folders to the workspace of a session with the standard ACP
`additionalDirectories`. `initialize` advertises it as
`agentCapabilities.sessionCapabilities.additionalDirectories`, an empty object,
and `session/new`, `session/load`, and `session/resume` accept it in `params`
(not in `_meta`):

```json
{ "cwd": "/work/app", "additionalDirectories": ["/work/shared", "/work/docs"] }
```

The workspace of the session is `[cwd] + additionalDirectories`. `cwd` stays the
main directory and the base of every relative path; a missing field, `null`, and
an empty array add nothing. Each path must be absolute: it is standardized and
its symlinks are resolved, as `cwd` is, and a path equal to `cwd` or repeated
is dropped. ZenCODE does not require the folders to exist, as ACP does not ask
for it, and a folder that is missing grants nothing until it is created. A value
that is not an array of strings, or a path that is empty, relative (`~` and
`file:` URLs included), or holds a NUL character, answers `-32602` and
`additionalDirectories must be an array of absolute path strings.` before the
request creates, loads, or resumes anything.

The roots are the workspace the tools work in, for the turns of that session:
the editor's prompts and the turns of its linked Telegram chat.

- **The tools that change files** (`local.write`, `local.edit`, `local.move`,
  `local.delete`, …) ask no consent for a target inside the working directory
  or an additional root, and still ask it for anything outside all of them. The
  rules are the ones of the working directory: the path is resolved
  (`~`, `..`, and its symlinks), it is compared with
  each root by path components (`/work/shared-old` is not inside `/work/shared`),
  a root itself is gated, and what cannot be shown to be inside is asked about.
  The roots are the client's choice: a client that adds `/` makes the whole file
  system part of the workspace.
  It is the only consent check ZenCODE has that takes the working directory as
  its perimeter: reading (`local.read`, `search.grep`, …), `local.exec`, and the
  other tools are not bound to it, and `agent.create` still starts a delegated agent only inside the
  coordinator's working directory. The roots belong to the session, not to the
  agents it delegates to: a delegated agent works in a session of its own, and
  for it only its own working directory is the workspace.
- **The commands of `local.exec`** in the [sandbox](#command-sandbox) can write
  in these roots too: it takes them as the workspace of the session.
- **The model** is told. The dynamic context of the session, the session-specific
  part that follows the stable system prompt, ends with a section that names the
  roots, one per line, after `Additional workspace roots`; a session without
  roots composes exactly what it always did.
- **Not saved.** The roots belong to the live session, which is one incarnation
  of the session id in this process. They are never saved: the saved session
  holds the dynamic context ZenCODE composes, without the section, so `/sessions`
  in the TUI never sees them, and a `session/load` or `session/resume` of a
  session the process does not hold never restores them. As ACP specifies, the
  client sends the complete list again at every open, and omitting it does not
  bring back what the session had.
- **Load and resume of a live session** apply the list the request carries as the
  complete list of that session: a different list replaces the session's, and a
  request without one (or with `null` or `[]`) removes them. The prompt sections
  are composed again at once, as a reconfiguration of the session (a new revision
  of the same session, with its history); the same list changes nothing. While a
  prompt is running, a different list answers `-32602` and `Cannot change the
  additional directories of the session while a prompt is running.`

Every time ZenCODE composes the prompt of the live session again — a
reconfiguration of its MCP servers, a change of model or thinking level — the
roots stay.

### Session History

ZenCODE keeps the conversation of every ACP session as a saved session of its
project, so a client that reopens a conversation after the agent restarted
finds it again, and `/sessions` lists it. As ACP specifies, a client reopens a
conversation with `session/load` or `session/resume` and sends only its
`sessionId`, `cwd`, and `mcpServers`: keeping the conversation is up to the
agent.

- **Saving.** At the end of every turn the session is saved, with its model,
  agent, thinking level, the tools of its agent, and the skills it runs with
  (its agent's, or the ones `/skills` chose), under
  `~/.zencode/sessions/<project key>/` (see [Project Key](#project-key)) like
  any saved session, marked as saved by ACP. The turns the linked Telegram
  chat runs on the session are saved too. A session without turns saves
  nothing, a save that fails is only logged and never changes a reply or a
  turn, nothing expires, and the saved-session index `sessions.json`, which
  records the sessions you save, is not changed. A `/skills` choice is saved as
  soon as the command applies it, without waiting for the next turn, and
  `/skills none` is restored as a choice.
- **Name.** The first save names the session after its first prompt, as
  `/sessions save` does, or after its id when the prompt has no text. When
  another session already has a saved session with that name, ` (2)`, ` (3)`,
  … is added: a save never overwrites the saved session of another session.
  The name stays the same for every later turn, after a restart too.
- **`/sessions`.** The terminal, the Telegram menu, and the other channels
  list, load, and delete these sessions like the ones you save. Loading one
  gives its conversation, model, thinking level, agent, and the agent's tools
  and skills. `/sessions save` of a loaded one saves it as a session of yours,
  no longer marked as saved by ACP, and `/sessions <name>` saves a copy of
  yours under another name. A session of yours stays as you saved it unless
  an ACP client goes on with the same conversation: its next turn saves the
  conversation again under the name the ACP session has, marked as saved by
  ACP.
- **Restoring.** `session/load` or `session/resume` of a session that the
  running process no longer holds, with no `history` from the client, restores
  the saved session of that id in the project of `cwd`: the one ACP saved,
  else the most recently saved one. `session/load` replays it to the client
  before its reply: every prompt as a `user_message_chunk` (a blank prompt with
  attachments asks to analyze them), followed by one `user_message_chunk` per
  image the history holds, from the bytes the saved session keeps and never
  from the file it may also name; every response as `agent_thought_chunk` and
  `agent_message_chunk`; every tool call as the `tool_call` a live turn writes
  and its result as the completing `tool_call_update`, with the call's id,
  title, content, `rawInput`, and locations and the result's output and error
  flag (a call the history never completed is `failed`; one of the turn that is
  running stays as announced, because it may still end). Each entry is a
  message with a deterministic `messageId` made of the session id and the
  position of the entry, so replaying the same history again gives the same
  ids and the same tool-call ids; `session/resume` replays nothing. In both
  cases the next prompt reaches the model with the earlier turns, and the next
  saves update the same saved session. The system prompt,
  the session context, the tools, and the MCP servers are composed again, not
  read from the file: the `mcpServers` of a restore of a session the process
  still holds replace the session's list whole (a server dropped from it is
  released with its tools, one whose definition changed is replaced, one whose
  definition is unchanged is kept), before the replay and the reply, and no
  prompt runs while that reconfiguration is applied.
- **What the client sends wins.** A non-empty `history` from the client
  replaces the saved conversation. The model is the client's `modelId`, else
  the saved one while it is still configured, else the default; the agent is
  the client's `agentId`, else the saved one while the profile still exists,
  else the project's default; the thinking level is the client's, else the
  saved one when the model offers it, else the default; `preserveThinking` is
  the client's, else off.
- **Nothing saved.** A `session/load` or `session/resume` of a session id the
  process does not hold, with no readable saved session and no non-empty
  `history` from the client, changes nothing and answers ACP
  `resource_not_found` (`-32002`) with the id in `data.sessionId`: no session,
  slot, or MCP server is created, and no file is written. A session that the
  process still holds is replayed from memory.
- **Listing.** `initialize` declares `additionalDirectories`, `close`, `delete`,
  `list`, `options`, `resume`, `systemPrompt`, and `title` in
  `sessionCapabilities`. `session/list`
  lists the sessions that ACP saved by itself, the ones `session/delete` deletes:
  one entry per session id, from
  the most recent of its saved sessions, with its `sessionId`, its `cwd` (the
  working directory it was saved in), its name as `title`, and the time it was
  last saved as `updatedAt` (ISO 8601). The most recently saved session comes
  first, and sessions saved at the same moment come in the order of their id.
  With `cwd`, an absolute path, only the sessions saved in exactly that
  directory are listed: `cwd` is resolved as `session/new` and `session/load`
  resolve it, symbolic links included, and every entry carries the `cwd` the
  client sent, so `session/load` with it finds the session. Another folder
  with the same name, which shares the project's saved sessions, is not
  listed. Without `cwd` every project is listed, each entry with the
  directory it was saved in. A page holds 50 sessions; while more remain, the
  reply has `nextCursor`, an opaque token the client sends back as `cursor`
  for the next page. A `cwd` that is not an absolute path, or a `cursor` that
  no reply gave, answers `-32602`. The sessions you saved with `/sessions`
  and a session without turns are not listed, and listing only reads the
  saved sessions: it restores, opens, and changes nothing. A session deleted
  with `session/delete` or from `/sessions` is no longer listed.
- **Deleting.** `session/delete` with the session's `sessionId` closes the
  session as `session/close` does, if the agent still runs it, then deletes
  the saved sessions that ACP saved for that id, in every project, each with
  its entry in `sessions.json`, and answers `{}`.
  Deleting a session that does not exist or was already deleted also answers
  `{}`; a saved session that cannot be removed answers with an error.
  A saved session you saved with `/sessions` under the same id stays.
  Deleting the session from `/sessions` works too, but a session the agent
  still runs is saved again by its next turn. `session/close` deletes
  nothing. After a deletion, `session/load` of the id restores the copy you
  saved with `/sessions` under that id in the project of `cwd`, if there is
  one: the most recently saved one of that id, when ACP has none left. The
  next turn of that session saves it again as an ACP session, so
  `session/list` lists it again and `session/delete` deletes it. Without a
  copy, `session/load` of the id answers `resource_not_found` (see **Nothing
  saved**).

### Authentication Methods

`initialize` publishes authentication methods according to the client's
`clientCapabilities`:

- `zencode-client-compatibility` (`type: agent`, name **Continue with
  ZenCODE**) is published when the client declares an `auth` capability. It
  is a no-op confirmation, required by some clients (for example Xcode 27
  beta 3) before they open a session. It does not configure or authenticate
  any provider.
- `zencode-setup` (`type: terminal`, name **Set up ZenCODE**, `args:
  ["--setup"]`) is published when the client can run a terminal method: the
  standard `clientCapabilities.auth.terminal` as `true`, or, for clients that
  predate that field, `clientCapabilities._meta["terminal-auth"]` as `true`, as
  the ACP Registry validator declares it. The standard field decides alone when
  it is present, so `auth.terminal: false` never publishes the method, whatever
  the extension says, and declaring both never yields two methods. The client
  runs the args in a terminal: a client that knows the standard field appends
  them to the launch of its ACP connection (`zen --acp` with its base options
  `--agent`, `--model`, `--working-directory`, `--skills`,
  `--max-tool-rounds`, and `--max-output-tokens`, then `--setup`), which ZenCODE
  accepts and validates as an ACP launch, while a client that replaces the
  default launch runs `zen --setup`. Both forms open the interactive setup
  (provider and sign-in), also when ZenCODE is already configured, and the
  process exits when the setup ends, with status 0 once ZenCODE is configured:
  no chat opens and no `/exit` is needed. Every other option still conflicts
  with `--setup`. The client then reconnects and initializes the agent again.

If both capabilities are declared, both methods are published, with the
`agent` method first. If neither is declared, `authMethods` is empty.

### Before ZenCODE Is Configured

When `zen --acp` runs without the configuration
required by the setup (`settings.json` or `agents.json` missing or invalid,
or no model configured), the interactive setup does not start inside the ACP
stream, and stdout still contains only JSON-RPC messages:

- `initialize` responds normally with `authMethods` and an empty model list.
- `session/new`, `session/load`, `session/resume`, `session/options`,
  `session/prompt`, and `_zencode/model/preload` respond with the ACP error `auth_required` (code
  `-32000`) and this message:

  ```text
  Authentication required: ZenCODE is not configured. Use the "Set up ZenCODE" terminal authentication method, or run `zen --setup` in a terminal.
  ```

- `session/list`, `session/set_title`, and `session/delete` respond as usual: they
  only read, rename, and delete the saved sessions (see
  [Session History](#session-history)).

When ZenCODE is configured but the saved API keys and sign-ins cannot be read,
ACP behaves the same way, and the `auth_required` message is
`Authentication required: ` followed by the reason (see
[Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)).

The configuration is not reloaded while the agent runs. After setup, the client
must restart the agent; the `zencode-setup` flow does this by itself. If setup
is cancelled, ZenCODE stays unconfigured and those requests keep returning
`-32000`.

### Sub-agents as Sessions

A v1 client that declares `clientCapabilities.subagents` in `initialize`, as an
object, reads each sub-agent as a child session, as a v2 client does (see
**Sub-agents** in [ACP v2](#acp-v2)): a `subagent_update` of its parent announces it
with its name, its profile and task, and its directory, and the messages it
receives, its text and reasoning, its tool calls, its permission requests, its
context use, and its model arrive with its own `sessionId`. The session keeps one
tool-call row for each execution, with a link to the child and the final answer.
For any other v1 client, also one that sends `null` or another value, nothing
changes: sub-agents are rows of the session, and no message names a child. A
repeated `initialize` changes this only while no session is open.

ACP v1 says less than v2:

- **State.** The `state` of the `subagent_update` is the only report: `running`,
  `requires_action` while a permission leaves the sub-agent nothing else to do, and
  `idle` with its `stopReason`, and the `error` when it failed. Nothing tells what
  goes on in the background, so the processes a sub-agent starts are not shown.
- **Tool calls.** A `tool_call` and then its `tool_call_update`, with diffs of the
  whole old and new text. ACP v1 has no cancelled calls: one that was stopped is
  `failed`.
- **After the prompt.** Its response does not end the sub-agents: their updates and
  their requests go on.
- **Cancel.** `session/cancel` with the id of a child stops that sub-agent alone,
  while its `capabilities` have `cancel`, with the same effects as in v2. ZenCODE
  withdraws no request on v1: the client answers the ones of a sub-agent that was
  cancelled or closed, and that answer permits nothing. Any other request with the
  id of a child answers `-32602`, `session/load`, `session/resume`, and
  `session/set_mode` included, and there is no way to write to a sub-agent.
  `session/cancel` of the session stops the sub-agents its turn waits for with
  `agent.wait` in the same way, and the prompt answers `cancelled` after their
  last state; the other sub-agents go on. For a client that does not declare
  `subagents` they all go on.
- **Files.** What a sub-agent reads and writes in the editor (`fs/read_text_file`
  and `fs/write_text_file`) is asked with the `sessionId` of its child session.
- **Load and resume.** The client forgets the children when it asks, and hears of
  them again. Before the response of `session/load` come, with the history, only
  their names, roles, and directories; after the response of either, for each
  sub-agent that is not closed, what the client can send, its state, and its model.
  A state that changes before the response of `session/load` is told after it. The
  text a sub-agent wrote before is not replayed. One that was already closed is only
  named, and a saved session has no child session.
- **Close.** `session/close` ends the children with the session: the text they had
  written arrives before the response, without a last state, and nothing after it.

### ACP v2

A client gets ACP v2 only when it asks for it; nothing changes for a v1 client.
A `protocolVersion` below 1 answers `-32022` with `data`
`{"requested": 0, "supported": [1, 2]}`, and one that is not an integer from 0 to
65535 answers `-32602`. `initialize` can be repeated until the client sends any
other request. After that, a v2 connection refuses it with `-32600`, and a v1
connection stays on v1: it answers every later version with v1. A v2 client sends
`info`, with a `name` and a `version`, and its `capabilities`.

Saved sessions, the session title, the appended system prompt, the additional
workspace roots, and an unconfigured ZenCODE work as described above. The rest
differs as follows.

- **Advertised.** `initialize` answers `protocolVersion: 2`, `info`,
  `authMethods`, `_meta.models`, and `capabilities.session`: `prompt` (`image`
  and `embeddedContext`), `mcp` (`stdio` and `http`), `delete`,
  `additionalDirectories`, `systemPrompt`, `options`, and `title`.
- **Methods.** `initialize`, `auth/login`, `auth/logout`, `session/new`,
  `session/resume`, `session/options`, `session/list`, `session/set_title`,
  `session/close`, `session/delete`, `session/prompt`, `session/cancel`,
  `session/set_config_option`, `terminal/cancel`, `$/cancel_request`, and the
  `_zencode/*` extensions. Any other method,
  `session/load` and `session/set_mode` included, answers `-32601`. A
  `session/prompt` or `session/set_config_option` for a session that is not open
  on the connection, and a `session/resume` for one ZenCODE does not have,
  answer `-32002`; `session/cancel` ignores such a session. For the child session
  of a sub-agent only `session/cancel`, and `terminal/cancel` for a terminal it
  shows, are accepted: any other request answers `-32602`.
- **Not offered.** There is no cancellation of a single tool call, and no
  `auth/status`. There is no client file system: ZenCODE reads and writes files on disk, and does not see what the
  editor has not saved. Audio prompts are refused.
- **Sub-agents.** Each sub-agent is a child session, which a `subagent_update` of
  its parent, the session, announces with its name, its profile and task, and its
  directory. The child shows what the agent does as the session shows what the
  main agent does: the messages it receives, its text and reasoning as they are
  written, every tool call with its diffs, its permission requests, the processes
  it starts, its context use, its model, and its state, which the parent repeats.
  A sub-agent that gets more work goes on in the same child session. The client
  can watch it and cancel what it does (see **Cancel and close**): a prompt with
  `@handle` is the way to write to it. The session itself keeps one tool-call row
  for each execution, with a link to the child and the final answer. While Telegram drives the session, the tool calls of the
  sub-agents and their permission requests are in the chat, not in the child. A
  sub-agent whose directory ZenCODE cannot tell is only a row, as in v1.
- **Prompts wait their turn.** A prompt is never refused because the session is
  busy with another prompt, a turn from Telegram, or a reconfiguration: it
  waits, and prompts run in the order they arrived. `session/prompt` is
  answered with `{"messageId": …}` when its turn starts, followed by a
  `user_message` with the blocks as the client sent them and a `running` state.
  A prompt that cannot be prepared, such as one with content other than `text`,
  `resource_link`, `image`, or `resource`, answers a JSON-RPC error and adds no
  message. Data the model does not receive, a binary `resource` that is not an
  image or a video or anything larger than 20 MB, is named in a `notice`. After
  the answer, a turn never ends with a JSON-RPC error: it ends with an `idle`
  state. Only a message to the live chat does not wait.
- **Messages to the live chat.** A prompt that starts with `@` and a participant
  goes to the [live chat](#live-agent-chat) at once, as in the terminal and the
  app, also while a turn runs, which goes on undisturbed, and while Telegram
  drives the session: `@coordinator` writes to the main agent, `@all` to it and
  every active sub-agent, and the `@handle` of an active sub-agent, such as
  `@worker look at the lexer`, to that one. The handle is the name of the agent in
  lower case, with dashes for spaces and a number when the name was already taken
  (`@worker-2`); upper and lower case are the same. An `@name` never chooses an
  agent profile: any other name is the text of an ordinary prompt, which waits its
  turn. The recipients get the rest of the text and the other blocks as text,
  without the context Xcode adds; as of every message of the live chat, a
  sub-agent reads 40 lines at most and is told how many are left out. The prompt
  is answered with a `messageId` and followed by its `user_message` once the chat
  has the message. While a turn runs, the state does not change; otherwise
  `running` and `idle` follow. The main agent reads `@coordinator` and `@all`
  after the next tool calls of its turn, or else in a turn of its own, which
  starts before the prompts that arrive later and which `session/cancel` covers.
  A message to a sub-agent also shows in its child session, as a
  `session_message`; what the agent writes to the coordinator or to you is a
  `session_message` of the session, and what the agents write to each other shows
  only in the child that receives it. The conversation keeps a message only when
  a turn of its own read it: a replay shows any other only during the turn it was
  sent in, and not when that turn is from Telegram. A message without text, with
  an image, or longer than 12,000 characters, and one for an agent that has just
  left, answer `-32602`; one the chat does not take answers `-32603`. None of them
  adds a message.
- **Retries.** An `idempotencyKey` (1 to 255 characters) makes a retry safe: the
  same key answers the same `messageId` and inserts nothing, and while the first
  request still waits, both are answered together. A key is recognized for as
  long as its message is kept in the conversation, after a restart too. For a
  message the conversation does not keep (a command, a message to the live chat,
  or one a compaction dropped), it is recognized while the session stays open. A
  prompt that answered an error frees its key.
- **Commands.** A command ZenCODE answers without the model, such as `/tasks` or
  `/skills`, is a prompt like the others: it waits for the running turn, gets a
  `messageId`, and reports `running` and `idle`. The conversation does not keep
  it, so a replay does not show it. While Telegram drives the session, a line
  other than `/telegram`, `/telegram off`, and a message to the live chat still
  gets the refusal text, after a running turn from Telegram has ended.
- **State.** `state_update` says what a session is doing: `running`;
  `requires_action` while a permission request of its agent leaves nothing else to
  go on (the request of a sub-agent changes the state of its child session only);
  and `idle`, with the `stopReason` of the last turn, if there was one. A failed turn has
  `stopReason: "error"` and an `error`. A turn from Telegram is reported too.
  Before `idle`, every tool call the turn left open gets a final status,
  `cancelled` or `failed`. The `background` list names what goes on without the
  turn: the rows and the child sessions of the sub-agents it created that still
  work, except while the turn waits for them with `agent.wait`, and the terminals
  of the processes its agent left running.
- **Background processes.** A process that `local.exec` starts with
  `background: true` is a terminal the client shows and can stop, in the session
  of the agent that started it: that of a sub-agent is in its child session. The
  tool call that started it is `completed` and shows the terminal in its
  `content`. A `terminal_update` gives the `command` and the `cwd`,
  `terminal_output_chunk` the output as the process writes it, and a last
  `terminal_update` the `exitStatus`: the exit code, or the name of the signal.
  The secrets of ZenCODE are replaced in this output, as in a tool result.
  The process never waits for the client: when it writes faster than the output
  can be sent, a `terminal_update` replaces what the client holds with the last
  256 KB. Until the process ends its `capabilities` have `cancel`, and
  `terminal/cancel` (`sessionId`, `terminalId`) stops that process alone, also when
  the sub-agent that started it rests or is closed. The empty response says that
  the process was asked to stop, and the `exitStatus` that it did; a process that
  ignores it is killed after a while. A terminal that has ended, or that the
  session does not show, answers `-32602`. The sessions of a connection share one backend, and opening a session
  or running a turn with another model, agent, or working directory than the
  last one replaces it: that stops every process and every sub-agent that runs,
  whichever session started it, and their end is reported: a sub-agent is `idle`
  with an `error`, "Interrupted."
- **Cancel and close.** `session/cancel` answers `-32800` to the prompts still
  waiting and ends the running turn as `idle` with `cancelled`. The sub-agents that
  turn waits for with `agent.wait` stop with it, each as if its own child session
  had been cancelled, and the session is `idle` once they are; the ones in the
  latest `background` list, and the background processes, go on. A sub-agent that
  ends by itself meanwhile keeps its end. A turn from Telegram stops alone: the
  sub-agents it waits for go on too. `$/cancel_request` drops one waiting prompt.
  `session/cancel` with the id of a child session stops that sub-agent alone,
  while its `capabilities` have `cancel`: the session and the other sub-agents go
  on. Its permission requests are withdrawn, the tool calls it was running end as
  `cancelled`, the ones that had ended keep their status, and the child is `idle`
  with `cancelled`. A sub-agent without a task then takes the next message in the
  same child session. One that works on a task is closed, and its task becomes
  `cancelled`. The `capabilities` of a sub-agent that is closed are `{}`. A
  cancellation that arrives when the turn has already ended changes nothing.
  `session/close` also answers the waiting prompts with `-32800`, reports `idle`
  with `cancelled` if a turn was running, withdraws the permission requests of the
  sub-agents, stops them and the background processes of the session, and then
  replies: nothing of the session or of its children follows.
- **Setup.** `cwd` is required and absolute, and for an open session it must be
  its working directory. `mcpServers` and `additionalDirectories` are the
  complete lists: leaving one out asks for none. Each MCP server needs a `type`
  (`stdio` or `http`), a unique `name`, and for `stdio` an absolute `command`.
  `configOptions` can give initial values, `{ "configId": …, "type": "id", "value":
  … }`: they are not saved as defaults, and a value the session does not accept is
  ignored. `session/options` tells them before the session is open, as over v1,
  with its `availableCommands` instead of the modes; the commands can change once
  the MCP servers of the session run. A malformed parameter answers
  `-32602`. An MCP server that cannot be started is reported with a `notice`. A
  request cannot choose the agent, the tools, or the history: `agentId`,
  `modelId`, `history`, and the other parameters that ACP does not define, which
  v1 accepts, are ignored. A new session has the agent of `--agent` or
  `ZENCODE_AGENT_NAME`, else the project's default, and a resumed one its own; the
  model is a `configOptions` value. Every parameter has only its ACP name.
- **Resume.** `session/resume` opens a saved session or synchronizes an open
  one; there is no `session/load`. Only `replayFrom: {"type": "start"}` replays
  the history: each message and tool call whole (`user_message`,
  `agent_message`, `agent_thought`, `tool_call_update`), the plan, and then
  `replay_complete`. The title, the child sessions of the sub-agents that are not
  closed, the background work (a terminal with its latest output), and the current
  states follow, then the reply; without `replayFrom` they come with no history.
  Before the history of the session come its child sessions: each is announced
  again, with the turn its sub-agent is running, whole and with its live ids, and
  its own `replay_complete`. The turns it ended are not kept, and a `notice` in the
  child says so. A sub-agent that is closed has only its name and its role, for the
  last 256; nothing says how it ended. What the client can cancel, and the states,
  come after the history. A saved session has no child session. A user message
  keeps the id its prompt was answered with. The agent messages and thoughts of an ended turn get ids that stay the
  same in every replay, also after a restart, while a turn still running is
  repeated with its live ids. A tool call that has no result and is not running
  is `cancelled`. What the session does meanwhile arrives after the replay. A
  second replay before the first one is answered gets `-32600`. When the resume of
  an open session fails, the states of its sub-agents, and what the client can
  cancel, come again after the error.
- **Limit of resume.** While a turn runs, a `session/resume` of the open session
  that changes its MCP servers, system prompt, or additional directories is
  refused with `-32602`. Leaving out `mcpServers` or `additionalDirectories` is
  a change when the session has some.
- **Options.** `session/set_config_option` (`configId`, `type: "id"`, `value`)
  is accepted while a turn runs: that turn ends as it started, and the next one
  uses the new value. The reply carries all `configOptions`, and the choice is
  saved as the default, as in v1. There are no session modes.
- **Permissions.** `session/request_permission` is of the session of the agent
  that asks, and has a `title`, a `description`, and a `subject`: the `command` and `cwd` of a shell command, or else the tool
  call. The names of the two "always" options say what they cover. An approval
  holds for the session, in every folder, for each program of a command with any
  arguments, or else for the exact operation; `permissions.json` has no part in
  it. A rejection lasts for the session, in the folder, and for
  the sub-agent, that asked. A request ZenCODE no longer waits for is withdrawn
  with `$/cancel_request`.
- **Diffs and plan.** A file change is a `diff` with the absolute `path` and the
  operation (`add`, `modify`, or `delete`), plus a `git_patch` when ZenCODE can
  build a reliable one (never for a binary file). The patch uses absolute paths,
  without `a/` and `b/`. The plan is a `plan_update`, where a cancelled task has
  the status `cancelled`.
- **Authentication.** The only method is `zencode-setup` (`type: terminal`),
  offered when `capabilities.auth.terminal` is an object. `auth/login` answers
  `-32602`, because the setup runs in a terminal. `auth/logout` answers `{}` and
  does **not** delete any credentials, which the terminal and the other channels
  use too. From then on, the requests that need authentication answer `-32000`
  until the client connects again. With no method offered, `auth/login` and
  `auth/logout` answer `-32601`.

## Telegram Mode

```bash
zen --telegram --agent <name> --working-directory ~/Projects
```

`zen --telegram` runs ZenCODE without the
TUI, for a machine that stays on: a Raspberry Pi, a home server, a Mac started
over ssh. It opens a session and hands it at once to the linked Telegram chat,
which drives it as it does after `/telegram on`: prompts, voice notes, `/plan`,
`/goal`, `/review`, the permission replies `/allow`, `/always`, and `/deny`,
`/status`, `/changes`, `/diff`, `/chat`, the selection menus `/sessions`,
`/models`, `/think`, and `/agents`, and `/help`. The chat receives the same
output as after `/telegram on`: responses, reasoning blocks, tool activity, the
task-graph card, and the sub-agent status (see
[Terminal TUI Commands](#terminal-tui-commands)). `/undo` answers `/undo is not
available in a session started with zen --telegram.` The mode works on Linux and
macOS, with any agent.

Telegram must be set up and paired before you start it, with `zen --setup`
(over ssh too). The mode never starts setup, and without a valid configuration
it stops with the not-configured message and exit status `1` (see [Startup
Without a Valid Configuration](#startup-without-a-valid-configuration)). It
never reads standard input or the terminal: standard input is redirected from
`/dev/null`.

The agent, model, skills, working directory, and limits come from `--agent`,
`--model`, `--skills`, `--working-directory`, `--max-tool-rounds`, and
`--max-output-tokens` (or the matching `ZENCODE_AGENT_*` variables) and stay
the same until the process restarts: the chat has no `/models`, `/agents`, or
`/sessions`. With several models configured and none selected, pass `--model`.
The conversation is neither saved nor resumed across restarts, but the
incomplete task graphs of earlier sessions are offered to the linked chat at
startup (see [Startup](#startup)); project memory persists as usual.
On macOS the process keeps the Mac awake while the session is open, like the
other modes.

### Startup

The mode starts in this order:

1. It checks that Telegram is configured; otherwise it logs `ZenCODE: Telegram
   is not set up. Run zen --setup to configure and pair Telegram.`
2. It resolves the agent and the model.
3. It creates the session and preloads the model.
4. It links Telegram.
5. If earlier sessions of the project left incomplete task graphs, it sends the
   linked chat the menu **Open tasks from previous sessions**.

The menu in the chat is the one described in [Recovering Incomplete Tasks at
Startup](#recovering-incomplete-tasks-at-startup): the message lists the entries
with their details (`<pending> of <total> tasks pending · updated <date>`), and
the inline buttons are one per graph, **Delete old tasks…**, **Start fresh**,
and **Cancel**. Tapping a graph resumes it; a resumed
`/goal` workflow continues with the next message. **Delete old tasks…** sends a
list of toggles (☑/☐) with **Done** and **Cancel**; only the graphs you select
are deleted. While the menu is open, any other message gets `Choose an option
from the menu above.` and does not run. The notices of the result are sent to
the chat. A SIGINT or SIGTERM while the menu is open cancels it and stops the
process as described under [Stopping](#stopping).

Any error during the startup ends the process with status `1`, and the mode
does not retry: a missing pairing, an invalid configuration, saved API keys and
sign-ins that cannot be read, Telegram that cannot be reached, a model that
cannot be loaded. Restarting is left to
whatever launches the process, for example systemd (see below).

After the startup, long polling retries by itself, with waits that grow up to
60 seconds. Only the problems that retrying does not fix are logged: an invalid
bot token (HTTP 401 or 403), or another process using the same bot (HTTP 409),
as `ZenCODE: Telegram is not receiving messages. …`. When polling works again,
the log says `Telegram polling recovered; messages are being received again.`
A bot can have one polling process only, so give every always-on machine a bot
of its own instead of sharing one with `/telegram on` elsewhere.

### Log

The log goes to standard error, one line per event, as `<timestamp> <text>`: the
local time in ISO 8601, to the second, with its offset. A text of several lines
becomes one log line for each line that is not blank, each with its own
timestamp. Standard output stays empty. Prompts and responses are never logged.

```text
2026-11-05T10:00:00+01:00 Starting ZenCODE <version> in Telegram mode: agent <name>, model <id>, working directory <path>.
2026-11-05T10:00:02+01:00 Telegram remote control is active.
2026-11-05T10:00:02+01:00 Linked chat: <title>
```

A fatal error is logged as `ZenCODE: <error>`, followed by `Run 'zen --doctor'
for a redacted diagnostic report; enable diagnostic logging with zen --setup ›
Diagnostic logging to emit redacted diagnostics to the system log.` The
exception is a configuration that is missing or invalid (`settings.json` or
`agents.json` missing or invalid, or no model configured): ``ZenCODE is not
configured. Run `zen --setup` to configure it, then start zen again.`` is then
printed as is, without a timestamp or the `ZenCODE: ` prefix, before the mode
starts, and the process exits with status `1`.

### Stopping

- SIGHUP is ignored, so closing the ssh session does not stop the process.
- SIGTERM always stops it cleanly; so does SIGINT, unless the parent process
  left it ignored (as a non-interactive shell does for the commands it starts
  in the background).
- A stop cancels the turn in progress, closes the link, logs `Stopping
  (SIGTERM).` or `Stopping (SIGINT).` and then `Stopped.`, and exits with
  status `0`. A signal that arrives during the startup is a clean stop too,
  with status `0`.
- A second signal during the stop logs `Forced stop.` and exits at once with
  status `1`.
- The chat cannot stop the process.

### Example: start it over ssh and log out

```bash
zen --telegram --agent <name> --working-directory ~/Projects > ~/zen-telegram.log 2>&1 &
exit
```

Redirect the output as shown: once ssh is closed the terminal no longer exists,
and the log, which goes to standard error, would be lost. The process itself
survives, since SIGHUP is ignored and the writes to a terminal that has gone
are ignored. Read the log from the file, and stop the process with `kill`
(SIGTERM).

On a Mac the login keychain is locked over ssh: run `security unlock-keychain`
first, in the same session (see
[Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins)).

### Example: a systemd user unit

Save this as `~/.config/systemd/user/zen-telegram.service`, and adjust the
path of `zen` (`%h` is systemd's specifier for the home directory):

```ini
[Unit]
Description=ZenCODE Telegram session

[Service]
ExecStart=/usr/local/bin/zen --telegram --agent <name> --working-directory %h/Projects
Restart=on-failure
RestartSec=30

[Install]
WantedBy=default.target
```

Then:

```bash
systemctl --user daemon-reload
systemctl --user enable --now zen-telegram
loginctl enable-linger $USER      # start at boot and stay active without a login
journalctl --user -u zen-telegram -f
systemctl --user stop zen-telegram
```

`Restart=on-failure` restarts the process after a failed startup (status `1`,
for example when the network is not up yet at boot), and after 30 seconds
tries again. It does not restart it after an intentional stop (status `0`).

## Recommended Workflow

1. `zen --setup` — configure providers, models, agents, or features the first time, and whenever you want to change them later (leave the chat first).
2. `cd /path/to/project && zen` — start in the target project.
3. `/tools` and `/skills` — select tools and skills.
4. `/plan <goal>` or `/goal <goal>` — optional planning before editing. `/plan` delegates to a Planner sub-agent with an approval step; `/goal` works until completion or a genuine blocker, executing directly or delegating when useful with a persistent task graph.
5. Implement with the active profile.
6. `/changes diff` and Git — inspect changes.
7. `/review` — read-only review before commit.
8. `/sessions name` — save meaningful checkpoints.
9. Update project memory at handoff points (via `memory.write` / `memory.update`).

## Troubleshooting

- **``ZenCODE is not configured. Run `zen --setup` to configure it, then start zen again.``**: required configuration (`settings.json` or `agents.json`) is missing or invalid, or no model is configured. Run `zen --setup`, complete it, and start `zen` again; no mode except ACP opens setup by itself. Use `zen --setup` later to reconfigure. When a file is invalid, the line that follows names it and the problem: fix the file by hand to keep its content, or let setup rewrite it (it asks when it opens for `settings.json`, and from Agents for `agents.json`), which keeps the previous file with the `.invalid` suffix.
- **`The API keys and sign-ins … cannot be read …`, or `… cannot be used …`**: the message says what to do; see [Saved API Keys and Sign-ins](#saved-api-keys-and-sign-ins).
- **macOS asks again for the keychain password or for privacy permissions after every update**: `zen` is signed ad hoc. Run the installer again in a terminal of your Mac session, and install into a folder that your user cannot change, nor any folder above it; see [Code Signing on macOS](#code-signing-on-macos).
- **An ACP client reports "Authentication required: ZenCODE is not configured"**: start the client's **Set up ZenCODE** method, or run `zen --setup` in a terminal, complete setup, and restart the agent in the client. See [ACP Mode](#acp-mode).
- **Model not found**: run `/models` or check `settings.json`.
- **A profile is never chosen for delegation**: check its role compatibility, its tool grant, and that it has a model binding with a capability — see [bindings.md](bindings.md).
- **No tools available**: use `/tools`, switch profile, or check ACP client tool exposure.
- **A command fails with `Operation not permitted`, `Permission denied`, or a network error**: it may have run in the [sandbox](#command-sandbox) of `local.exec`, which limits writes and has no network. Approve it when the model asks with `unsandboxed`, or run it yourself in a terminal.
- **No command runs in the sandbox, and `local.exec` asks for every command that is not approved**: `commandSandboxEnabled` is `false`, or the [sandbox](#command-sandbox) cannot be used: for example on macOS when `zen` runs inside another sandbox, or after an update moved the running `zen` or app (quit it and start it again), and on Linux without Landlock or unprivileged namespaces. The [diagnostic log](#diagnostics), if you turned it on, says why.
- **A command ends with exit status 71 and `The command was not run, because the process sandbox is not available.`**: the system refused the sandbox when the command started. The rest of the message says why.
- **`/feature` unavailable**: the command belongs to the `builder` role, so switch to `/agents Builder` (or to another profile with that role). To have a tool built without switching, an agent with `sub-agents` can offer it and, once you agree, delegate it to a Builder sub-agent; see [Autonomous Feature Development](builder.md#autonomous-feature-development).
- **The model never offers to have a missing tool built or an existing tool changed, or a tool it built appears without `/tools`**: both are the Builder delegation of that section. When no tool can do the work, the model asks whether you want a new feature developed, and when an existing tool of a generated feature lacks something or could be improved it asks whether you want that tool changed; it delegates after you agree (or at once when you asked for it) and not before that. It never offers to change a core tool or a tool of a bundled or optional feature. It needs `sub-agents` in the session's tools and a delegatable profile with the `builder` role associated with the project (`/agents`); removing either turns it off. Only the exposure ends with the conversation: the feature stays enabled, and you select it from `/tools` after a restart.
- **Optional feature tools are missing**: install the package with `zen --install-features <id>` (or choose it in setup), then enable/select it with `/tools`.
- **`/plan` or `/review` needs sub-agents**: enable `sub-agents` with `/tools` or switch profile. `/goal` does not require sub-agents; delegation is optional.
- **Xcode tools missing**: make sure Xcode is running. See [xcode.md](xcode.md).
- **Confluence tools report `Confluence is not configured` or a missing API token**: they read the Atlassian site, email, and token stored by the Jira tools and never ask for them. Install `jira-tools` and run its setup once (see [Confluence tools](#confluence-tools)); do not paste the token into the chat. `Confluence rejected the stored Atlassian credentials` (HTTP 401) means the token is wrong, revoked, or expired; `Confluence denied access` (HTTP 403) means the account cannot read that content.
- **Figma tools missing**: install the bundled `figma-tools` feature and sign in with `figma.login`. The sign-in page opens in the system browser on macOS and Linux; if no browser can be opened, run `figma-tools-feature --login` in a terminal and open the address it prints in a browser on the same machine.
- **Live voice or Telegram voice messages do not work**: see the troubleshooting table in [voice.md](voice.md#troubleshooting).
- **A scheduled prompt fails, never runs, or sends no mail**: see [Errors and fixes](#errors-and-fixes) for `/cron`.
